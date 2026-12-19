import Foundation

/// A connected, unicast datagram socket. One channel serves one request attempt; a fresh
/// channel (and therefore a fresh ephemeral source port) per attempt means late answers to a
/// previous attempt can never be mistaken for the current one.
public protocol DatagramChannel: Sendable {
    /// Sends one datagram. Waits until the path is usable.
    func send(_ data: Data) async throws
    /// Waits for the next datagram. Must honour task cancellation.
    func receive() async throws -> Data
    /// Releases the socket. Pending `receive()` calls fail.
    func close()
}

public protocol DatagramChannelFactory: Sendable {
    func makeChannel(host: String, port: UInt16) throws -> any DatagramChannel
}

// MARK: - Inbox

/// Thread-safe single-consumer mailbox bridging callback-based sockets to `async` receives.
/// Datagrams that arrive while nobody waits are buffered. Cancellation of the waiting task
/// resumes it immediately with `CancellationError`.
final class DatagramInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: [Data] = []
    private var waiter: CheckedContinuation<Data, Error>?
    private var terminalError: Error?

    func deliver(_ data: Data) {
        lock.lock()
        if let waiter {
            self.waiter = nil
            lock.unlock()
            waiter.resume(returning: data)
        } else {
            if terminalError == nil { buffer.append(data) }
            lock.unlock()
        }
    }

    /// Fails the current and all future receives (buffered datagrams are still handed out first).
    func fail(_ error: Error) {
        lock.lock()
        if terminalError == nil { terminalError = error }
        let waiter = self.waiter
        self.waiter = nil
        lock.unlock()
        waiter?.resume(throwing: error)
    }

    func next() async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if !buffer.isEmpty {
                    let data = buffer.removeFirst()
                    lock.unlock()
                    continuation.resume(returning: data)
                } else if let terminalError {
                    lock.unlock()
                    continuation.resume(throwing: terminalError)
                } else if waiter != nil {
                    lock.unlock()
                    continuation.resume(throwing: MarstekError.invalidResponse("concurrent receive on one channel"))
                } else {
                    waiter = continuation
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            let waiter = self.waiter
            self.waiter = nil
            lock.unlock()
            waiter?.resume(throwing: CancellationError())
        }
    }
}

// MARK: - Timeout

struct TimeoutElapsed: Error {}

/// Runs `operation`, failing with `TimeoutElapsed` once `duration` passes. The operation is
/// cancelled on timeout, so it must react to cancellation (all channel operations do).
func withTimeout<T: Sendable>(
    _ duration: Duration,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: duration)
            throw TimeoutElapsed()
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else { throw CancellationError() }
        return result
    }
}
