import XCTest
@testable import MarstekKit

final class ClientTests: XCTestCase {
    private func makeClient(
        factory: ScriptedChannelFactory,
        timeoutMs: Int = 150,
        retries: Int = 1,
        gapMs: Int = 0,
        recorder: Recorder<ExchangeRecord>? = nil
    ) -> UDPJSONRPCClient {
        UDPJSONRPCClient(
            configuration: .init(host: "192.168.1.50", port: 30000,
                                 requestTimeout: .milliseconds(timeoutMs), maxRetries: retries,
                                 retryDelay: .milliseconds(10), minimumGap: .milliseconds(gapMs)),
            channelFactory: factory,
            observer: recorder.map { recorder in { @Sendable record in recorder.append(record) } }
        )
    }

    func testMatchesResponseByIDAndIgnoresStrays() async throws {
        let factory = ScriptedChannelFactory { request in
            [
                // Spaced widely so timer jitter under load can't reorder them.
                .after(5, Data("garbage, not json".utf8)),
                .after(40, reply(id: request.id + 1000, result: ["bat_soc": 1])),
                .after(80, reply(id: request.id, result: ["bat_soc": 77])),
            ]
        }
        let recorder = Recorder<ExchangeRecord>()
        let client = makeClient(factory: factory, timeoutMs: 1000, recorder: recorder)

        let exchange = try await client.call(MarstekMethod.energySystemStatus)

        XCTAssertEqual(exchange.result["bat_soc"]?.doubleValue, 77)
        XCTAssertEqual(exchange.attempts, 1)
        XCTAssertEqual(exchange.source, "VenusE-test")
        XCTAssertEqual(recorder.values.filter { $0.kind == .stray }.count, 2)
        XCTAssertEqual(recorder.values.filter { $0.kind == .success }.count, 1)
    }

    func testTimeoutRetriesOnceThenFails() async throws {
        let factory = ScriptedChannelFactory { _ in [] }
        let recorder = Recorder<ExchangeRecord>()
        let client = makeClient(factory: factory, timeoutMs: 100, retries: 1, recorder: recorder)
        let start = ContinuousClock.now

        do {
            _ = try await client.call(MarstekMethod.batteryStatus)
            XCTFail("expected timeout")
        } catch let error as MarstekError {
            XCTAssertEqual(error, .timeout)
        }

        let elapsed = ContinuousClock.now - start
        XCTAssertEqual(factory.channelsMade, 2, "one attempt + exactly one retry")
        XCTAssertGreaterThanOrEqual(elapsed.milliseconds, 200)
        XCTAssertLessThan(elapsed.milliseconds, 1500)
        XCTAssertEqual(recorder.values.filter { $0.kind == .timeout }.count, 2)
        let ids = factory.snapshotOfRequests.map(\.id)
        XCTAssertEqual(Set(ids).count, 2, "each attempt uses a fresh id")
    }

    func testRetrySucceedsOnSecondAttempt() async throws {
        let factory = ScriptedChannelFactory { request in
            request.channelIndex == 1 ? [] : [.after(5, reply(id: request.id, result: ["soc": 50]))]
        }
        let client = makeClient(factory: factory, timeoutMs: 80)
        let exchange = try await client.call(MarstekMethod.batteryStatus)
        XCTAssertEqual(exchange.attempts, 2)
        XCTAssertEqual(exchange.result["soc"]?.intValue, 50)
    }

    func testLateAnswerToFirstAttemptIsNotUsedForRetry() async throws {
        // Attempt 1's answer arrives after its timeout, on its own (closed) channel; attempt 2
        // gets a different answer. The client must return attempt 2's data.
        let factory = ScriptedChannelFactory { request in
            request.channelIndex == 1
                ? [.after(120, reply(id: request.id, result: ["v": 1]))]
                : [.after(5, reply(id: request.id, result: ["v": 2]))]
        }
        let client = makeClient(factory: factory, timeoutMs: 60)
        let exchange = try await client.call(MarstekMethod.batteryStatus)
        XCTAssertEqual(exchange.result["v"]?.intValue, 2)
    }

