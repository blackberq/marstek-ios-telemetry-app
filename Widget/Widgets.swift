import MarstekFeatures
import MarstekKit
import SwiftUI
import WidgetKit

// MARK: - 1. Battery (SOC + power), Home Screen and Lock Screen

struct BatteryWidget: Widget {
    let kind = "MarstekBatteryWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: BatteryTimelineProvider()) { entry in
            BatteryWidgetView(entry: entry)
        }
        .configurationDisplayName("Battery")
        .description("State of charge and battery power.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct BatteryWidgetView: View {
    @Environment(\.widgetFamily) var environmentFamily
    let entry: BatteryEntry
    /// Lets the renderer tool draw a specific family outside WidgetKit.
    var familyOverride: WidgetFamily?
    private var family: WidgetFamily { familyOverride ?? environmentFamily }

    var body: some View {
        switch family {
        case .accessoryCircular:
            CircularAccessoryView(entry: entry)
                .containerBackground(for: .widget) { AccessoryWidgetBackground() }
                .widgetURL(URL(string: "marstek://overview"))
        case .accessoryRectangular:
            RectangularAccessoryView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
                .widgetURL(URL(string: "marstek://overview"))
        case .accessoryInline:
            InlineAccessoryView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
        case .systemMedium:
            BatteryMediumView(entry: entry).homeWidget(entry)
        default:
            BatterySmallView(entry: entry).homeWidget(entry)
        }
    }
}

struct BatterySmallView: View {
    let entry: BatteryEntry

    var body: some View {
        WidgetContent(entry: entry) { snapshot in
            VStack(spacing: 6) {
                WidgetHeader(entry: entry)
                SocRing(soc: snapshot.soc, lineWidth: 9, dimmed: entry.isStale) {
                    socLabel(snapshot.soc, size: 26)
                }
                .widgetAccentable()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if entry.isStale {
                    AgeLabel(entry: entry, timestamp: snapshot.timestamp)
                } else {
                    PowerLine(snapshot: snapshot)
                    if snapshot.chargingState != .charging, entry.runtime != nil {
                        RuntimeFooter(entry: entry, snapshot: snapshot)
                    }
                }
            }
        }
    }
}

struct BatteryMediumView: View {
    let entry: BatteryEntry

