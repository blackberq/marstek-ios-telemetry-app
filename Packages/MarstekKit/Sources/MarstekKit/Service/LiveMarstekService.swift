import Foundation

/// Talks to a real battery through `UDPJSONRPCClient`.
///
/// Each refresh reads `ES.GetStatus` and `Bat.GetStatus`; slower tiers (`ES.GetMode`,
/// `EM.GetStatus`, `Wifi.GetStatus`, `Marstek.GetDevice`) only when their interval has passed.
/// Values not read in a refresh are carried over from the previous snapshot.
public final class LiveMarstekService: MarstekService {
    public let client: UDPJSONRPCClient
    private let scaling: ScalingOptions
    private let cache: (SnapshotCaching & DeviceCaching)?
    private let origin: ExchangeRecord.Origin
    private let tiers = TierState()

    /// Two methods in a row without any answer means the battery is unreachable; stop early.
    static let consecutiveTimeoutLimit = 2

    /// - Parameters:
    ///   - cache: where the last snapshot and device info are kept (nil = nothing persisted).
    ///   - log: receives every request/response for the Diagnostics screen.
    public init(
        configuration: UDPJSONRPCClient.Configuration,
        scaling: ScalingOptions = .standard,
        cache: (SnapshotCaching & DeviceCaching)?,
        log: ExchangeLogging?,
        origin: ExchangeRecord.Origin = .app,
        channelFactory: any DatagramChannelFactory = NWDatagramChannelFactory()
    ) {
        self.scaling = scaling
        self.cache = cache
        self.origin = origin
        self.client = UDPJSONRPCClient(
            configuration: configuration,
            channelFactory: channelFactory,
            observer: { record in
                var record = record
                record.origin = origin
                log?.appendLog(record)
            }
        )
    }

    /// Convenience: one store plays all roles.
    public convenience init(
        configuration: UDPJSONRPCClient.Configuration,
        scaling: ScalingOptions = .standard,
        store: SharedStore? = nil,
        origin: ExchangeRecord.Origin = .app,
        channelFactory: any DatagramChannelFactory = NWDatagramChannelFactory()
    ) {
        self.init(configuration: configuration, scaling: scaling, cache: store, log: store, origin: origin,
                  channelFactory: channelFactory)
    }

    private var host: String { client.configuration.host }
    /// Same format as `ConnectionSettings.targetID`.
    private var targetID: String { "\(host):\(client.configuration.port)" }

    public func fetchDeviceInfo() async throws -> DeviceInfo {
        let exchange = try await client.call(MarstekMethod.getDevice, params: MarstekMethod.deviceParams)
        let info = DeviceInfo(result: exchange.result, source: exchange.source)
        cache?.saveDevice(CachedDevice(info: info, host: host))
        return info
    }

