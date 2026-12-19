import Foundation

/// User settings shared by the app and the widget.
public struct ConnectionSettings: Codable, Sendable, Equatable {
    public static let defaultPort: UInt16 = 30000
    /// Marstek's default depth of discharge is 88 %, i.e. a 12 % reserve.
    public static let defaultReservePercent: Double = 12

    public var host: String
    public var port: UInt16
    public var polarity: PowerPolarity
    public var energyCounterScale: EnergyCounterScale
    public var temperatureScale: TemperatureScale
    /// SOC at which discharging stops, used for the "time until empty" estimate.
    public var dischargeReservePercent: Double
    /// Planned grid outages ("will the battery last until the power is back?").
    public var outage: OutageSchedule

    public init(host: String = "", port: UInt16 = ConnectionSettings.defaultPort,
                polarity: PowerPolarity = .standard, energyCounterScale: EnergyCounterScale = .automatic,
                temperatureScale: TemperatureScale = .automatic,
                dischargeReservePercent: Double = ConnectionSettings.defaultReservePercent,
                outage: OutageSchedule = OutageSchedule()) {
        self.host = host
        self.port = port
        self.polarity = polarity
        self.energyCounterScale = energyCounterScale
        self.temperatureScale = temperatureScale
        self.dischargeReservePercent = dischargeReservePercent
        self.outage = outage
    }

    // Tolerant decoding: settings saved by older versions lack the newer keys.
    private enum CodingKeys: String, CodingKey {
        case host, port, polarity, energyCounterScale, temperatureScale, dischargeReservePercent, outage
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try container.decodeIfPresent(UInt16.self, forKey: .port) ?? Self.defaultPort
        polarity = try container.decodeIfPresent(PowerPolarity.self, forKey: .polarity) ?? .standard
        energyCounterScale = (try? container.decodeIfPresent(EnergyCounterScale.self, forKey: .energyCounterScale)) ?? .automatic
        temperatureScale = (try? container.decodeIfPresent(TemperatureScale.self, forKey: .temperatureScale)) ?? .automatic
        dischargeReservePercent = try container.decodeIfPresent(Double.self, forKey: .dischargeReservePercent)
            ?? Self.defaultReservePercent
        outage = (try? container.decodeIfPresent(OutageSchedule.self, forKey: .outage)) ?? OutageSchedule()
    }

    public var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var isConfigured: Bool { !trimmedHost.isEmpty }

    public var endpointDescription: String { "\(trimmedHost):\(port)" }

    /// Identifies the data source (one battery address).
    public var targetID: String { endpointDescription }

    public var scalingOptions: ScalingOptions {
        ScalingOptions(polarity: polarity, energyCounterScale: energyCounterScale, temperatureScale: temperatureScale)
    }
}

/// Device info cached per host (firmware/hardware drive value scaling).
public struct CachedDevice: Codable, Sendable, Equatable {
    public var info: DeviceInfo
    public var host: String
    public var fetchedAt: Date

    public init(info: DeviceInfo, host: String, fetchedAt: Date = Date()) {
        self.info = info
        self.host = host
        self.fetchedAt = fetchedAt
    }
}

/// Persistence shared between the app and the widget extension.
///
/// The default implementation is App Group `UserDefaults`. If the App Group can't be provisioned
/// (see README), `isSharedWithWidget` is false and each process keeps its own copy; the widget
/// then fetches on its own. Swapping in another source (e.g. a widget configuration intent) only
/// requires a different conformance.
public protocol SharedStore: SettingsStoring, SnapshotCaching, DeviceCaching, ExchangeLogging, PublishedOutageCaching {
    /// True when the store really is shared across processes.
    var isSharedWithWidget: Bool { get }
}

// Role protocols (Interface Segregation): each consumer depends only on what it uses.

/// Persisted user settings.
public protocol SettingsStoring: AnyObject, Sendable {
    func loadSettings() -> ConnectionSettings
    func saveSettings(_ settings: ConnectionSettings)
}

/// The last good snapshot (shared with the widget).
public protocol SnapshotCaching: AnyObject, Sendable {
    func loadSnapshot() -> BatterySnapshot?
    func saveSnapshot(_ snapshot: BatterySnapshot)
}

