import MarstekFeatures
import MarstekKit
import SwiftUI
import WidgetKit

/// Background shared by all Home Screen widgets: card colour with a soft state-coloured glow.
struct WidgetCanvas: View {
    let entry: BatteryEntry

    var body: some View {
        ZStack {
            Palette.widgetBackground
            if let snapshot = entry.snapshot, !entry.isStale {
                RadialGradient(colors: [snapshot.chargingState.color.opacity(0.18), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 240)
            }
        }
    }
}

/// Wraps a widget body: renders the "set up / offline" state when there's no snapshot.
struct WidgetContent<Content: View>: View {
    let entry: BatteryEntry
    var compact = true
    @ViewBuilder var content: (BatterySnapshot) -> Content

    var body: some View {
        if let snapshot = entry.snapshot {
            content(snapshot)
        } else {
            WidgetMessageView(entry: entry, compact: compact)
        }
    }
}

struct WidgetHeader: View {
    let entry: BatteryEntry
    var title: LocalizedStringKey = "Venus"
    var systemImage = "bolt.batteryblock.fill"

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .foregroundStyle(entry.isStale ? Palette.idle : (entry.snapshot?.chargingState.color ?? Palette.idle))
            Text(title)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if entry.isStale {
                Image(systemName: "clock.badge.exclamationmark")
                    .foregroundStyle(Palette.discharging)
            }
        }
        .font(.caption.weight(.semibold))
        .widgetAccentable()
    }
}

func socLabel(_ soc: Double?, size: CGFloat) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 1) {
        Text(Format.percentNumber(soc))
            .font(.metric(size, weight: .bold))
        Text(verbatim: "%")
            .font(.metric(size * 0.5, weight: .semibold))
            .foregroundStyle(.secondary)
    }
    .minimumScaleFactor(0.7)
    .lineLimit(1)
}

struct PowerLine: View {
    let snapshot: BatterySnapshot
    var font: Font = .metric(15)

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: snapshot.chargingState.arrowSymbol)
                .font(.caption.weight(.heavy))
            Text(snapshot.chargingState == .idle ? snapshot.chargingState.label : Format.power(snapshot.batteryPowerW))
                .font(font)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(snapshot.chargingState.color)
    }
}

extension BatteryEntry {
    /// How long the battery lasts at the current consumption: "≈ 4 h 20 min"; "Not discharging"
    /// when nothing draws from it and no load is known; nil without anything to say.
    func runtimeValue(_ snapshot: BatterySnapshot) -> String? {
        if let runtime { return runtime.durationText }
        guard snapshot.batteryPowerW != nil, snapshot.chargingState != .discharging else { return nil }
        return String(localized: "Not discharging")
    }

    /// `runtimeValue`, or "—" where a value is always shown.
    func runtimeText(_ snapshot: BatterySnapshot) -> String {
        runtimeValue(snapshot) ?? "—"
    }

    /// When the battery runs out at the current consumption (not while charging or at the reserve).
    func emptyAt(_ snapshot: BatterySnapshot) -> Date? {
        guard let runtime, !runtime.isAtReserve, snapshot.chargingState != .charging else { return nil }
        return snapshot.emptyAt(runtime)
    }

    /// "430 W · current discharge" under the runtime, when there is an estimate.
    var runtimeDetail: String? { runtime.flatMap { $0.isAtReserve ? nil : $0.detailText } }
}

/// Footer of medium widgets: the runtime at the current consumption while the data is fresh,
/// the update time when it is stale.
struct RuntimeFooter: View {
    let entry: BatteryEntry
    let snapshot: BatterySnapshot

    var body: some View {
        if entry.isStale {
            AgeLabel(entry: entry, timestamp: snapshot.timestamp)
        } else {
            HStack(spacing: 3) {
                Image(systemName: entry.runtime?.isAtReserve == true ? "battery.0percent" : "hourglass")
                Text(entry.runtimeText(snapshot))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(entry.runtime == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.discharging))
        }
    }
}

/// Compact labelled value with a badge.
struct WidgetMetric: View {
    let symbol: String
    let tint: Color
    let title: LocalizedStringKey
    let value: String
    var badgeSize: CGFloat = 22

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: badgeSize * 0.5, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: badgeSize, height: badgeSize)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: badgeSize * 0.28, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(value)
                    .font(.metric(15))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
    }
}

/// "Updated 12:11" (with the date when older than today). Absolute time stays correct however
/// long WidgetKit waits before the next reload.
struct UpdatedText: View {
    let timestamp: Date

    var body: some View {
        if Calendar.current.isDateInToday(timestamp) {
            Text("Updated \(timestamp, format: .dateTime.hour().minute())")
        } else {
            Text("Updated \(timestamp, format: .dateTime.day().month(.abbreviated).hour().minute())")
        }
    }
}

struct AgeLabel: View {
    let entry: BatteryEntry
    let timestamp: Date

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "clock")
            UpdatedText(timestamp: timestamp)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .font(.caption2.weight(entry.isStale ? .semibold : .regular))
        .foregroundStyle(entry.isStale ? Palette.discharging : .secondary)
    }
}

struct WidgetMessageView: View {
    let entry: BatteryEntry
    let compact: Bool

