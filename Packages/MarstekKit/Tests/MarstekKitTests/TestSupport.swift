import Foundation
import XCTest
@testable import MarstekKit

enum Fixture {
    static func data(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"),
            "Missing fixture \(name).json", file: file, line: line
        )
        return try Data(contentsOf: url)
    }

    /// The `result` object of a fixture response.
    static func result(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> JSONValue {
        let response = try XCTUnwrap(RPCResponse(data: try data(name, file: file, line: line)), file: file, line: line)
        return try XCTUnwrap(response.result, file: file, line: line)
    }

    /// The fixture with its top-level `id` replaced, so it answers a specific request.
    static func reply(_ name: String, id: Int) throws -> Data {
        guard case .object(var object) = try XCTUnwrap(JSONValue.parse(try data(name))) else {
            throw MarstekError.invalidResponse("fixture is not an object")
        }
        object["id"] = .number(Double(id))
        return Data(JSONValue.object(object).jsonText().utf8)
    }
}

/// Thread-safe collector for observer callbacks.
final class Recorder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [T] = []

    func append(_ value: T) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [T] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// A fake datagram network. For each request the `responder` returns the datagrams to deliver,
/// each after a delay. Tracks how many channels exist at once to prove serialization.
final class ScriptedChannelFactory: DatagramChannelFactory, @unchecked Sendable {
    struct Reply: Sendable {
        var delay: Duration
        var data: Data

        static func after(_ milliseconds: Int, _ data: Data) -> Reply {
            Reply(delay: .milliseconds(milliseconds), data: data)
        }
    }

    struct SentRequest: Sendable {
        var id: Int
        var method: String
        var params: JSONValue?
        var text: String
        var sentAt: ContinuousClock.Instant
        var channelIndex: Int
    }

    typealias Responder = @Sendable (_ request: SentRequest) throws -> [Reply]

    private let lock = NSLock()
    private let responder: Responder
    private var active = 0
    private(set) var maxActive = 0
    private(set) var channelsMade = 0
    private(set) var closedAt: [ContinuousClock.Instant] = []
    private(set) var requests: [SentRequest] = []

    init(responder: @escaping Responder) {
        self.responder = responder
    }

    func makeChannel(host: String, port: UInt16) throws -> any DatagramChannel {
        lock.lock()
        defer { lock.unlock() }
        active += 1
        maxActive = max(maxActive, active)
        channelsMade += 1
        return ScriptedChannel(factory: self, index: channelsMade)
    }

    fileprivate func didClose() {
        lock.lock()
        active -= 1
        closedAt.append(ContinuousClock.now)
        lock.unlock()
    }

    fileprivate func handle(_ data: Data, channelIndex: Int) throws -> [Reply] {
        let json = JSONValue.parse(data)
        let request = SentRequest(
            id: json?["id"]?.intValue ?? -1,
            method: json?["method"]?.stringValue ?? "",
            params: json?["params"],
            text: String(decoding: data, as: UTF8.self),
            sentAt: .now,
            channelIndex: channelIndex
        )
        lock.lock()
        requests.append(request)
        lock.unlock()
        return try responder(request)
    }

    var snapshotOfRequests: [SentRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

private final class ScriptedChannel: DatagramChannel, @unchecked Sendable {
    private let factory: ScriptedChannelFactory
    private let index: Int
    private let inbox = DatagramInbox()
    private let lock = NSLock()
    private var closed = false
    private var deliveries: [Task<Void, Never>] = []

    init(factory: ScriptedChannelFactory, index: Int) {
        self.factory = factory
        self.index = index
    }

    func send(_ data: Data) async throws {
        let replies = try factory.handle(data, channelIndex: index)
        for reply in replies {
            let inbox = self.inbox
            let task = Task {
                try? await Task.sleep(for: reply.delay)
                if !Task.isCancelled { inbox.deliver(reply.data) }
            }
            track(task)
        }
    }

    private func track(_ task: Task<Void, Never>) {
        lock.lock()
        deliveries.append(task)
        lock.unlock()
    }

    func receive() async throws -> Data {
        try await inbox.next()
    }

    func close() {
        lock.lock()
        let wasClosed = closed
        closed = true
        let tasks = deliveries
        lock.unlock()
        guard !wasClosed else { return }
        tasks.forEach { $0.cancel() }
        inbox.fail(CancellationError())
        factory.didClose()
    }
}

/// Builds a result-only response for request `id`.
func reply(id: Int, result: JSONValue = .object(["id": 0])) -> Data {
    Data(JSONValue.object(["id": .number(Double(id)), "src": "VenusE-test", "result": result]).jsonText().utf8)
}

extension Duration {
    var milliseconds: Double {
        Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }
}