/// Device info used for scaling.
public protocol DeviceCaching: AnyObject, Sendable {
    func loadDevice() -> CachedDevice?
    func saveDevice(_ device: CachedDevice)
}

/// The last fetched published outage schedule (shared with the widget).
public protocol PublishedOutageCaching: AnyObject, Sendable {
    func loadPublishedOutages() -> PublishedOutages?
    func savePublishedOutages(_ outages: PublishedOutages)
}

/// Protocol debug log.
public protocol ExchangeLogging: AnyObject, Sendable {
    func loadLog() -> [ExchangeRecord]
    func appendLog(_ records: [ExchangeRecord])
    func clearLog()
    /// Writes buffered entries now (call before the process may be suspended).
    func flushLog()
}

extension ExchangeLogging {
    public func appendLog(_ record: ExchangeRecord) {
        appendLog([record])
    }

    /// Unbuffered implementations have nothing to flush.
    public func flushLog() {}
}

extension DeviceCaching {
    /// Cached device info if it belongs to `host`.
    public func device(for host: String) -> CachedDevice? {
        guard let cached = loadDevice(), cached.host == host else { return nil }
        return cached
    }
}

// MARK: - UserDefaults implementation

public final class UserDefaultsSharedStore: SharedStore, @unchecked Sendable {
    public static let appGroupInfoKey = AppGroup.infoKey
    public static let maxLogEntries = 80

    private enum Key {
        static let settings = "marstek.settings.v1"
        static let snapshot = "marstek.snapshot.v1"
        static let device = "marstek.device.v1"
        static let publishedOutages = "marstek.outages.v1"
        static let log = "marstek.log.v1"
        static let logVersion = "marstek.log.version"
    }

    private let defaults: UserDefaults
    private let lock = NSLock()
    // Log entries are buffered in memory and written in batches: appending happens on the hot
    // request path, and rewriting the whole log for every UDP attempt is wasteful.
    private var pendingLog: [ExchangeRecord] = []
    private var flushScheduled = false
    private var logCache: (version: Int, records: [ExchangeRecord])?
    private let flushQueue = DispatchQueue(label: "MarstekKit.logFlush", qos: .utility)
    public static let logFlushDelay: TimeInterval = 1
    public let isSharedWithWidget: Bool
    public let appGroupID: String?

    public init(defaults: UserDefaults, isShared: Bool, appGroupID: String? = nil) {
        self.defaults = defaults
        self.isSharedWithWidget = isShared
        self.appGroupID = appGroupID
    }

    /// The App Group store when provisioned, otherwise the process-local standard defaults.
    public static func makeDefault(bundle: Bundle = .main) -> UserDefaultsSharedStore {
        if let groupID = AppGroup.identifier(bundle: bundle),
           AppGroup.containerURL(bundle: bundle) != nil,
           let defaults = UserDefaults(suiteName: groupID) {
            return UserDefaultsSharedStore(defaults: defaults, isShared: true, appGroupID: groupID)
        }
        return UserDefaultsSharedStore(defaults: .standard, isShared: false, appGroupID: nil)
    }

    public func loadSettings() -> ConnectionSettings {
        read(ConnectionSettings.self, Key.settings) ?? ConnectionSettings()
    }

    public func saveSettings(_ settings: ConnectionSettings) {
        lock.lock()
        defer { lock.unlock() }
        let previous = readUnlocked(ConnectionSettings.self, Key.settings)
        writeUnlocked(settings, Key.settings)
        // Cached data belongs to a specific battery; drop it when the target changes.
        if previous?.trimmedHost != settings.trimmedHost || previous?.port != settings.port {
            defaults.removeObject(forKey: Key.snapshot)
            defaults.removeObject(forKey: Key.device)
        }
    }

