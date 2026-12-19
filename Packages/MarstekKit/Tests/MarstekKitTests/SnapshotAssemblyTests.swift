import XCTest
@testable import MarstekKit

final class SnapshotAssemblyTests: XCTestCase {
    func testHardwareGenerationParsing() {
        XCTAssertEqual(HardwareGeneration(model: "VenusE"), .v2)
        XCTAssertEqual(HardwareGeneration(model: "VenusE 3.0"), .v3)
        XCTAssertEqual(HardwareGeneration(model: "VenusC 2.0"), .v2)
        XCTAssertEqual(HardwareGeneration(model: nil), .v2)
    }

    func testDivisorLookupPicksHighestFirmwareNotAboveDevice() {
        XCTAssertEqual(ScalingProfile(hardware: .v2, firmware: 120).divisor(for: .batteryPower), 10)
        XCTAssertEqual(ScalingProfile(hardware: .v2, firmware: 154).divisor(for: .batteryPower), 1)
        XCTAssertEqual(ScalingProfile(hardware: .v2, firmware: 200).divisor(for: .batteryPower), 1)
        XCTAssertEqual(ScalingProfile(hardware: .v3, firmware: 139).divisor(for: .batteryTemperature), 10)
        XCTAssertEqual(ScalingProfile(hardware: .v3, firmware: 138).divisor(for: .batteryTemperature), 1)
        XCTAssertEqual(ScalingProfile(hardware: .v2, firmware: nil).divisor(for: .batteryCapacity), 1,
                       "unknown firmware assumes the latest entry")
    }

    func testTemperaturePlausibilityFallback() {
        let v2Latest = ScalingProfile(hardware: .v2, firmware: 154)
        XCTAssertEqual(v2Latest.temperature(25), 25, "×10 would give 250 °C, raw value wins")
        XCTAssertEqual(v2Latest.temperature(2.5), 25)
        XCTAssertEqual(ScalingProfile(hardware: .v3, firmware: 139).temperature(255), 25.5)
        XCTAssertNil(ScalingProfile(hardware: .v2, firmware: 154).temperature(nil))
    }

    func testRemainingCapacityPrefersCandidateMatchingSOC() {
        let v3 = ScalingProfile(hardware: .v3, firmware: 139)
        XCTAssertEqual(v3.remainingCapacity(389, soc: 76, rated: 5120), 3890)
        let v2Old = ScalingProfile(hardware: .v2, firmware: 120)
        XCTAssertEqual(v2Old.remainingCapacity(281_600, soc: 55, rated: 5120), 2816)
        XCTAssertNil(v3.remainingCapacity(-5, soc: 50, rated: 5120))
    }

    func testV2Assembly() throws {
        let snapshot = SnapshotAssembler.assemble(
            device: DeviceInfo(result: try Fixture.result("device_v2")),
            energySystem: EnergySystemStatusResponse(result: try Fixture.result("es_status_v2")),
            battery: BatteryStatusResponse(result: try Fixture.result("bat_status_v2")),
            mode: EnergySystemModeResponse(result: try Fixture.result("es_mode"))
        )
        XCTAssertEqual(snapshot.soc, 98)
        XCTAssertEqual(snapshot.batteryPowerW, -350)
        XCTAssertFalse(snapshot.batteryPowerIsDerived)
        XCTAssertEqual(snapshot.chargingState, .discharging)
        XCTAssertEqual(snapshot.gridPowerW, -340, "ES.GetStatus wins over ES.GetMode")
        XCTAssertEqual(snapshot.temperatureC, 25)
        XCTAssertEqual(snapshot.remainingCapacityWh, 5017)
        XCTAssertEqual(snapshot.ratedCapacityWh, 5120)
        XCTAssertEqual(snapshot.mode, "Auto")
        XCTAssertEqual(snapshot.firmware, 154)
    }

    func testV3Assembly() throws {
        let snapshot = SnapshotAssembler.assemble(
            device: DeviceInfo(result: try Fixture.result("device_v3")),
            energySystem: EnergySystemStatusResponse(result: try Fixture.result("es_status_v3_strings")),
            battery: BatteryStatusResponse(result: try Fixture.result("bat_status_v3")),
            mode: nil
        )
        XCTAssertEqual(snapshot.soc, 76)
        XCTAssertEqual(snapshot.batteryPowerW, 812.5)
        XCTAssertEqual(snapshot.chargingState, .charging)
        XCTAssertEqual(snapshot.gridPowerW, 845)
        XCTAssertEqual(snapshot.temperatureC, 25.5)
        XCTAssertEqual(snapshot.remainingCapacityWh, 3890)
        XCTAssertNil(snapshot.mode)
    }

