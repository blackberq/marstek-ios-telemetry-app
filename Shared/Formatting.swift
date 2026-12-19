import Foundation
import MarstekKit

/// Locale-aware formatting for app and widgets. Units (W, kWh, °C, V…) come from Foundation's
/// `Measurement` formatting, so they are translated automatically ("820 Вт", "3,3 кВт·год").
enum Format {
    private static func measurement<U: Dimension>(_ value: Double, _ unit: U, digits: ClosedRange<Int>) -> String {
        Measurement(value: value, unit: unit).formatted(
            .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(digits)))
        )
    }

    /// "820 W", "1.25 kW". Sign is dropped unless `signed`; direction is shown separately.
    static func power(_ watts: Double?, signed: Bool = false) -> String {
        guard let watts else { return "—" }
        let magnitude = abs(watts)
        let sign = signed && watts <= -0.5 ? "−" : (signed && watts >= 0.5 ? "+" : "")
        if magnitude >= 1000 {
            return sign + measurement(magnitude / 1000, UnitPower.kilowatts, digits: magnitude >= 10_000 ? 1...1 : 2...2)
        }
        return sign + measurement(magnitude, UnitPower.watts, digits: 0...0)
    }

    /// Compact power for tight widget slots.
    static func powerCompact(_ watts: Double?) -> String {
        guard let watts else { return "—" }
        let magnitude = abs(watts)
        if magnitude >= 1000 {
            return measurement(magnitude / 1000, UnitPower.kilowatts, digits: 1...1)
        }
        return measurement(magnitude, UnitPower.watts, digits: 0...0)
    }

    static func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return (value / 100).formatted(.percent.precision(.fractionLength(0)))
    }

    /// Fraction 0…1 as percent ("87 %").
    static func ratio(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value.formatted(.percent.precision(.fractionLength(0)))
    }

    /// Just the number of the SOC, for layouts that style the % separately.
    static func percentNumber(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.precision(.fractionLength(0)))
    }

    /// Always in kWh (Foundation has no localized Wh): "0.61 kWh", "3.3 kWh", "1,284 kWh".
    static func energy(_ wattHours: Double?) -> String {
        guard let wattHours else { return "—" }
        let kWh = wattHours / 1000
        let digits: ClosedRange<Int> = kWh >= 100 ? 0...0 : (kWh >= 10 ? 1...1 : (kWh >= 1 ? 1...1 : 2...2))
        return measurement(kWh, UnitEnergy.kilowattHours, digits: digits)
    }

    static func temperature(_ celsius: Double?) -> String {
        guard let celsius else { return "—" }
        return measurement(celsius, UnitTemperature.celsius, digits: 0...1)
    }

    static func voltage(_ volts: Double?) -> String {
        guard let volts else { return "—" }
        return measurement(volts, UnitElectricPotentialDifference.volts, digits: 1...1)
    }

    static func current(_ amps: Double?) -> String {
        guard let amps else { return "—" }
        return measurement(amps, UnitElectricCurrent.amperes, digits: 1...1)
    }

    static func number(_ value: Double?, digits: Int = 1) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.precision(.fractionLength(0...digits)))
    }

    /// "2 h 15 min" (localized).
    static func duration(_ seconds: TimeInterval) -> String {
        let rounded = max(60, (seconds / 60).rounded() * 60)
        return Duration.seconds(rounded).formatted(
            .units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2)
        )
    }

    /// "just now", "3 min ago", localized.
    static func age(of date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) < 45 { return String(localized: "just now") }
        return date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

extension BatterySnapshot {
    /// "Charging · 820 W", "Idle".
    var stateLine: String {
        switch chargingState {
        case .idle, .unknown: return chargingState.label
        default: return "\(chargingState.label) · \(Format.power(batteryPowerW))"
        }
    }

    /// Direction of the AC grid-port flow from the home's point of view.
    var gridDirectionLabel: String {
        guard let grid = gridPowerW, abs(grid) >= ChargingState.idleThreshold else { return String(localized: "No flow") }
        return grid > 0 ? String(localized: "From grid") : String(localized: "To home")
    }

    /// Direction at the CT meter.
    var meterDirectionLabel: String {
        guard let meter = meterPowerW, abs(meter) >= ChargingState.idleThreshold else { return String(localized: "Balanced") }
        return meter > 0 ? String(localized: "Importing") : String(localized: "Exporting")
    }

    /// "Full in 2 h 15 min" / "Reserve in 5 h" or nil.
    func timeEstimateLine(reservePercent: Double) -> String? {
        guard let estimate = timeEstimate(reservePercent: reservePercent) else { return nil }
        let duration = Format.duration(estimate.seconds)
        switch estimate.kind {
        case .untilFull: return String(localized: "Full in \(duration)")
        case .untilReserve: return String(localized: "Reserve in \(duration)")
        }
    }
}

extension RuntimeEstimate {
    /// "≈ 4 h 20 min", or "Reserve reached". An estimate, so always marked as approximate.
    var durationText: String {
        isAtReserve ? String(localized: "Reserve reached") : "≈ " + Format.duration(seconds)
    }

    /// Where the load figure comes from.
    var basisText: String {
        switch basis {
        case .currentDischarge: return String(localized: "current discharge")
        case .homeLoad: return String(localized: "current home load")
        case .recentAverage: return String(localized: "24 h average")
        }
    }

    /// "430 W · current discharge".
    var detailText: String {
        "\(Format.power(loadW)) · \(basisText)"
    }

    /// One line for cards: "Lasts ≈ 4 h 20 min at 430 W".
    var headline: String {
        isAtReserve
            ? String(localized: "Reserve reached")
            : String(localized: "Lasts \(durationText) at \(Format.power(loadW))")
    }
}
