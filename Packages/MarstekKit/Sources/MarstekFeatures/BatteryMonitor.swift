import Foundation
import MarstekKit
import Observation

/// Talks to the configured battery: refreshes, polls in the foreground, records history and keeps
/// the widgets in step. Reacts to settings changes through `SettingsRepository`.
@MainActor
@Observable
public final class BatteryMonitor {
    /// Foreground polling interval (from the end of one refresh to the start of the next).
    public static let pollInterval: Duration = .seconds(10)

    public private(set) var snapshot: BatterySnapshot?
    public private(set) var device: DeviceInfo?
    public private(set) var lastError: MarstekError?
    public private(set) var lastAttempt: Date?
    public private(set) var isRefreshing = false
    /// Bumped after every completed refresh (drives haptics and animations).
    public private(set) var refreshCount = 0

    /// Request/response log of the battery connection (Diagnostics).
    @ObservationIgnored public let exchangeLog: ExchangeLogging

    @ObservationIgnored private let settings: SettingsRepository
    @ObservationIgnored private let history: HistoryRepository
    @ObservationIgnored private let factory: MarstekServiceMaking
    @ObservationIgnored private let cache: SnapshotCaching & DeviceCaching
    @ObservationIgnored private let widgets: WidgetReloading
    @ObservationIgnored private let clock: any Clock
    @ObservationIgnored private var service: any MarstekService
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Identifies the refresh whose results may still be applied; a cancelled one must not touch state.
    @ObservationIgnored private var currentRefreshID: UUID?
    /// After a settings change the widgets are reloaded once the first refresh for the new target
    /// is done — reloading earlier makes the widget query the battery while the app does.
    @ObservationIgnored private var widgetReloadPending = false

    public init(
        settings: SettingsRepository,
        history: HistoryRepository,
        factory: MarstekServiceMaking,
        cache: SnapshotCaching & DeviceCaching,
        log: ExchangeLogging,
        widgets: WidgetReloading,
        clock: any Clock = SystemClock()
    ) {
        self.settings = settings
        self.history = history
        self.factory = factory
        self.cache = cache
        self.exchangeLog = log
        self.widgets = widgets
        self.clock = clock
        self.snapshot = cache.loadSnapshot()
        // Only device info of the configured battery (the cache may hold another host's, e.g. the
        // former demo mode's).
        self.device = cache.device(for: settings.settings.trimmedHost)?.info
        self.service = factory.makeService(settings: settings.settings, origin: .app, persistent: true)
        settings.addObserver { [weak self] old, new in
            self?.settingsChanged(from: old, to: new)
        }
    }

    public var isConfigured: Bool { settings.settings.isConfigured }

    /// Data on screen is older than the last failed attempt, or simply old.
    public var isShowingStaleData: Bool {
        guard let snapshot else { return false }
        return lastError != nil || snapshot.isStale(at: clock.now)
    }

    // MARK: Refresh

    /// Refreshes once. Concurrent callers (pull-to-refresh during polling) share the same run.
    public func refresh() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        guard isConfigured else {
            lastError = .notConfigured
            return
        }
        let id = UUID()
        currentRefreshID = id
        let task = Task { await performRefresh(id: id) }
        refreshTask = task
        await task.value
        if refreshTask == task { refreshTask = nil }
    }

    /// After failed refreshes the next ones come sooner: right after the app returns to the
    /// foreground the Wi‑Fi path is often not usable for a few seconds, and waiting a full
    /// interval keeps the app "Offline" for no reason. Then the normal interval again.
    public static let retryIntervals: [Duration] = [.seconds(3), .seconds(5)]

    /// Polls while the calling task lives (tie it to the scene being active). Refreshes right away.
    public func pollWhileActive(interval: Duration = BatteryMonitor.pollInterval,
                                retryIntervals: [Duration] = BatteryMonitor.retryIntervals) async {
        var failuresInRow = 0
        while !Task.isCancelled {
            await refresh()
            failuresInRow = lastError == nil ? 0 : failuresInRow + 1
            let delay = failuresInRow >= 1 && failuresInRow <= retryIntervals.count
                ? retryIntervals[failuresInRow - 1] : interval
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
        }
    }

    private func performRefresh(id: UUID) async {
        isRefreshing = true
        defer {
            // A refresh cancelled by a settings change must not end the newer one's spinner.
            if currentRefreshID == id {
                currentRefreshID = nil
                isRefreshing = false
                refreshCount += 1
            }
        }
        lastAttempt = clock.now
        do {
            let snapshot = try await service.fetchSnapshot(options: .app)
            // Settings changed while this refresh ran: its data belongs to the old target.
            guard !Task.isCancelled, currentRefreshID == id else { return }
            self.snapshot = snapshot
            device = cache.device(for: settings.settings.trimmedHost)?.info ?? device
            lastError = nil
            // While the app is open the widgets aren't visible; reloading them every minute would
            // only start the widget process and compete for CPU. They are reloaded when the app
            // goes to the background, and right after a settings change.
            if widgetReloadPending {
                widgetReloadPending = false
                reloadWidgets()
            }
            await history.record(snapshot)
        } catch {
            let mapped = MarstekError.wrap(error)
            guard mapped != .cancelled, !Task.isCancelled, currentRefreshID == id else { return }
            lastError = mapped
            if widgetReloadPending {
                // Let the widget drop the previous battery's state even though this read failed.
                widgetReloadPending = false
                reloadWidgets()
            }
        }
    }

    // MARK: Connection test

    /// Reads `Marstek.GetDevice` for settings that may not be saved yet.
    public func testConnection(_ candidate: ConnectionSettings) async -> Result<DeviceInfo, MarstekError> {
        // Same battery: reuse the live client so requests stay strictly sequential.
        let reuses = !candidate.targetDiffers(from: settings.settings)
        let testService = reuses ? service : factory.makeService(settings: candidate, origin: .app, persistent: false)
        do {
            let info = try await testService.fetchDeviceInfo()
            if reuses { device = info }
            return .success(info)
        } catch {
            return .failure(MarstekError.wrap(error))
        }
    }

    // MARK: Widgets & lifecycle

    public func reloadWidgets() {
        widgets.reloadAllTimelines()
    }

    /// The app leaves the foreground. iOS suspends it together with its sockets, so a request in
    /// flight would only fail (or hang) after the app comes back and keep the next refresh waiting:
    /// abandon it now. Then let widgets pick up the freshest snapshot.
    public func didEnterBackground() {
        abandonRefresh()
        exchangeLog.flushLog()
        if snapshot != nil || widgetReloadPending {
            widgetReloadPending = false
            reloadWidgets()
        }
    }

    /// Cancels the refresh in flight; its results are discarded and the next refresh starts afresh.
    private func abandonRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        currentRefreshID = nil
        isRefreshing = false
    }

    private func settingsChanged(from old: ConnectionSettings, to new: ConnectionSettings) {
        abandonRefresh()
        service = factory.makeService(settings: new, origin: .app, persistent: true)
        if new.targetDiffers(from: old) {
            snapshot = nil
            device = nil
        }
        lastError = nil
        if new.isConfigured {
            widgetReloadPending = true
        } else {
            reloadWidgets()
        }
    }
}
