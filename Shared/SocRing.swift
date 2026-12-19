import MarstekKit
import SwiftUI

/// The state-of-charge ring used by the dashboard and the widgets.
struct SocRing<Center: View>: View {
    var soc: Double?
    var lineWidth: CGFloat
    var dimmed: Bool = false
    @ViewBuilder var center: () -> Center

    private var fraction: Double { min(max((soc ?? 0) / 100, 0), 1) }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Palette.ringTrack, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(Palette.socGradient(soc), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(soc == nil ? 0 : 1)
            center()
        }
        .saturation(dimmed ? 0.15 : 1)
        .opacity(dimmed ? 0.6 : 1)
        .padding(lineWidth / 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("State of charge")
        .accessibilityValue(Format.percent(soc))
    }
}