    var body: some View {
        WidgetContent(entry: entry, compact: false) { snapshot in
            let plan = entry.outagePlan().flatMap { $0.isKnown ? $0 : nil }
            HStack(spacing: 14) {
                SocRing(soc: snapshot.soc, lineWidth: 12, dimmed: entry.isStale) {
                    VStack(spacing: 0) {
                        socLabel(snapshot.soc, size: 30)
                        if let remaining = snapshot.remainingCapacityWh {
                            Text(Format.energy(remaining))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .widgetAccentable()
                .frame(width: 112, height: 112)

                VStack(alignment: .leading, spacing: 7) {
                    WidgetHeader(entry: entry)
                    // Power and grid first, then voltage and current when the battery reports them.
                    StatGrid(stats: entry.stats(snapshot), columns: 2, limit: 4, valueSize: 14)
                    Spacer(minLength: 0)
                    if !entry.isStale, let line = autonomyLine(snapshot, plan: plan) {
                        StatusCapsule(text: line,
                                      symbol: plan?.symbol ?? (snapshot.chargingState == .charging ? "bolt.badge.clock" : "hourglass"),
                                      tint: plan?.tint ?? (snapshot.chargingState == .charging ? Palette.charging : Palette.discharging))
                    } else {
                        AgeLabel(entry: entry, timestamp: snapshot.timestamp)
                    }
                }
                .opacity(entry.isStale ? 0.7 : 1)
            }
        }
    }
}

extension BatteryMediumView {
    /// "Full in 2 h" while charging, otherwise "Lasts 4 h at 430 W".
    func autonomyLine(_ snapshot: BatterySnapshot, plan: OutagePlan?) -> String? {
        if let plan {
            return [plan.title, plan.badge].compactMap { $0 }.joined(separator: " · ")
        }
        if snapshot.chargingState == .charging,
           let estimate = snapshot.timeEstimate(reservePercent: entry.reservePercent), estimate.kind == .untilFull {
            return String(localized: "Full in \(Format.duration(estimate.seconds))")
        }
        if let runtime = entry.runtime {
            // Short, to fit the capsule: "≈ 4 h 17 min · 430 W".
            return runtime.isAtReserve ? runtime.headline : "\(runtime.durationText) · \(Format.power(runtime.loadW))"
        }
        return entry.runtimeValue(snapshot)
    }
}

struct CircularAccessoryView: View {
    let entry: BatteryEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            Gauge(value: snapshot.socFraction ?? 0) {
                Image(systemName: snapshot.chargingState == .charging ? "bolt.fill" : "battery.75percent")
            } currentValueLabel: {
                Text(Format.percentNumber(snapshot.soc))
                    .font(.system(.title3, design: .rounded).weight(.semibold))
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .opacity(entry.isStale ? 0.5 : 1)
            .widgetAccentable()
        } else {
            Image(systemName: entry.status == .notConfigured ? "gearshape.fill" : "wifi.slash")
                .font(.title3)
        }
    }
}

struct RectangularAccessoryView: View {
    let entry: BatteryEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "bolt.batteryblock.fill")
                    Text(Format.percent(snapshot.soc))
                        .font(.system(.headline, design: .rounded))
                    if entry.isStale {
                        Image(systemName: "clock.badge.exclamationmark").font(.caption)
                    }
                }
                .widgetAccentable()
                if entry.isStale {
                    UpdatedText(timestamp: snapshot.timestamp)
                        .font(.caption)
                        .lineLimit(1)
                } else {
                    HStack(spacing: 3) {
                        Image(systemName: snapshot.chargingState.arrowSymbol)
                        Text(snapshot.chargingState == .idle ? snapshot.chargingState.label : Format.power(snapshot.batteryPowerW))
                        if snapshot.chargingState != .charging, let runtime = entry.runtime {
                            Text(verbatim: "· \(runtime.durationText)")
                        }
                    }
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                Gauge(value: snapshot.socFraction ?? 0) { EmptyView() }
                    .gaugeStyle(.accessoryLinearCapacity)
                    .opacity(entry.isStale ? 0.5 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Label("Venus", systemImage: "bolt.batteryblock.fill")
                    .font(.headline)
                    .widgetAccentable()
                Text(WidgetMessageView.title(for: entry))
                    .font(.caption)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct InlineAccessoryView: View {
    let entry: BatteryEntry

    var body: some View {
        if let snapshot = entry.snapshot {
            ViewThatFits {
                if snapshot.chargingState != .charging, let runtime = entry.runtime {
                    Label {
                        Text(verbatim: "\(Format.percent(snapshot.soc)) · \(runtime.durationText)")
                    } icon: {
                        Image(systemName: "hourglass")
                    }
                }
                Label {
                    Text(verbatim: "\(Format.percent(snapshot.soc)) · \(snapshot.chargingState == .idle ? snapshot.chargingState.label : Format.power(snapshot.batteryPowerW))")
                } icon: {
                    Image(systemName: snapshot.chargingState == .charging ? "bolt.fill" : "battery.75percent")
                }
                Label(Format.percent(snapshot.soc), systemImage: "battery.75percent")
            }
        } else {
            Label(WidgetMessageView.title(for: entry), systemImage: "bolt.batteryblock")
        }
    }
}

// MARK: - 2. Power flow

struct PowerFlowWidget: Widget {
    let kind = "MarstekPowerFlowWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: BatteryTimelineProvider()) { entry in
            PowerFlowWidgetView(entry: entry)
        }
        .configurationDisplayName("Power flow")
        .description("Where energy is going: grid, home and battery.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct PowerFlowWidgetView: View {
    @Environment(\.widgetFamily) var environmentFamily
    let entry: BatteryEntry
    /// Lets the renderer tool draw a specific family outside WidgetKit.
    var familyOverride: WidgetFamily?
    private var family: WidgetFamily { familyOverride ?? environmentFamily }

    var body: some View {
        WidgetContent(entry: entry, compact: family == .systemSmall) { snapshot in
            VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 10) {
                WidgetHeader(entry: entry, title: "Power flow", systemImage: "arrow.triangle.swap")
                if family == .systemSmall {
                    VStack(alignment: .leading, spacing: 7) {
                        if snapshot.meterConnected == true {
                            flowRow(symbol: "bolt.horizontal.fill", tint: Palette.meter, value: snapshot.meterPowerW,
                                    caption: snapshot.meterDirectionLabel)
                        }
                        flowRow(symbol: "powerplug.fill", tint: Palette.grid, value: snapshot.gridPowerW,
                                caption: snapshot.gridDirectionLabel)
                        flowRow(symbol: snapshot.chargingState.batterySymbol, tint: snapshot.chargingState.color,
                                value: snapshot.batteryPowerW, caption: snapshot.chargingState.label)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                } else {
                    HStack(spacing: 0) {
                        if snapshot.meterConnected == true {
                            node("Grid", symbol: "bolt.horizontal.fill", tint: Palette.meter, value: snapshot.meterPowerW,
                                 caption: snapshot.meterDirectionLabel)
                            arrow(snapshot.meterPowerW, tint: Palette.meter)
                        }
                        node("Home", symbol: "house.fill", tint: Palette.grid, value: snapshot.gridPowerW,
                             caption: snapshot.gridDirectionLabel)
                        arrow(snapshot.batteryPowerW, tint: snapshot.chargingState.color)
                        node("Battery", symbol: snapshot.chargingState.batterySymbol, tint: snapshot.chargingState.color,
                             value: snapshot.batteryPowerW, caption: Format.percent(snapshot.soc))
                    }
                    .frame(maxHeight: .infinity)
                }
                if family != .systemSmall || entry.isStale {
                    RuntimeFooter(entry: entry, snapshot: snapshot)
                }
            }
            .opacity(entry.isStale ? 0.7 : 1)
        }
        .homeWidget(entry)
    }

    private func flowRow(symbol: String, tint: Color, value: Double?, caption: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .background(tint.opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 0) {
                Text(Format.power(value))
                    .font(.metric(14))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func node(_ title: LocalizedStringKey, symbol: String, tint: Color, value: Double?, caption: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tint.opacity(0.15), in: Circle())
                .widgetAccentable()
            Text(Format.power(value))
                .font(.metric(13))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    private func arrow(_ watts: Double?, tint: Color) -> some View {
        let direction: String
        if let watts, abs(watts) >= ChargingState.idleThreshold {
            direction = watts > 0 ? "chevron.forward.2" : "chevron.backward.2"
        } else {
            direction = "minus"
        }
        return Image(systemName: direction)
            .font(.caption.weight(.heavy))
            .foregroundStyle(tint.opacity(0.8))
            .padding(.bottom, 30)
    }
}

// MARK: - 3. Energy today

struct EnergyTodayWidget: Widget {
    let kind = "MarstekEnergyTodayWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: BatteryTimelineProvider()) { entry in
            EnergyTodayWidgetView(entry: entry)
        }
        .configurationDisplayName("Energy today")
        .description("Energy charged and discharged today.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

struct EnergyTodayWidgetView: View {
    @Environment(\.widgetFamily) var environmentFamily
    let entry: BatteryEntry
    /// Lets the renderer tool draw a specific family outside WidgetKit.
    var familyOverride: WidgetFamily?
    private var family: WidgetFamily { familyOverride ?? environmentFamily }

    private var totals: EnergyTotals { entry.today ?? EnergyTotals() }

    var body: some View {
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label("Today", systemImage: "calendar")
                    .font(.headline)
                    .widgetAccentable()
                Label(Format.energy(totals.chargedWh), systemImage: "arrow.down.to.line")
                    .font(.caption)
                Label(Format.energy(totals.dischargedWh), systemImage: "arrow.up.to.line")
                    .font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .containerBackground(for: .widget) { Color.clear }
            .widgetURL(URL(string: "marstek://statistics"))
        case .systemMedium:
            WidgetContent(entry: entry, compact: false) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    WidgetHeader(entry: entry, title: "Energy today", systemImage: "calendar")
                    HStack(spacing: 10) {
                        bigFigure("Charged", value: totals.chargedWh, tint: Palette.charging, symbol: "arrow.down.to.line")
                        bigFigure("Discharged", value: totals.dischargedWh, tint: Palette.discharging, symbol: "arrow.up.to.line")
                        if totals.meterImportWh != nil {
                            bigFigure("From grid", value: totals.meterImportWh, tint: Palette.meter, symbol: "arrow.down.right")
                        }
                    }
                    Spacer(minLength: 0)
                    if let share = totals.batteryShare {
                        ShareStrip(share: share)
                    } else {
                        RatioStrip(charged: totals.chargedWh, discharged: totals.dischargedWh)
                    }
                }
            }
            .homeWidget(entry, link: "statistics")
        default:
            WidgetContent(entry: entry) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    WidgetHeader(entry: entry, title: "Today", systemImage: "calendar")
                    Spacer(minLength: 0)
                    bigFigure("Charged", value: totals.chargedWh, tint: Palette.charging, symbol: "arrow.down.to.line")
                    bigFigure("Discharged", value: totals.dischargedWh, tint: Palette.discharging, symbol: "arrow.up.to.line")
                    RatioStrip(charged: totals.chargedWh, discharged: totals.dischargedWh)
                }
            }
            .homeWidget(entry, link: "statistics")
        }
    }

    private func bigFigure(_ title: LocalizedStringKey, value: Double?, tint: Color, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(title, systemImage: symbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
            Text(Format.energy(value))
                .font(.metric(18))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Two-colour bar: charged vs discharged.
private struct RatioStrip: View {
    let charged: Double
    let discharged: Double

    var body: some View {
        GeometryReader { proxy in
            let total = max(charged + discharged, 1)
            HStack(spacing: 2) {
                Capsule().fill(Palette.charging).frame(width: max(4, proxy.size.width * charged / total))
                Capsule().fill(Palette.discharging)
            }
        }
        .frame(height: 6)
        .widgetAccentable()
    }
}

private struct ShareStrip: View {
    let share: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Battery share of home demand").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Text(Format.ratio(share)).font(.metric(13)).foregroundStyle(Palette.charging)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.meter.opacity(0.25))
                    Capsule().fill(Palette.charging).frame(width: proxy.size.width * share)
                }
            }
            .frame(height: 6)
        }
    }
}

