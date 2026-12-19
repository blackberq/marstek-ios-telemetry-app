import MarstekFeatures
import MarstekKit
import SwiftUI
import UIKit

/// Writes PNGs into the app's Documents folder; render.sh copies them out.
@main
struct RendererApp: App {
    init() {
        Task { @MainActor in
            Renderer.brand()
            Renderer.widgetGallery()
            print("RENDER-DONE")
        }
    }

    var body: some Scene { WindowGroup { Text(verbatim: "Rendering…") } }
}

@MainActor
enum Renderer {
    static let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    static func write<V: View>(_ view: V, name: String, scale: CGFloat, opaque: Bool = true) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        renderer.isOpaque = opaque
        guard let image = renderer.uiImage, let data = image.pngData() else { return }
        try? data.write(to: output.appendingPathComponent(name))
    }

    static func brand() {
        write(AppIconArtwork(variant: .standard).frame(width: 1024, height: 1024), name: "AppIcon.png", scale: 1)
        write(AppIconArtwork(variant: .dark).frame(width: 1024, height: 1024), name: "AppIcon-Dark.png", scale: 1)
        write(AppIconArtwork(variant: .tinted).frame(width: 1024, height: 1024), name: "AppIcon-Tinted.png", scale: 1)
        let size = SplashView_markSize
        for scale in [1, 2, 3] {
            write(BrandMark().frame(width: size, height: size), name: "LaunchMark@\(scale)x.png",
                  scale: CGFloat(scale), opaque: false)
        }
    }

    /// Every widget family in its main states, light and dark.
    static func widgetGallery() {
        let entries: [BatteryEntry] = [.previewLive, .previewDischarging, .previewOutageShort, .previewStale, .previewOffline]
        for scheme in [ColorScheme.light, .dark] {
            let sheet = VStack(alignment: .leading, spacing: 18) {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .top, spacing: 16) {
                        tile(BatterySmallView(entry: entry), 170, 170, entry)
                        tile(BatteryMediumView(entry: entry), 364, 170, entry)
                        tile(PowerFlowWidgetView(entry: entry, familyOverride: .systemSmall), 170, 170, entry)
                        tile(PowerFlowWidgetView(entry: entry, familyOverride: .systemMedium), 364, 170, entry)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        tile(EnergyTodayWidgetView(entry: entry, familyOverride: .systemSmall), 170, 170, entry)
                        tile(EnergyTodayWidgetView(entry: entry, familyOverride: .systemMedium), 364, 170, entry)
                        tile(BatteryHealthWidgetView(entry: entry, familyOverride: .systemSmall), 170, 170, entry)
                        tile(BatteryHealthWidgetView(entry: entry, familyOverride: .systemMedium), 364, 170, entry)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        tile(OverviewWidgetView(entry: entry, familyOverride: .systemLarge), 364, 382, entry)
                        tile(OverviewWidgetView(entry: entry, familyOverride: .systemMedium), 364, 170, entry)
                        VStack(alignment: .leading, spacing: 10) {
                            CircularAccessoryView(entry: entry).frame(width: 72, height: 72)
                                .background(Circle().fill(Color.gray.opacity(0.25)))
                            RectangularAccessoryView(entry: entry).frame(width: 172, height: 76)
                                .padding(6).background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.15)))
                            InlineAccessoryView(entry: entry).frame(width: 230, alignment: .leading)
                        }
                    }
                    HStack(alignment: .top, spacing: 16) {
                        tile(OutageSmallView(entry: entry), 170, 170, entry)
                        tile(OutageMediumView(entry: entry), 364, 170, entry)
                        OutageRectangularView(entry: entry).frame(width: 172, height: 76)
                            .padding(6).background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.15)))
                    }
                    Divider()
                }
            }
            .padding(20)
            .background(scheme == .dark ? Color.black : Color(white: 0.9))
            .environment(\.colorScheme, scheme)
            write(sheet, name: "widgets-\(scheme == .dark ? "dark" : "light").png", scale: 1.5)
        }
    }

    static func tile<V: View>(_ view: V, _ width: CGFloat, _ height: CGFloat, _ entry: BatteryEntry) -> some View {
        view.padding(16)
            .frame(width: width, height: height)
            .background(WidgetCanvas(entry: entry))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Same size the splash uses (kept in sync with `SplashView.markSize`).
let SplashView_markSize: CGFloat = 220
