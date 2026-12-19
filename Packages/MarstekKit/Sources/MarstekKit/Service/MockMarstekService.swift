import Foundation

/// Fixture-backed service for tests and SwiftUI previews.
public final class MockMarstekService: MarstekService {
    public enum Scenario: String, CaseIterable, Sendable {
        /// Realistic day profile (night discharge, solar charging, evening discharge).
        case live
        case charging
        case discharging
        case idle
        case lowBattery
        /// Every request fails with a timeout.
        case unreachable
    }

    public static let device = DeviceInfo(model: "VenusE", firmware: 154, bleMac: "a1b2c3d4e5f6",
                                          wifiMac: "f6e5d4c3b2a1", wifiName: "Home", ip: "192.168.1.50",
                                          source: "VenusE-a1b2c3d4e5f6")

    private let scenario: Scenario
    private let latency: Duration
    private let cache: (SnapshotCaching & DeviceCaching)?
    private let log: ExchangeLogging?

    public init(scenario: Scenario = .live, latency: Duration = .milliseconds(450),
                cache: (SnapshotCaching & DeviceCaching)?, log: ExchangeLogging?) {
        self.scenario = scenario
        self.latency = latency
        self.cache = cache
        self.log = log
    }

    public convenience init(scenario: Scenario = .live, latency: Duration = .milliseconds(450), store: SharedStore? = nil) {
        self.init(scenario: scenario, latency: latency, cache: store, log: store)
    }

    public func fetchDeviceInfo() async throws -> DeviceInfo {
        try await simulateLatency()
        if scenario == .unreachable { throw MarstekError.timeout }
        cache?.saveDevice(CachedDevice(info: Self.device, host: "mock"))
        note(MarstekMethod.getDevice)
        return Self.device
    }

    public func fetchSnapshot(options: FetchOptions) async throws -> BatterySnapshot {
        try await simulateLatency()
        if scenario == .unreachable {
            note(MarstekMethod.energySystemStatus, error: MarstekError.timeout.userMessage)
            throw MarstekError.timeout
        }
        let snapshot = BatterySnapshot.sample(scenario, at: Date())
        note(MarstekMethod.energySystemStatus)
        cache?.saveSnapshot(snapshot)
        return snapshot
    }

    private func simulateLatency() async throws {
        do {
            try await Task.sleep(for: latency)
        } catch {
            throw MarstekError.cancelled
        }
    }

    private func note(_ method: String, error: String? = nil) {
        self.log?.appendLog(ExchangeRecord(kind: error == nil ? .note : .timeout, method: method, host: "mock",
                                        response: error == nil ? "Mock data (no network request)" : nil,
                                        error: error))
    }
}

/// A deterministic household day: battery discharges at night and in the morning, charges from
/// solar surplus around noon and discharges in the evening. SOC returns to 40 % at midnight, so any
/// moment can be computed in closed form, and lifetime counters stay consistent with the curve.
public enum MockProfile {
    static let rated = 5120.0
    static let midnightSOC = 40.0
    static let nightDischargeWh = 1100.0 // 0–2 h at 300 W + 7–9 h at 250 W
    static let acInLoss = 0.92            // AC energy in → stored
    static let acOutGain = 0.95           // stored → AC energy out
    static let meterImportPerDay = 3200.0
    static let meterExportPerDay = 1500.0

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    private static let epoch = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01

    static func dayIndex(_ date: Date) -> Int {
        let start = calendar.startOfDay(for: epoch)
        return calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day ?? 0
    }

    /// Evening discharge power for a day (varies day to day).
    static func eveningPower(_ day: Int) -> Double { 350 + 100 * sin(Double(day) * 0.9) }

    /// Energy charged (stored) during a day; equals the day's discharge so SOC is periodic.
    static func dailyCharge(_ day: Int) -> Double { nightDischargeWh + 6 * eveningPower(day) }

    static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double { min(max(value, low), high) }

    /// Stored energy charged so far today (Wh) at fractional hour `h`.
    static func chargedToday(_ day: Int, hour h: Double) -> Double {
        let tau = clamp(h - 10, 0, 5)
        let wave = 0.3 * 5 / (2 * .pi) * (1 - cos(2 * .pi * tau / 5))
        return dailyCharge(day) / 5 * (tau + wave)
    }

    static func dischargedToday(_ day: Int, hour h: Double) -> Double {
        300 * clamp(h, 0, 2) + 250 * clamp(h - 7, 0, 2) + eveningPower(day) * clamp(h - 18, 0, 6)
    }

    static func batteryPower(_ day: Int, hour h: Double) -> Double {
        switch h {
        case 0..<2: return -300
        case 7..<9: return -250
        case 10..<15: return dailyCharge(day) / 5 * (1 + 0.3 * sin(2 * .pi * (h - 10) / 5))
        case 18..<24: return -eveningPower(day)
        default: return 0
        }
    }

    /// Home load and solar, for the simulated CT meter.
    static func meterPower(_ day: Int, hour h: Double) -> Double {
        let load: Double
        switch h {
        case 0..<6: load = 220
        case 6..<9: load = 450
        case 9..<17: load = 300
        case 17..<23: load = 520
        default: load = 300
        }
        let cloud = 0.75 + 0.25 * sin(Double(day) * 1.7)
        let solar = (9..<17).contains(h) ? 2600 * cloud * sin(.pi * (h - 9) / 8) : 0
        return load + batteryPower(day, hour: h) - solar
    }

