import Foundation

/// App Group helpers shared by the stores.
public enum AppGroup {
    /// Info.plist key holding the App Group identifier (set from `Config.xcconfig`).
    public static let infoKey = "MarstekAppGroupID"

    public static func identifier(bundle: Bundle = .main) -> String? {
        guard let id = bundle.object(forInfoDictionaryKey: infoKey) as? String,
              !id.isEmpty, !id.contains("$(") else { return nil }
        return id
    }

    /// The shared container, or nil when the App Group isn't provisioned.
    public static func containerURL(bundle: Bundle = .main) -> URL? {
        guard let id = identifier(bundle: bundle) else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
    }
}

/// One point of recorded history. Short coding keys keep the file small.
public struct HistorySample: Codable, Sendable, Equatable {
    public var date: Date
    public var soc: Double?
    public var batteryPowerW: Double?
    public var gridPowerW: Double?
    public var meterPowerW: Double?
    public var temperatureC: Double?
    public var chargedWh: Double?
    public var dischargedWh: Double?
    public var meterImportWh: Double?
    public var meterExportWh: Double?
    /// Number of raw samples averaged into this one (nil = 1). Keeps repeated compaction exact.
    public var weight: Double?

    private enum CodingKeys: String, CodingKey {
        case date = "t", soc = "s", batteryPowerW = "p", gridPowerW = "g", meterPowerW = "m", temperatureC = "c"
        case chargedWh = "ci", dischargedWh = "co", meterImportWh = "mi", meterExportWh = "me", weight = "w"
    }

    public init(date: Date, soc: Double? = nil, batteryPowerW: Double? = nil, gridPowerW: Double? = nil,
                meterPowerW: Double? = nil, temperatureC: Double? = nil, chargedWh: Double? = nil,
                dischargedWh: Double? = nil, meterImportWh: Double? = nil, meterExportWh: Double? = nil,
                weight: Double? = nil) {
        self.date = date
        self.soc = soc
        self.batteryPowerW = batteryPowerW
        self.gridPowerW = gridPowerW
        self.meterPowerW = meterPowerW
        self.temperatureC = temperatureC
        self.chargedWh = chargedWh
        self.dischargedWh = dischargedWh
        self.meterImportWh = meterImportWh
        self.meterExportWh = meterExportWh
        self.weight = weight
    }

    public init(snapshot: BatterySnapshot) {
        self.init(date: snapshot.timestamp, soc: snapshot.soc, batteryPowerW: snapshot.batteryPowerW,
                  gridPowerW: snapshot.gridPowerW, meterPowerW: snapshot.meterPowerW,
                  temperatureC: snapshot.temperatureC, chargedWh: snapshot.totalChargedWh,
                  dischargedWh: snapshot.totalDischargedWh, meterImportWh: snapshot.meterImportWh,
                  meterExportWh: snapshot.meterExportWh)
    }
}

/// Persisted telemetry history, shared by the app and the widget.
public protocol HistoryStoring: AnyObject, Sendable {
    /// All samples, oldest first.
    func samples() -> [HistorySample]
    /// Records a snapshot (throttled to one sample per `minimumSpacing`). Returns true if stored.
    @discardableResult func record(_ snapshot: BatterySnapshot) -> Bool
    func replaceAll(_ samples: [HistorySample])
    func clear()
}

/// JSON file in the App Group container. Recent data is kept at one sample per minute; older
/// data is averaged into 15-minute buckets; anything beyond the retention window is dropped.
public final class FileHistoryStore: HistoryStoring, @unchecked Sendable {
    public static let minimumSpacing: TimeInterval = 60
    public static let fullResolutionWindow: TimeInterval = 48 * 3600
    public static let bucketSize: TimeInterval = 15 * 60
    public static let retention: TimeInterval = 35 * 24 * 3600

    /// On-disk format. The compaction time is persisted so the app and the widget (which creates a
    /// new store for every refresh) compact at most once an hour between them.
    private struct HistoryFile: Codable {
        var compactedAt: Date?
        var samples: [HistorySample]
    }

    private let fileURL: URL
    private let lock = NSLock()
    private var cache: HistoryFile?
    private var cacheModified: Date?

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// The history file in the App Group container (or Application Support without one).
    public static func makeDefault(bundle: Bundle = .main) -> FileHistoryStore {
        FileHistoryStore(fileURL: defaultDirectory(bundle: bundle).appendingPathComponent("history.json"))
    }

    /// Deletes the history file of the removed demo mode. The caller runs it once, off the main thread.
    public static func removeLegacyDemoHistory(bundle: Bundle = .main) {
        try? FileManager.default.removeItem(at: defaultDirectory(bundle: bundle).appendingPathComponent("history-demo.json"))
    }

