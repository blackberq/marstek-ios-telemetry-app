import Foundation
import MarstekKit
import Observation

/// Single source of truth for the user's settings. Other components subscribe to changes
/// instead of being called by whoever edits the settings (Open/Closed, loose coupling).
@MainActor
@Observable
public final class SettingsRepository {
    public typealias Observer = (_ old: ConnectionSettings, _ new: ConnectionSettings) -> Void

    public private(set) var settings: ConnectionSettings
    /// Whether settings and caches are visible to the widget (App Group provisioned).
    public let isSharedWithWidget: Bool

    @ObservationIgnored private let store: SettingsStoring
    @ObservationIgnored private var observers: [Observer] = []

    public init(store: SettingsStoring, isSharedWithWidget: Bool) {
        self.store = store
        self.isSharedWithWidget = isSharedWithWidget
        self.settings = store.loadSettings()
    }

    public func addObserver(_ observer: @escaping Observer) {
        observers.append(observer)
    }

    /// Persists and broadcasts new settings. No-op when nothing changed.
    public func save(_ newSettings: ConnectionSettings) {
        guard newSettings != settings else { return }
        let old = settings
        store.saveSettings(newSettings)
        settings = newSettings
        observers.forEach { $0(old, newSettings) }
    }
}

extension ConnectionSettings {
    /// True when `other` talks to a different battery.
    public func targetDiffers(from other: ConnectionSettings) -> Bool {
        trimmedHost != other.trimmedHost || port != other.port
    }
}
