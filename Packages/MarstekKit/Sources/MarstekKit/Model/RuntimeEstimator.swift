import Foundation

/// "At the current consumption the battery lasts …".
public struct RuntimeEstimate: Sendable, Equatable {
    /// Where the load figure comes from, best first.
    public enum Basis: Sendable, Equatable {
        /// The battery is discharging right now; its output is the load.
        case currentDischarge
        /// Not discharging: the home's net load measured by the CT meter, as if the battery covered it.
        case homeLoad
        /// No live load: the average discharge power over the last 24 hours.
        case recentAverage
    }

    /// Seconds until the discharge reserve is reached (0 when already at the reserve).
    public var seconds: TimeInterval
    /// Load used for the estimate, W (already limited to what the battery can deliver).
    public var loadW: Double
    public var basis: Basis
    /// Energy available above the reserve, Wh.
    public var usableWh: Double

    public var isAtReserve: Bool { usableWh <= 0 }
}

/// Estimates how long the battery can supply the current consumption.
public enum RuntimeEstimator {
    /// Loads below this are noise (standby, CT jitter).
    public static let minimumLoadW: Double = 30
    /// Venus E maximum AC output; a bigger home load is partly covered by the grid anyway.
    public static let maximumOutputW: Double = 2500
    /// Longer estimates aren't meaningful.
    public static let maximumSeconds: TimeInterval = 7 * 24 * 3600

    public static func estimate(
        snapshot: BatterySnapshot,
        reservePercent: Double,
        history: [HistorySample] = [],
        now: Date = Date()
    ) -> RuntimeEstimate? {
        guard let soc = snapshot.soc, let rated = snapshot.ratedCapacityWh, rated > 0 else { return nil }
        let usable = max(0, rated * (soc - reservePercent) / 100)

        guard let (load, basis) = currentLoad(snapshot: snapshot, history: history, now: now) else { return nil }
        let effective = min(load, maximumOutputW)
        let seconds = usable / effective * 3600
        guard seconds.isFinite else { return nil }
        return RuntimeEstimate(seconds: min(seconds, maximumSeconds), loadW: effective, basis: basis, usableWh: usable)
    }

    static func currentLoad(snapshot: BatterySnapshot, history: [HistorySample], now: Date) -> (Double, RuntimeEstimate.Basis)? {
        if let power = snapshot.batteryPowerW, power <= -minimumLoadW {
            return (-power, .currentDischarge)
        }
        // Home net load = what the meter imports + what the battery delivers − what it absorbs.
        if let meter = snapshot.meterPowerW, let port = snapshot.gridPowerW {
            let load = meter - port
            if load >= minimumLoadW { return (load, .homeLoad) }
        }
        let discharges = HistoryStatistics.window(history, from: now.addingTimeInterval(-24 * 3600), to: now)
            .compactMap(\.batteryPowerW)
            .filter { $0 <= -minimumLoadW }
        guard !discharges.isEmpty else { return nil }
        return (-discharges.reduce(0, +) / Double(discharges.count), .recentAverage)
    }
}
