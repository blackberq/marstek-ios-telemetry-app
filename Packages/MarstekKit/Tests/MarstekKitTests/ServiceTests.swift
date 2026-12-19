import XCTest
@testable import MarstekKit

final class ServiceTests: XCTestCase {
    private let host = "192.168.1.50"

    /// Answers each method with a fixture; methods listed in `silent` never answer.
    private func fixtureFactory(silent: Set<String> = [], refused: Bool = false) -> ScriptedChannelFactory {
        ScriptedChannelFactory { request in
            if refused { throw MarstekError.connectionRefused }
            guard !silent.contains(request.method) else { return [] }
            let fixture: String
            switch request.method {
            case MarstekMethod.getDevice: fixture = "device_v2"
            case MarstekMethod.energySystemStatus: fixture = "es_status_v2"
            case MarstekMethod.batteryStatus: fixture = "bat_status_v2"
            case MarstekMethod.energySystemMode: fixture = "es_mode"
            case MarstekMethod.energyMeterStatus: fixture = "em_status"
            case MarstekMethod.wifiStatus: fixture = "wifi_status"
            default: return []
            }
            return [.after(2, try Fixture.reply(fixture, id: request.id))]
        }
    }

    private func makeService(_ factory: ScriptedChannelFactory, store: SharedStore,
                             retries: Int = 0) -> LiveMarstekService {
        LiveMarstekService(
            configuration: .init(host: host, port: 30000, requestTimeout: .milliseconds(80),
                                 maxRetries: retries, retryDelay: .milliseconds(5), minimumGap: .zero),
            store: store,
            origin: .test,
            channelFactory: factory
        )
    }

    func testFullRefreshAssemblesAndCaches() async throws {
        let store = InMemorySharedStore(settings: ConnectionSettings(host: host))
        let factory = fixtureFactory()
        let snapshot = try await makeService(factory, store: store).fetchSnapshot(options: .app)

        XCTAssertEqual(snapshot.soc, 98)
        XCTAssertEqual(snapshot.batteryPowerW, -350)
        XCTAssertEqual(snapshot.mode, "Auto")
        XCTAssertTrue(snapshot.warnings.isEmpty)
        XCTAssertEqual(store.loadSnapshot(), snapshot)
        XCTAssertEqual(store.device(for: host)?.info.firmware, 154)
        XCTAssertEqual(factory.snapshotOfRequests.map(\.method),
                       [MarstekMethod.getDevice, MarstekMethod.energySystemStatus,
                        MarstekMethod.batteryStatus, MarstekMethod.energySystemMode,
                        MarstekMethod.energyMeterStatus, MarstekMethod.wifiStatus])
        XCTAssertEqual(snapshot.meterPowerW, 355)
        XCTAssertEqual(snapshot.wifiRSSI, -59)
        XCTAssertTrue(store.loadLog().allSatisfy { $0.origin == .test })
    }

    func testWidgetOptionsSkipModeAndUseCachedDevice() async throws {
        let store = InMemorySharedStore(
            settings: ConnectionSettings(host: host),
            device: CachedDevice(info: DeviceInfo(model: "VenusE", firmware: 154), host: host,
                                 fetchedAt: .distantPast)
        )
        let factory = fixtureFactory()
        _ = try await makeService(factory, store: store).fetchSnapshot(options: .widget)
        XCTAssertEqual(factory.snapshotOfRequests.map(\.method),
                       [MarstekMethod.energySystemStatus, MarstekMethod.batteryStatus])
    }

    func testUnresponsiveESStatusFallsBackToOtherMethods() async throws {
        let store = InMemorySharedStore()
        let factory = fixtureFactory(silent: [MarstekMethod.energySystemStatus])
        let snapshot = try await makeService(factory, store: store).fetchSnapshot(options: .widget)

        XCTAssertEqual(snapshot.soc, 98, "SOC from Bat.GetStatus")
        XCTAssertEqual(snapshot.gridPowerW, 100, "grid from ES.GetMode fallback")
        XCTAssertEqual(snapshot.warnings, ["ES.GetStatus: Battery not responding"])
        XCTAssertTrue(factory.snapshotOfRequests.map(\.method).contains(MarstekMethod.energySystemMode),
                      "ES.GetMode is queried when ES.GetStatus failed, even for the widget")
    }

