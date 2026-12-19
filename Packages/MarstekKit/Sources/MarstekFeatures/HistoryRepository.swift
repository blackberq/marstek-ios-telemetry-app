import Foundation
import MarstekKit
import Observation

/// Recorded telemetry history of the configured battery.
@MainActor
@Observable
public final class HistoryRepository {
    /// All samples, oldest first.
    public private(set) var samples: [HistorySample] = [] {
        didSet { version &+= 1 }
    }
    /// Changes whenever `samples` changes: a cheap, observable key for caching derived values.
    public private(set) var version = 0

    @ObservationIgnored private let store: HistoryStoring
    /// The last queued store operation. Operations run one at a time in call order and each
    /// publishes its result before the next starts, so a slow read never overwrites a newer write.
    @ObservationIgnored private var tail: Task<Bool, Never>?

    /// Loading happens off the main thread; `samples` fills in shortly after. Call `load()` to wait for it.
    public init(store: HistoryStoring) {
        self.store = store
        Task { await load() }
    }

    /// Adds a snapshot (throttled by the store). File I/O — sorting, encoding and writing up to 35
    /// days of samples — runs off the main thread. Returns true if a sample was stored.
    @discardableResult
    public func record(_ snapshot: BatterySnapshot) async -> Bool {
        await enqueue(priority: .utility) { store in
            store.record(snapshot) ? store.samples() : nil
        }
    }

    public func clear() async {
        await enqueue(priority: .userInitiated) { store in
            store.clear()
            return store.samples()
        }
    }

    /// (Re)reads the history from the store.
    public func load() async {
        await enqueue(priority: .userInitiated) { $0.samples() }
    }

    /// Runs `operation` off the main thread after all earlier operations and publishes its result
    /// (nil = nothing changed). Returns true if `samples` was updated.
    @discardableResult
    private func enqueue(priority: TaskPriority,
                         _ operation: @escaping @Sendable (HistoryStoring) -> [HistorySample]?) async -> Bool {
        let store = self.store
        let previous = tail
        let task = Task { [weak self] () -> Bool in
            _ = await previous?.value
            let result = await Task.detached(priority: priority) { operation(store) }.value
            guard let result, let self else { return false }
            self.samples = result
            return true
        }
        tail = task
        return await task.value
    }
}
