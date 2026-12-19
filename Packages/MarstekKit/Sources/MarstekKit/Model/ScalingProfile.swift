import Foundation

/// Venus E hardware revision, derived from the `device` model string.
public enum HardwareGeneration: String, Codable, Sendable {
    case v2
    case v3

    /// `"VenusE"` → v2, `"VenusE 3.0"` → v3. Unknown/missing → v2 (as ha-marstek-local-api does).
    public init(model: String?) {
        guard let model,
              let range = model.range(of: #"(\d+)\.\d+"#, options: .regularExpression),
              let major = Int(model[range].split(separator: ".").first ?? "") else {
            self = .v2
            return
        }
        self = major >= 3 ? .v3 : .v2
    }
}

/// Fields whose raw unit depends on hardware generation and firmware.
public enum ScaledField: Sendable, CaseIterable {
    case batteryPower
    case batteryCapacity
    case batteryTemperature
    case batteryVoltage
    case batteryCurrent
    /// `total_grid_input_energy`, `total_grid_output_energy`, `total_load_energy`.
    case energyCounter
}

/// User override for the unit of the ES energy counters, whose scaling differs between
/// firmwares and is reported inconsistently by the reference integrations.
public enum EnergyCounterScale: String, Codable, Sendable, CaseIterable {
    /// Use the hardware/firmware table.
    case automatic
    /// Raw value is Wh.
    case wattHours
    /// Raw value is 10 Wh.
    case tenWattHours
    /// Raw value is 100 Wh (ha-marstek-local-api assumes this for v2 firmware ≥ 154).
    case hundredWattHours

    /// Multiplier from raw to Wh, or nil for automatic.
    public var multiplier: Double? {
        switch self {
        case .automatic: return nil
        case .wattHours: return 1
        case .tenWattHours: return 10
        case .hundredWattHours: return 100
        }
    }
}

/// User override for the unit of `bat_temp`, which differs between firmwares of the same
/// hardware (Venus E 3.0 firmware 148 sends °C where the table expects tenths).
public enum TemperatureScale: String, Codable, Sendable, CaseIterable {
    /// The table, preferring a typical pack temperature (5–50 °C) when units are ambiguous.
    case automatic
    /// Raw value is °C.
    case celsius
    /// Raw value is tenths of °C.
    case tenths
}

/// Converts raw values to physical units (W, Wh, °C, V, A).
///
/// The divisor table is taken from ha-marstek-local-api (`compatibility.py`), which was built
/// empirically from user reports: `value = raw / divisor`, choosing the entry with the highest
/// firmware version not above the device's firmware. When the firmware is unknown the latest
/// entry is assumed. Because the table is empirical, every conversion is followed by a
/// plausibility check that falls back to other common scalings when the result is absurd.
public struct ScalingProfile: Sendable, Equatable {
    public var hardware: HardwareGeneration
    public var firmware: Int?

    public init(hardware: HardwareGeneration, firmware: Int?) {
        self.hardware = hardware
        self.firmware = firmware
    }

    public init(device: DeviceInfo?) {
        self.init(hardware: device?.hardware ?? .v2, firmware: device?.firmware)
    }

    private static let table: [ScaledField: [HardwareGeneration: [(firmware: Int, divisor: Double)]]] = [
        .batteryTemperature: [
            .v2: [(0, 1.0), (154, 0.1)],
            .v3: [(0, 1.0), (139, 10.0)],
        ],
        .batteryCapacity: [
            .v2: [(0, 100.0), (154, 1.0)],
            .v3: [(0, 1.0), (139, 0.1)],
        ],
        .batteryPower: [
            .v2: [(0, 10.0), (154, 1.0)],
            .v3: [(0, 1.0)],
        ],
        .batteryVoltage: [
            .v2: [(0, 100.0)],
            .v3: [(0, 100.0)],
        ],
        .batteryCurrent: [
            .v2: [(0, 100.0)],
            .v3: [(0, 100.0)],
        ],
        .energyCounter: [
            .v2: [(0, 0.1), (154, 0.01)],
            .v3: [(0, 1.0)],
        ],
    ]

    public func divisor(for field: ScaledField) -> Double {
        guard let entries = Self.table[field]?[hardware], !entries.isEmpty else { return 1.0 }
        let sorted = entries.sorted { $0.firmware < $1.firmware }
        guard let firmware else { return sorted.last?.divisor ?? 1.0 }
        return sorted.last(where: { $0.firmware <= firmware })?.divisor ?? 1.0
    }

    /// Raw → table-scaled value, without plausibility checks.
    public func scale(_ raw: Double?, _ field: ScaledField) -> Double? {
        guard let raw else { return nil }
        return raw / divisor(for: field)
    }

    // MARK: Plausibility-checked conversions

    /// Battery temperature in °C.
    public func temperature(_ raw: Double?, unit: TemperatureScale = .automatic) -> Double? {
        guard let raw else { return nil }
        let plausible: ClosedRange<Double> = -30...85
        switch unit {
        case .celsius: return plausible.contains(raw) ? raw : nil
        case .tenths: return plausible.contains(raw / 10) ? raw / 10 : nil
        case .automatic: break
        }
        // Automatic can't tell 45 = 45 °C from 45 = 4.5 °C; a cold pack in a firmware that sends
        // tenths needs the manual setting.
        // Units differ even within a hardware generation (Venus E 3.0 firmware 148 sends plain
        // °C where the table expects tenths), so a typical pack temperature wins over the table:
        // 24 is 24 °C, not 2.4 °C; 255 is still 25.5 °C.
        let typical: ClosedRange<Double> = 5...50
        let candidates = [scale(raw, .batteryTemperature) ?? raw, raw, raw / 10, raw * 10]
        return candidates.first(where: typical.contains) ?? candidates.first(where: plausible.contains)
    }

