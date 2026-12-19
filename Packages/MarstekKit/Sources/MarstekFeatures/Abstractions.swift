import Foundation
import MarstekKit

/// Asks the system to refresh widget timelines. The app passes a WidgetKit-backed implementation;
/// the feature layer never imports WidgetKit (Dependency Inversion).
public protocol WidgetReloading: Sendable {
    func reloadAllTimelines()
}

/// Does nothing (tests, previews, widget process).
public struct NoWidgetReloading: WidgetReloading {
    public init() {}
    public func reloadAllTimelines() {}
}

/// Current time, injectable for deterministic tests.
public protocol Clock: Sendable {
    var now: Date { get }
}

public struct SystemClock: Clock {
    public init() {}
    public var now: Date { Date() }
}
