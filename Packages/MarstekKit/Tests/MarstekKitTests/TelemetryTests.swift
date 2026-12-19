import XCTest
@testable import MarstekKit

final class TelemetryTests: XCTestCase {
    private let host = "192.168.1.50"

    // MARK: Decoding & scaling

    func testEnergyMeterDecoding() throws {
        let meter = EnergyMeterResponse(result: try Fixture.result("em_status"))
        XCTAssertEqual(meter.ctConnected, true)
        XCTAssertEqual(meter.phaseBPower, -120)
        XCTAssertEqual(meter.totalPower, 355)
        XCTAssertEqual(ScalingProfile.meterEnergy(meter.inputEnergy), 2_431_500)
    }

    func testWifiDecoding() throws {
        let wifi = WifiStatusResponse(result: try Fixture.result("wifi_status"))
        XCTAssertEqual(wifi.ssid, "Hame")
        XCTAssertEqual(wifi.rssi, -59)
        XCTAssertEqual(wifi.ip, "192.168.137.41")
    }

    func testModeCarriesMeterFields() throws {
        let mode = EnergySystemModeResponse(result: try Fixture.result("es_mode"))
        XCTAssertEqual(mode.ctConnected, false)
        XCTAssertEqual(mode.meter.inputEnergy, 3_086_320)
        XCTAssertTrue(mode.meter.hasData)
    }

    func testEnergyCounterScaling() {
        XCTAssertEqual(ScalingProfile(hardware: .v2, firmware: 154).energyCounter(2548), 254_800)
        XCTAssertEqual(ScalingProfile(hardware: .v2, firmware: 120).energyCounter(2548), 25_480)
        XCTAssertEqual(ScalingProfile(hardware: .v3, firmware: 139).energyCounter(2548), 2548)
        XCTAssertEqual(ScalingProfile(hardware: .v2, firmware: 154).energyCounter(2548, unit: .wattHours), 2548)
        XCTAssertNil(ScalingProfile(hardware: .v2, firmware: 154).energyCounter(-1))
    }

    func testAssemblyWithExtendedTelemetry() throws {
        let snapshot = SnapshotAssembler.assemble(
            device: DeviceInfo(result: try Fixture.result("device_v3")),
            energySystem: EnergySystemStatusResponse(result: try Fixture.result("es_status_v3_strings")),
            battery: BatteryStatusResponse(result: try Fixture.result("bat_status_v3")),
            mode: nil,
            meter: EnergyMeterResponse(result: try Fixture.result("em_status")),
            wifi: WifiStatusResponse(result: try Fixture.result("wifi_status"))
        )
        XCTAssertEqual(snapshot.batteryVoltageV, 52.8)
        XCTAssertEqual(snapshot.batteryCurrentA, 15.4)
        XCTAssertEqual(snapshot.meterConnected, true)
        XCTAssertEqual(snapshot.phasePowersW, [463, -120, 12])
        XCTAssertEqual(snapshot.meterExportWh, 918_200)
        XCTAssertEqual(snapshot.totalDischargedWh, 1200, "v3: counters already in Wh")
        XCTAssertEqual(snapshot.wifiSSID, "Hame")
    }

    func testMeterFallsBackToModeCTFields() throws {
        let snapshot = SnapshotAssembler.assemble(
            device: nil, energySystem: nil, battery: nil,
            mode: EnergySystemModeResponse(result: try Fixture.result("es_mode"))
        )
        XCTAssertEqual(snapshot.meterConnected, false)
        XCTAssertEqual(snapshot.meterImportWh ?? 0, 308_632, accuracy: 0.001)
    }