    /// Battery power in W (positive = charging, before user polarity).
    public func batteryPower(_ raw: Double?) -> Double? {
        guard let raw else { return nil }
        let plausible: ClosedRange<Double> = -6000...6000
        let candidates = [scale(raw, .batteryPower) ?? raw, raw, raw / 10]
        return candidates.first(where: plausible.contains)
    }

    /// Remaining energy in Wh. When SOC and rated capacity are known, the candidate closest to
    /// `soc × rated` wins; otherwise the first value within `0...rated` (or 0...50 kWh).
    public func remainingCapacity(_ raw: Double?, soc: Double?, rated: Double?) -> Double? {
        guard let raw, raw >= 0 else { return nil }
        let candidates = [scale(raw, .batteryCapacity) ?? raw, raw, raw * 10, raw / 10, raw / 100]
        let upperBound = (rated ?? 50_000) * 1.05
        let plausible = candidates.filter { $0 <= upperBound }
        if let soc, let rated, rated > 0 {
            let expected = soc / 100 * rated
            let tolerance = max(rated * 0.15, 150)
            if let best = plausible.min(by: { abs($0 - expected) < abs($1 - expected) }),
               abs(best - expected) <= tolerance {
                return best
            }
        }
        return plausible.first
    }

    /// Battery power derived from undocumented voltage/current fields, if both are present.
    /// Uses the same unit decision as the displayed voltage and current.
    public func derivedPower(voltage: Double?, current: Double?) -> Double? {
        let electrical = electrical(voltageRaw: voltage, currentRaw: current)
        guard let volts = electrical.volts, let amps = electrical.amps else { return nil }
        let watts = volts * amps
        return (-6000...6000).contains(watts) ? watts : nil
    }

    /// Converts the undocumented `bat_voltage` / `bat_current` pair. Firmwares differ: most
    /// report centivolts and centiamperes, others volts and amperes, decivolts or millivolts, and
    /// the two don't always share a unit.
    ///
    /// The voltage unit is the one that makes the pack voltage plausible (10–100 V). The current
    /// normally shares it. A measured battery power (`bat_power`) can override that when V × A
    /// only matches it in another unit. When the shared unit gives an implausible current, the
    /// unit whose V × A matches `estimatedPowerW` (e.g. from the AC ports, which may lag) wins,
    /// else the first plausible one.
    public func electrical(voltageRaw: Double?, currentRaw: Double?, measuredPowerW: Double? = nil,
                           estimatedPowerW: Double? = nil) -> (volts: Double?, amps: Double?) {
        let plausibleVolts: ClosedRange<Double> = 10...100
        let plausibleAmps: ClosedRange<Double> = -150...150

        var volts: Double?
        var unit: Double?
        if let raw = voltageRaw, raw != 0,
           let match = Self.unitCandidates(first: divisor(for: .batteryVoltage)).first(where: { plausibleVolts.contains(raw / $0) }) {
            volts = raw / match
            unit = match
        }

        guard let raw = currentRaw else { return (volts, nil) }
        var preferred = unit.map { [$0] } ?? []
        preferred.append(divisor(for: .batteryCurrent))
        let candidates = Self.unitCandidates(first: preferred)
            .map { raw / $0 }
            .filter { plausibleAmps.contains($0) }

        // The right unit puts V × A within a factor of ~1.5 of the power (conversion losses,
        // timing); a wrong one is 10× off.
        func matching(_ reference: Double?) -> Double? {
            guard let volts, let reference, abs(reference) >= 50,
                  let best = candidates.min(by: { abs(abs(volts * $0) - abs(reference)) < abs(abs(volts * $1) - abs(reference)) })
            else { return nil }
            return (0.66...1.5).contains(abs(volts * best) / abs(reference)) ? best : nil
        }
        if let measured = matching(measuredPowerW) { return (volts, measured) }
        if let unit, plausibleAmps.contains(raw / unit) { return (volts, raw / unit) }
        return (volts, matching(estimatedPowerW) ?? candidates.first)
    }

    /// Unit divisors to try, the given ones first.
    static func unitCandidates(first: [Double]) -> [Double] {
        var divisors: [Double] = []
        for candidate in first + [1, 10, 100, 1000] where !divisors.contains(candidate) { divisors.append(candidate) }
        return divisors
    }

    static func unitCandidates(first: Double) -> [Double] { unitCandidates(first: [first]) }

    /// ES energy counter in Wh (`total_grid_*_energy`, `total_load_energy`).
    public func energyCounter(_ raw: Double?, unit: EnergyCounterScale = .automatic) -> Double? {
        guard let raw, raw >= 0 else { return nil }
        if let multiplier = unit.multiplier { return raw * multiplier }
        return scale(raw, .energyCounter)
    }

    /// CT meter energy in Wh (raw unit is 0.1 Wh per spec §3.7).
    public static func meterEnergy(_ raw: Double?) -> Double? {
        guard let raw, raw >= 0 else { return nil }
        return raw / 10
    }
}
