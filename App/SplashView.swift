import SwiftUI

/// Animated continuation of the static launch screen. The first frame matches the launch image
/// exactly (same colour, same mark at the same size), so the hand-off is seamless; then the ring
/// completes with a shimmer, the bolt pops, and the mark zooms through the screen into the app.
struct SplashView: View {
    /// Point size of the mark; the launch image (`LaunchMark`) is rendered at this size.
    static let markSize: CGFloat = 220

    var onFinish: () -> Void

    @State private var progress = 0.75
    @State private var glow = 0.0
    @State private var shimmer = Angle.zero
    @State private var boltScale: CGFloat = 1
    @State private var markScale: CGFloat = 1
    @State private var markOpacity = 1.0
    @State private var backgroundOpacity = 1.0
    @State private var gradientOpacity = 0.0
    @State private var finished = false
    /// During the zoom the mark is drawn without shadows (see `BrandMark.flat`).
    @State private var zooming = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ZStack {
                BrandPalette.launch
                BrandPalette.background.opacity(gradientOpacity)
                RadialGradient(colors: [BrandPalette.mint.opacity(0.25 * glow), .clear], center: .center,
                               startRadius: 0, endRadius: 360)
            }
            .opacity(backgroundOpacity)
            .ignoresSafeArea()

            BrandMark(progress: progress, boltScale: boltScale, glow: glow, shimmer: shimmer, flat: zooming)
                .frame(width: Self.markSize, height: Self.markSize)
                .scaleEffect(markScale)
                .opacity(markOpacity)
        }
        .ignoresSafeArea()
        .sensoryFeedback(.impact(weight: .light), trigger: finished)
        .task {
            // If the task is cancelled (view re-created), don't finish early: a new task restarts it.
            do { try await run() } catch {}
        }
        .accessibilityHidden(true)
    }

    private func run() async throws {
        if reduceMotion {
            try await Task.sleep(for: .milliseconds(250))
            withAnimation(.easeOut(duration: 0.35)) {
                markOpacity = 0
                backgroundOpacity = 0
            }
            try await Task.sleep(for: .milliseconds(350))
            onFinish()
            return
        }

        withAnimation(.easeOut(duration: 0.5)) { gradientOpacity = 1 }
        withAnimation(.easeInOut(duration: 0.7)) {
            progress = 1
            glow = 1
        }
        withAnimation(.linear(duration: 1.1)) { shimmer = .degrees(360) }

        try await Task.sleep(for: .milliseconds(380))
        withAnimation(.spring(duration: 0.35, bounce: 0.6)) { boltScale = 1.18 }
        try await Task.sleep(for: .milliseconds(200))
        withAnimation(.spring(duration: 0.4, bounce: 0.4)) { boltScale = 1 }

        try await Task.sleep(for: .milliseconds(380))
        // Anticipation, then zoom through. The glow fades first: a blurred layer scaled 9× is
        // expensive to render and invisible at that size anyway.
        withAnimation(.easeInOut(duration: 0.16)) {
            markScale = 0.88
            glow = 0
        }
        try await Task.sleep(for: .milliseconds(160))
        finished = true
        zooming = true
        withAnimation(.easeIn(duration: 0.42)) {
            markScale = 9
            markOpacity = 0
        }
        withAnimation(.easeIn(duration: 0.42).delay(0.1)) { backgroundOpacity = 0 }
        try await Task.sleep(for: .milliseconds(520))
        onFinish()
    }
}

#Preview {
    SplashView {}
}