    func testDerivedFigures() {
        var snapshot = BatterySnapshot.sample(.charging)
        XCTAssertEqual(snapshot.cycleEstimate ?? 0, 1_102_000 / 5120, accuracy: 0.001)
        XCTAssertEqual(snapshot.roundTripEfficiency ?? 0, 1_102_000 / 1_284_000, accuracy: 0.0001)

        // 64 % of 5120 Wh charging at 820 W → 36 % × 5120 / 820 h
        let full = try? XCTUnwrap(snapshot.timeEstimate(reservePercent: 12))
        XCTAssertEqual(full?.kind, .untilFull)
        XCTAssertEqual(full?.seconds ?? 0, 0.36 * 5120 / 820 * 3600, accuracy: 1)

        snapshot.batteryPowerW = -512
        let empty = snapshot.timeEstimate(reservePercent: 14)
        XCTAssertEqual(empty?.kind, .untilReserve)
        XCTAssertEqual(empty?.seconds ?? 0, 0.5 * 5120 / 512 * 3600, accuracy: 1)

        snapshot.batteryPowerW = 5
        XCTAssertNil(snapshot.timeEstimate(reservePercent: 12), "no estimate when idle")
    }

    func testFillingSlowFieldsKeepsRecentValuesOnly() {
        let old = BatterySnapshot.sample(.charging, at: Date(timeIntervalSince1970: 1000))
        var fresh = BatterySnapshot(timestamp: Date(timeIntervalSince1970: 1060), soc: 65)
        var merged = fresh.fillingSlowFields(from: old)
        XCTAssertEqual(merged.mode, "Auto")
        XCTAssertEqual(merged.meterPowerW, old.meterPowerW)
        XCTAssertEqual(merged.wifiRSSI, -57)
        XCTAssertEqual(merged.soc, 65)

        fresh.timestamp = Date(timeIntervalSince1970: 1000 + 3600)
        merged = fresh.fillingSlowFields(from: old)
        XCTAssertNil(merged.mode, "an hour-old snapshot is not merged")
    }

    func testSettingsDecodeFromOlderVersion() throws {
        let legacy = #"{"host":"10.0.0.5","port":30000,"useMockData":false,"polarity":{"invertBatteryPower":true,"invertGridPower":false}}"#
        let settings = try JSONDecoder().decode(ConnectionSettings.self, from: Data(legacy.utf8))
        XCTAssertEqual(settings.host, "10.0.0.5")
        XCTAssertTrue(settings.polarity.invertBatteryPower)
        XCTAssertEqual(settings.energyCounterScale, .automatic)
        XCTAssertEqual(settings.dischargeReservePercent, 12)
    }

    // MARK: Tiers

    private func service(_ factory: ScriptedChannelFactory, store: SharedStore) -> LiveMarstekService {
        LiveMarstekService(
            configuration: .init(host: host, port: 30000, requestTimeout: .milliseconds(60),
                                 maxRetries: 0, retryDelay: .milliseconds(5), minimumGap: .zero),
            store: store, origin: .test, channelFactory: factory)
    }