    static func title(for entry: BatteryEntry) -> String {
        switch entry.status {
        case .notConfigured: return MarstekError.notConfigured.shortMessage
        case .unavailable(let error): return error.shortMessage
        case .stale(let error): return error?.shortMessage ?? String(localized: "Data unavailable")
        case .live: return String(localized: "No data yet")
        }
    }

    private var symbol: String {
        switch entry.status {
        case .notConfigured: return "gearshape.fill"
        case .unavailable(.networkUnavailable), .unavailable(.timeout): return "wifi.slash"
        case .unavailable(.localNetworkDenied): return "lock.shield"
        default: return "exclamationmark.triangle.fill"
        }
    }

    private var subtitle: LocalizedStringKey {
        switch entry.status {
        case .notConfigured: return "Enter your battery's IP address."
        case .unavailable(.timeout), .unavailable(.networkUnavailable): return "Connect to your home Wi‑Fi."
        case .unavailable(.localNetworkDenied): return "Allow Local Network for Venus."
        default: return "Tap to open the app."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            WidgetHeader(entry: entry)
            Spacer(minLength: 0)
            Image(systemName: symbol)
                .font(.system(size: compact ? 26 : 30, weight: .semibold))
                .foregroundStyle(entry.status == .notConfigured ? Palette.charging : Palette.discharging)
                .symbolRenderingMode(.hierarchical)
            Text(Self.title(for: entry))
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

extension View {
    /// Standard Home Screen widget chrome.
    func homeWidget(_ entry: BatteryEntry, link: String = "overview") -> some View {
        containerBackground(for: .widget) { WidgetCanvas(entry: entry) }
            .widgetURL(URL(string: "marstek://\(link)"))
    }
}

// MARK: - Stat tiles

/// One value for a stat tile.
struct WidgetStat: Identifiable {
    var id: String { symbol + value }
    let symbol: String
    let tint: Color
    let title: LocalizedStringKey
    let value: String
}

extension BatteryEntry {
    /// The battery's live figures in display order. Values the battery doesn't report are left
    /// out, so tiles never show an empty "—".
    func stats(_ snapshot: BatterySnapshot) -> [WidgetStat] {
        var stats: [WidgetStat] = []
        if snapshot.batteryPowerW != nil {
            stats.append(WidgetStat(symbol: snapshot.chargingState.arrowSymbol, tint: snapshot.chargingState.color,
                                    title: LocalizedStringKey(snapshot.chargingState.label),
                                    value: Format.power(snapshot.batteryPowerW)))
        }
        if snapshot.gridPowerW != nil {
            stats.append(WidgetStat(symbol: "powerplug.fill", tint: Palette.grid, title: "Grid port",
                                    value: Format.power(snapshot.gridPowerW)))
        }
        stats += electricalStats(snapshot)
        if snapshot.temperatureC != nil {
            stats.append(WidgetStat(symbol: "thermometer.medium", tint: Palette.thermal, title: "Temperature",
                                    value: Format.temperature(snapshot.temperatureC)))
        }
        if let remaining = snapshot.remainingCapacityWh {
            stats.append(WidgetStat(symbol: "battery.75percent", tint: Palette.soc(snapshot.soc), title: "Stored",
                                    value: Format.energy(remaining)))
        }
        return stats
    }

    /// Voltage and current, when the battery reports them.
    func electricalStats(_ snapshot: BatterySnapshot) -> [WidgetStat] {
        var stats: [WidgetStat] = []
        if snapshot.batteryVoltageV != nil {
            stats.append(WidgetStat(symbol: "bolt.fill", tint: Palette.electric, title: "Voltage",
                                    value: Format.voltage(snapshot.batteryVoltageV)))
        }
        if snapshot.batteryCurrentA != nil {
            stats.append(WidgetStat(symbol: "waveform.path", tint: Palette.electric, title: "Current",
                                    value: Format.current(snapshot.batteryCurrentA)))
        }
        return stats
    }
}

/// A tinted tile: icon and caption over the value.
struct StatTile: View {
    let stat: WidgetStat
    var valueSize: CGFloat = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 3) {
                Image(systemName: stat.symbol)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(stat.tint)
                    .widgetAccentable()
                Text(stat.title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Text(stat.value)
                .font(.metric(valueSize))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(stat.tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Tiles in a grid of `columns`, at most `limit` of them.
struct StatGrid: View {
    let stats: [WidgetStat]
    var columns = 2
    var limit = 4
    var valueSize: CGFloat = 15

    var body: some View {
        let shown = Array(stats.prefix(limit))
        let rows = stride(from: 0, to: shown.count, by: columns).map { Array(shown[$0..<min($0 + columns, shown.count)]) }
        Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(row) { StatTile(stat: $0, valueSize: valueSize) }
                    // Keep the last row's tiles the same width as the others.
                    ForEach(0..<(columns - row.count), id: \.self) { _ in Color.clear.gridCellUnsizedAxes(.vertical) }
                }
            }
        }
    }
}

/// A short status line in a tinted capsule ("≈ 3 h 15 min", "Empty at 16:24 · Short by 20 min").
struct StatusCapsule: View {
    let text: String
    let symbol: String
    let tint: Color

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.13), in: Capsule())
    }
}
