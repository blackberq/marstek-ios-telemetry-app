import Foundation

/// Serialises all requests to one device across every client in the process.
///
/// The Marstek firmware misbehaves under overlapping traffic, so "one request at a time with a
/// small gap" must hold per *device*, not per client object: the poller, a connection test with a
/// different port, and a throw-away client all share the same gate for a host.
final class HostGate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var lastExchangeEndStorage: ContinuousClock.Instant?

    /// Waits until no other request to this host is in flight. FIFO.
    func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if busy {
                waiters.append(continuation)
                lock.unlock()
            } else {
                busy = true
                lock.unlock()
                continuation.resume()
            }
        }
    }

    /// Hands the gate to the next waiter (ownership transfers; `busy` stays true) or frees it.
    func release() {
        lock.lock()
        if waiters.isEmpty {
            busy = false
            lock.unlock()
        } else {
            let next = waiters.removeFirst()
            lock.unlock()
            next.resume()
        }
    }

    /// When the last exchange with this host ended (for the minimum gap between requests).
    var lastExchangeEnd: ContinuousClock.Instant? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return lastExchangeEndStorage
        }
        set {
            lock.lock()
            lastExchangeEndStorage = newValue
            lock.unlock()
        }
    }
}

/// One gate per host for the whole process.
enum HostGateRegistry {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var gates: [String: HostGate] = [:]

    static func gate(for host: String) -> HostGate {
        let key = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        lock.lock()
        defer { lock.unlock() }
        if let gate = gates[key] { return gate }
        let gate = HostGate()
        gates[key] = gate
        return gate
    }
}
