import MarstekFeatures
import MarstekKit
import SwiftUI

@main
struct MarstekMonitorApp: App {
    @State private var container = AppContainer.live()

    var body: some Scene {
        WindowGroup {
            RootView()
                .dependencies(container)
        }
    }
}

struct RootView: View {
    @Environment(AppRouter.self) private var router
    @Environment(BatteryMonitor.self) private var monitor
    @Environment(SettingsRepository.self) private var settings
    @Environment(OutageScheduleRepository.self) private var outages
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var router = router
        ZStack {
            TabView(selection: $router.selectedTab) {
                OverviewView()
                    // Continuous animations run only while this tab is on screen and the app is active.
                    .environment(\.liveAnimations, router.selectedTab == .overview && scenePhase == .active && !router.showSplash)
                    .tabItem { Label("Overview", systemImage: "bolt.batteryblock.fill") }
                    .tag(AppRouter.Tab.overview)
                StatisticsView()
                    .tabItem { Label("Statistics", systemImage: "chart.bar.xaxis") }
                    .tag(AppRouter.Tab.statistics)
                TelemetryView()
                    .tabItem { Label("Telemetry", systemImage: "gauge.with.dots.needle.67percent") }
                    .tag(AppRouter.Tab.telemetry)
                SettingsView()
                    .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                    .tag(AppRouter.Tab.settings)
            }
            .sensoryFeedback(.selection, trigger: router.selectedTab)

            if router.showSplash {
                SplashView {
                    router.showSplash = false
                }
                .zIndex(1)
                .task {
                    // Safety net: never leave the splash on screen.
                    guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
                    router.showSplash = false
                }
            }
        }
        .statusBarHidden(router.showSplash)
        // Poll only while the app is in the foreground; restart when the target changes.
        .task(id: PollKey(active: scenePhase == .active, settings: settings.settings)) {
            guard scenePhase == .active, monitor.isConfigured else { return }
            await monitor.pollWhileActive()
        }
        // The published outage schedule: checked every few minutes while active, fetched only
        // when due (and right away after the group changes).
        .task(id: ScheduleKey(active: scenePhase == .active, outage: settings.settings.outage)) {
            guard scenePhase == .active, settings.settings.outage.publishedGroup != nil else { return }
            await outages.keepFresh()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { monitor.didEnterBackground() }
        }
        .onChange(of: router.showSplash) { _, showing in
            if !showing { LocalNetworkPermission.requestOnFirstLaunch() }
        }
        .onAppear {
            if !router.showSplash { LocalNetworkPermission.requestOnFirstLaunch() }
            #if DEBUG
            FrameRateProbe.startIfRequested()
            #endif
        }
        .onOpenURL { router.open($0) }
    }

    private struct ScheduleKey: Equatable {
        var active: Bool
        var outage: OutageSchedule
    }

    private struct PollKey: Equatable {
        var active: Bool
        var settings: ConnectionSettings
    }
}