    private func responder(missing: Set<String> = [], silent: Set<String> = []) -> ScriptedChannelFactory {
        ScriptedChannelFactory { request in
            if silent.contains(request.method) { return [] }
            if missing.contains(request.method) {
                return [.after(1, Data(#"{"id":\#(request.id),"error":{"code":-32601,"message":"Method not found"}}"#.utf8))]
            }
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
            return [.after(1, try Fixture.reply(fixture, id: request.id))]
        }
    }

    func testSlowTiersAreSkippedOnSecondRefresh() async throws {
        let store = InMemorySharedStore(settings: ConnectionSettings(host: host))
        let factory = responder()
        let live = service(factory, store: store)
        _ = try await live.fetchSnapshot(options: .app)
        let firstCount = factory.snapshotOfRequests.count
        let second = try await live.fetchSnapshot(options: .app)
        let secondMethods = factory.snapshotOfRequests.dropFirst(firstCount).map(\.method)
        XCTAssertEqual(secondMethods, [MarstekMethod.energySystemStatus, MarstekMethod.batteryStatus])
        XCTAssertEqual(second.meterPowerW, 355, "meter carried over from the first refresh")
        XCTAssertEqual(second.mode, "Auto")
    }

    func testUnsupportedMeterIsNotQueriedAgain() async throws {
        let store = InMemorySharedStore()
        let factory = responder(missing: [MarstekMethod.energyMeterStatus])
        let live = service(factory, store: store)
        let zero = FetchOptions(modeInterval: nil, meterInterval: 0, wifiInterval: nil, deviceInfoMaxAge: .infinity)
        let first = try await live.fetchSnapshot(options: zero)
        XCTAssertTrue(first.warnings.isEmpty, "a method the firmware doesn't have is not a warning")
        _ = try await live.fetchSnapshot(options: zero)
        let meterCalls = factory.snapshotOfRequests.filter { $0.method == MarstekMethod.energyMeterStatus }
        XCTAssertEqual(meterCalls.count, 1)
    }

    func testSilentSlowTiersDoNotDiscardCoreData() async throws {
        let store = InMemorySharedStore()
        let factory = responder(silent: [MarstekMethod.energyMeterStatus, MarstekMethod.wifiStatus,
                                         MarstekMethod.energySystemMode])
        let snapshot = try await service(factory, store: store).fetchSnapshot(options: .app)
        XCTAssertEqual(snapshot.soc, 98)
        XCTAssertEqual(snapshot.warnings.count, 3)
    }

    // MARK: History & statistics

    private func sample(_ minutes: Double, charged: Double? = nil, discharged: Double? = nil,
                        power: Double? = nil, soc: Double? = nil) -> HistorySample {
        HistorySample(date: Date(timeIntervalSince1970: 1_700_000_000 + minutes * 60), soc: soc,
                      batteryPowerW: power, chargedWh: charged, dischargedWh: discharged)
    }

    func testEnergyFromCountersSurvivesGapsAndResets() {
        let samples = [
            sample(0, charged: 1000, discharged: 500),
            sample(60, charged: 1600, discharged: 500),   // +600 charged in 1 h
            sample(240, charged: 1600, discharged: 1700), // +1200 discharged across a 3 h gap
            sample(241, charged: 10, discharged: 5),      // counter reset → ignored
            sample(242, charged: 20, discharged: 5),      // +10
        ]
        let totals = HistoryStatistics.energy(samples, from: .distantPast, to: .distantFuture)
        XCTAssertEqual(totals.chargedWh, 610)
        XCTAssertEqual(totals.dischargedWh, 1200)
        XCTAssertFalse(totals.isEstimated)
    }

    func testEnergyIntegratesPowerWithoutCounters() {
        let samples = [sample(0, power: 600), sample(5, power: 600), sample(10, power: -300), sample(120, power: -300)]
        let totals = HistoryStatistics.energy(samples, from: .distantPast, to: .distantFuture)
        // 0–5 min: 600 W → 50 Wh; 5–10 min: trapezoid 300 W charge half / 150 W discharge half → 25 + 12.5;
        // 10–120 min gap is too long to integrate.
        XCTAssertEqual(totals.chargedWh, 75, accuracy: 0.001)
        XCTAssertEqual(totals.dischargedWh, 12.5, accuracy: 0.001)
        XCTAssertTrue(totals.isEstimated)
    }

    func testEnergyByDayAndBatteryShare() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let now = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13 UTC
        let history = MockProfile.history(days: 3, until: now)
        let days = HistoryStatistics.energyByDay(history, days: 3, now: now, calendar: calendar)
        XCTAssertEqual(days.count, 3)
        XCTAssertTrue(days.allSatisfy { $0.totals.chargedWh >= 0 })
        let yesterday = days[1].totals
        XCTAssertGreaterThan(yesterday.chargedWh, 2500)
        XCTAssertGreaterThan(yesterday.dischargedWh, 2000)
        XCTAssertNotNil(yesterday.batteryShare)
    }

    func testSummaryAndDownsample() {
        let samples = (0..<500).map { sample(Double($0), power: Double($0 % 7 == 0 ? -400 : 300), soc: Double($0 % 100)) }
        let summary = HistoryStatistics.summary(samples, from: .distantPast, to: .distantFuture)
        XCTAssertEqual(summary?.socMin, 0)
        XCTAssertEqual(summary?.socMax, 99)
        XCTAssertEqual(summary?.peakDischargeW, 400)
        let reduced = HistoryStatistics.downsample(samples, from: samples[0].date, to: samples[499].date, maxPoints: 50)
        XCTAssertLessThanOrEqual(reduced.count, 50)
        XCTAssertGreaterThan(reduced.count, 40)
    }

    func testSegmentsBreakOnGaps() {
        let samples = [sample(0), sample(1), sample(100), sample(101)]
        XCTAssertEqual(HistoryStatistics.segments(samples).map(\.count), [2, 2])
    }

    func testCompactionBucketsOldDataAndKeepsCounters() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let old = (0..<60).map { minute in
            HistorySample(date: now.addingTimeInterval(-4 * 86_400 + Double(minute) * 60), soc: 50,
                          batteryPowerW: Double(minute), chargedWh: Double(1000 + minute))
        }
        let expired = HistorySample(date: now.addingTimeInterval(-40 * 86_400), soc: 1)
        let recent = HistorySample(date: now.addingTimeInterval(-60), soc: 70)
        let compacted = FileHistoryStore.compact([expired] + old + [recent], now: now)
        XCTAssertFalse(compacted.contains(expired))
        XCTAssertEqual(compacted.last, recent)
        XCTAssertLessThanOrEqual(compacted.count, 6, "60 minutes → ≤ 5 buckets of 15 min + recent")
        XCTAssertEqual(compacted.dropLast().last?.chargedWh, 1059, "bucket keeps the latest counter")
    }

    func testFileHistoryStoreThrottlesAndPersists() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = FileHistoryStore(fileURL: url)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(store.record(BatterySnapshot(timestamp: base, soc: 50)))
        XCTAssertFalse(store.record(BatterySnapshot(timestamp: base.addingTimeInterval(10), soc: 51)), "throttled")
        XCTAssertTrue(store.record(BatterySnapshot(timestamp: base.addingTimeInterval(61), soc: 52)))
        XCTAssertEqual(FileHistoryStore(fileURL: url).samples().map(\.soc), [50, 52], "read back by another instance")
    }

