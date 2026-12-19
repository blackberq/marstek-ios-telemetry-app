import Foundation

/// A daily period without grid power, in local wall-clock time (e.g. 12:00–17:00 from the
/// utility's outage schedule). An end before the start means the period crosses midnight.
public struct OutageWindow: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    /// Minutes after midnight, 0..<1440.
    public var startMinute: Int
    /// Minutes after midnight, 0..<1440.
    public var endMinute: Int

    public init(id: UUID = UUID(), startMinute: Int, endMinute: Int) {
        self.id = id
        self.startMinute = Self.normalized(startMinute)
        self.endMinute = Self.normalized(endMinute)
    }

    public init(id: UUID = UUID(), start: (hour: Int, minute: Int), end: (hour: Int, minute: Int)) {
        self.init(id: id, startMinute: start.hour * 60 + start.minute, endMinute: end.hour * 60 + end.minute)
    }

    private enum CodingKeys: String, CodingKey {
        case id, startMinute, endMinute
    }

    /// Normalises minutes from storage; a missing id gets a new one.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: (try? container.decode(UUID.self, forKey: .id)) ?? UUID(),
                  startMinute: try container.decode(Int.self, forKey: .startMinute),
                  endMinute: try container.decode(Int.self, forKey: .endMinute))
    }

    /// Length in minutes of wall-clock time (1…1440).
    public var durationMinutes: Int {
        let length = (endMinute - startMinute + 1440) % 1440
        return length == 0 ? 1440 : length
    }

    /// The occurrence of this window that starts on the day of `day`. Built from wall-clock
    /// times, so a 12:00–17:00 window stays 12:00–17:00 on days when the clocks change.
    public func interval(onDayOf day: Date, calendar: Calendar) -> DateInterval? {
        guard let start = Self.time(startMinute, onDayOf: day, calendar: calendar) else { return nil }
        let endDay = endMinute > startMinute ? day : calendar.date(byAdding: .day, value: 1, to: day) ?? day
        guard let end = Self.time(endMinute, onDayOf: endDay, calendar: calendar), end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// `minutes` after midnight as a wall-clock time on the day of `day` (a time skipped by a
    /// clock change becomes the next valid one).
    public static func time(_ minutes: Int, onDayOf day: Date, calendar: Calendar) -> Date? {
        let minutes = normalized(minutes)
        return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
    }

    static func normalized(_ minute: Int) -> Int { ((minute % 1440) + 1440) % 1440 }
}

/// The user's outage schedule (repeats daily).
public struct OutageSchedule: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    /// Manual daily periods, or the operator's published schedule for a group.
    public var source: OutageSource
    /// Manual periods (used when `source` is `.manual`).
    public var windows: [OutageWindow]
    /// Free text shown with a manual schedule, e.g. "Group 19.1".
    public var label: String

    public init(isEnabled: Bool = false, source: OutageSource = .manual, windows: [OutageWindow] = [],
                label: String = "") {
        self.isEnabled = isEnabled
        self.source = source
        self.windows = windows
        self.label = label
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, source, windows, label
    }

    /// Tolerant: a window that can't be read is dropped, the others are kept.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? false
        source = (try? container.decodeIfPresent(OutageSource.self, forKey: .source)) ?? .manual
        let lossy = (try? container.decodeIfPresent([LossyWindow].self, forKey: .windows)) ?? nil
        windows = lossy?.compactMap(\.window) ?? []
        label = (try? container.decodeIfPresent(String.self, forKey: .label)) ?? ""
    }

    private struct LossyWindow: Decodable {
        let window: OutageWindow?
        init(from decoder: Decoder) throws {
            window = try? OutageWindow(from: decoder)
        }
    }

    public var isActive: Bool {
        guard isEnabled else { return false }
        if case .manual = source { return !windows.isEmpty }
        return true
    }

    /// The published group this schedule follows, if any.
    public var publishedGroup: (provider: ScheduleProvider, group: String)? {
        if case .published(let provider, let group) = source { return (provider, group) }
        return nil
    }

    /// The outage in progress at `now`, else the next one starting within `horizon`. A published
    /// schedule needs its fetched data (`published`, for the same group).
    public func relevantOutage(at now: Date, calendar: Calendar = .current,
                               horizon: TimeInterval = 24 * 3600,
                               published: PublishedOutages? = nil) -> DateInterval? {
        guard isActive else { return nil }
        if let followed = publishedGroup {
            guard let published, published.provider == followed.provider, published.group == followed.group else { return nil }
            return published.relevantOutage(at: now, horizon: horizon)
        }
        // Yesterday's occurrences matter for windows that cross midnight.
        let days = (-1...1).compactMap { calendar.date(byAdding: .day, value: $0, to: now) }
        // Back-to-back or overlapping periods are one outage (20:00–00:00 + 00:00–04:00 ends at 04:00).
        let occurrences = PublishedOutages.merge(windows.flatMap { window in
            days.compactMap { window.interval(onDayOf: $0, calendar: calendar) }
        })
        if let ongoing = occurrences.filter({ $0.start <= now && now < $0.end }).min(by: { $0.end < $1.end }) {
            return ongoing
        }
        return occurrences
            .filter { $0.start > now && $0.start.timeIntervalSince(now) <= horizon }
            .min { $0.start < $1.start }
    }
}

