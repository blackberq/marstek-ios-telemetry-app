import SwiftUI

/// The Venus brand mark: an SOC ring with a lightning bolt. Drawn in a 1024-unit square so the
/// app icon, the launch image and the animated splash share exactly the same geometry.
struct BrandMark: View {
    /// Ring sweep, 0…1 (the logo shows 0.75).
    var progress: Double = 0.75
    var boltScale: CGFloat = 1
    var boltOpacity: Double = 1
    /// Extra glow behind the ring, 0…1.
    var glow: Double = 0
    /// Rotation of the ring gradient (used by the splash shimmer).
    var shimmer: Angle = .zero
    var monochrome = false
    /// Skips shadows (used while the splash scales the mark up, where they'd be costly and invisible).
    var flat = false

    var body: some View {
        GeometryReader { proxy in
            let unit = min(proxy.size.width, proxy.size.height) / 1024
            let lineWidth = 84 * unit
            let diameter = 660 * unit
            ZStack {
                if glow > 0 {
                    Circle()
                        .fill(BrandPalette.mint.opacity(0.55 * glow))
                        .frame(width: diameter, height: diameter)
                        .blur(radius: 90 * unit)
                }
                Circle()
                    .stroke(Color.white.opacity(monochrome ? 0.25 : 0.13), lineWidth: lineWidth)
                    .frame(width: diameter, height: diameter)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(ringStyle, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: diameter, height: diameter)
                    .shadow(color: BrandPalette.mint.opacity(monochrome || flat ? 0 : 0.45), radius: flat ? 0 : 24 * unit)
                BoltShape()
                    .fill(boltStyle)
                    .frame(width: 270 * unit, height: 500 * unit)
                    .shadow(color: .black.opacity(monochrome || flat ? 0 : 0.3), radius: flat ? 0 : 18 * unit, y: flat ? 0 : 8 * unit)
                    .scaleEffect(boltScale)
                    .opacity(boltOpacity)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private var ringStyle: AnyShapeStyle {
        if monochrome { return AnyShapeStyle(Color.white) }
        return AnyShapeStyle(AngularGradient(
            colors: [BrandPalette.mintLight, BrandPalette.mint, BrandPalette.green, BrandPalette.cyan, BrandPalette.mintLight],
            center: .center,
            angle: shimmer
        ))
    }

    private var boltStyle: AnyShapeStyle {
        if monochrome { return AnyShapeStyle(Color.white) }
        return AnyShapeStyle(LinearGradient(colors: [.white, Color(white: 0.93)], startPoint: .top, endPoint: .bottom))
    }
}

/// Lightning bolt in a 270 × 500 box.
struct BoltShape: Shape {
    func path(in rect: CGRect) -> Path {
        // Original artwork points (in the 1024 icon), relative to the bolt's bounding box origin (380, 264).
        let points: [CGPoint] = [
            CGPoint(x: 180, y: 0), CGPoint(x: 0, y: 280), CGPoint(x: 120, y: 280),
            CGPoint(x: 75, y: 500), CGPoint(x: 270, y: 200), CGPoint(x: 145, y: 200),
        ]
        let sx = rect.width / 270, sy = rect.height / 500
        var path = Path()
        path.addLines(points.map { CGPoint(x: rect.minX + $0.x * sx, y: rect.minY + $0.y * sy) })
        path.closeSubpath()
        return path
    }
}

/// Brand colours (fixed; the brand looks the same in light and dark mode).
enum BrandPalette {
    static let deep = Color(red: 0.024, green: 0.086, blue: 0.110)       // #06161C
    static let teal = Color(red: 0.043, green: 0.231, blue: 0.247)       // #0B3B3F
    static let green = Color(red: 0.078, green: 0.643, blue: 0.302)      // #14A44D
    static let forest = Color(red: 0.059, green: 0.420, blue: 0.333)     // #0F6B55
    static let mint = Color(red: 0.239, green: 0.863, blue: 0.518)       // #3DDC84
    static let mintLight = Color(red: 0.545, green: 0.961, blue: 0.710)  // #8BF5B5
    static let cyan = Color(red: 0.176, green: 0.831, blue: 0.749)       // #2DD4BF
    /// Solid colour of the static launch screen (matches the gradient's centre).
    static let launch = Color(red: 0.039, green: 0.165, blue: 0.180)     // #0A2A2E

    static var background: LinearGradient {
        LinearGradient(colors: [deep, teal, forest], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Full app icon artwork (used by the icon renderer).
struct AppIconArtwork: View {
    enum Variant {
        case standard
        case dark
        case tinted
    }

    var variant: Variant = .standard

    var body: some View {
        ZStack {
            switch variant {
            case .standard:
                BrandPalette.background
                RadialGradient(colors: [BrandPalette.mint.opacity(0.32), .clear], center: .init(x: 0.5, y: 0.46),
                               startRadius: 0, endRadius: 560)
                LinearGradient(colors: [.white.opacity(0.10), .clear], startPoint: .top, endPoint: .center)
            case .dark:
                Color.black
                RadialGradient(colors: [BrandPalette.mint.opacity(0.18), .clear], center: .center,
                               startRadius: 0, endRadius: 520)
            case .tinted:
                Color.black
            }
            BrandMark(monochrome: variant == .tinted)
        }
    }
}