// MARK: - 4. Battery health

struct BatteryHealthWidget: Widget {
    let kind = "MarstekHealthWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: BatteryTimelineProvider()) { entry in
            BatteryHealthWidgetView(entry: entry)
        }
        .configurationDisplayName("Battery health")
        .description("Voltage, current, temperature and signal.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct BatteryHealthWidgetView: View {
    @Environment(\.widgetFamily) var environmentFamily
    let entry: BatteryEntry
    /// Lets the renderer tool draw a specific family outside WidgetKit.
    var familyOverride: WidgetFamily?
    private var family: WidgetFamily { familyOverride ?? environmentFamily }

    var body: some View {
        WidgetContent(entry: entry, compact: family == .systemSmall) { snapshot in
            VStack(alignment: .leading, spacing: 7) {
                WidgetHeader(entry: entry, title: "Health", systemImage: "heart.text.square.fill")
                if family == .systemSmall {
                    StatGrid(stats: healthStats(snapshot, compact: true), columns: 2, limit: 4, valueSize: 13)
                } else {
                    StatGrid(stats: healthStats(snapshot), columns: 3, limit: 6, valueSize: 14)
                }
                Spacer(minLength: 0)
            }
            .opacity(entry.isStale ? 0.7 : 1)
        }
        .homeWidget(entry, link: "telemetry")
    }

    /// Voltage and current first, then the rest that is known. `compact` (small widget) leaves out
    /// the runtime, which is too long for a quarter tile.
    private func healthStats(_ snapshot: BatterySnapshot, compact: Bool = false) -> [WidgetStat] {
        var stats = entry.electricalStats(snapshot)
        if snapshot.temperatureC != nil {
            stats.append(WidgetStat(symbol: "thermometer.medium", tint: Palette.thermal, title: "Temperature",
                                    value: Format.temperature(snapshot.temperatureC)))
        }
        if !compact {
            stats.append(WidgetStat(symbol: "hourglass", tint: Palette.discharging, title: "Runtime",
                                    value: entry.runtimeText(snapshot)))
        }
        if let rssi = snapshot.wifiRSSI {
            stats.append(WidgetStat(symbol: "wifi", tint: Palette.network, title: "Wi‑Fi", value: "\(rssi) dBm"))
        }
        if let cycles = snapshot.cycleEstimate {
            stats.append(WidgetStat(symbol: "arrow.triangle.2.circlepath", tint: .teal, title: "Cycles",
                                    value: Format.number(cycles, digits: 0)))
        }
        if let remaining = snapshot.remainingCapacityWh {
            stats.append(WidgetStat(symbol: "battery.75percent", tint: Palette.soc(snapshot.soc), title: "Stored",
                                    value: Format.energy(remaining)))
        }
        return stats
    }
}

