import MarstekFeatures
import MarstekKit
import SwiftUI
import WidgetKit

/// Composition root: the only place that knows the concrete types. Everything else receives
/// abstractions (stores, factories, reloaders) through initialisers or the SwiftUI environment.
@MainActor
final class AppContainer {
    let settings: SettingsRepository
    let history: HistoryRepository
    let monitor: BatteryMonitor
    let outages: OutageScheduleRepository
    let router: AppRouter

    init(
        store: SharedStore,
        history: HistoryStoring,
        factory: MarstekServiceMaking,
        scheduleFetcher: OutageScheduleFetching,
        widgets: WidgetReloading,
        router: AppRouter
    ) {
        settings = SettingsRepository(store: store, isSharedWithWidget: store.isSharedWithWidget)
        self.history = HistoryRepository(store: history)
        monitor = BatteryMonitor(settings: settings, history: self.history, factory: factory, cache: store, log: store,
                                 widgets: widgets)
        outages = OutageScheduleRepository(settings: settings, store: store, fetcher: scheduleFetcher)
        self.router = router
    }

    /// Production wiring.
    static func live(launch: LaunchOptions = .current) -> AppContainer {
        let store = UserDefaultsSharedStore.makeDefault()
        launch.applyOverrides(to: store)
        LegacyCleanup.runOnce()
        return AppContainer(
            store: store,
            history: FileHistoryStore.makeDefault(),
            factory: DefaultMarstekServiceFactory(store: store),
            scheduleFetcher: YasnoScheduleFetcher(),
            widgets: WidgetCenterReloader(),
            router: AppRouter(initialTab: launch.initialTab, showSplash: launch.showSplash)
        )
    }

    /// In-memory wiring with simulated data for SwiftUI previews.
    static func preview(settings: ConnectionSettings = ConnectionSettings(host: "192.168.1.50"),
                        snapshot: BatterySnapshot? = .sample(.live), tab: AppRouter.Tab = .overview) -> AppContainer {
        let store = InMemorySharedStore(settings: settings, snapshot: snapshot)
        let history = InMemoryHistoryStore()
        history.replaceAll(MockProfile.history(days: 30, until: Date()))
        return AppContainer(
            store: store,
            history: history,
            factory: PreviewServiceFactory(store: store),
            scheduleFetcher: OfflineScheduleFetcher(),
            widgets: NoWidgetReloading(),
            router: AppRouter(initialTab: tab, showSplash: false)
        )
    }
}

extension View {
    /// Injects the app's dependencies into the environment.
    func dependencies(_ container: AppContainer) -> some View {
        environment(container.settings)
            .environment(container.history)
            .environment(container.monitor)
            .environment(container.outages)
            .environment(container.router)
    }
}

/// Navigation state (selected tab, splash visibility).
@MainActor
@Observable
final class AppRouter {
    enum Tab: Hashable {
        case overview
        case statistics
        case telemetry
        case settings
    }

    var selectedTab: Tab
    var showSplash: Bool

    init(initialTab: Tab = .overview, showSplash: Bool = true) {
        selectedTab = initialTab
        self.showSplash = showSplash
    }

    /// Handles `marstek://overview|statistics|telemetry` deep links from widgets.
    func open(_ url: URL) {
        guard url.scheme == "marstek" else { return }
        switch url.host() {
        case "statistics": selectedTab = .statistics
        case "telemetry": selectedTab = .telemetry
        default: selectedTab = .overview
        }
    }
}

/// WidgetKit-backed implementation of the feature layer's `WidgetReloading`.
struct WidgetCenterReloader: WidgetReloading {
    func reloadAllTimelines() {
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// One-time cleanup of data left by earlier versions. Runs off the main thread.
enum LegacyCleanup {
    private static let doneKey = "marstek.cleanup.demoHistory"

    static func runOnce() {
        guard !UserDefaults.standard.bool(forKey: doneKey) else { return }
        Task.detached(priority: .background) {
            FileHistoryStore.removeLegacyDemoHistory()
            UserDefaults.standard.set(true, forKey: doneKey)
        }
    }
}

/// Previews never go online.
struct OfflineScheduleFetcher: OutageScheduleFetching {
    func fetch(_ provider: ScheduleProvider, group: String) async throws -> PublishedOutages {
        throw URLError(.notConnectedToInternet)
    }
}

/// Simulated battery for SwiftUI previews.
struct PreviewServiceFactory: MarstekServiceMaking {
    let store: SharedStore

    func makeService(settings: ConnectionSettings, origin: ExchangeRecord.Origin, persistent: Bool) -> any MarstekService {
        MockMarstekService(scenario: .live, cache: persistent ? store : nil, log: store)
    }
}

/// Debug launch arguments (set in the scheme). Ignored in Release builds.
struct LaunchOptions {
    var host: String?
    /// "12:00-17:00": a daily outage period; "kyiv:1.1": Kyiv's published schedule for a group.
    var outage: OutageWindow?
    var outageGroup: String?
    var initialTab = AppRouter.Tab.overview
    var showSplash = true

    static var current: LaunchOptions {
        var options = LaunchOptions()
        #if DEBUG
        let defaults = UserDefaults.standard
        options.host = defaults.string(forKey: "MarstekHost")
        if let value = defaults.string(forKey: "MarstekOutage") {
            if value.hasPrefix("kyiv:") {
                options.outageGroup = String(value.dropFirst(5))
            } else {
                options.outage = Self.parseWindow(value)
            }
        }
        options.showSplash = !defaults.bool(forKey: "MarstekNoSplash")
        switch defaults.string(forKey: "MarstekTab") {
        case "statistics": options.initialTab = .statistics
        case "telemetry": options.initialTab = .telemetry
        case "settings": options.initialTab = .settings
        default: break
        }
        #endif
        return options
    }

    /// "HH:MM-HH:MM" → a daily window.
    static func parseWindow(_ text: String) -> OutageWindow? {
        let minutes = text.split(separator: "-").map { part -> Int? in
            let hm = part.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            return hm.count == 2 ? hm[0] * 60 + hm[1] : nil
        }
        guard minutes.count == 2, let start = minutes[0], let end = minutes[1] else { return nil }
        return OutageWindow(startMinute: start, endMinute: end)
    }

    /// Applies overrides to the stored settings before the repositories load them.
    func applyOverrides(to store: SettingsStoring) {
        var settings = store.loadSettings()
        let original = settings
        if let host, HostValidator.isValid(host) {
            settings.host = host
        }
        if let outage {
            settings.outage = OutageSchedule(isEnabled: true, windows: [outage], label: settings.outage.label)
        }
        if let outageGroup {
            settings.outage = OutageSchedule(isEnabled: true, source: .published(.kyiv, group: outageGroup),
                                             windows: settings.outage.windows, label: settings.outage.label)
        }
        if settings != original { store.saveSettings(settings) }
    }
}
