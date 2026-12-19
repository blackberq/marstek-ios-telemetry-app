import Foundation

/// Energy moved in a period, in Wh.
public struct EnergyTotals: Sendable, Equatable {
    /// Into the battery (AC in).
    public var chargedWh: Double = 0
    /// Out of the battery (AC out).
    public var dischargedWh: Double = 0
    /// Imported / exported at the CT meter, when available.
    public var meterImportWh: Double?
    public var meterExportWh: Double?
    /// True when part of the battery figures had to be integrated from power samples.
    public var isEstimated = false

    public init(chargedWh: Double = 0, dischargedWh: Double = 0, meterImportWh: Double? = nil,
                meterExportWh: Double? = nil, isEstimated: Bool = false) {
        self.chargedWh = chargedWh
        self.dischargedWh = dischargedWh
        self.meterImportWh = meterImportWh
        self.meterExportWh = meterExportWh
        self.isEstimated = isEstimated
    }

    /// Share of the home's grid-side demand covered by the battery:
    /// discharged ÷ (discharged + imported from grid). Needs the CT meter.
    public var batteryShare: Double? {
        guard let imported = meterImportWh else { return nil }
        let demand = dischargedWh + imported
        guard demand > 50 else { return nil }
        return dischargedWh / demand
    }

    public var isEmpty: Bool {
        chargedWh < 1 && dischargedWh < 1 && (meterImportWh ?? 0) < 1 && (meterExportWh ?? 0) < 1
    }

    /// The same totals multiplied by `factor` (used to split an interval across days).
    func scaled(by factor: Double) -> EnergyTotals {
        EnergyTotals(chargedWh: chargedWh * factor, dischargedWh: dischargedWh * factor,
                     meterImportWh: meterImportWh.map { $0 * factor }, meterExportWh: meterExportWh.map { $0 * factor },
                     isEstimated: isEstimated)
    }

    public mutating func add(_ other: EnergyTotals) {
        chargedWh += other.chargedWh
        dischargedWh += other.dischargedWh
        if let value = other.meterImportWh { meterImportWh = (meterImportWh ?? 0) + value }
        if let value = other.meterExportWh { meterExportWh = (meterExportWh ?? 0) + value }
        isEstimated = isEstimated || other.isEstimated
    }
}

public struct DayEnergy: Sendable, Equatable, Identifiable {
    public var day: Date
    public var totals: EnergyTotals
    public var id: Date { day }
}

/// Extremes and peaks over a period.
public struct PeriodSummary: Sendable, Equatable {
    public var socMin: Double?
    public var socMax: Double?
    public var peakChargeW: Double?
    public var peakDischargeW: Double?
    public var temperatureMin: Double?
    public var temperatureMax: Double?
    public var sampleCount: Int
}

/// Pure statistics over recorded history.
public enum HistoryStatistics {
    /// Largest gap across which power is integrated when counters are missing.
    public static let maxIntegrationGap: TimeInterval = 10 * 60

    /// Energy for one pair of consecutive samples. Counters (exact, survive gaps) are preferred;
    /// without them power is integrated over short gaps only.
    static func energy(from a: HistorySample, to b: HistorySample) -> EnergyTotals {
        let gap = b.date.timeIntervalSince(a.date)
        guard gap > 0 else { return EnergyTotals() }
        var totals = EnergyTotals()

        func counterDelta(_ x: Double?, _ y: Double?, maxWatts: Double) -> Double? {
            guard let x, let y else { return nil }
            let delta = y - x
            // Negative = counter reset; huge = unit change or glitch. Ignore both.
            guard delta >= 0, delta <= maxWatts * gap / 3600 * 1.5 + 200 else { return nil }
            return delta
        }

        let charged = counterDelta(a.chargedWh, b.chargedWh, maxWatts: 3500)
        let discharged = counterDelta(a.dischargedWh, b.dischargedWh, maxWatts: 3500)
        if let charged, let discharged {
            totals.chargedWh = charged
            totals.dischargedWh = discharged
        } else if gap <= maxIntegrationGap, let p0 = a.batteryPowerW, let p1 = b.batteryPowerW {
            // Trapezoid, split into the charging and discharging parts.
            let positive = (max(p0, 0) + max(p1, 0)) / 2 * gap / 3600
            let negative = (max(-p0, 0) + max(-p1, 0)) / 2 * gap / 3600
            totals.chargedWh = positive
            totals.dischargedWh = negative
            totals.isEstimated = true
        }

        totals.meterImportWh = counterDelta(a.meterImportWh, b.meterImportWh, maxWatts: 25_000)
        totals.meterExportWh = counterDelta(a.meterExportWh, b.meterExportWh, maxWatts: 25_000)
        return totals
    }

    /// Gaps longer than this are spread evenly over their duration and flagged as estimated.
    public static let longGap: TimeInterval = 60 * 60

    /// Share of the interval `[start, end]` that lies inside `[from, to)`.
    static func overlap(_ start: Date, _ end: Date, from: Date, to: Date) -> Double {
        let length = end.timeIntervalSince(start)
        guard length > 0 else { return 0 }
        let inside = min(end, to).timeIntervalSince(max(start, from))
        return max(0, min(1, inside / length))
    }

