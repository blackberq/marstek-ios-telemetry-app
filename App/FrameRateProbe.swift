#if DEBUG
import QuartzCore
import UIKit

/// Debug-only frame-rate probe (`-MarstekFPS YES` launch argument). Every 2 s it prints the
/// average frame rate and the longest main-thread frame, measured with a display link.
@MainActor
final class FrameRateProbe: NSObject {
    static let shared = FrameRateProbe()

    private var link: CADisplayLink?
    private var windowStart: CFTimeInterval = 0
    private var lastTimestamp: CFTimeInterval = 0
    private var frames = 0
    private var worstFrame: CFTimeInterval = 0
    /// Reporting window; `-MarstekFPSWindow 0.5` gives finer resolution (e.g. for the splash).
    private let window: CFTimeInterval = {
        let value = UserDefaults.standard.double(forKey: "MarstekFPSWindow")
        return value > 0 ? value : 2
    }()

    static func startIfRequested() {
        guard UserDefaults.standard.bool(forKey: "MarstekFPS") else { return }
        shared.start()
    }

    private func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        if windowStart == 0 {
            windowStart = link.timestamp
            lastTimestamp = link.timestamp
            return
        }
        worstFrame = max(worstFrame, link.timestamp - lastTimestamp)
        lastTimestamp = link.timestamp
        frames += 1
        let elapsed = link.timestamp - windowStart
        if elapsed >= window {
            print(String(format: "[FPS] avg %.1f  worst frame %.1f ms", Double(frames) / elapsed, worstFrame * 1000))
            windowStart = link.timestamp
            frames = 0
            worstFrame = 0
        }
    }
}
#endif