    /// Cumulative import/export at fractional hour, normalised to fixed daily totals.
    static func meterToday(_ day: Int, hour h: Double) -> (imported: Double, exported: Double) {
        let step = 1.0 / 12 // 5 minutes
        var imported = 0.0, exported = 0.0, importedAtH = 0.0, exportedAtH = 0.0
        var t = 0.0
        while t < 24 {
            let p = meterPower(day, hour: t + step / 2)
            if p > 0 { imported += p * step } else { exported += -p * step }
            if t + step <= h {
                importedAtH = imported
                exportedAtH = exported
            }
            t += step
        }
        return (meterImportPerDay * importedAtH / max(imported, 1), meterExportPerDay * exportedAtH / max(exported, 1))
    }

    public static func snapshot(at date: Date) -> BatterySnapshot {
        let day = dayIndex(date)
        let start = calendar.startOfDay(for: date)
        let hour = date.timeIntervalSince(start) / 3600
        let power = (batteryPower(day, hour: hour) / 5).rounded() * 5
        let soc = midnightSOC + (chargedToday(day, hour: hour) - dischargedToday(day, hour: hour)) / rated * 100

        var chargedBefore = 0.0
        if day > 0 { for k in 0..<day { chargedBefore += dailyCharge(k) } }
        let charged = 125_000 + (chargedBefore + chargedToday(day, hour: hour)) / acInLoss
        let discharged = 104_000 + (chargedBefore + dischargedToday(day, hour: hour)) * acOutGain
        let meter = meterToday(day, hour: hour)
        let meterBase = Double(max(day, 0))
        let voltage = 48 + 6 * soc / 100 + power * 0.0015
        let grid = abs(power) < ChargingState.idleThreshold ? 0 : (power > 0 ? power / acInLoss : power * acOutGain)
        let meterPower = meterPower(day, hour: hour).rounded()
        let temperature = 21 + abs(power) * 0.004 + 2 * sin(2 * .pi * (hour - 9) / 24)

        return BatterySnapshot(
            timestamp: date,
            soc: soc.rounded(),
            batteryPowerW: power,
            gridPowerW: grid.rounded(),
            offGridPowerW: 0,
            temperatureC: (temperature * 10).rounded() / 10,
            remainingCapacityWh: (soc / 100 * rated).rounded(),
            ratedCapacityWh: rated,
            mode: "Auto",
            chargeAllowed: true,
            dischargeAllowed: true,
            deviceModel: MockMarstekService.device.model,
            firmware: MockMarstekService.device.firmware,
            batteryVoltageV: (voltage * 100).rounded() / 100,
            batteryCurrentA: (power / voltage * 100).rounded() / 100,
            meterConnected: true,
            meterPowerW: meterPower,
            phasePowersW: [meterPower * 0.5, meterPower * 0.3, meterPower * 0.2].map { $0.rounded() },
            meterImportWh: 2_400_000 + meterBase * meterImportPerDay + meter.imported,
            meterExportWh: 900_000 + meterBase * meterExportPerDay + meter.exported,
            totalChargedWh: charged.rounded(),
            totalDischargedWh: discharged.rounded(),
            totalOffGridWh: 0,
            wifiSSID: "Home",
            wifiRSSI: -55 + Int(4 * sin(hour))
        )
    }

    /// Samples every 10 minutes over the last `days` days.
    public static func history(days: Int, until end: Date) -> [HistorySample] {
        let start = end.addingTimeInterval(-Double(days) * 86_400)
        return stride(from: start.timeIntervalSince1970, through: end.timeIntervalSince1970, by: 600).map {
            HistorySample(snapshot: snapshot(at: Date(timeIntervalSince1970: $0)))
        }
    }
}

extension BatterySnapshot {
    /// Deterministic sample data for previews and tests.
    public static func sample(_ scenario: MockMarstekService.Scenario = .charging, at date: Date = Date()) -> BatterySnapshot {
        if scenario == .live { return MockProfile.snapshot(at: date) }
        let rated = 5120.0
        let soc: Double
        let power: Double
        let temperature: Double
        switch scenario {
        case .charging, .unreachable, .live:
            soc = 64; power = 820; temperature = 26.5
        case .discharging:
            soc = 48; power = -430; temperature = 24.0
        case .idle:
            soc = 100; power = 0; temperature = 22.5
        case .lowBattery:
            soc = 12; power = -180; temperature = 19.5
        }
        let grid = abs(power) < ChargingState.idleThreshold ? 0 : (power > 0 ? power * 1.04 : power * 0.96)
        let voltage = 48 + 6 * soc / 100
        let meter = power > 0 ? -350.0 : 120.0
        return BatterySnapshot(
            timestamp: date,
            soc: soc,
            batteryPowerW: power,
            gridPowerW: grid.rounded(),
            offGridPowerW: 0,
            temperatureC: temperature,
            remainingCapacityWh: soc / 100 * rated,
            ratedCapacityWh: rated,
            mode: "Auto",
            chargeAllowed: true,
            dischargeAllowed: true,
            deviceModel: MockMarstekService.device.model,
            firmware: MockMarstekService.device.firmware,
            batteryVoltageV: (voltage * 100).rounded() / 100,
            batteryCurrentA: (power / voltage * 100).rounded() / 100,
            meterConnected: true,
            meterPowerW: meter,
            phasePowersW: [meter * 0.5, meter * 0.3, meter * 0.2],
            meterImportWh: 2_431_500,
            meterExportWh: 918_200,
            totalChargedWh: 1_284_000,
            totalDischargedWh: 1_102_000,
            totalOffGridWh: 0,
            wifiSSID: "Home",
            wifiRSSI: -57
        )
    }
}
