import Foundation

/// JSON-RPC over unicast UDP, tuned for the fragile Marstek firmware:
///
/// * Calls are strictly sequential: a call waits until the previous one has finished,
///   even when several tasks call concurrently.
/// * A minimum gap separates the end of one exchange and the start of the next.
/// * Each attempt has its own timeout and its own socket; only timeouts are retried.
/// * Responses are matched by `id`; anything else is logged as stray and ignored.
public actor UDPJSONRPCClient {
    public struct Configuration: Sendable, Equatable {
        public var host: String
        public var port: UInt16
        public var requestTimeout: Duration
        public var maxRetries: Int
        public var retryDelay: Duration
        public var minimumGap: Duration

        public init(
            host: String,
            port: UInt16 = 30000,
            requestTimeout: Duration = .seconds(5),
            maxRetries: Int = 1,
            retryDelay: Duration = .milliseconds(500),
            minimumGap: Duration = .milliseconds(400)
        ) {
            self.host = host
            self.port = port
            self.requestTimeout = requestTimeout
            self.maxRetries = max(0, maxRetries)
            self.retryDelay = retryDelay
            self.minimumGap = minimumGap
        }
    }

    public nonisolated let configuration: Configuration
    private let channelFactory: any DatagramChannelFactory
    private let observer: (@Sendable (ExchangeRecord) -> Void)?
    private let clock = ContinuousClock()

    private var nextRequestID: Int
    /// Shared by every client talking to the same host (see `HostGate`).
    private let gate: HostGate

    public init(
        configuration: Configuration,
        channelFactory: any DatagramChannelFactory = NWDatagramChannelFactory(),
        observer: (@Sendable (ExchangeRecord) -> Void)? = nil
    ) {
        self.configuration = configuration
        self.channelFactory = channelFactory
        self.observer = observer
        self.gate = HostGateRegistry.gate(for: configuration.host)
        // A random start makes collisions with answers addressed to another app session unlikely.
        self.nextRequestID = Int.random(in: 1...9_000)
    }

    /// Performs one call and returns the `result` object. Waits for any other request to the
    /// same host — from this or any other client — to finish first.
    public func call(_ method: String, params: [String: JSONValue] = MarstekMethod.instanceParams) async throws -> RPCExchange {
        await gate.acquire()
        defer { gate.release() }
        return try await performWithRetries(method: method, params: params)
    }

    // MARK: Request logic

    private func performWithRetries(method: String, params: [String: JSONValue]) async throws -> RPCExchange {
        let attempts = configuration.maxRetries + 1
        let started = clock.now
        var lastError = MarstekError.timeout

        for attempt in 1...attempts {
            if Task.isCancelled { throw MarstekError.cancelled }
            if attempt > 1 {
                try await sleep(configuration.retryDelay)
            }
            try await respectMinimumGap()

            let id = makeRequestID()
            let request = RPCRequestEncoder.encode(id: id, method: method, params: params)
            let requestText = String(decoding: request, as: UTF8.self)
            let attemptStart = clock.now

            do {
                let response = try await performAttempt(id: id, method: method, request: request)
                gate.lastExchangeEnd = clock.now
                let exchange = RPCExchange(
                    method: method,
                    requestID: id,
                    requestText: requestText,
                    responseText: response.text,
                    source: response.source,
                    result: response.result,
                    attempts: attempt,
                    duration: clock.now - started
                )
                report(.success, method: method, id: id, attempt: attempt, request: requestText,
                       response: response.text, error: nil, since: attemptStart)
                return exchange
            } catch {
                gate.lastExchangeEnd = clock.now
                let mapped = (error as? AttemptFailure)?.error ?? MarstekError.wrap(error)
                // A request the app abandoned itself (it went to the background, settings changed)
                // isn't a failure of the battery: log it as a note.
                let kind: ExchangeRecord.Kind = mapped == .timeout ? .timeout : mapped == .cancelled ? .note : .failure
                report(kind, method: method, id: id, attempt: attempt,
                       request: requestText, response: (error as? AttemptFailure)?.responseText,
                       error: mapped.userMessage, since: attemptStart)
                lastError = mapped
                guard mapped.isRetryable, attempt < attempts else { throw mapped }
            }
        }
        throw lastError
    }

    private struct AttemptResponse: Sendable {
        let text: String
        let source: String?
        let result: JSONValue
    }

    /// Carries the raw response text of a failed attempt to the log.
    private struct AttemptFailure: Error {
        let error: MarstekError
        let responseText: String
    }

    private func performAttempt(id: Int, method: String, request: Data) async throws -> AttemptResponse {
        let channel = try channelFactory.makeChannel(host: configuration.host, port: configuration.port)
        defer { channel.close() }
        let observer = self.observer
        let host = configuration.host

        do {
            return try await withTimeout(configuration.requestTimeout) {
                try await channel.send(request)
                while true {
                    let data = try await channel.receive()
                    let text = String(decoding: data, as: UTF8.self)
                    guard let response = RPCResponse(data: data) else {
                        observer?(ExchangeRecord(kind: .stray, method: method, host: host, requestID: id,
                                                 response: text, error: "Not a JSON object, ignored"))
                        continue
                    }
                    guard response.id == id else {
                        observer?(ExchangeRecord(kind: .stray, method: method, host: host, requestID: id,
                                                 response: text,
                                                 error: "Response id \(response.id.map(String.init) ?? "missing") ≠ \(id), ignored"))
                        continue
                    }
                    if let rpcError = response.error {
                        throw AttemptFailure(error: .rpc(code: rpcError.code, message: rpcError.message), responseText: text)
                    }
                    guard let result = response.result, result.objectValue != nil else {
                        throw AttemptFailure(error: .invalidResponse("missing result object"), responseText: text)
                    }
                    return AttemptResponse(text: text, source: response.source, result: result)
                }
            }
        } catch is TimeoutElapsed {
            throw MarstekError.timeout
        } catch let failure as AttemptFailure {
            throw failure
        } catch {
            if Task.isCancelled { throw MarstekError.cancelled }
            throw MarstekError.wrap(error)
        }
    }

    private func respectMinimumGap() async throws {
        guard let lastExchangeEnd = gate.lastExchangeEnd else { return }
        let earliest = lastExchangeEnd.advanced(by: configuration.minimumGap)
        let now = clock.now
        if earliest > now {
            try await sleep(earliest - now)
        }
    }

    private func sleep(_ duration: Duration) async throws {
        do {
            try await Task.sleep(for: duration)
        } catch {
            throw MarstekError.cancelled
        }
    }

    private func makeRequestID() -> Int {
        let id = nextRequestID
        nextRequestID = nextRequestID >= 999_999 ? 1 : nextRequestID + 1
        return id
    }

    private func report(_ kind: ExchangeRecord.Kind, method: String, id: Int, attempt: Int, request: String,
                        response: String?, error: String?, since start: ContinuousClock.Instant) {
        guard let observer else { return }
        let elapsed = clock.now - start
        let milliseconds = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        observer(ExchangeRecord(kind: kind, method: method, host: configuration.host, requestID: id,
                                attempt: attempt, request: request, response: response, error: error,
                                durationMs: milliseconds))
    }
}
