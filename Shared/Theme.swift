import MarstekKit
import SwiftUI
import UIKit

/// Colours and typography shared by the app and the widgets. Every colour adapts to light and dark.
enum Palette {
    static let charging = Color(light: 0x14A44D, dark: 0x3DDC84)
    static let discharging = Color(light: 0xE07A00, dark: 0xFFB13D)
    static let idle = Color(light: 0x5B7083, dark: 0x9AAEC2)
    static let grid = Color(light: 0x2F6FED, dark: 0x6EA2FF)
    static let warning = Color(light: 0xD93A2B, dark: 0xFF6B5E)
    static let meter = Color(light: 0x5856D6, dark: 0x7D7AFF)
    static let thermal = Color(light: 0x0A9396, dark: 0x40C8C8)
    static let electric = Color(light: 0xAF52DE, dark: 0xBF5AF2)
    static let network = Color(light: 0x007AFF, dark: 0x0A84FF)
    static let solar = Color(light: 0xE6A100, dark: 0xFFD60A)

    static let socLow = Color(light: 0xE5484D, dark: 0xFF6369)
    static let socMid = Color(light: 0xF0A000, dark: 0xFFC53D)
    static let socHigh = Color(light: 0x14A44D, dark: 0x3DDC84)

    static let canvasTop = Color(light: 0xEEF3F8, dark: 0x0B1016)
    static let canvasBottom = Color(light: 0xF7F8FA, dark: 0x05070A)
    static let card = Color(light: 0xFFFFFF, dark: 0x141A22)
    static let widgetBackground = Color(light: 0xFFFFFF, dark: 0x12171E)
    static let cardStroke = Color(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.05, darkAlpha: 0.07)
    static let ringTrack = Color(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.07, darkAlpha: 0.10)

    /// Colour of the SOC ring for a level 0…100.
    static func soc(_ soc: Double?) -> Color {
        guard let soc else { return idle }
        switch soc {
        case ..<20: return socLow
        case ..<45: return socMid
        default: return socHigh
        }
    }

    static func socGradient(_ soc: Double?) -> AngularGradient {
        let base = Palette.soc(soc)
        return AngularGradient(
            gradient: Gradient(colors: [base.opacity(0.55), base]),
            center: .center,
            startAngle: .degrees(0),
            endAngle: .degrees(360 * max(0.01, (soc ?? 0) / 100))
        )
    }
}

extension ChargingState {
    var color: Color {
        switch self {
        case .charging: return Palette.charging
        case .discharging: return Palette.discharging
        case .idle, .unknown: return Palette.idle
        }
    }

    /// Arrow pointing the way energy moves relative to the battery.
    var arrowSymbol: String {
        switch self {
        case .charging: return "arrow.up"
        case .discharging: return "arrow.down"
        case .idle: return "pause.fill"
        case .unknown: return "questionmark"
        }
    }

    var circleSymbol: String {
        switch self {
        case .charging: return "arrow.up.circle.fill"
        case .discharging: return "arrow.down.circle.fill"
        case .idle: return "pause.circle.fill"
        case .unknown: return "questionmark.circle.fill"
        }
    }

    var batterySymbol: String {
        switch self {
        case .charging: return "battery.100percent.bolt"
        default: return "battery.75percent"
        }
    }
}

extension Color {
    /// A colour that switches between two sRGB hex values with the interface style.
    init(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(hex: dark, alpha: darkAlpha)
                : UIColor(hex: light, alpha: lightAlpha)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

extension Font {
    /// Rounded numerals for all measurements.
    static func metric(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

/// Settings-app style icon: white SF Symbol on a coloured rounded square.
struct IconBadge: View {
    var systemImage: String
    var tint: Color
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}