    private static func defaultDirectory(bundle: Bundle) -> URL {
        let directory = AppGroup.containerURL(bundle: bundle)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    public func samples() -> [HistorySample] {
        lock.lock()
        defer { lock.unlock() }
        return loadUnlocked().samples
    }

    @discardableResult
    public func record(_ snapshot: BatterySnapshot) -> Bool {
        guard snapshot.hasData else { return false }
        lock.lock()
        defer { lock.unlock() }
        var file = loadUnlocked()
        if let last = file.samples.last, snapshot.timestamp.timeIntervalSince(last.date) < Self.minimumSpacing {
            return false
        }
        file.samples.append(HistorySample(snapshot: snapshot))
        file.samples.sort { $0.date < $1.date }
        if snapshot.timestamp.timeIntervalSince(file.compactedAt ?? .distantPast) > Self.compactionInterval {
            file.samples = Self.compact(file.samples, now: snapshot.timestamp)
            file.compactedAt = snapshot.timestamp
        }
        saveUnlocked(file)
        return true
    }

    public func replaceAll(_ samples: [HistorySample]) {
        lock.lock()
        defer { lock.unlock() }
        saveUnlocked(HistoryFile(compactedAt: nil, samples: samples.sorted { $0.date < $1.date }))
    }

    public static let compactionInterval: TimeInterval = 3600

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
        cache = HistoryFile(compactedAt: nil, samples: [])
        cacheModified = nil
    }

    /// Drops expired samples and averages old ones into buckets. Counters keep their last value.
    public static func compact(_ samples: [HistorySample], now: Date) -> [HistorySample] {
        let retentionStart = now.addingTimeInterval(-retention)
        let fullResolutionStart = now.addingTimeInterval(-fullResolutionWindow)
        var result: [HistorySample] = []
        var bucket: [HistorySample] = []
        var bucketKey: Int?

        func flush() {
            guard let first = bucket.first, let last = bucket.last else { return }
            if bucket.count == 1 {
                result.append(first)
                bucket.removeAll()
                return
            }
            // Weighted by how many raw samples each entry already represents.
            func average(_ path: KeyPath<HistorySample, Double?>) -> Double? {
                var sum = 0.0, weight = 0.0
                for sample in bucket {
                    guard let value = sample[keyPath: path] else { continue }
                    let w = sample.weight ?? 1
                    sum += value * w
                    weight += w
                }
                return weight > 0 ? sum / weight : nil
            }
            func latest(_ path: KeyPath<HistorySample, Double?>) -> Double? {
                bucket.reversed().lazy.compactMap { $0[keyPath: path] }.first
            }
            let midpoint = first.date.addingTimeInterval(last.date.timeIntervalSince(first.date) / 2)
            result.append(HistorySample(
                date: midpoint,
                soc: average(\.soc), batteryPowerW: average(\.batteryPowerW), gridPowerW: average(\.gridPowerW),
                meterPowerW: average(\.meterPowerW), temperatureC: average(\.temperatureC),
                chargedWh: latest(\.chargedWh), dischargedWh: latest(\.dischargedWh),
                meterImportWh: latest(\.meterImportWh), meterExportWh: latest(\.meterExportWh),
                weight: bucket.reduce(0) { $0 + ($1.weight ?? 1) }
            ))
            bucket.removeAll()
        }

        for sample in samples where sample.date >= retentionStart {
            if sample.date >= fullResolutionStart {
                flush()
                bucketKey = nil
                result.append(sample)
                continue
            }
            let key = Int(sample.date.timeIntervalSinceReferenceDate / bucketSize)
            if key != bucketKey {
                flush()
                bucketKey = key
            }
            bucket.append(sample)
        }
        flush()
        return result
    }

    // MARK: File I/O (lock held)

    private func loadUnlocked() -> HistoryFile {
        let modified = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate]) as? Date
        if let cache, modified == cacheModified {
            return cache
        }
        var file = HistoryFile(compactedAt: nil, samples: [])
        if let data = try? Data(contentsOf: fileURL) {
            if let decoded = try? Self.decoder.decode(HistoryFile.self, from: data) {
                file = decoded
            } else if let legacy = try? Self.decoder.decode([HistorySample].self, from: data) {
                file.samples = legacy // first version stored a bare array
            }
        }
        cache = file
        cacheModified = modified
        return file
    }

    private func saveUnlocked(_ file: HistoryFile) {
        guard let data = try? Self.encoder.encode(file) else { return }
        try? data.write(to: fileURL, options: .atomic)
        cache = file
        cacheModified = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate]) as? Date
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}

/// In-memory history for tests and previews.
public final class InMemoryHistoryStore: HistoryStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [HistorySample]

    public init(samples: [HistorySample] = []) {
        storage = samples.sorted { $0.date < $1.date }
    }

    public func samples() -> [HistorySample] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    @discardableResult
    public func record(_ snapshot: BatterySnapshot) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let last = storage.last, snapshot.timestamp.timeIntervalSince(last.date) < FileHistoryStore.minimumSpacing {
            return false
        }
        storage.append(HistorySample(snapshot: snapshot))
        return true
    }

    public func replaceAll(_ samples: [HistorySample]) {
        lock.lock()
        storage = samples.sorted { $0.date < $1.date }
        lock.unlock()
    }

    public func clear() {
        lock.lock()
        storage.removeAll()
        lock.unlock()
    }
}
