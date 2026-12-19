import Foundation
import MarstekKit

// Pure presentation state built from domain data. Views only lay these values out, so all the
// arithmetic is unit-tested here instead of hiding in SwiftUI `body`s.

/// The history-derived part of the overview: changes once a minute (when a sample is recorded),
/// costs a few milliseconds, so the UI computes it off the main thread.
public struct HistoryDigest: Sendable, Equatable {
    /// Energy moved since midnight.
    public var today: EnergyTotals
    /// Downsampled history of the last 24 hours.
    public var last24h: [HistorySample]

    public static let empty = HistoryDigest(today: EnergyTotals(), last24h: [])

    public init(today: EnergyTotals, last24h: [HistorySample]) {
        self.today = today
        self.last24h = last24h
    }

    public init(samples: [HistorySample], now: Date = Date(), calendar: Calendar = .current,
                maxPoints: Int = DashboardSummary.maxPoints) {
        let dayStart = calendar.startOfDay(for: now)
        today = HistoryStatistics.energy(samples, from: dayStart, to: now.addingTimeInterval(60))
        last24h = HistoryStatistics.downsample(samples, from: now.addingTimeInterval(-86_400), to: now, maxPoints: maxPoints)
    }
}

/// Everything the overview needs beyond the raw snapshot.
public struct DashboardSummary: Sendable, Equatable {
    /// Energy moved since midnight.
    public var today: EnergyTotals
    /// Downsampled history of the last 24 hours (≤ `maxPoints`).
    public var last24h: [HistorySample]
    /// How long the battery lasts at the current consumption.
    public var runtime: RuntimeEstimate?
    /// Seconds until full while charging.
    public var timeToFull: TimeInterval?

    public static let maxPoints = 96

    /// Cheap: combines a precomputed digest with the live snapshot (runtime and time to full use a
    /// binary-searched 24-hour window only).
    public init(digest: HistoryDigest, snapshot: BatterySnapshot?, samples: [HistorySample], reservePercent: Double,
                now: Date = Date()) {
        today = digest.today
        last24h = digest.last24h
        if let snapshot {
            runtime = RuntimeEstimator.estimate(snapshot: snapshot, reservePercent: reservePercent, history: samples, now: now)
            if let estimate = snapshot.timeEstimate(reservePercent: reservePercent), estimate.kind == .untilFull {
                timeToFull = estimate.seconds
            }
        }
    }

    /// Computes everything at once (widget, tests).
    public init(snapshot: BatterySnapshot?, samples: [HistorySample], reservePercent: Double,
                now: Date = Date(), calendar: Calendar = .current, maxPoints: Int = DashboardSummary.maxPoints) {
        self.init(digest: HistoryDigest(samples: samples, now: now, calendar: calendar, maxPoints: maxPoints),
                  snapshot: snapshot, samples: samples, reservePercent: reservePercent, now: now)
    }

    /// A chart is worth showing once it spans at least an hour (a few minutes of history would
    /// draw a lone spike at the right edge).
    public var hasChart: Bool { DashboardSummary.isChartable(last24h) }

    public static func isChartable(_ samples: [HistorySample]) -> Bool {
        guard samples.count > 2, let first = samples.first, let last = samples.last else { return false }
        return last.date.timeIntervalSince(first.date) >= 3600
    }
}

/// One calendar day of statistics.
public struct DayStatisticsState: Sendable, Equatable {
    public var dayStart: Date
    public var dayEnd: Date
    public var points: [HistorySample]
    public var totals: EnergyTotals
    public var summary: PeriodSummary?
    public var canGoBack: Bool
    public var canGoForward: Bool

    /// - Parameter dayOffset: 0 = today, 1 = yesterday, …
    public init(samples: [HistorySample], dayOffset: Int, now: Date = Date(), calendar: Calendar = .current,
                maxPoints: Int = 96) {
        let today = calendar.startOfDay(for: now)
        dayStart = calendar.date(byAdding: .day, value: -max(dayOffset, 0), to: today) ?? today
        dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? now
        points = HistoryStatistics.downsample(samples, from: dayStart, to: dayEnd, maxPoints: maxPoints)
        totals = HistoryStatistics.energy(samples, from: dayStart, to: dayEnd)
        summary = HistoryStatistics.summary(samples, from: dayStart, to: dayEnd)
        let oldest = samples.first.map { calendar.startOfDay(for: $0.date) } ?? today
        canGoBack = dayStart > oldest
        canGoForward = dayOffset > 0
    }

    public func nearest(to date: Date) -> HistorySample? {
        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

/// The last N days of statistics.
public struct RangeStatisticsState: Sendable, Equatable {
    public var days: [DayEnergy]
    public var totals: EnergyTotals
    /// Days that recorded any energy (for averages).
    public var activeDays: Int
    /// Equivalent full cycles in the period.
    public var cycles: Double?

    public init(samples: [HistorySample], dayCount: Int, ratedWh: Double?, now: Date = Date(),
                calendar: Calendar = .current) {
        days = HistoryStatistics.energyByDay(samples, days: dayCount, now: now, calendar: calendar)
        var totals = EnergyTotals()
        days.forEach { totals.add($0.totals) }
        self.totals = totals
        activeDays = max(1, days.filter { !$0.totals.isEmpty }.count)
        if let ratedWh, ratedWh > 0 {
            cycles = totals.dischargedWh / ratedWh
        }
    }

    public var chargedPerDay: Double { totals.chargedWh / Double(activeDays) }
    public var dischargedPerDay: Double { totals.dischargedWh / Double(activeDays) }

    public func day(matching date: Date, calendar: Calendar = .current) -> DayEnergy? {
        days.first { calendar.isDate($0.day, inSameDayAs: date) }
    }
}