    func testRPCErrorIsNotRetried() async throws {
        let factory = ScriptedChannelFactory { request in
            [.after(5, Data(JSONValue.object([
                "id": .number(Double(request.id)),
                "error": ["code": -32601, "message": "Method not found"],
            ]).jsonText().utf8))]
        }
        let client = makeClient(factory: factory)
        do {
            _ = try await client.call("ES.Unknown")
            XCTFail("expected rpc error")
        } catch let error as MarstekError {
            XCTAssertEqual(error, .rpc(code: -32601, message: "Method not found"))
        }
        XCTAssertEqual(factory.channelsMade, 1)
    }

    func testMissingResultIsInvalidResponse() async throws {
        let factory = ScriptedChannelFactory { request in
            [.after(5, Data(#"{"id":\#(request.id),"result":[1,2]}"#.utf8))]
        }
        let client = makeClient(factory: factory)
        do {
            _ = try await client.call(MarstekMethod.batteryStatus)
            XCTFail("expected invalid response")
        } catch let error as MarstekError {
            guard case .invalidResponse = error else { return XCTFail("got \(error)") }
        }
    }

    func testConcurrentCallsAreSerialized() async throws {
        let factory = ScriptedChannelFactory { request in
            [.after(20, reply(id: request.id, result: ["method": .string(request.method)]))]
        }
        let client = makeClient(factory: factory, timeoutMs: 1000)
        let methods = (0..<5).map { "Test.Method\($0)" }

        let results = try await withThrowingTaskGroup(of: String?.self) { group in
            for method in methods {
                group.addTask { try await client.call(method).result["method"]?.stringValue }
            }
            var collected: [String] = []
            for try await value in group {
                if let value { collected.append(value) }
            }
            return collected
        }

        XCTAssertEqual(Set(results), Set(methods), "every caller receives its own answer")
        XCTAssertEqual(factory.maxActive, 1, "never more than one request in flight")
    }

    func testMinimumGapBetweenRequests() async throws {
        let factory = ScriptedChannelFactory { request in [.after(1, reply(id: request.id))] }
        let client = makeClient(factory: factory, gapMs: 150)
        _ = try await client.call(MarstekMethod.batteryStatus)
        _ = try await client.call(MarstekMethod.energySystemStatus)
        let requests = factory.snapshotOfRequests
        XCTAssertEqual(requests.count, 2)
        let gap = requests[1].sentAt - requests[0].sentAt
        XCTAssertGreaterThanOrEqual(gap.milliseconds, 150)
    }

    func testCancellationStopsWaitingPromptly() async throws {
        let factory = ScriptedChannelFactory { _ in [] }
        let client = makeClient(factory: factory, timeoutMs: 5000, retries: 1)
        let start = ContinuousClock.now
        let task = Task { try await client.call(MarstekMethod.batteryStatus) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch let error as MarstekError {
            XCTAssertEqual(error, .cancelled)
        }
        XCTAssertLessThan((ContinuousClock.now - start).milliseconds, 1000)
        XCTAssertEqual(factory.channelsMade, 1, "no retry after cancellation")
    }

    func testRequestsUseSpecShape() async throws {
        let factory = ScriptedChannelFactory { request in [.after(1, reply(id: request.id))] }
        let client = makeClient(factory: factory)
        _ = try await client.call(MarstekMethod.getDevice, params: MarstekMethod.deviceParams)
        let request = try XCTUnwrap(factory.snapshotOfRequests.first)
        XCTAssertEqual(request.method, "Marstek.GetDevice")
        XCTAssertEqual(request.params, .object(["ble_mac": "0"]))
        XCTAssertTrue(request.text.hasPrefix(#"{"id":\#(request.id),"method":"Marstek.GetDevice""#))
    }
}
