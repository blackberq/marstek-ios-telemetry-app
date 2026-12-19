import Foundation
import MarstekFeatures
import MarstekKit
import WidgetKit

/// Widget entries are the feature layer's `WidgetState`.
typealias BatteryEntry = WidgetState

// Adapter at the layer boundary: the feature layer stays free of WidgetKit.
extension WidgetState: @retroactive TimelineEntry {}

extension WidgetState {
    static let placeholder: WidgetState = {
        let now = Date()
        return WidgetState(date: now, snapshot: .sample(.charging), status: .live)
            .decorated(with: MockProfile.history(days: 1, until: now))
    }()
}

/// Composition root of the widget extension: wires the concrete stores and service factory into
/// the feature layer's loader. All timeline logic lives (and is tested) in MarstekFeatures.
enum WidgetDependencies {
    static let loader: CoalescingWidgetLoader = {
        let store = UserDefaultsSharedStore.makeDefault()
        return CoalescingWidgetLoader(loader: WidgetTimelineLoader(
            store: store,
            history: FileHistoryStore.makeDefault(),
            factory: DefaultMarstekServiceFactory(store: store),
            outageFetcher: YasnoScheduleFetcher()
        ))
    }()

    /// WidgetKit asks again after this interval; more frequent updates aren't guaranteed.
    static let refreshInterval: TimeInterval = 15 * 60
}

struct BatteryTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> BatteryEntry {
        .placeholder
    }

    func getSnapshot(in context: Context, completion: @escaping (BatteryEntry) -> Void) {
        if context.isPreview {
            completion(.placeholder)
            return
        }
        let store = UserDefaultsSharedStore.makeDefault()
        let settings = store.loadSettings()
        if let cached = store.loadSnapshot() {
            completion(WidgetState(date: Date(), snapshot: cached, status: .live,
                                   reservePercent: settings.dischargeReservePercent, outage: settings.outage,
                                   published: store.loadPublishedOutages())
                .decorated(with: []))
        } else if !settings.isConfigured {
            completion(WidgetState(date: Date(), snapshot: nil, status: .notConfigured))
        } else {
            completion(.placeholder)
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BatteryEntry>) -> Void) {
        // WidgetKit's completion handler isn't annotated @Sendable; it is safe to call from any thread.
        let completion = UncheckedCompletion(call: completion)
        Task {
            let entries = await WidgetDependencies.loader.states()
            let next = Date().addingTimeInterval(WidgetDependencies.refreshInterval)
            completion.call(Timeline(entries: entries, policy: .after(next)))
        }
    }
}

private struct UncheckedCompletion<Value>: @unchecked Sendable {
    let call: (Value) -> Void
}
