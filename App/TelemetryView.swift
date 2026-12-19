import MarstekFeatures
import MarstekKit
import SwiftUI

/// Every value the battery reports, grouped like the iOS Settings app.
struct TelemetryView: View {
    @Environment(BatteryMonitor.self) private var monitor
    @Environment(SettingsRepository.self) private var settings
    @Environment(OutageScheduleRepository.self) private var outages
    @Environment(HistoryRepository.self) private var history

    var body: some View {
        NavigationStack {
            Group {
                if let snapshot = monitor.snapshot {
                    // Only the cheap, snapshot-dependent part is needed here (no history digest).
                    let summary = DashboardSummary(digest: .empty, snapshot: snapshot, samples: history.samples,
                                                   reservePercent: settings.settings.dischargeReservePercent)
                    List {
                        if summary.runtime != nil || summary.timeToFull != nil || settings.settings.outage.isActive {
                            autonomySection(summary, snapshot: snapshot)
                        }
                        batterySection(snapshot)
                        gridSection(snapshot)
                        if snapshot.meterConnected != nil {
                            meterSection(snapshot)
                        }
                        deviceSection(snapshot)
                    }
                    .listStyle(.insetGrouped)
                    .refreshable { await monitor.refresh() }
                } else {
                    ContentUnavailableView {
                        Label("No telemetry yet", systemImage: "gauge.with.dots.needle.0percent")
                    } description: {
                        Text("Set up the battery in Settings to see live values.")
                    }
                }
            }
            .navigationTitle("Telemetry")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { StatusIndicator() }
            }
        }
    }

    // MARK: Sections

    private func autonomySection(_ summary: DashboardSummary, snapshot: BatterySnapshot) -> some View {
        Section {
            if let runtime = summary.runtime {
                TelemetryRow(title: "Runtime at current load", value: runtime.durationText, detail: runtime.detailText,
                             systemImage: runtime.isAtReserve ? "battery.0percent" : "hourglass",
                             tint: runtime.isAtReserve ? Palette.warning : Palette.discharging)
                if !runtime.isAtReserve {
                    TelemetryRow(title: "Runs out at", value: Format.time(snapshot.emptyAt(runtime)),
                                 systemImage: "clock.badge.exclamationmark", tint: Palette.discharging)
                }
            }
            if settings.settings.outage.isActive {
                // Re-evaluated every minute, so it follows the outage start/end even while offline.
                TimelineView(.everyMinute) { context in
                    if outages.current?.isEmergency(at: context.date) == true {
                        TelemetryRow(title: "Power outage", value: String(localized: "Emergency shutdowns"),
                                     systemImage: "exclamationmark.triangle.fill", tint: Palette.warning)
                    } else if let plan = OutagePlanner.plan(schedule: settings.settings.outage, published: outages.current,
                                                     snapshot: snapshot,
                                                     runtime: summary.runtime, now: context.date) {
                        TelemetryRow(title: "Power outage", value: plan.title, detail: plan.badge,
                                     systemImage: plan.symbol, tint: plan.tint)
                    }
                }
            }
            if let full = summary.timeToFull {
                TelemetryRow(title: "Full in", value: Format.duration(full), systemImage: "bolt.badge.clock",
                             tint: Palette.charging)
            }
        } header: {
            Text("Autonomy")
        } footer: {
            Text("Energy above the discharge reserve divided by the current load: the battery's discharge, otherwise the home's load from the CT meter, otherwise the average discharge of the last 24 hours. Limited to the battery's 2.5 kW output.")
        }
    }

    private func batterySection(_ s: BatterySnapshot) -> some View {
        Section {
            TelemetryRow(title: "State of charge", value: Format.percent(s.soc), systemImage: "battery.75percent",
                         tint: Palette.soc(s.soc)) {
                Gauge(value: s.socFraction ?? 0) { EmptyView() }
                    .gaugeStyle(.accessoryLinearCapacity)
                    .tint(Palette.soc(s.soc))
                    .frame(width: 60)
            }
            TelemetryRow(title: "Remaining energy", value: Format.energy(s.remainingCapacityWh),
                         systemImage: "battery.100percent.bolt", tint: Palette.socHigh)
            TelemetryRow(title: "Rated capacity", value: Format.energy(s.ratedCapacityWh),
                         systemImage: "square.stack.3d.up.fill", tint: .gray)
            TelemetryRow(title: "Power", value: Format.power(s.batteryPowerW, signed: true) + (s.batteryPowerIsDerived ? " *" : ""),
                         systemImage: s.chargingState.arrowSymbol, tint: s.chargingState.color)
            if s.batteryVoltageV != nil {
                TelemetryRow(title: "Voltage", value: Format.voltage(s.batteryVoltageV), systemImage: "bolt.fill",
                             tint: Palette.electric)
            }
            if s.batteryCurrentA != nil {
                TelemetryRow(title: "Current", value: Format.current(s.batteryCurrentA), systemImage: "waveform.path",
                             tint: Palette.electric)
            }
            TelemetryRow(title: "Temperature", value: Format.temperature(s.temperatureC), systemImage: "thermometer.medium",
                         tint: Palette.thermal)
            TelemetryRow(title: "Charging allowed", value: flag(s.chargeAllowed), systemImage: "arrow.down.to.line",
                         tint: Palette.charging)
            TelemetryRow(title: "Discharging allowed", value: flag(s.dischargeAllowed), systemImage: "arrow.up.to.line",
                         tint: Palette.discharging)
            TelemetryRow(title: "Equivalent cycles", value: Format.number(s.cycleEstimate, digits: 1),
                         systemImage: "arrow.triangle.2.circlepath", tint: .teal)
            TelemetryRow(title: "Round-trip efficiency", value: Format.ratio(s.roundTripEfficiency),
                         systemImage: "gauge.with.needle", tint: .teal)
        } header: {
            Text("Battery")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if s.batteryPowerIsDerived {
                    Text("* Estimated from voltage × current or the AC ports.")
                }
                if s.batteryVoltageV == nil || s.batteryCurrentA == nil {
                    Text("The battery's firmware doesn't report voltage and current (Bat.GetStatus). Settings › Diagnostics shows its raw answer.")
                }
            }
        }
    }

    private func gridSection(_ s: BatterySnapshot) -> some View {
        Section("Grid port") {
            TelemetryRow(title: "AC power", value: Format.power(s.gridPowerW, signed: true), detail: s.gridDirectionLabel,
                         systemImage: "powerplug.fill", tint: Palette.grid)
            TelemetryRow(title: "Backup socket", value: Format.power(s.offGridPowerW), systemImage: "poweroutlet.type.f.fill",
                         tint: Palette.discharging)
            if let pv = s.pvPowerW, pv > 0 {
                TelemetryRow(title: "Solar input", value: Format.power(pv), systemImage: "sun.max.fill", tint: Palette.solar)
            }
            TelemetryRow(title: "Charged, lifetime", value: Format.energy(s.totalChargedWh),
                         systemImage: "arrow.down.circle.fill", tint: Palette.charging)
            TelemetryRow(title: "Discharged, lifetime", value: Format.energy(s.totalDischargedWh),
                         systemImage: "arrow.up.circle.fill", tint: Palette.discharging)
            if let offGrid = s.totalOffGridWh, offGrid > 0 {
                TelemetryRow(title: "Backup socket, lifetime", value: Format.energy(offGrid),
                             systemImage: "poweroutlet.type.f", tint: Palette.discharging)
            }
        }
    }

    private func meterSection(_ s: BatterySnapshot) -> some View {
        Section {
            TelemetryRow(title: "CT meter", value: s.meterConnected == true ? String(localized: "Connected") : String(localized: "Not connected"),
                         systemImage: "sensor.fill", tint: s.meterConnected == true ? Palette.charging : .gray)
            TelemetryRow(title: "Home grid power", value: Format.power(s.meterPowerW, signed: true), detail: s.meterDirectionLabel,
                         systemImage: "bolt.horizontal.fill", tint: Palette.meter)
            if let phases = s.phasePowersW, phases.count == 3 {
                ForEach(Array(zip(["A", "B", "C"], phases)), id: \.0) { name, watts in
                    TelemetryRow(title: "Phase \(name)", value: Format.power(watts, signed: true),
                                 systemImage: "\(name.lowercased()).circle.fill", tint: Palette.meter)
                }
            }
            TelemetryRow(title: "Imported, lifetime", value: Format.energy(s.meterImportWh),
                         systemImage: "arrow.down.right.circle.fill", tint: Palette.meter)
            TelemetryRow(title: "Exported, lifetime", value: Format.energy(s.meterExportWh),
                         systemImage: "arrow.up.right.circle.fill", tint: Palette.meter)
        } header: {
            Text("Energy meter")
        } footer: {
            Text("Measured by the CT clamp at your home's grid connection. Values are valid in Auto and AI mode.")
        }
    }

    private func deviceSection(_ s: BatterySnapshot) -> some View {
        Section("Device") {
            TelemetryRow(title: "Model", value: monitor.device?.displayModel ?? s.deviceModel ?? "—", systemImage: "cube.fill",
                         tint: .gray)
            TelemetryRow(title: "Firmware", value: (monitor.device?.firmware ?? s.firmware).map(String.init) ?? "—",
                         systemImage: "cpu.fill", tint: .gray)
            TelemetryRow(title: "Operating mode", value: s.mode ?? "—", systemImage: "slider.horizontal.3", tint: .indigo)
            TelemetryRow(title: "Wi‑Fi", value: s.wifiSSID ?? monitor.device?.wifiName ?? "—", systemImage: "wifi",
                         tint: Palette.network)
            if let rssi = s.wifiRSSI {
                TelemetryRow(title: "Signal", value: "\(rssi) dBm", detail: signalQuality(rssi),
                             systemImage: "wifi", tint: Palette.network) {
                    SignalBars(rssi: rssi)
                }
            }
            TelemetryRow(title: "IP address", value: monitor.device?.ip ?? settings.settings.trimmedHost,
                         systemImage: "network", tint: Palette.network)
            if let mac = monitor.device?.wifiMac {
                TelemetryRow(title: "Wi‑Fi MAC", value: mac, systemImage: "barcode", tint: .gray)
            }
        }
    }

    private func flag(_ value: Bool?) -> String {
        guard let value else { return "—" }
        return value ? String(localized: "Yes") : String(localized: "No")
    }

    private func signalQuality(_ rssi: Int) -> String {
        switch rssi {
        case (-60)...: return String(localized: "Excellent")
        case (-70)...: return String(localized: "Good")
        case (-80)...: return String(localized: "Fair")
        default: return String(localized: "Weak")
        }
    }
}

/// A Settings-style row: badge, title, optional detail, value and accessory.
private struct TelemetryRow<Accessory: View>: View {
    var title: LocalizedStringKey
    var value: String
    var detail: String?
    var systemImage: String
    var tint: Color
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(systemImage: systemImage, tint: tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            accessory()
            Text(value)
                .font(.body.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .textSelection(.enabled)
        }
        .animation(.snappy, value: value)
    }
}

extension TelemetryRow where Accessory == EmptyView {
    init(title: LocalizedStringKey, value: String, detail: String? = nil, systemImage: String, tint: Color) {
        self.init(title: title, value: value, detail: detail, systemImage: systemImage, tint: tint) { EmptyView() }
    }
}

/// Four bars like the status bar's Wi‑Fi indicator.
private struct SignalBars: View {
    var rssi: Int

    private var level: Int {
        switch rssi {
        case (-60)...: return 4
        case (-70)...: return 3
        case (-80)...: return 2
        default: return 1
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { bar in
                RoundedRectangle(cornerRadius: 1)
                    .fill(bar <= level ? Palette.network : Color.secondary.opacity(0.25))
                    .frame(width: 4, height: CGFloat(bar) * 4)
            }
        }
        .accessibilityHidden(true)
    }
}
