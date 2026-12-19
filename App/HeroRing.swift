import MarstekKit
import SwiftUI

/// The big animated SOC ring: sweeps in on appear, springs to new values, shimmers while
/// charging, and carries a glowing tip at the end of the arc.
///
/// Performance: only the thin gradient arc is redrawn per frame while charging. The glow, the tip
/// and the centre text live outside the `TimelineView`, so they render once per value change.
struct HeroRing<Center: View>: View {
    var soc: Double?
    var state: ChargingState
    var dimmed: Bool
    var lineWidth: CGFloat = 22
    @ViewBuilder var center: () -> Center

    @State private var displayed: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.liveAnimations) private var liveAnimations

    private var fraction: Double { min(max((soc ?? 0) / 100, 0), 1) }
    private var tint: Color { Palette.soc(soc) }
    private var shimmering: Bool { state == .charging && !dimmed && !reduceMotion && liveAnimations }

    var body: some View {
        GeometryReader { proxy in
            let diameter = min(proxy.size.width, proxy.size.height) - lineWidth
            ZStack {
                Circle()
                    .stroke(Palette.ringTrack, lineWidth: lineWidth)
                if !dimmed {
                    // Static glow: re-rendered only when the value changes.
                    arc(style: AnyShapeStyle(tint.opacity(0.45)))
                        .blur(radius: 10)
                }
                if shimmering {
                    TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                        let spin = Angle.degrees(context.date.timeIntervalSinceReferenceDate * 60)
                        arc(style: gradient(angle: spin))
                    }
                } else {
                    arc(style: gradient(angle: .zero))
                }
                if displayed > 0.015 {
                    Circle()
                        .fill(.white)
                        .frame(width: lineWidth * 0.42, height: lineWidth * 0.42)
                        .shadow(color: tint, radius: 5)
                        .offset(y: -diameter / 2)
                        .rotationEffect(.degrees(360 * displayed))
                        .opacity(dimmed ? 0.4 : 1)
                }
                center()
            }
            .frame(width: diameter, height: diameter)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .modifier(DimmedEffect(dimmed: dimmed))
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(duration: 1.5, bounce: 0.15).delay(0.15)) {
                displayed = fraction
            }
        }
        .onChange(of: fraction) { _, newValue in
            withAnimation(.spring(duration: 0.9)) { displayed = newValue }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("State of charge"))
        .accessibilityValue(Text(Format.percent(soc)))
    }

    private func arc(style: AnyShapeStyle) -> some View {
        Circle()
            .trim(from: 0, to: displayed)
            .stroke(style, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(-90))
    }

    private func gradient(angle: Angle) -> AnyShapeStyle {
        AnyShapeStyle(AngularGradient(colors: [tint.opacity(0.6), tint, tint.opacity(0.8), tint.opacity(0.6)],
                                      center: .center, angle: angle))
    }
}

/// Grid ⇄ Home ⇄ Battery with animated energy particles. Without a CT meter: Home ⇄ Battery.
struct PowerFlowView: View {
    var snapshot: BatterySnapshot
    var dimmed: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.liveAnimations) private var liveAnimations

    private var animate: Bool { !reduceMotion && !dimmed && liveAnimations }
    private var state: ChargingState { snapshot.chargingState }
    private var hasMeter: Bool { snapshot.meterConnected == true && snapshot.meterPowerW != nil }

    /// Home balance behind the meter: meter import minus what the battery port draws. Positive is the
    /// net load; negative means other generation (e.g. solar) produces more than the home uses.
    private var homeBalance: Double? {
        guard let meter = snapshot.meterPowerW, let port = snapshot.gridPowerW else { return nil }
        return meter - port
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            CardHeader(title: "Power flow", systemImage: "arrow.triangle.swap", tint: Palette.grid) {
                if snapshot.batteryPowerIsDerived {
                    Text("estimated").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .top, spacing: 0) {
                if hasMeter {
                    node(title: "Grid", value: Format.power(snapshot.meterPowerW), caption: snapshot.meterDirectionLabel,
                         symbol: "bolt.horizontal.fill", tint: Palette.meter)
                    FlowLink(direction: direction(of: snapshot.meterPowerW), watts: snapshot.meterPowerW,
                             tint: Palette.meter, animate: animate)
                }
                node(title: "Home",
                     value: hasMeter ? Format.power(homeBalance) : Format.power(snapshot.gridPowerW),
                     caption: hasMeter
                        ? ((homeBalance ?? 0) >= 0 ? String(localized: "Net load") : String(localized: "Surplus"))
                        : snapshot.gridDirectionLabel,
                     symbol: "house.fill", tint: Palette.grid)
                FlowLink(direction: batteryDirection, watts: snapshot.batteryPowerW, tint: state.color,
                         animate: animate)
                node(title: "Battery", value: Format.power(snapshot.batteryPowerW), caption: state.label,
                     symbol: state.batterySymbol, tint: state.color)
            }
        }
        .card()
        .modifier(DimmedEffect(dimmed: dimmed))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Power flow"))
        .accessibilityValue(Text(verbatim: "\(snapshot.stateLine). \(Format.power(snapshot.gridPowerW)), \(snapshot.gridDirectionLabel)"))
    }

    /// +1: towards the right node, −1: towards the left, 0: no flow.
    private var batteryDirection: Int {
        switch state {
        case .charging: return 1
        case .discharging: return -1
        case .idle, .unknown: return 0
        }
    }

    private func direction(of watts: Double?) -> Int {
        guard let watts, abs(watts) >= ChargingState.idleThreshold else { return 0 }
        return watts > 0 ? 1 : -1
    }

    private func node(title: LocalizedStringKey, value: String, caption: String, symbol: String, tint: Color) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().fill(tint.opacity(0.14))
                Circle().strokeBorder(tint.opacity(0.25), lineWidth: 1)
                Image(systemName: symbol)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(tint)
                    .symbolEffect(.bounce, value: caption)
            }
            .frame(width: 52, height: 52)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.metric(14))
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(width: hasMeter ? 74 : 92)
    }
}

/// Dots travelling along a link; speed grows with power.
///
/// Drawn as a dashed stroke whose dash phase moves (zero-length dashes with round caps are dots):
/// a cheap vector shape instead of re-rasterising a canvas every frame. The fade at both ends is
/// a static mask.
private struct FlowLink: View {
    var direction: Int
    var watts: Double?
    var tint: Color
    var animate: Bool

    private static let spacing: CGFloat = 18
    /// Points per second.
    private var speed: Double { 15 + min(abs(watts ?? 0), 2500) / 2500 * 45 }

    var body: some View {
        ZStack {
            Capsule()
                .fill(tint.opacity(0.16))
                .frame(height: 3)
            if direction != 0 {
                if animate {
                    TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                        dots(phase: phase(at: context.date))
                    }
                } else {
                    dots(phase: 0)
                }
            }
        }
        .frame(height: 52) // same height as the node circles; the row is top-aligned
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 2)
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                   .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .accessibilityHidden(true)
    }

    private func phase(at date: Date) -> CGFloat {
        let travelled = CGFloat(date.timeIntervalSinceReferenceDate * speed)
            .truncatingRemainder(dividingBy: Self.spacing)
        // A negative phase moves the dashes towards the end of the line.
        return direction > 0 ? -travelled : travelled
    }

    private func dots(phase: CGFloat) -> some View {
        LinkLine()
            .stroke(tint, style: StrokeStyle(lineWidth: 6, lineCap: .round, dash: [0, Self.spacing], dashPhase: phase))
    }
}

/// A horizontal line through the middle of the frame.
private struct LinkLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}
