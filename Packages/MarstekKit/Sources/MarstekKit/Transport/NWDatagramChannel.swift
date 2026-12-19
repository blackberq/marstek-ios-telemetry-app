import Foundation
import Network

/// Creates real UDP channels on Network.framework.
public struct NWDatagramChannelFactory: DatagramChannelFactory {
    public init() {}

    public func makeChannel(host: String, port: UInt16) throws -> any DatagramChannel {
        try NWDatagramChannel(host: host, port: port)
    }
}

/// A connected UDP `NWConnection` to `host:port` from an ephemeral local port.
/// The battery answers to the sender's address/port, so no fixed local bind is needed.
final class NWDatagramChannel: DatagramChannel, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "MarstekKit.NWDatagramChannel")
    private let inbox = DatagramInbox()
    private let readiness = ReadinessGate()

    init(host: String, port: UInt16) throws {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { throw MarstekError.notConfigured }
        guard port != 0, let endpointPort = NWEndpoint.Port(rawValue: port) else {
            throw MarstekError.invalidAddress("port \(port)")
        }
        guard HostValidator.isValid(trimmedHost) else {
            throw MarstekError.invalidAddress(trimmedHost)
        }

        let parameters = NWParameters.udp
        // A LAN address is never reachable over cellular; fail fast instead of waiting.
        parameters.prohibitedInterfaceTypes = [.cellular]
        connection = NWConnection(host: NWEndpoint.Host(trimmedHost), port: endpointPort, using: parameters)

        connection.stateUpdateHandler = { [weak self] state in
            self?.handle(state)
        }
        connection.start(queue: queue)
        scheduleReceive()
    }

    deinit {
        connection.cancel()
    }

    func send(_ data: Data) async throws {
        try await readiness.wait()
        // Cancelling the connection completes a pending send, so a timeout can always end the
        // attempt (a send stuck on a socket the system tore down would otherwise block forever).
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: NWErrorMapper.map(error))
                    } else {
                        continuation.resume()
                    }
                })
            }
        } onCancel: { [connection] in
            connection.cancel()
        }
    }

    func receive() async throws -> Data {
        try await inbox.next()
    }

    func close() {
        connection.cancel()
        inbox.fail(CancellationError())
        readiness.fail(CancellationError())
    }

    // MARK: Private

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            readiness.open()
        case .waiting(let error):
            // For a short-lived request, "waiting" (no route, permission prompt pending/denied)
            // is a failure. The next refresh will create a new connection.
            let mapped = NWErrorMapper.map(error)
            readiness.fail(mapped)
            inbox.fail(mapped)
        case .failed(let error):
            let mapped = NWErrorMapper.map(error)
            readiness.fail(mapped)
            inbox.fail(mapped)
        case .cancelled:
            readiness.fail(CancellationError())
            inbox.fail(CancellationError())
        case .setup, .preparing:
            break
        @unknown default:
            break
        }
    }

    private func scheduleReceive() {
        connection.receiveMessage { [weak self] content, _, _, error in
            guard let self else { return }
            if let content, !content.isEmpty {
                self.inbox.deliver(content)
            }
            if let error {
                self.inbox.fail(NWErrorMapper.map(error))
                return
            }
            self.scheduleReceive()
        }
    }
}

// MARK: - Readiness

/// One-shot gate: `wait()` returns once the connection is ready or throws once it failed.
final class ReadinessGate: @unchecked Sendable {
    private enum State {
        case pending
        case open
        case failed(Error)
    }

    private let lock = NSLock()
    private var state = State.pending
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    func open() {
        resolve(.open)
    }

    func fail(_ error: Error) {
        resolve(.failed(error))
    }

    func wait() async throws {
        let token = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                switch state {
                case .open:
                    lock.unlock()
                    continuation.resume()
                case .failed(let error):
                    lock.unlock()
                    continuation.resume(throwing: error)
                case .pending:
                    if Task.isCancelled {
                        lock.unlock()
                        continuation.resume(throwing: CancellationError())
                    } else {
                        waiters[token] = continuation
                        lock.unlock()
                    }
                }
            }
        } onCancel: {
            lock.lock()
            let waiter = waiters.removeValue(forKey: token)
            lock.unlock()
            waiter?.resume(throwing: CancellationError())
        }
    }

    private func resolve(_ newState: State) {
        lock.lock()
        guard case .pending = state else {
            lock.unlock()
            return
        }
        state = newState
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending.values {
            switch newState {
            case .failed(let error): waiter.resume(throwing: error)
            default: waiter.resume()
            }
        }
    }
}

// MARK: - Error mapping

enum NWErrorMapper {
    /// `kDNSServiceErr_PolicyDenied`: reported when Local Network access is not granted.
    static let policyDenied: Int32 = -65570

    static func map(_ error: Error) -> MarstekError {
        guard let error = error as? NWError else { return MarstekError.wrap(error) }
        switch error {
        case .dns(let code) where code == policyDenied:
            return .localNetworkDenied
        case .posix(let code):
            switch code {
            case .ECONNREFUSED:
                return .connectionRefused
            case .ENETUNREACH, .EHOSTUNREACH, .ENETDOWN, .EHOSTDOWN, .EADDRNOTAVAIL:
                return .networkUnavailable(code == .ENETDOWN ? "network down" : "no route to the battery")
            case .ECANCELED:
                return .cancelled
            case .EPERM, .EACCES:
                return .localNetworkDenied
            default:
                return .networkUnavailable(String(describing: code))
            }
        default:
            return .networkUnavailable(error.localizedDescription)
        }
    }
}

// MARK: - Host validation

public enum HostValidator {
    /// Accepts dotted IPv4 addresses and plain hostnames (e.g. `venus.local`). IPv6 is
    /// accepted too, although Marstek devices currently only use IPv4.
    public static func isValid(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, host.count <= 253 else { return false }
        // Dotted numbers must be a full IPv4 address (IPv4Address alone accepts "192.168.1").
        if host.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) {
            let octets = host.split(separator: ".", omittingEmptySubsequences: false)
            return octets.count == 4 && octets.allSatisfy { octet in
                guard let value = Int(octet), octet.count <= 3 else { return false }
                return (0...255).contains(value)
            }
        }
        if IPv6Address(host) != nil { return true }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-."))
        return host.unicodeScalars.allSatisfy { allowed.contains($0) }
            && !host.hasPrefix("-") && !host.hasPrefix(".")
    }
}
