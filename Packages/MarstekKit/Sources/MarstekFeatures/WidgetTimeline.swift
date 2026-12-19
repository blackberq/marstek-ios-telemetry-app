import Foundation
import MarstekKit

/// What a widget shows at one point in time. The widget extension makes it a `TimelineEntry`.
public struct WidgetState: Sendable {
    public enum Status: Equatable, Sendable {
        /// Fresh data (just read, or recently cached by the app).
        case live
        /// Showing the cached snapshot because this refresh failed.
        case stale(MarstekError?)
        /// No address saved yet.
        case notConfigured
        /// Refresh failed and nothing is cached.
        case unavailable(MarstekError)
    }

    public var date: Date
    public var snapshot: BatterySnapshot?
    public var status: Status
    public var reservePercent: Double
    /// State of charge over the last 24 h (≤ 48 points) for charts.
    public var series: [HistorySample]
    /// Energy moved today, when history is available.
    public var today: EnergyTotals?
    /// How long the battery lasts at the current consumption.
    public var runtime: RuntimeEstimate?
    /// Planned grid outages.
    public var outage: OutageSchedule
    /// The operator's published schedule, when `outage` follows one.
    public var published: PublishedOutages?

    public init(date: Date, snapshot: BatterySnapshot?, status: Status,
                reservePercent: Double = ConnectionSettings.defaultReservePercent, series: [HistorySample] = [],
                today: EnergyTotals? = nil, runtime: RuntimeEstimate? = nil, outage: OutageSchedule = OutageSchedule(),
                published: PublishedOutages? = nil) {
        self.date = date
        self.snapshot = snapshot
        self.status = status
        self.reservePercent = reservePercent
        self.series = series
        self.today = today
        self.runtime = runtime
        self.outage = outage
        self.published = published
    }

    /// Whether the battery lasts through the outage in progress or the next one, as seen at
    /// `date`. The estimate stays anchored at the snapshot's time, so later timeline entries and
    /// stale data don't move the empty time.
    public func outagePlan(calendar: Calendar = .current) -> OutagePlan? {
        guard let snapshot else { return nil }
        return OutagePlanner.plan(schedule: outage, published: published, snapshot: snapshot, runtime: runtime,
                                  now: date, calendar: calendar)
    }

    /// True when the snapshot should be drawn dimmed with its update time.
    public var isStale: Bool {
        guard let snapshot else { return false }
        if case .stale = status { return true }
        return snapshot.isStale(at: date)
    }

    /// Adds history-derived figures (chart series, today's energy, runtime).
    public func decorated(with samples: [HistorySample], calendar: Calendar = .current) -> WidgetState {
        var state = self
        if samples.count > 1 {
            let summary = DashboardSummary(snapshot: snapshot, samples: samples, reservePercent: reservePercent,
                                           now: date, calendar: calendar, maxPoints: 48)
            state.series = summary.last24h
            state.today = summary.today
            state.runtime = summary.runtime
        } else if let snapshot {
            state.runtime = RuntimeEstimator.estimate(snapshot: snapshot, reservePercent: reservePercent, now: date)
        }
        return state
    }
}

/// Builds widget timelines: reuse a fresh cache, else fetch within a time budget, record history,
/// and fall back to stale / unavailable states. Pure dependencies → unit-tested.
public struct WidgetTimelineLoader: Sendable {
    /// Overall budget for one widget refresh (all requests together).
    public static let defaultBudget: Duration = .seconds(10)
    /// A snapshot cached within this window is used as-is, so the widget doesn't talk to the
    /// battery while the app is polling it (one client at a time).
    public static let reuseCacheWithin: TimeInterval = 120
    /// Extra timeline entries are added only this far ahead.
    public static let extraEntryHorizon: TimeInterval = 3600

    private let store: SharedStore
    private let history: HistoryStoring
    private let factory: MarstekServiceMaking
    private let outageFetcher: OutageScheduleFetching?
    private let budget: Duration
    /// The widget fetches the published schedule itself only when the shared copy is older than
    /// this (the app keeps it fresher while open).
    public static let publishedScheduleMaxAge: TimeInterval = 60 * 60

    public init(store: SharedStore, history: HistoryStoring, factory: MarstekServiceMaking,
                outageFetcher: OutageScheduleFetching? = nil, budget: Duration = WidgetTimelineLoader.defaultBudget) {
        self.store = store
        self.history = history
        self.factory = factory
        self.outageFetcher = outageFetcher
        self.budget = budget
    }