    func testUnreachableBatteryStopsAfterTwoSilentMethods() async throws {
        let store = InMemorySharedStore()
        let factory = fixtureFactory(silent: [MarstekMethod.getDevice, MarstekMethod.energySystemStatus,
                                              MarstekMethod.batteryStatus, MarstekMethod.energySystemMode])
        do {
            _ = try await makeService(factory, store: store).fetchSnapshot(options: .app)
            XCTFail("expected timeout")
        } catch let error as MarstekError {
            XCTAssertEqual(error, .timeout)
        }
        XCTAssertEqual(factory.channelsMade, 2, "GetDevice + ES.GetStatus, then give up")
        XCTAssertNil(store.loadSnapshot())
    }

    func testNetworkLevelErrorAbortsImmediately() async throws {
        let store = InMemorySharedStore()
        let factory = fixtureFactory(refused: true)
        do {
            _ = try await makeService(factory, store: store, retries: 1).fetchSnapshot(options: .app)
            XCTFail("expected refusal")
        } catch let error as MarstekError {
            XCTAssertEqual(error, .connectionRefused)
        }
        XCTAssertEqual(factory.channelsMade, 1)
    }

    func testMockServiceProducesDataAndUnreachableScenarioFails() async throws {
        let store = InMemorySharedStore(settings: ConnectionSettings(host: "10.0.0.2"))
        let snapshot = try await MockMarstekService(scenario: .charging, latency: .zero, store: store)
            .fetchSnapshot(options: .app)
        XCTAssertEqual(snapshot.chargingState, .charging)
        XCTAssertNotNil(store.loadSnapshot())

        do {
            _ = try await MockMarstekService(scenario: .unreachable, latency: .zero).fetchSnapshot(options: .app)
            XCTFail("expected timeout")
        } catch let error as MarstekError {
            XCTAssertEqual(error, .timeout)
        }
    }

    func testLiveMockSnapshotStaysInRange() {
        for hour in 0..<24 {
            let snapshot = BatterySnapshot.sample(.live, at: Date(timeIntervalSinceReferenceDate: Double(hour) * 1234))
            XCTAssertTrue((0...100).contains(snapshot.soc ?? -1))
            XCTAssertTrue((-1200...1200).contains(snapshot.batteryPowerW ?? .infinity))
        }
    }

    func testSettingsChangeClearsCachedData() throws {
        let suite = "MarstekKitTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSharedStore(defaults: defaults, isShared: false)

        store.saveSettings(ConnectionSettings(host: "10.0.0.2"))
        store.saveSnapshot(.sample(.charging))
        store.saveDevice(CachedDevice(info: MockMarstekService.device, host: "10.0.0.2"))
        store.saveSettings(ConnectionSettings(host: "10.0.0.2", polarity: PowerPolarity(invertBatteryPower: true)))
        XCTAssertNotNil(store.loadSnapshot(), "polarity change keeps the cache")

        store.saveSettings(ConnectionSettings(host: "10.0.0.3"))
        XCTAssertNil(store.loadSnapshot())
        XCTAssertNil(store.loadDevice())
        XCTAssertEqual(store.loadSettings().host, "10.0.0.3")
    }

    func testLogIsCapped() throws {
        let suite = "MarstekKitTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSharedStore(defaults: defaults, isShared: false)
        let records = (0..<200).map { ExchangeRecord(kind: .note, method: "m\($0)", host: "h") }
        store.appendLog(records)
        XCTAssertEqual(store.loadLog().count, UserDefaultsSharedStore.maxLogEntries)
        XCTAssertEqual(store.loadLog().last?.method, "m199")
    }

    func testHostValidation() {
        XCTAssertTrue(HostValidator.isValid("192.168.1.50"))
        XCTAssertTrue(HostValidator.isValid(" venus-e.local "))
        XCTAssertFalse(HostValidator.isValid("192.168.1.300"))
        XCTAssertFalse(HostValidator.isValid("192.168.1"))
        XCTAssertFalse(HostValidator.isValid(""))
        XCTAssertFalse(HostValidator.isValid("http://192.168.1.5"))
    }
}
