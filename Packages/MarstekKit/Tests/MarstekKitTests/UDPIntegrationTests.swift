import Network
import XCTest
@testable import MarstekKit

/// End-to-end tests of the real Network.framework transport against a fake battery on loopback.
final class UDPIntegrationTests: XCTestCase {
    /// A UDP server on 127.0.0.1 that answers JSON-RPC requests like a Venus E (or stays silent).
    private final class FakeBattery: @unchecked Sendable {
        private let listener: NWListener
        private let queue = DispatchQueue(label: "FakeBattery")
        private let silent: Bool
        private let lock = NSLock()
        private var connections: [NWConnection] = []
        private(set) var receivedMethods: [String] = []

        init(silent: Bool = false) throws {
            self.silent = silent
            let parameters = NWParameters.udp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
        }

        func start() async throws -> UInt16 {
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            return try await withCheckedThrowingContinuation { continuation in
                let resumed = ResumeOnce()
                listener.stateUpdateHandler = { [listener] state in
                    switch state {
                    case .ready:
                        if let port = listener.port?.rawValue, resumed.claim() {
                            continuation.resume(returning: port)
                        }
                    case .failed(let error):
                        if resumed.claim() { continuation.resume(throwing: error) }
                    default:
                        break
                    }
                }
                listener.start(queue: queue)
            }
        }

        func stop() {
            listener.cancel()
            lock.lock()
            connections.forEach { $0.cancel() }
            lock.unlock()
        }

        var methods: [String] {
            lock.lock()
            defer { lock.unlock() }
            return receivedMethods
        }

        private func accept(_ connection: NWConnection) {
            lock.lock()
            connections.append(connection)
            lock.unlock()
            connection.start(queue: queue)
            receive(on: connection)
        }

        private func receive(on connection: NWConnection) {
            connection.receiveMessage { [weak self] data, _, _, error in
                guard let self, error == nil else { return }
                if let data, let request = JSONValue.parse(data) {
                    let method = request["method"]?.stringValue ?? ""
                    self.lock.lock()
                    self.receivedMethods.append(method)
                    self.lock.unlock()
                    if !self.silent, let id = request["id"]?.intValue {
                        // A stray packet first, then the real answer.
                        connection.send(content: reply(id: id + 1, result: ["stray": true]), completion: .idempotent)
                        let result: JSONValue = method == MarstekMethod.getDevice
                            ? ["device": "VenusE", "ver": 154]
                            : ["id": 0, "bat_soc": 64, "bat_power": 820]
                        connection.send(content: reply(id: id, result: result), completion: .idempotent)
                    }
                }
                self.receive(on: connection)
            }
        }
    }

    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    func testRealUDPRoundTrip() async throws {
        let battery = try FakeBattery()
        let port = try await battery.start()
        defer { battery.stop() }

        let client = UDPJSONRPCClient(configuration: .init(host: "127.0.0.1", port: port,
                                                           requestTimeout: .seconds(2), maxRetries: 0,
                                                           minimumGap: .milliseconds(50)))
        let device = try await client.call(MarstekMethod.getDevice, params: MarstekMethod.deviceParams)
        XCTAssertEqual(DeviceInfo(result: device.result).firmware, 154)

        let status = try await client.call(MarstekMethod.energySystemStatus)
        XCTAssertEqual(EnergySystemStatusResponse(result: status.result).batteryPower, 820)
        XCTAssertEqual(battery.methods, [MarstekMethod.getDevice, MarstekMethod.energySystemStatus])
    }

    func testRealUDPTimeout() async throws {
        let battery = try FakeBattery(silent: true)
        let port = try await battery.start()
        defer { battery.stop() }

        let client = UDPJSONRPCClient(configuration: .init(host: "127.0.0.1", port: port,
                                                           requestTimeout: .milliseconds(300), maxRetries: 1,
                                                           retryDelay: .milliseconds(10)))
        let start = ContinuousClock.now
        do {
            _ = try await client.call(MarstekMethod.batteryStatus)
            XCTFail("expected timeout")
        } catch let error as MarstekError {
            XCTAssertEqual(error, .timeout)
        }
        XCTAssertLessThan((ContinuousClock.now - start).milliseconds, 2000)
        XCTAssertEqual(battery.methods.count, 2, "original + one retry reached the device")
    }

    func testInvalidAddressIsRejectedBeforeSending() async throws {
        let client = UDPJSONRPCClient(configuration: .init(host: "192.168.1.300"))
        do {
            _ = try await client.call(MarstekMethod.batteryStatus)
            XCTFail("expected invalid address")
        } catch let error as MarstekError {
            XCTAssertEqual(error, .invalidAddress("192.168.1.300"))
        }
    }
}