    func testMockProfileIsConsistent() {
        let now = Date()
        let history = MockProfile.history(days: 2, until: now)
        for (a, b) in zip(history, history.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b.chargedWh ?? 0, a.chargedWh ?? 0, "counters are monotonic")
            XCTAssertGreaterThanOrEqual(b.meterImportWh ?? 0, a.meterImportWh ?? 0)
            XCTAssertTrue((5...100).contains(b.soc ?? -1), "SOC in range: \(b.soc ?? -1)")
        }
    }
}

final class RuntimeEstimatorTests: XCTestCase {
    private func snapshot(soc: Double = 50, power: Double? = nil, meter: Double? = nil, port: Double? = nil) -> BatterySnapshot {
        BatterySnapshot(soc: soc, batteryPowerW: power, gridPowerW: port, ratedCapacityWh: 5000, meterPowerW: meter)
    }

    func testUsesCurrentDischarge() throws {
        // (50 − 10) % of 5000 Wh = 2000 Wh at 500 W → 4 h
        let estimate = try XCTUnwrap(RuntimeEstimator.estimate(snapshot: snapshot(power: -500), reservePercent: 10))
        XCTAssertEqual(estimate.basis, .currentDischarge)
        XCTAssertEqual(estimate.seconds, 4 * 3600, accuracy: 1)
        XCTAssertEqual(estimate.usableWh, 2000)
    }

    func testUsesHomeLoadWhileCharging() throws {
        // Charging 300 W from the port while the meter imports 1300 W → home uses 1000 W.
        let estimate = try XCTUnwrap(RuntimeEstimator.estimate(
            snapshot: snapshot(power: 300, meter: 1300, port: 300), reservePercent: 10))
        XCTAssertEqual(estimate.basis, .homeLoad)
        XCTAssertEqual(estimate.loadW, 1000)
        XCTAssertEqual(estimate.seconds, 2 * 3600, accuracy: 1)
    }

    func testLoadIsCappedAtMaximumOutput() throws {
        let estimate = try XCTUnwrap(RuntimeEstimator.estimate(
            snapshot: snapshot(power: 0, meter: 6000, port: 0), reservePercent: 10))
        XCTAssertEqual(estimate.loadW, RuntimeEstimator.maximumOutputW)
    }