/// "Will the battery last until the power comes back?"
public struct OutagePlan: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        /// The battery lasts the whole outage, with this much to spare (nil: practically unlimited).
        case lasts(spare: TimeInterval?)
        /// The battery runs out this long before the power returns; reducing the load by
        /// `reduceLoadByW` would make it last.
        case runsShort(by: TimeInterval, reduceLoadByW: Double)
        /// No estimate.
        case unknown(UnknownReason)
    }

    public enum UnknownReason: Sendable, Equatable {
        /// Not discharging and no consumption figure (no CT meter, no recent history).
        case noLoad
        /// The battery doesn't report its charge level or capacity.
        case missingData
    }

    /// The outage (in progress or upcoming).
    public var outage: DateInterval
    public var isOngoing: Bool
    /// When the battery reaches the discharge reserve at the assumed load.
    public var emptyAt: Date?
    /// The load the estimate assumes, W.
    public var loadW: Double?
    public var verdict: Verdict

    public var powerReturnsAt: Date { outage.end }

    public var runsShort: Bool {
        if case .runsShort = verdict { return true }
        return false
    }

    public var isKnown: Bool {
        if case .unknown = verdict { return false }
        return true
    }
}

public enum OutagePlanner {
    /// Advice is rounded up to this step, W.
    public static let adviceStep: Double = 10

    /// - Parameters:
    ///   - snapshot: the reading `runtime` was estimated from. Its timestamp anchors the
    ///     estimate, so a later `now` (a future timeline entry, stale data) doesn't push the
    ///     empty time later.
    ///   - now: the moment the plan is shown for.
    public static func plan(schedule: OutageSchedule, published: PublishedOutages? = nil, snapshot: BatterySnapshot,
                            runtime: RuntimeEstimate?, now: Date, calendar: Calendar = .current) -> OutagePlan? {
        guard let outage = schedule.relevantOutage(at: now, calendar: calendar, published: published) else { return nil }
        let isOngoing = outage.start <= now
        guard let runtime else {
            let missingData = snapshot.soc == nil || (snapshot.ratedCapacityWh ?? 0) <= 0
            let reason: OutagePlan.UnknownReason = missingData ? .missingData : .noLoad
            return OutagePlan(outage: outage, isOngoing: isOngoing, emptyAt: nil, loadW: nil, verdict: .unknown(reason))
        }
        // The reading's own time (not clamped to `now`: a caller's "now" may be the start of the
        // minute, which would move the empty time).
        let measuredAt = snapshot.timestamp
        // A battery discharging when measured keeps draining from then; otherwise (charging,
        // idle) it is assumed to hold its charge until the outage starts.
        let drainStart = runtime.basis == .currentDischarge ? measuredAt : max(outage.start, measuredAt)
        let emptyAt = drainStart.addingTimeInterval(runtime.seconds)
        let verdict: OutagePlan.Verdict
        if emptyAt >= outage.end {
            let capped = runtime.seconds >= RuntimeEstimator.maximumSeconds - 60
            verdict = .lasts(spare: capped ? nil : emptyAt.timeIntervalSince(outage.end))
        } else {
            // Advice for from now on: the energy left now, spread over the time until power is back.
            let drained = runtime.loadW * max(0, now.timeIntervalSince(drainStart)) / 3600
            let remainingWh = max(0, runtime.usableWh - drained)
            let hoursLeft = outage.end.timeIntervalSince(max(now, drainStart)) / 3600
            let affordableW = hoursLeft > 0 ? remainingWh / hoursLeft : 0
            let reduce = max(0, runtime.loadW - affordableW)
            // Counted within the outage: a battery that is already empty when it starts is short
            // by the whole (remaining) outage, not more.
            verdict = .runsShort(by: outage.end.timeIntervalSince(max(emptyAt, outage.start, now)),
                                 reduceLoadByW: (reduce / adviceStep).rounded(.up) * adviceStep)
        }
        return OutagePlan(outage: outage, isOngoing: isOngoing, emptyAt: emptyAt, loadW: runtime.loadW, verdict: verdict)
    }
}

extension BatterySnapshot {
    /// When the battery reaches the reserve per `runtime`, an estimate made from this reading.
    public func emptyAt(_ runtime: RuntimeEstimate) -> Date {
        timestamp.addingTimeInterval(runtime.seconds)
    }
}
