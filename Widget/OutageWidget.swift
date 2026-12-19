import MarstekFeatures
import MarstekKit
import SwiftUI
import WidgetKit

// MARK: - 6. Power outage ("will it last until the power is back?")

struct OutageWidget: Widget {
    let kind = "MarstekOutageWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: BatteryTimelineProvider()) { entry in
            OutageWidgetView(entry: entry)
        }
        .configurationDisplayName("Power outage")
        .description("When the battery runs out and whether it lasts until the power is back.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

struct OutageWidgetView: View {
    @Environment(\.widgetFamily) var environmentFamily
    let entry: BatteryEntry
    /// Lets the renderer tool draw a specific family outside WidgetKit.
    var familyOverride: WidgetFamily?
    private var family: WidgetFamily { familyOverride ?? environmentFamily }

    var body: some View {
        switch family {
        case .accessoryRectangular:
            OutageRectangularView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
                .widgetURL(URL(string: "marstek://overview"))
        case .systemMedium:
            OutageMediumView(entry: entry).homeWidget(entry)
        default:
            OutageSmallView(entry: entry).homeWidget(entry)
        }
    }
}

/// Big clock time: when the battery runs out, or "✓" when it lasts.
private struct OutageHeadline: View {
    let entry: BatteryEntry
    let snapshot: BatterySnapshot
    let plan: OutagePlan?
    var size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(caption)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let empty = emptyAt {
                Text(Format.time(empty))
                    .font(.metric(size, weight: .bold))
                    .foregroundStyle(plan?.runsShort == true ? Palette.warning : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            } else {
                Text(entry.runtimeText(snapshot))
                    .font(.metric(size * 0.55, weight: .bold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
    }

    private var emptyAt: Date? {
        if let plan { return plan.emptyAt }
        return entry.emptyAt(snapshot)
    }

    private var caption: LocalizedStringKey {
        if let runtime = entry.runtime, runtime.isAtReserve { return "Reserve reached" }
        return emptyAt == nil ? "Runtime" : "Runs out at"
    }
}

struct OutageSmallView: View {
    let entry: BatteryEntry

    var body: some View {
        WidgetContent(entry: entry) { snapshot in
            let plan = entry.outagePlan()
            VStack(alignment: .leading, spacing: 6) {
                WidgetHeader(entry: entry, title: "Outage", systemImage: "bolt.slash.fill")
                Spacer(minLength: 0)
                OutageHeadline(entry: entry, snapshot: snapshot, plan: plan, size: 34)
                if let plan {
                    if let badge = plan.badge {
                        Label(badge, systemImage: plan.symbol)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(plan.tint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    OutageBar(plan: plan, now: entry.date, height: 6)
                    Text(plan.nextEventText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else if entry.published?.isEmergency(at: entry.date) == true {
                    Label("Emergency shutdowns", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Palette.warning)
                        .lineLimit(2)
                } else {
                    Text("No outage scheduled")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .opacity(entry.isStale ? 0.7 : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct OutageMediumView: View {
    let entry: BatteryEntry

    var body: some View {
        WidgetContent(entry: entry, compact: false) { snapshot in
            let plan = entry.outagePlan()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    WidgetHeader(entry: entry, title: "Outage", systemImage: "bolt.slash.fill")
                    if let plan, let badge = plan.badge {
                        Text(badge.uppercased())
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(plan.tint)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                HStack(alignment: .lastTextBaseline) {
                    OutageHeadline(entry: entry, snapshot: snapshot, plan: plan, size: 40)
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(verbatim: "\(Format.percent(snapshot.soc)) · \(Format.power(snapshot.batteryPowerW, signed: true))")
                            .font(.metric(15))
                            .foregroundStyle(snapshot.chargingState.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        if let runtime = entry.runtime, !runtime.isAtReserve {
                            Text(runtime.durationText)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                if let plan {
                    OutageBar(plan: plan, now: entry.date)
                    HStack(alignment: .firstTextBaseline) {
                        Text(plan.advice ?? plan.scheduleText(label: entry.outage.displayLabel))
                            .foregroundStyle(plan.advice == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 8)
                        Text(plan.nextEventText)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .font(.caption2)
                } else {
                    Spacer(minLength: 0)
                    HStack {
                        if entry.published?.isEmergency(at: entry.date) == true {
                            Label("Emergency shutdowns: the schedule doesn't apply.", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(Palette.warning)
                                .lineLimit(2)
                        } else {
                            Text(entry.outage.isActive ? "No outage in the next 24 hours" : "Add your outage schedule in Settings.")
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        if entry.isStale { AgeLabel(entry: entry, timestamp: snapshot.timestamp) }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            .opacity(entry.isStale ? 0.7 : 1)
        }
    }
}

struct OutageRectangularView: View {
    let entry: BatteryEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            let plan = entry.outagePlan()
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: plan?.runsShort == true ? "exclamationmark.triangle.fill" : "bolt.slash.fill")
                    if let plan, let empty = plan.emptyAt, plan.runsShort {
                        Text("Empty at \(Format.time(empty))")
                    } else if let plan, case .lasts = plan.verdict {
                        Text("Lasts until \(Format.time(plan.powerReturnsAt))")
                    } else if let empty = entry.emptyAt(snapshot) {
                        Text("Empty at \(Format.time(empty))")
                    } else {
                        Text(Format.percent(snapshot.soc))
                    }
                }
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .widgetAccentable()
                Text(plan.map { [$0.nextEventText, $0.badge].compactMap { $0 }.joined(separator: " · ") }
                     ?? "\(Format.percent(snapshot.soc)) · \(Format.power(snapshot.batteryPowerW, signed: true))")
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let plan {
                    OutageBar(plan: plan, now: entry.date, height: 5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(entry.isStale ? 0.6 : 1)
        } else {
            Label(WidgetMessageView.title(for: entry), systemImage: "bolt.slash.fill")
                .font(.caption)
        }
    }
}

// MARK: - Previews

extension BatteryEntry {
    /// 13:25, 64 %, −820 W, outage 12:00–17:00: runs out at ~16:24.
    static let previewOutageShort: BatteryEntry = {
        let calendar = Calendar.current
        let now = calendar.date(bySettingHour: 13, minute: 25, second: 0, of: .now) ?? .now
        var snapshot = BatterySnapshot.sample(.discharging, at: now)
        snapshot.soc = 64
        snapshot.batteryPowerW = -820
        return BatteryEntry(date: now, snapshot: snapshot, status: .live,
                            outage: OutageSchedule(isEnabled: true,
                                                   windows: [OutageWindow(start: (12, 0), end: (17, 0))],
                                                   label: "Group 19.1"))
            .decorated(with: [])
    }()
}

#Preview("Outage S", as: .systemSmall) {
    OutageWidget()
} timeline: {
    BatteryEntry.previewOutageShort
    BatteryEntry.previewDischarging
}

#Preview("Outage M", as: .systemMedium) {
    OutageWidget()
} timeline: {
    BatteryEntry.previewOutageShort
    BatteryEntry.previewDischarging
}

#Preview("Outage rectangular", as: .accessoryRectangular) {
    OutageWidget()
} timeline: {
    BatteryEntry.previewOutageShort
}