    /// Only returns a snapshot that belongs to the currently configured battery.
    public func loadSnapshot() -> BatterySnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let snapshot = readUnlocked(BatterySnapshot.self, Key.snapshot) else { return nil }
        let target = (readUnlocked(ConnectionSettings.self, Key.settings) ?? ConnectionSettings()).targetID
        if let source = snapshot.source, source != target { return nil }
        return snapshot
    }

    public func saveSnapshot(_ snapshot: BatterySnapshot) {
        write(snapshot, Key.snapshot)
    }

    public func loadDevice() -> CachedDevice? {
        read(CachedDevice.self, Key.device)
    }

    public func saveDevice(_ device: CachedDevice) {
        write(device, Key.device)
    }

    public func loadPublishedOutages() -> PublishedOutages? {
        read(PublishedOutages.self, Key.publishedOutages)
    }

    public func savePublishedOutages(_ outages: PublishedOutages) {
        write(outages, Key.publishedOutages)
    }

    public func loadLog() -> [ExchangeRecord] {
        flushLog()
        lock.lock()
        defer { lock.unlock() }
        let version = defaults.integer(forKey: Key.logVersion)
        if let logCache, logCache.version == version { return logCache.records }
        let records = readUnlocked([ExchangeRecord].self, Key.log) ?? []
        logCache = (version, records)
        return records
    }

    public func appendLog(_ records: [ExchangeRecord]) {
        guard !records.isEmpty else { return }
        lock.lock()
        pendingLog.append(contentsOf: records)
        let schedule = !flushScheduled
        flushScheduled = true
        lock.unlock()
        if schedule {
            flushQueue.asyncAfter(deadline: .now() + Self.logFlushDelay) { [weak self] in self?.flushLog() }
        }
    }

    public func flushLog() {
        lock.lock()
        defer { lock.unlock() }
        flushScheduled = false
        guard !pendingLog.isEmpty else { return }
        var log = readUnlocked([ExchangeRecord].self, Key.log) ?? []
        log.append(contentsOf: pendingLog)
        pendingLog.removeAll()
        if log.count > Self.maxLogEntries {
            log.removeFirst(log.count - Self.maxLogEntries)
        }
        writeUnlocked(log, Key.log)
        bumpLogVersion(cached: log)
    }

    public func clearLog() {
        lock.lock()
        defer { lock.unlock() }
        pendingLog.removeAll()
        defaults.removeObject(forKey: Key.log)
        bumpLogVersion(cached: [])
    }

    private func bumpLogVersion(cached records: [ExchangeRecord]) {
        let version = defaults.integer(forKey: Key.logVersion) &+ 1
        defaults.set(version, forKey: Key.logVersion)
        logCache = (version, records)
    }

    // MARK: Private

    private func read<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        lock.lock()
        defer { lock.unlock() }
        return readUnlocked(type, key)
    }

    private func write<T: Encodable>(_ value: T, _ key: String) {
        lock.lock()
        defer { lock.unlock() }
        writeUnlocked(value, key)
    }

    private func readUnlocked<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func writeUnlocked<T: Encodable>(_ value: T, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}

// MARK: - In-memory implementation (tests, previews)

public final class InMemorySharedStore: SharedStore, @unchecked Sendable {
    private let lock = NSLock()
    private var settings: ConnectionSettings
    private var snapshot: BatterySnapshot?
    private var device: CachedDevice?
    private var publishedOutages: PublishedOutages?
    private var log: [ExchangeRecord] = []

    public let isSharedWithWidget = true

    public init(settings: ConnectionSettings = ConnectionSettings(), snapshot: BatterySnapshot? = nil,
                device: CachedDevice? = nil) {
        self.settings = settings
        self.snapshot = snapshot
        self.device = device
    }

    public func loadSettings() -> ConnectionSettings { locked { settings } }
    public func saveSettings(_ settings: ConnectionSettings) { locked { self.settings = settings } }
    public func loadSnapshot() -> BatterySnapshot? {
        locked {
            guard let snapshot else { return nil }
            if let source = snapshot.source, source != settings.targetID { return nil }
            return snapshot
        }
    }
    public func saveSnapshot(_ snapshot: BatterySnapshot) { locked { self.snapshot = snapshot } }
    public func loadDevice() -> CachedDevice? { locked { device } }
    public func saveDevice(_ device: CachedDevice) { locked { self.device = device } }
    public func loadPublishedOutages() -> PublishedOutages? { locked { publishedOutages } }
    public func savePublishedOutages(_ outages: PublishedOutages) { locked { publishedOutages = outages } }
    public func loadLog() -> [ExchangeRecord] { locked { log } }
    public func appendLog(_ records: [ExchangeRecord]) { locked { log.append(contentsOf: records) } }
    public func clearLog() { locked { log.removeAll() } }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