    public func fetchSnapshot(options: FetchOptions) async throws -> BatterySnapshot {
        var run = RefreshRun()
        let now = Date()

        // 1. Device info (drives scaling). Cached; a failure here is not fatal.
        var device = cache?.device(for: host)
        if device == nil || now.timeIntervalSince(device?.fetchedAt ?? .distantPast) > options.deviceInfoMaxAge {
            if let info = try await run.attempt(MarstekMethod.getDevice, { try await self.fetchDeviceInfo() }) {
                device = CachedDevice(info: info, host: host)
            }
        }

        // 2. Fast tier, strictly one after another.
        let energySystem = try await run.attempt(MarstekMethod.energySystemStatus) {
            EnergySystemStatusResponse(result: try await self.client.call(MarstekMethod.energySystemStatus).result)
        }
        let battery = try await run.attempt(MarstekMethod.batteryStatus) {
            BatteryStatusResponse(result: try await self.client.call(MarstekMethod.batteryStatus).result)
        }
        // From here on, timeouts of optional methods must not discard the data we already have.
        run.hasCoreData = energySystem != nil || battery != nil

        // 3. Slow tiers.
        var mode: EnergySystemModeResponse?
        if energySystem == nil || tiers.isDue(.mode, interval: options.modeInterval, now: now) {
            mode = try await run.attempt(MarstekMethod.energySystemMode) {
                EnergySystemModeResponse(result: try await self.client.call(MarstekMethod.energySystemMode).result)
            }
            tiers.markFetched(.mode, at: now) // also on failure: a slow tier must not retry every refresh
        }

        var meter: EnergyMeterResponse?
        if !tiers.isUnsupported(.meter), tiers.isDue(.meter, interval: options.meterInterval, now: now) {
            meter = try await run.attempt(MarstekMethod.energyMeterStatus, unsupported: { self.tiers.markUnsupported(.meter) }) {
                EnergyMeterResponse(result: try await self.client.call(MarstekMethod.energyMeterStatus).result)
            }
            tiers.markFetched(.meter, at: now) // also on failure: a slow tier must not retry every refresh
        }

        var wifi: WifiStatusResponse?
        if !tiers.isUnsupported(.wifi), tiers.isDue(.wifi, interval: options.wifiInterval, now: now) {
            wifi = try await run.attempt(MarstekMethod.wifiStatus, unsupported: { self.tiers.markUnsupported(.wifi) }) {
                WifiStatusResponse(result: try await self.client.call(MarstekMethod.wifiStatus).result)
            }
            tiers.markFetched(.wifi, at: now) // also on failure: a slow tier must not retry every refresh
        }

        guard energySystem != nil || battery != nil || mode != nil else {
            throw run.firstError ?? .timeout
        }

        var snapshot = SnapshotAssembler.assemble(
            device: device?.info,
            energySystem: energySystem,
            battery: battery,
            mode: mode,
            meter: meter,
            wifi: wifi,
            polarity: scaling.polarity,
            energyCounterScale: scaling.energyCounterScale,
            temperatureScale: scaling.temperatureScale,
            warnings: run.warnings
        )
        snapshot.source = targetID
        snapshot = snapshot.fillingSlowFields(from: cache?.loadSnapshot())
        // Settings changed while this refresh ran: never write the old battery's data to the cache.
        guard !Task.isCancelled else { throw MarstekError.cancelled }
        cache?.saveSnapshot(snapshot)
        return snapshot
    }
}

/// When each slow tier was last read, and which methods the device doesn't implement.
private final class TierState: @unchecked Sendable {
    enum Tier: Hashable {
        case mode
        case meter
        case wifi
    }

    private let lock = NSLock()
    private var fetched: [Tier: Date] = [:]
    private var unsupported: Set<Tier> = []

    func isDue(_ tier: Tier, interval: TimeInterval?, now: Date) -> Bool {
        guard let interval else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard let last = fetched[tier] else { return true }
        return now.timeIntervalSince(last) >= interval
    }

    func markFetched(_ tier: Tier, at date: Date) {
        lock.lock()
        fetched[tier] = date
        lock.unlock()
    }

    func isUnsupported(_ tier: Tier) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return unsupported.contains(tier)
    }

    func markUnsupported(_ tier: Tier) {
        lock.lock()
        unsupported.insert(tier)
        lock.unlock()
    }
}

/// Bookkeeping for one refresh: collects per-method warnings and decides when to give up.
private struct RefreshRun {
    var warnings: [String] = []
    var firstError: MarstekError?
    var consecutiveTimeouts = 0
    var hasCoreData = false

    /// Runs one method. Returns `nil` for a tolerable failure, rethrows fatal ones.
    /// `unsupported` is called when the device reports the method doesn't exist.
    mutating func attempt<T>(_ method: String, unsupported: (() -> Void)? = nil,
                             _ body: () async throws -> T) async throws -> T? {
        do {
            let value = try await body()
            consecutiveTimeouts = 0
            return value
        } catch {
            let mapped = MarstekError.wrap(error)
            if mapped.abortsRefresh { throw mapped }
            if case .rpc(let code, _) = mapped, code == -32601, let unsupported {
                // An optional method this firmware doesn't have: expected, not worth a warning
                // (Diagnostics still logs it). It isn't asked again.
                unsupported()
                consecutiveTimeouts = 0
                return nil
            }
            if firstError == nil { firstError = mapped }
            warnings.append("\(method): \(mapped.shortMessage)")
            if mapped == .timeout {
                consecutiveTimeouts += 1
                if !hasCoreData, consecutiveTimeouts >= LiveMarstekService.consecutiveTimeoutLimit { throw mapped }
            } else {
                consecutiveTimeouts = 0
            }
            return nil
        }
    }
}