    /// The cached published schedule for the configured group, refreshed when old (best effort,
    /// a few seconds at most; a failure keeps the cached copy).
    func publishedOutages(for settings: ConnectionSettings, now: Date) async -> PublishedOutages? {
        guard settings.outage.isEnabled, let followed = settings.outage.publishedGroup else { return nil }
        var cached = store.loadPublishedOutages()
        if cached?.provider != followed.provider || cached?.group != followed.group { cached = nil }
        let isOld = cached.map { now.timeIntervalSince($0.fetchedAt) >= Self.publishedScheduleMaxAge } ?? true
        if isOld, let outageFetcher {
            if let fresh = try? await withMarstekDeadline(.seconds(6), operation: {
                try await outageFetcher.fetch(followed.provider, group: followed.group)
            }) {
                store.savePublishedOutages(fresh)
                return fresh
            }
        }
        return cached
    }

    /// One entry for `now`, plus one that turns stale if WidgetKit delays the next reload.
    /// Settings the next load will use (lets callers detect changes).
    public func currentSettings() -> ConnectionSettings {
        store.loadSettings()
    }

    public func load(now: Date) async -> [WidgetState] {
        let settings = store.loadSettings()
        guard settings.isConfigured else {
            return [WidgetState(date: now, snapshot: nil, status: .notConfigured)]
        }
        // Independent of the battery: runs alongside its read, so an unreachable schedule server
        // (no internet during an outage) doesn't add to the battery's time budget.
        async let publishedResult = publishedOutages(for: settings, now: now)
        let cached = store.loadSnapshot()
        let snapshot: BatterySnapshot
        if let cached, cached.age(at: now) < Self.reuseCacheWithin {
            snapshot = cached
        } else {
            do {
                let service = factory.makeService(settings: settings, origin: .widget, persistent: true)
                let options: FetchOptions = cached?.meterConnected == true ? .widgetWithMeter : .widget
                snapshot = try await withMarstekDeadline(budget) {
                    try await service.fetchSnapshot(options: options)
                }
                history.record(snapshot)
            } catch {
                let mapped = MarstekError.wrap(error)
                store.appendLog(ExchangeRecord(kind: .failure, origin: .widget, method: "Widget refresh",
                                               host: settings.endpointDescription, error: mapped.userMessage))
                store.flushLog()
                let published = await publishedResult
                let state = WidgetState(date: now, snapshot: cached,
                                        status: cached == nil ? .unavailable(mapped) : .stale(mapped),
                                        reservePercent: settings.dischargeReservePercent, outage: settings.outage,
                                        published: published)
                // The outage can start or end while the battery is unreachable (often because of
                // it): those entries matter most here.
                return Self.withExtraEntries(state.decorated(with: history.samples()), settings: settings,
                                             now: now, staleAt: nil)
            }
        }

        store.flushLog()
        let published = await publishedResult
        let samples = history.samples()
        let live = WidgetState(date: now, snapshot: snapshot, status: .live,
                               reservePercent: settings.dischargeReservePercent,
                               outage: settings.outage, published: published).decorated(with: samples)
        return Self.withExtraEntries(live, settings: settings, now: now,
                                     staleAt: snapshot.timestamp.addingTimeInterval(BatterySnapshot.staleAfter + 1))
    }

    /// `state` plus copies at the moments what the widget says changes: the outage starts or
    /// ends, the data turns stale. WidgetKit asks again within ~15 min anyway, so only the near
    /// ones matter.
    static func withExtraEntries(_ state: WidgetState, settings: ConnectionSettings, now: Date,
                                 staleAt: Date?) -> [WidgetState] {
        var dates: [Date] = staleAt.map { [$0] } ?? []
        if state.snapshot != nil, let outage = settings.outage.relevantOutage(at: now, published: state.published) {
            dates += [outage.start, outage.end]
        }
        var states = [state]
        for date in Set(dates).sorted() where date > now && date.timeIntervalSince(now) < extraEntryHorizon {
            var later = state
            later.date = date
            states.append(later)
        }
        return states
    }
}

/// Coalesces timeline requests: WidgetKit may ask several widget kinds at once; they share one
/// in-flight load so the battery never sees parallel requests. A result is reused only for a few
/// seconds and only while the settings are unchanged, so an explicit reload from the app (after
/// saving settings or deleting history) always gets fresh states.
public actor CoalescingWidgetLoader {
    private let loader: WidgetTimelineLoader
    private let reuseWithin: TimeInterval
    private var inFlight: Task<[WidgetState], Never>?
    private var lastResult: (date: Date, settings: ConnectionSettings, states: [WidgetState])?

    public init(loader: WidgetTimelineLoader, reuseWithin: TimeInterval = 5) {
        self.loader = loader
        self.reuseWithin = reuseWithin
    }

    public func states(now: Date = Date()) async -> [WidgetState] {
        let settings = loader.currentSettings()
        if let lastResult, now.timeIntervalSince(lastResult.date) < reuseWithin, lastResult.settings == settings {
            return lastResult.states
        }
        if let inFlight {
            return await inFlight.value
        }
        let loader = self.loader
        let task = Task { await loader.load(now: now) }
        inFlight = task
        let states = await task.value
        inFlight = nil
        lastResult = (now, settings, states)
        return states
    }
}
