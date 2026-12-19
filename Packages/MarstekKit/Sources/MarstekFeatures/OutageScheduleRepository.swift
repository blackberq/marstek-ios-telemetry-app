import Foundation
import MarstekKit
import Observation

/// Keeps the operator's published outage schedule for the configured group: loads the cached
/// copy, fetches a new one rarely (the endpoint is a public, unofficial feed), and keeps the
/// last good copy when a fetch fails.
@MainActor
@Observable
public final class OutageScheduleRepository {
    /// Fetch again only when the copy is older than this (schedules change a few times a day;
    /// tomorrow's usually appears in the evening).
    public static let refreshInterval: TimeInterval = 30 * 60
    /// After a failure, don't try again sooner than this.
    public static let retryInterval: TimeInterval = 5 * 60

    public private(set) var published: PublishedOutages?
    public private(set) var isLoading = false
    /// Why the last fetch failed (the cached copy, if any, is still used).
    public private(set) var lastError: String?

    @ObservationIgnored private let settings: SettingsRepository
    @ObservationIgnored private let store: PublishedOutageCaching
    @ObservationIgnored private let fetcher: OutageScheduleFetching
    @ObservationIgnored private let clock: any Clock
    @ObservationIgnored private var lastFailureAt: Date?
    @ObservationIgnored private var inFlight: (key: String, task: Task<Void, Never>)?

    public init(settings: SettingsRepository, store: PublishedOutageCaching, fetcher: OutageScheduleFetching,
                clock: any Clock = SystemClock()) {
        self.settings = settings
        self.store = store
        self.fetcher = fetcher
        self.clock = clock
        published = store.loadPublishedOutages()
    }

    /// The published schedule for the group in the settings (nil for another group or none).
    public var current: PublishedOutages? {
        guard let followed = settings.settings.outage.publishedGroup, let published,
              published.provider == followed.provider, published.group == followed.group else { return nil }
        return published
    }

    /// Fetches when following a published schedule and the copy is missing, for another group, or
    /// old. `force` ignores the age and the failure back-off (pull to refresh, "Try again").
    ///
    /// The download runs in its own task: a caller that goes away (the view's task restarts when
    /// the app leaves the foreground or the group changes) neither cancels it nor counts as a
    /// failure, and a request for the same group joins the one in flight.
    public func refreshIfNeeded(force: Bool = false) async {
        let outage = settings.settings.outage
        guard outage.isEnabled, let followed = outage.publishedGroup else { return }
        let key = "\(followed.provider.id)/\(followed.group)"
        if let inFlight, inFlight.key == key {
            await inFlight.task.value
            return
        }
        let now = clock.now
        if !force {
            if let current, now.timeIntervalSince(current.fetchedAt) < Self.refreshInterval { return }
            if let lastFailureAt, now.timeIntervalSince(lastFailureAt) < Self.retryInterval { return }
        }
        let fetcher = self.fetcher
        let task = Task { [weak self] in
            let result: Result<PublishedOutages, Error>
            do {
                result = .success(try await fetcher.fetch(followed.provider, group: followed.group))
            } catch {
                result = .failure(error)
            }
            self?.finish(result, key: key, followed: followed, startedAt: now)
        }
        inFlight = (key, task)
        isLoading = true
        await task.value
    }

    private func finish(_ result: Result<PublishedOutages, Error>, key: String,
                        followed: (provider: ScheduleProvider, group: String), startedAt: Date) {
        if inFlight?.key == key {
            inFlight = nil
            isLoading = false
        }
        switch result {
        case .success(let fresh):
            // The group may have changed meanwhile: the cache holds one group, so an old group's
            // answer must not overwrite it.
            guard settings.settings.outage.publishedGroup.map({ $0.provider == followed.provider && $0.group == followed.group }) == true
            else { return }
            store.savePublishedOutages(fresh)
            published = fresh
            lastError = nil
            lastFailureAt = nil
        case .failure(let error):
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            lastFailureAt = startedAt
            lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Keeps the schedule fresh while the calling task lives (checks every few minutes; fetches
    /// only when due).
    public func keepFresh(checkEvery interval: Duration = .seconds(5 * 60)) async {
        while !Task.isCancelled {
            await refreshIfNeeded()
            do { try await Task.sleep(for: interval) } catch { return }
        }
    }
}