    func testOldV2FirmwareScalesBatteryPower() throws {
        let snapshot = SnapshotAssembler.assemble(
            device: DeviceInfo(model: "VenusE", firmware: 120),
            energySystem: EnergySystemStatusResponse(result: try Fixture.result("es_status_v2_old_fw")),
            battery: nil,
            mode: nil
        )
        XCTAssertEqual(snapshot.batteryPowerW, -125)
        XCTAssertEqual(snapshot.remainingCapacityWh ?? 0, 2816, accuracy: 0.001, "estimated from SOC × rated")
    }

    func testFallbacksWhenESStatusIsMissing() throws {
        // ES.GetStatus unresponsive (known on some v3 firmwares): SOC from Bat, grid from ES.GetMode,
        // power derived from voltage × current.
        let snapshot = SnapshotAssembler.assemble(
            device: DeviceInfo(result: try Fixture.result("device_v3")),
            energySystem: nil,
            battery: BatteryStatusResponse(result: try Fixture.result("bat_status_v3")),
            mode: EnergySystemModeResponse(result: try Fixture.result("es_mode")),
            warnings: ["ES.GetStatus: Battery not responding"]
        )
        XCTAssertEqual(snapshot.soc, 76)
        XCTAssertEqual(snapshot.gridPowerW, 100)
        XCTAssertEqual(snapshot.batteryPowerW ?? 0, 813.12, accuracy: 0.01)
        XCTAssertTrue(snapshot.batteryPowerIsDerived)
        XCTAssertEqual(snapshot.ratedCapacityWh, 5120)
        XCTAssertEqual(snapshot.warnings.count, 1)
    }

    func testBatteryPowerFromACPortsWhenNothingElseIsReported() {
        // Venus E 3.0 firmware without `bat_power` and without voltage/current.
        let es: JSONValue = ["bat_soc": 100, "bat_cap": 5120, "ongrid_power": -420, "offgrid_power": 30]
        let bat: JSONValue = ["soc": 100, "rated_capacity": 5120]
        let snapshot = SnapshotAssembler.assemble(
            device: DeviceInfo(model: "VenusE 3.0", firmware: 139),
            energySystem: EnergySystemStatusResponse(result: es),
            battery: BatteryStatusResponse(result: bat),
            mode: nil
        )
        XCTAssertEqual(snapshot.batteryPowerW, -450, "feeds the home 420 W plus the 30 W off-grid load")
        XCTAssertTrue(snapshot.batteryPowerIsDerived)
        XCTAssertEqual(snapshot.chargingState, .discharging)

        let idle = SnapshotAssembler.assemble(
            device: nil,
            energySystem: EnergySystemStatusResponse(result: ["bat_soc": 100, "ongrid_power": 0]),
            battery: nil,
            mode: nil
        )
        XCTAssertEqual(idle.chargingState, .idle, "a full, idle battery is idle, not unknown")

        // The grid sign correction carries over; the battery switch doesn't flip it twice.
        let corrected = SnapshotAssembler.assemble(
            device: nil,
            energySystem: EnergySystemStatusResponse(result: ["bat_soc": 50, "ongrid_power": 300]),
            battery: nil,
            mode: nil,
            polarity: PowerPolarity(invertBatteryPower: true, invertGridPower: true)
        )
        XCTAssertEqual(corrected.gridPowerW, -300)
        XCTAssertEqual(corrected.batteryPowerW, -300)
    }

    func testPolarityInversion() throws {
        let snapshot = SnapshotAssembler.assemble(
            device: nil,
            energySystem: EnergySystemStatusResponse(result: try Fixture.result("es_status_v2")),
            battery: nil,
            mode: nil,
            polarity: PowerPolarity(invertBatteryPower: true, invertGridPower: true)
        )
        XCTAssertEqual(snapshot.batteryPowerW, 350)
        XCTAssertEqual(snapshot.chargingState, .charging)
        XCTAssertEqual(snapshot.gridPowerW, 340)
    }

    func testOutOfRangeSOCIsIgnored() {
        var es = EnergySystemStatusResponse(result: .object([:]))
        es.soc = 255
        var bat = BatteryStatusResponse(result: .object([:]))
        bat.soc = 61
        let snapshot = SnapshotAssembler.assemble(device: nil, energySystem: es, battery: bat, mode: nil)
        XCTAssertEqual(snapshot.soc, 61)
    }

    func testChargingStateDeadband() {
        XCTAssertEqual(ChargingState(batteryPowerW: 8), .idle)
        XCTAssertEqual(ChargingState(batteryPowerW: -9.9), .idle)
        XCTAssertEqual(ChargingState(batteryPowerW: 11), .charging)
        XCTAssertEqual(ChargingState(batteryPowerW: -11), .discharging)
        XCTAssertEqual(ChargingState(batteryPowerW: nil), .unknown)
    }

    func testStaleness() {
        let now = Date()
        let fresh = BatterySnapshot(timestamp: now.addingTimeInterval(-60))
        let old = BatterySnapshot(timestamp: now.addingTimeInterval(-42 * 60))
        XCTAssertFalse(fresh.isStale(at: now))
        XCTAssertTrue(old.isStale(at: now))
    }
}