// MARK: - 5. Overview (chart)

struct OverviewWidget: Widget {
    let kind = "MarstekOverviewWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: BatteryTimelineProvider()) { entry in
            OverviewWidgetView(entry: entry)
        }
        .configurationDisplayName("Overview")
        .description("Battery status with the last 24 hours of charge.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct OverviewWidgetView: View {
    @Environment(\.widgetFamily) var environmentFamily
    let entry: BatteryEntry
    /// Lets the renderer tool draw a specific family outside WidgetKit.
    var familyOverride: WidgetFamily?
    private var family: WidgetFamily { familyOverride ?? environmentFamily }

    var body: some View {
        WidgetContent(entry: entry, compact: false) { snapshot in
            if family == .systemLarge {
                large(snapshot)
            } else {
                medium(snapshot)
            }
        }
        .homeWidget(entry, link: "statistics")
    }

    private var range: ClosedRange<Date> { entry.date.addingTimeInterval(-86_400)...entry.date }

    private func medium(_ snapshot: BatterySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                WidgetHeader(entry: entry, title: "Last 24 hours", systemImage: "chart.xyaxis.line")
                socLabel(snapshot.soc, size: 22)
                    .fixedSize()
            }
            chart(compact: true)
            HStack {
                PowerLine(snapshot: snapshot, font: .metric(13))
                Spacer()
                RuntimeFooter(entry: entry, snapshot: snapshot)
            }
        }
    }

    private func large(_ snapshot: BatterySnapshot) -> some View {
        let plan = entry.outagePlan()
        return VStack(alignment: .leading, spacing: 9) {
            WidgetHeader(entry: entry)
            HStack(spacing: 14) {
                SocRing(soc: snapshot.soc, lineWidth: 12, dimmed: entry.isStale) {
                    VStack(spacing: 0) {
                        socLabel(snapshot.soc, size: 28)
                        if let remaining = snapshot.remainingCapacityWh {
                            Text(Format.energy(remaining))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .widgetAccentable()
                .frame(width: 104, height: 104)
                StatGrid(stats: entry.stats(snapshot), columns: 2, limit: 4, valueSize: 14)
            }
            .fixedSize(horizontal: false, vertical: true)
            if !entry.isStale {
                runtimeRow(snapshot)
            }
            if let plan {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Image(systemName: plan.symbol)
                            .foregroundStyle(plan.tint)
                        Text([plan.title, plan.badge].compactMap { $0 }.joined(separator: " · "))
                            .fontWeight(.semibold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 6)
                        Text(plan.nextEventText)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .font(.caption)
                    OutageBar(plan: plan, now: entry.date, height: 6)
                }
            }
            chart(compact: false)
                .frame(minHeight: 56, maxHeight: .infinity)
            if let today = entry.today {
                HStack(spacing: 6) {
                    todayFigure("Charged today", today.chargedWh, Palette.charging)
                    todayFigure("Discharged today", today.dischargedWh, Palette.discharging)
                    if let share = today.batteryShare {
                        todayTile("Battery share", Format.ratio(share), Palette.meter)
                    }
                }
            }
            AgeLabel(entry: entry, timestamp: snapshot.timestamp)
        }
        .opacity(entry.isStale ? 0.75 : 1)
    }

    /// "⌛ ≈ 3 h 15 min   820 W · current discharge".
    private func runtimeRow(_ snapshot: BatterySnapshot) -> some View {
        HStack(spacing: 8) {
            StatusCapsule(text: entry.runtimeText(snapshot),
                          symbol: entry.runtime?.isAtReserve == true ? "battery.0percent" : "hourglass",
                          tint: entry.runtime == nil ? Palette.idle : Palette.discharging)
                .fixedSize()
            Text(entry.runtimeDetail ?? String(localized: "Runtime at current load"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    @ViewBuilder
    private func chart(compact: Bool) -> some View {
        if DashboardSummary.isChartable(entry.series) {
            SocHistoryChart(samples: entry.series, range: range, compact: compact)
                .widgetAccentable()
                .frame(maxHeight: .infinity)
        } else {
            Text("History appears after a few refreshes.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func todayFigure(_ title: LocalizedStringKey, _ wattHours: Double, _ tint: Color) -> some View {
        todayTile(title, Format.energy(wattHours), tint)
    }

    private func todayTile(_ title: LocalizedStringKey, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
            Text(value).font(.metric(14)).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Previews

extension BatteryEntry {
    static let previewLive = BatteryEntry.placeholder
    static let previewDischarging = BatteryEntry(date: .now, snapshot: .sample(.discharging), status: .live)
        .decorated(with: MockProfile.history(days: 1, until: .now))
    static let previewLow = BatteryEntry(date: .now, snapshot: .sample(.lowBattery), status: .live)
    static let previewStale = BatteryEntry(
        date: .now,
        snapshot: .sample(.discharging, at: .now.addingTimeInterval(-42 * 60)),
        status: .stale(.timeout),
        series: BatteryEntry.placeholder.series
    )
    static let previewNotConfigured = BatteryEntry(date: .now, snapshot: nil, status: .notConfigured)
    static let previewOffline = BatteryEntry(date: .now, snapshot: nil, status: .unavailable(.networkUnavailable("no route")))
}

#Preview("Battery S", as: .systemSmall) {
    BatteryWidget()
} timeline: {
    BatteryEntry.previewLive
    BatteryEntry.previewDischarging
    BatteryEntry.previewLow
    BatteryEntry.previewStale
    BatteryEntry.previewNotConfigured
    BatteryEntry.previewOffline
}

#Preview("Battery M", as: .systemMedium) {
    BatteryWidget()
} timeline: {
    BatteryEntry.previewLive
    BatteryEntry.previewStale
    BatteryEntry.previewOffline
}

#Preview("Circular", as: .accessoryCircular) {
    BatteryWidget()
} timeline: {
    BatteryEntry.previewLive
    BatteryEntry.previewStale
    BatteryEntry.previewNotConfigured
}

#Preview("Rectangular", as: .accessoryRectangular) {
    BatteryWidget()
} timeline: {
    BatteryEntry.previewLive
    BatteryEntry.previewStale
    BatteryEntry.previewOffline
}

#Preview("Inline", as: .accessoryInline) {
    BatteryWidget()
} timeline: {
    BatteryEntry.previewLive
    BatteryEntry.previewNotConfigured
}

#Preview("Power flow M", as: .systemMedium) {
    PowerFlowWidget()
} timeline: {
    BatteryEntry.previewLive
    BatteryEntry.previewDischarging
    BatteryEntry.previewStale
}

#Preview("Power flow S", as: .systemSmall) {
    PowerFlowWidget()
} timeline: {
    BatteryEntry.previewLive
    BatteryEntry.previewOffline
}

#Preview("Energy S", as: .systemSmall) {
    EnergyTodayWidget()
} timeline: {
    BatteryEntry.previewLive
    BatteryEntry.previewNotConfigured
}

#Preview("Energy M", as: .systemMedium) {
    EnergyTodayWidget()
} timeline: {
    BatteryEntry.previewLive
    BatteryEntry.previewStale
}

#Preview("Health M", as: .systemMedium) {
    BatteryHealthWidget()
} timeline: {
    BatteryEntry.previewLive
    BatteryEntry.previewStale
}

#Preview("Overview L", as: .systemLarge) {
    OverviewWidget()
} timeline: {
    BatteryEntry.previewLive
    BatteryEntry.previewStale
    BatteryEntry.previewNotConfigured
}