    func testFallsBackToRecentAverage() throws {
        let now = Date()
        let history = [
            HistorySample(date: now.addingTimeInterval(-90_000), batteryPowerW: -2000), // older than 24 h
            HistorySample(date: now.addingTimeInterval(-3600), batteryPowerW: -400),
            HistorySample(date: now.addingTimeInterval(-1800), batteryPowerW: -600),
            HistorySample(date: now.addingTimeInterval(-900), batteryPowerW: 800),
        ] // history is always sorted by date
        let estimate = try XCTUnwrap(RuntimeEstimator.estimate(snapshot: snapshot(power: 0), reservePercent: 10,
                                                               history: history, now: now))
        XCTAssertEqual(estimate.basis, .recentAverage)
        XCTAssertEqual(estimate.loadW, 500)
    }

    func testNoLoadNoEstimateAndReserveReached() throws {
        XCTAssertNil(RuntimeEstimator.estimate(snapshot: snapshot(power: 0), reservePercent: 10))
        let atReserve = try XCTUnwrap(RuntimeEstimator.estimate(snapshot: snapshot(soc: 8, power: -300), reservePercent: 10))
        XCTAssertTrue(atReserve.isAtReserve)
        XCTAssertEqual(atReserve.seconds, 0)
    }
}

/// Regression tests for the code-review findings.
final class ReviewRegressionTests: XCTestCase {
    // #1 Snapshots are tied to their battery.
    func testStoreHidesSnapshotOfAnotherBattery() throws {
        let suite = "MarstekKitTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSharedStore(defaults: defaults, isShared: false)
        store.saveSettings(ConnectionSettings(host: "10.0.0.2"))
        var snapshot = BatterySnapshot.sample(.charging)
        snapshot.source = "10.0.0.1:30000" // a late write from the previous battery
        store.saveSnapshot(snapshot)
        XCTAssertNil(store.loadSnapshot())
        snapshot.source = "10.0.0.2:30000"
        store.saveSnapshot(snapshot)
        XCTAssertNotNil(store.loadSnapshot())
    }

    func testLiveServiceStampsSource() async throws {
        let store = InMemorySharedStore(settings: ConnectionSettings(host: "192.168.1.50"))
        let factory = ScriptedChannelFactory { request in
            [.after(1, try Fixture.reply(request.method == MarstekMethod.batteryStatus ? "bat_status_v2" : "es_status_v2",
                                         id: request.id))]
        }
        let service = LiveMarstekService(
            configuration: .init(host: "192.168.1.50", requestTimeout: .milliseconds(100), maxRetries: 0, minimumGap: .zero),
            store: store, origin: .test, channelFactory: factory)
        let snapshot = try await service.fetchSnapshot(options: .widget)
        XCTAssertEqual(snapshot.source, "192.168.1.50:30000")
        XCTAssertEqual(store.loadSnapshot()?.source, snapshot.source)
    }

    // #2 Long gaps are spread over the days they cover.
    func testCounterDeltaOverLongGapIsSpreadAcrossDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let dayStart = Date(timeIntervalSince1970: 1_700_006_400) // 2023-11-15 00:00 UTC
        let before = HistorySample(date: dayStart.addingTimeInterval(-2 * 86_400), chargedWh: 0, dischargedWh: 0)
        let after = HistorySample(date: dayStart.addingTimeInterval(12 * 3600), chargedWh: 6000, dischargedWh: 6000)
        let now = after.date
        let today = HistoryStatistics.energy([before, after], from: dayStart, to: now.addingTimeInterval(60))
        XCTAssertEqual(today.chargedWh, 6000 * 12 / 60, accuracy: 0.01, "12 of the gap's 60 hours fall on today")
        XCTAssertTrue(today.isEstimated)

