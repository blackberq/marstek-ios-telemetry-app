import Foundation

/// What a refresh should include. Slow-changing data is read less often to spare the
/// fragile API: `nil` interval = never, `0` = every refresh.
public struct FetchOptions: Sendable, Equatable {
    /// `ES.GetMode` (operating mode, CT fallback).
    public var modeInterval: TimeInterval?
    /// `EM.GetStatus` (CT meter).
    public var meterInterval: TimeInterval?
    /// `Wifi.GetStatus` (signal strength).
    public var wifiInterval: TimeInterval?
    /// Re-read `Marstek.GetDevice` when the cached copy is older than this.
    public var deviceInfoMaxAge: TimeInterval

    public init(modeInterval: TimeInterval?, meterInterval: TimeInterval?, wifiInterval: TimeInterval?,
                deviceInfoMaxAge: TimeInterval) {
        self.modeInterval = modeInterval
        self.meterInterval = meterInterval
        self.wifiInterval = wifiInterval
        self.deviceInfoMaxAge = deviceInfoMaxAge
    }

    /// Foreground app: ES + Bat every refresh, mode/meter every 30 s, Wi‑Fi every 5 min.
    public static let app = FetchOptions(modeInterval: 30, meterInterval: 30, wifiInterval: 300,
                                         deviceInfoMaxAge: 10 * 60)
    /// Widget: ES + Bat only (device info only if none is cached), to stay within its budget.
    public static let widget = FetchOptions(modeInterval: nil, meterInterval: nil, wifiInterval: nil,
                                            deviceInfoMaxAge: .infinity)

    /// Widget variant that also reads the CT meter (used when a meter is known to exist).
    public static let widgetWithMeter = FetchOptions(modeInterval: nil, meterInterval: 0, wifiInterval: nil,
                                                     deviceInfoMaxAge: .infinity)
}

/// Read-only access to one battery.
public protocol MarstekService: Sendable {
    /// `Marstek.GetDevice`, used by "Test connection". Caches the result.
    func fetchDeviceInfo() async throws -> DeviceInfo
    /// Reads the status methods sequentially and returns one combined snapshot.
    /// Throws only if no status method produced data.
    func fetchSnapshot(options: FetchOptions) async throws -> BatterySnapshot
}

extension UDPJSONRPCClient.Configuration {
    /// Foreground app: 5 s per request, one retry.
    public static func app(host: String, port: UInt16) -> Self {
        Self(host: host, port: port, requestTimeout: .seconds(5), maxRetries: 1,
             retryDelay: .milliseconds(500), minimumGap: .milliseconds(400))
    }

    /// Widget: shorter timeout and no retries; the whole refresh also has an overall budget.
    public static func widget(host: String, port: UInt16) -> Self {
        Self(host: host, port: port, requestTimeout: .seconds(4), maxRetries: 0,
             retryDelay: .milliseconds(300), minimumGap: .milliseconds(300))
    }
}

/// Creates services for a given configuration (Dependency Inversion: callers depend on this
/// abstraction, not on the concrete services).
public protocol MarstekServiceMaking: Sendable {
    /// - Parameter persistent: false for throw-away services (e.g. testing an unsaved address),
    ///   which must not overwrite the cache of the configured battery.
    func makeService(settings: ConnectionSettings, origin: ExchangeRecord.Origin, persistent: Bool) -> any MarstekService
}

/// Live UDP service.
public struct DefaultMarstekServiceFactory: MarstekServiceMaking {
    private let store: SharedStore?
    private let channelFactory: any DatagramChannelFactory

    public init(store: SharedStore?, channelFactory: any DatagramChannelFactory = NWDatagramChannelFactory()) {
        self.store = store
        self.channelFactory = channelFactory
    }

    public func makeService(settings: ConnectionSettings, origin: ExchangeRecord.Origin, persistent: Bool) -> any MarstekService {
        let cache: SharedStore? = persistent ? store : nil
        let configuration: UDPJSONRPCClient.Configuration = origin == .widget
            ? .widget(host: settings.trimmedHost, port: settings.port)
            : .app(host: settings.trimmedHost, port: settings.port)
        return LiveMarstekService(configuration: configuration, scaling: settings.scalingOptions, cache: cache,
                                  log: store, origin: origin, channelFactory: channelFactory)
    }
}

/// Runs `operation` with an overall deadline (used by the widget, whose refresh time is limited).
/// The operation is cancelled when the deadline passes and `MarstekError.timeout` is thrown.
public func withMarstekDeadline<T: Sendable>(
    _ duration: Duration,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    do {
        return try await withTimeout(duration, operation: operation)
    } catch is TimeoutElapsed {
        throw MarstekError.timeout
    }
}