    /// The energy of one sample pair, attributed to `[from, to)` in proportion to the overlap.
    /// A counter delta across a gap (e.g. the phone was away for days) is spread over the gap
    /// instead of landing entirely on the day the app came back.
    static func energy(from a: HistorySample, to b: HistorySample, within from: Date, _ to: Date) -> EnergyTotals? {
        let share = overlap(a.date, b.date, from: from, to: to)
        guard share > 0 else { return nil }
        var totals = energy(from: a, to: b).scaled(by: share)
        if share < 0.999, b.date.timeIntervalSince(a.date) > longGap { totals.isEstimated = true }
        return totals
    }

    /// Index of the first sample at or after `date` (samples are sorted by date).
    static func lowerBound(_ samples: [HistorySample], _ date: Date) -> Int {
        var low = 0, high = samples.count
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].date < date { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Samples in `[from, to]`, found by binary search (O(log n) instead of scanning everything).
    public static func window(_ samples: [HistorySample], from: Date, to: Date) -> ArraySlice<HistorySample> {
        let start = lowerBound(samples, from)
        var end = lowerBound(samples, to)
        if end < samples.count, samples[end].date == to { end += 1 }
        return samples[start..<max(start, end)]
    }

    /// The window plus one neighbour on each side, so intervals crossing the edges are included.
    static func pairWindow(_ samples: [HistorySample], from: Date, to: Date) -> ArraySlice<HistorySample> {
        let start = max(0, lowerBound(samples, from) - 1)
        let end = min(samples.count, lowerBound(samples, to) + 1)
        return samples[start..<max(start, end)]
    }

    /// Total energy moved inside `[from, to)`.
    public static func energy(_ samples: [HistorySample], from: Date, to: Date) -> EnergyTotals {
        var totals = EnergyTotals()
        let slice = pairWindow(samples, from: from, to: to)
        for (a, b) in zip(slice, slice.dropFirst()) where b.date > from && a.date < to {
            if let part = energy(from: a, to: b, within: from, to) { totals.add(part) }
        }
        return totals
    }

    /// One entry per calendar day for the last `days` days (oldest first, including empty days).
    public static func energyByDay(_ samples: [HistorySample], days: Int, now: Date = Date(),
                                   calendar: Calendar = .current) -> [DayEnergy] {
        let today = calendar.startOfDay(for: now)
        let firstDay = calendar.date(byAdding: .day, value: -(max(days, 1) - 1), to: today) ?? today
        var buckets: [Date: EnergyTotals] = [:]
        let slice = pairWindow(samples, from: firstDay, to: now.addingTimeInterval(86_400))
        for (a, b) in zip(slice, slice.dropFirst()) where b.date > firstDay {
            var dayStart = max(calendar.startOfDay(for: a.date), firstDay)
            while dayStart < b.date {
                guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { break }
                if let part = energy(from: a, to: b, within: dayStart, dayEnd) {
                    buckets[dayStart, default: EnergyTotals()].add(part)
                }
                dayStart = dayEnd
            }
        }
        return (0..<max(days, 1)).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return DayEnergy(day: day, totals: buckets[day] ?? EnergyTotals())
        }
    }

    public static func summary(_ samples: [HistorySample], from: Date, to: Date) -> PeriodSummary? {
        let window = self.window(samples, from: from, to: to).filter { $0.date < to }
        guard !window.isEmpty else { return nil }
        let socs = window.compactMap(\.soc)
        let powers = window.compactMap(\.batteryPowerW)
        let temperatures = window.compactMap(\.temperatureC)
        return PeriodSummary(
            socMin: socs.min(),
            socMax: socs.max(),
            peakChargeW: powers.filter { $0 > 0 }.max(),
            peakDischargeW: powers.filter { $0 < 0 }.min().map { -$0 },
            temperatureMin: temperatures.min(),
            temperatureMax: temperatures.max(),
            sampleCount: window.count
        )
    }

    /// At most `maxPoints` samples evenly bucketed over `[from, to]` (averages per bucket) for charts.
    public static func downsample(_ samples: [HistorySample], from: Date, to: Date, maxPoints: Int) -> [HistorySample] {
        let window = Array(self.window(samples, from: from, to: to))
        guard window.count > maxPoints, maxPoints > 0 else { return window }
        let span = to.timeIntervalSince(from) / Double(maxPoints)
        var groups: [Int: [HistorySample]] = [:]
        for sample in window {
            let index = min(Int(sample.date.timeIntervalSince(from) / span), maxPoints - 1)
            groups[index, default: []].append(sample)
        }
        return groups.keys.sorted().compactMap { key in
            guard let group = groups[key], let first = group.first else { return nil }
            func average(_ path: KeyPath<HistorySample, Double?>) -> Double? {
                let values = group.compactMap { $0[keyPath: path] }
                return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
            }
            return HistorySample(
                date: first.date.addingTimeInterval((group.last?.date.timeIntervalSince(first.date) ?? 0) / 2),
                soc: average(\.soc), batteryPowerW: average(\.batteryPowerW), gridPowerW: average(\.gridPowerW),
                meterPowerW: average(\.meterPowerW), temperatureC: average(\.temperatureC)
            )
        }
    }

    /// Breaks a series where data is missing so charts don't draw lines across gaps.
    public static func segments(_ samples: [HistorySample], maxGap: TimeInterval = 30 * 60) -> [[HistorySample]] {
        var result: [[HistorySample]] = []
        var current: [HistorySample] = []
        for sample in samples {
            if let last = current.last, sample.date.timeIntervalSince(last.date) > maxGap {
                result.append(current)
                current = []
            }
            current.append(sample)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}