        let days = HistoryStatistics.energyByDay([before, after], days: 3, now: now, calendar: calendar)
        XCTAssertEqual(days.map { ($0.totals.chargedWh).rounded() }, [2400, 2400, 1200])
        XCTAssertEqual(days.reduce(0) { $0 + $1.totals.chargedWh }, 6000, accuracy: 0.01, "nothing is lost")
    }

    // #3 Carried values expire by the time they were read.
    func testCarriedValuesExpire() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var snapshot = BatterySnapshot(timestamp: start, soc: 50, mode: "Auto", wifiRSSI: -60, modeReadAt: start, wifiReadAt: start)
        // 20 refreshes 1 minute apart without slow-tier data: values roll for 15 minutes only.
        for minute in 1...20 {
            snapshot = BatterySnapshot(timestamp: start.addingTimeInterval(Double(minute) * 60), soc: 50)
                .fillingSlowFields(from: snapshot)
            if minute < 15 {
                XCTAssertEqual(snapshot.mode, "Auto", "minute \(minute)")
                XCTAssertEqual(snapshot.modeReadAt, start, "keeps the original read time")
            }
        }
        XCTAssertNil(snapshot.mode)
        XCTAssertNil(snapshot.wifiRSSI)
    }

    func testSlowFieldsAreNotMergedAcrossBatteries() {
        let old = BatterySnapshot(timestamp: Date(), mode: "Auto", source: "a:30000")
        let new = BatterySnapshot(timestamp: Date(), soc: 1, source: "b:30000").fillingSlowFields(from: old)
        XCTAssertNil(new.mode)
    }

    // #7 Two clients to the same device never overlap.
    func testClientsToTheSameHostAreSerialized() async throws {
        let factory = ScriptedChannelFactory { request in [.after(20, reply(id: request.id))] }
        let host = "10.9.9.\(Int.random(in: 1...250))"
        let a = UDPJSONRPCClient(configuration: .init(host: host, port: 30000, requestTimeout: .seconds(1), minimumGap: .zero),
                                 channelFactory: factory)
        let b = UDPJSONRPCClient(configuration: .init(host: host, port: 30001, requestTimeout: .seconds(1), minimumGap: .zero),
                                 channelFactory: factory)
        async let first = a.call(MarstekMethod.batteryStatus)
        async let second = b.call(MarstekMethod.getDevice, params: MarstekMethod.deviceParams)
        _ = try await (first, second)
        XCTAssertEqual(factory.maxActive, 1)
    }

    // #8 Voltage/current units are decided together.
    func testPlainUnitVoltageAndCurrentDerivePower() {
        let profile = ScalingProfile(hardware: .v2, firmware: 154)
        let electrical = profile.electrical(voltageRaw: 52.3, currentRaw: 15.4)
        XCTAssertEqual(electrical.volts, 52.3)
        XCTAssertEqual(electrical.amps, 15.4)
        XCTAssertEqual(profile.derivedPower(voltage: 52.3, current: 15.4) ?? 0, 805.42, accuracy: 0.01)
        XCTAssertEqual(profile.derivedPower(voltage: 5230, current: 1540) ?? 0, 805.42, accuracy: 0.01)
    }

    func testVoltageAndCurrentInOtherUnitsAndFieldNames() throws {
        let profile = ScalingProfile(hardware: .v3, firmware: 139)
        // Millivolts / milliamperes.
        var electrical = profile.electrical(voltageRaw: 52_300, currentRaw: -15_400)
        XCTAssertEqual(try XCTUnwrap(electrical.volts), 52.3, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(electrical.amps), -15.4, accuracy: 0.001)
        // Decivolts / deciamperes.
        electrical = profile.electrical(voltageRaw: 523, currentRaw: 154)
        XCTAssertEqual(try XCTUnwrap(electrical.volts), 52.3, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(electrical.amps), 15.4, accuracy: 0.001)
        // Current alone (no voltage): the table's centiamperes.
        XCTAssertEqual(try XCTUnwrap(profile.electrical(voltageRaw: nil, currentRaw: 1540).amps), 15.4, accuracy: 0.001)
        // A zero voltage isn't a reading.
        XCTAssertNil(profile.electrical(voltageRaw: 0, currentRaw: 0).volts)

        let battery = BatteryStatusResponse(result: ["soc": 64, "bat_volt": 52_300, "bat_cur": -15_400])
        let snapshot = SnapshotAssembler.assemble(device: DeviceInfo(model: "VenusE 3.0", firmware: 139),
                                                  energySystem: nil, battery: battery, mode: nil)
        XCTAssertEqual(try XCTUnwrap(snapshot.batteryVoltageV), 52.3, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(snapshot.batteryCurrentA), -15.4, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(snapshot.batteryPowerW), -805.42, accuracy: 0.01, "power derived from V × A")
    }

    func testCurrentInADifferentUnitThanTheVoltage() throws {
        let profile = ScalingProfile(hardware: .v3, firmware: 139)
        // Centivolts with milliamperes: 154 A at the voltage's unit is implausible; mA fits.
        let mixed = profile.electrical(voltageRaw: 5230, currentRaw: -15_400)
        XCTAssertEqual(try XCTUnwrap(mixed.amps), -15.4, accuracy: 0.001)
        // Decivolts with centiamperes: 85 A would be plausible, but V × A must match the 442 W the
        // battery reports.
        let matched = profile.electrical(voltageRaw: 520, currentRaw: 850, measuredPowerW: 442)
        XCTAssertEqual(try XCTUnwrap(matched.volts), 52, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(matched.amps), 8.5, accuracy: 0.001)

        // End to end: Venus E 3.0 without bat_power; the AC ports say −800 W.
        let snapshot = SnapshotAssembler.assemble(
            device: DeviceInfo(model: "VenusE 3.0", firmware: 139),
            energySystem: EnergySystemStatusResponse(result: ["bat_soc": 64, "ongrid_power": -800]),
            battery: BatteryStatusResponse(result: ["soc": 64, "bat_voltage": 520, "bat_current": -1540]),
            mode: nil)
        XCTAssertEqual(try XCTUnwrap(snapshot.batteryVoltageV), 52, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(snapshot.batteryCurrentA), -15.4, accuracy: 0.001)
    }

    /// A real Venus E 3.0 answer (firmware 148): no voltage or current, temperature in plain °C,
    /// capacity in Wh.
    func testVenusE3Firmware148BatteryStatus() throws {
        let battery = BatteryStatusResponse(result: try Fixture.result("bat_status_v3_fw148"))
        let snapshot = SnapshotAssembler.assemble(
            device: DeviceInfo(model: "VenusE 3.0", firmware: 148),
            energySystem: EnergySystemStatusResponse(result: ["bat_soc": 100, "ongrid_power": 0]),
            battery: battery, mode: nil)
        XCTAssertEqual(snapshot.temperatureC, 24, "not 2.4 °C")
        XCTAssertEqual(snapshot.remainingCapacityWh, 5120)
        XCTAssertEqual(snapshot.ratedCapacityWh, 5120)
        XCTAssertNil(snapshot.batteryVoltageV)
        XCTAssertNil(snapshot.batteryCurrentA)
        XCTAssertEqual(snapshot.chargingState, .idle, "power from the AC ports")

        let profile = ScalingProfile(hardware: .v3, firmware: 148)
        XCTAssertEqual(profile.temperature(255), 25.5, "tenths still work")
    }

    func testTemperatureUnitOverride() {
        let profile = ScalingProfile(hardware: .v3, firmware: 148)
        XCTAssertEqual(profile.temperature(45), 45, "automatic: typical temperature")
        XCTAssertEqual(profile.temperature(45, unit: .tenths), 4.5, "a cold pack, set by the user")
        XCTAssertEqual(profile.temperature(24, unit: .celsius), 24)
        XCTAssertNil(profile.temperature(900, unit: .celsius))

        let options = ConnectionSettings(host: "10.0.0.2", temperatureScale: .tenths).scalingOptions
        let snapshot = SnapshotAssembler.assemble(device: DeviceInfo(model: "VenusE 3.0", firmware: 148), energySystem: nil,
                                                  battery: BatteryStatusResponse(result: ["soc": 50, "bat_temp": 45]),
                                                  mode: nil, temperatureScale: options.temperatureScale)
        XCTAssertEqual(snapshot.temperatureC, 4.5)
    }

    func testGenericKeysAreNotTakenForBatteryVoltageAndCurrent() {
        let battery = BatteryStatusResponse(result: ["soc": 50, "voltage": 230, "current": 16])
        XCTAssertNil(battery.voltage)
        XCTAssertNil(battery.current)
    }

    func testImplausibleBatPowerIsNotReplacedByThePortEstimate() {
        // `bat_power` is reported but can't be scaled: leave it unknown instead of silently
        // substituting the AC-port estimate.
        let es = EnergySystemStatusResponse(result: ["bat_soc": 50, "bat_power": 9_999_999, "ongrid_power": 300])
        let snapshot = SnapshotAssembler.assemble(device: nil, energySystem: es, battery: nil, mode: nil)
        XCTAssertNil(snapshot.batteryPowerW)
        XCTAssertFalse(snapshot.batteryPowerIsDerived)
    }

    // #9 Compaction time survives new store instances; averages are weighted.
    func testCompactionRunsOncePerIntervalAcrossInstances() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("h-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date()
        let old = (0..<30).map { HistorySample(date: now.addingTimeInterval(-3 * 86_400 + Double($0) * 60), soc: 50) }
        FileHistoryStore(fileURL: url).replaceAll(old)

        XCTAssertTrue(FileHistoryStore(fileURL: url).record(BatterySnapshot(timestamp: now, soc: 60)))
        let compacted = FileHistoryStore(fileURL: url).samples().count
        XCTAssertLessThan(compacted, 31, "first record compacts")

        let more = (0..<30).map { HistorySample(date: now.addingTimeInterval(-2.5 * 86_400 + Double($0) * 60), soc: 40) }
        let store = FileHistoryStore(fileURL: url)
        // A fresh instance (like each widget refresh) must not compact again within the hour.
        XCTAssertTrue(store.record(BatterySnapshot(timestamp: now.addingTimeInterval(120), soc: 61)))
        XCTAssertEqual(store.samples().count, compacted + 1)
        _ = more
    }

    func testCompactionWeightsAlreadyAveragedSamples() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let bucketStart = Date(timeIntervalSinceReferenceDate:
            (now.addingTimeInterval(-3 * 86_400).timeIntervalSinceReferenceDate / 900).rounded(.down) * 900)
        let averaged = HistorySample(date: bucketStart.addingTimeInterval(60), soc: 10, weight: 9)
        let raw = HistorySample(date: bucketStart.addingTimeInterval(600), soc: 100)
        let result = FileHistoryStore.compact([averaged, raw], now: now)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].soc ?? 0, 19, accuracy: 0.001, "(9×10 + 1×100) / 10")
        XCTAssertEqual(result[0].weight, 10)
    }

    func testLegacyHistoryFileIsRead() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode([HistorySample(date: Date(), soc: 42)]).write(to: url)
        XCTAssertEqual(FileHistoryStore(fileURL: url).samples().first?.soc, 42)
    }

    // #10 The log is buffered but never lost on read.
    func testBufferedLogIsVisibleOnRead() throws {
        let suite = "MarstekKitTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSharedStore(defaults: defaults, isShared: false)
        store.appendLog(ExchangeRecord(kind: .note, method: "a", host: "h"))
        store.appendLog(ExchangeRecord(kind: .note, method: "b", host: "h"))
        XCTAssertNil(defaults.data(forKey: "marstek.log.v1"), "not written yet")
        XCTAssertEqual(store.loadLog().map(\.method), ["a", "b"], "reading flushes")
        XCTAssertNotNil(defaults.data(forKey: "marstek.log.v1"))
        let other = UserDefaultsSharedStore(defaults: defaults, isShared: false)
        XCTAssertEqual(other.loadLog().count, 2, "visible to another instance (process)")
    }
}

final class HistoryWindowTests: XCTestCase {
    func testWindowMatchesLinearFilter() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let samples = (0..<500).map { HistorySample(date: base.addingTimeInterval(Double($0) * 60), soc: Double($0 % 100)) }
        for (from, to) in [(-10.0, 30.0), (100, 100), (250.5, 260.5), (490, 900), (600, 700)] {
            let start = base.addingTimeInterval(from * 60), end = base.addingTimeInterval(to * 60)
            let expected = samples.filter { $0.date >= start && $0.date <= end }
            XCTAssertEqual(Array(HistoryStatistics.window(samples, from: start, to: end)), expected, "\(from)…\(to)")
        }
    }
}
