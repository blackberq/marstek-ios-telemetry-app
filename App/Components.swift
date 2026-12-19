import MarstekFeatures
import MarstekKit
import SwiftUI

/// Rounded card surface (system grouped style) used across the app.
struct CardModifier: ViewModifier {
    var padding: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The shadow belongs to the background shape only. Applied to the whole card it would
            // be re-blurred on every frame of any animation inside the card.
            .background {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Palette.card)
                    .shadow(color: .black.opacity(0.05), radius: 18, y: 8)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Palette.cardStroke, lineWidth: 1)
            )
    }
}

extension View {
    func card(padding: CGFloat = 18) -> some View {
        modifier(CardModifier(padding: padding))
    }

    /// Fades and slides the view in once, `index` steps after the first card.
    func staggeredAppear(_ index: Int) -> some View {
        modifier(StaggeredAppear(index: index))
    }
}

struct StaggeredAppear: ViewModifier {
    var index: Int
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            .offset(y: visible || reduceMotion ? 0 : 24)
            .scaleEffect(visible || reduceMotion ? 1 : 0.98)
            .onAppear {
                withAnimation(.spring(duration: 0.6, bounce: 0.25).delay(Double(index) * 0.07)) {
                    visible = true
                }
            }
    }
}

/// Card title row: icon badge, title and optional trailing accessory.
struct CardHeader<Accessory: View>: View {
    var title: LocalizedStringKey
    var systemImage: String
    var tint: Color
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 10) {
            IconBadge(systemImage: systemImage, tint: tint, size: 26)
            Text(title)
                .font(.headline)
            Spacer(minLength: 0)
            accessory()
        }
    }
}

extension CardHeader where Accessory == EmptyView {
    init(title: LocalizedStringKey, systemImage: String, tint: Color) {
        self.init(title: title, systemImage: systemImage, tint: tint) { EmptyView() }
    }
}

/// Soft gradient canvas with light blobs tinted by the charging state. Drawn once (static), and
/// cross-fades when the tint changes — a full-screen animated canvas costs frames on every screen.
struct CanvasBackground: View {
    var tint: Color

    var body: some View {
        ZStack {
            LinearGradient(colors: [Palette.canvasTop, Palette.canvasBottom], startPoint: .top, endPoint: .bottom)
            GeometryReader { proxy in
                let size = proxy.size
                ZStack {
                    blob(at: CGPoint(x: size.width * 0.2, y: size.height * 0.06), radius: size.width * 0.8)
                    blob(at: CGPoint(x: size.width * 0.85, y: size.height * 0.12), radius: size.width * 0.8)
                    blob(at: CGPoint(x: size.width * 0.5, y: size.height * 0.28), radius: size.width * 0.7)
                }
            }
        }
        .animation(.easeInOut(duration: 1.2), value: tint)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    private func blob(at center: CGPoint, radius: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(colors: [tint.opacity(0.16), tint.opacity(0)], center: .center,
                                 startRadius: 0, endRadius: radius / 2))
            .frame(width: radius, height: radius)
            .position(center)
    }
}

/// Whether continuous animations (ring shimmer, flow particles) should run. False while the screen
/// is hidden (another tab, app in background) so nothing renders that nobody sees.
private struct LiveAnimationsKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var liveAnimations: Bool {
        get { self[LiveAnimationsKey.self] }
        set { self[LiveAnimationsKey.self] = newValue }
    }
}

/// Applies the "stale data" look only when needed; a filter that is always present (even at
/// identity values) forces an extra offscreen pass for animated content.
struct DimmedEffect: ViewModifier {
    var dimmed: Bool

    func body(content: Content) -> some View {
        if dimmed {
            content.saturation(0.2).opacity(0.7)
        } else {
            content
        }
    }
}

/// Small capsule with an icon and a label.
struct Pill: View {
    var text: LocalizedStringKey
    var systemImage: String
    var tint: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .fixedSize()
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tint.opacity(0.14), in: Capsule())
    }
}

/// One measurement tile.
struct MetricTile: View {
    var title: LocalizedStringKey
    var value: String
    var detail: String?
    var systemImage: String
    var tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            IconBadge(systemImage: systemImage, tint: tint, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(value)
                    .font(.metric(20))
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(detail ?? " ")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .card(padding: 14)
        .accessibilityElement(children: .combine)
    }
}

/// Small labelled figure used inside cards.
struct FigureView: View {
    var title: LocalizedStringKey
    var value: String
    var tint: Color?
    var systemImage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(tint ?? .secondary)
                }
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.metric(19))
                .foregroundStyle(tint ?? .primary)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Subtle press feedback for tappable cards.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

/// Pill in the navigation bar showing live / offline state.
struct StatusIndicator: View {
    @Environment(BatteryMonitor.self) private var monitor

    var body: some View {
        Group {
            if monitor.isRefreshing && monitor.snapshot == nil {
                ProgressView().controlSize(.small)
            } else if monitor.lastError != nil {
                Pill(text: "Offline", systemImage: "wifi.exclamationmark", tint: Palette.warning)
            } else if monitor.snapshot != nil {
                LivePill(pulsing: monitor.isRefreshing)
            }
        }
        .animation(.easeInOut, value: monitor.isRefreshing)
    }
}

/// "Live" pill whose dot pulses while a refresh is in flight.
private struct LivePill: View {
    var pulsing: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Palette.charging)
                .frame(width: 7, height: 7)
                .scaleEffect(pulsing ? 1.4 : 1)
                .opacity(pulsing ? 0.6 : 1)
                .animation(pulsing ? .easeInOut(duration: 0.5).repeatForever(autoreverses: true) : .default, value: pulsing)
            Text("Live")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(Palette.charging)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Palette.charging.opacity(0.14), in: Capsule())
        .fixedSize()
    }
}
