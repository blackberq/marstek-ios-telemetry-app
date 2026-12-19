import MarstekFeatures
import MarstekKit
import SwiftUI
import UIKit

/// Protocol diagnostics: environment, decoded snapshot and the raw request/response log
/// (shared with the widget through the App Group, so widget failures show up here too).
struct DebugView: View {
    @Environment(BatteryMonitor.self) private var monitor
    @Environment(SettingsRepository.self) private var settings
    @State private var records: [ExchangeRecord] = []
    @State private var showErrorsOnly = false
    @State private var copied = false

    var body: some View {
        List {
                environmentSection
                rawAnswersSection
                snapshotSection
                logSection
            }
            .navigationTitle("Diagnostics")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: exportText) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(records.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            Task { await monitor.refresh(); reload() }
                        } label: {
                            Label("Refresh now", systemImage: "arrow.clockwise")
                        }
                        Button(role: .destructive) {
                            monitor.exchangeLog.clearLog()
                            reload()
                        } label: {
                            Label("Clear log", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .refreshable { reload() }
            .task {
                // Keep the list current while visible; the log lives in shared storage.
                while !Task.isCancelled {
                    reload()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
    }

    // MARK: Sections

    private var environmentSection: some View {
        Section("Environment") {
            row("Target", settings.settings.endpointDescription)
            row("App Group", settings.isSharedWithWidget ? String(localized: "Shared with widget") : String(localized: "Not available (local only)"))
            if let device = monitor.device {
                row("Device", device.model ?? "—")
                row("Firmware", device.firmware.map(String.init) ?? "—")
                row("Hardware / scaling", "\(device.hardware.rawValue) / fw \(device.firmware.map(String.init) ?? "—")")
                row("Source", device.source ?? "—")
            }
            if let attempt = monitor.lastAttempt {
                row("Last attempt", attempt.formatted(date: .omitted, time: .standard))
            }
            if let error = monitor.lastError {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Last error").font(.caption).foregroundStyle(.secondary)
                    Text(error.userMessage).font(.footnote).foregroundStyle(Palette.warning)
                }
            }
        }
    }

    @ViewBuilder
    private var snapshotSection: some View {
        if let snapshot = monitor.snapshot {
            Section("Decoded snapshot") {
                row("Timestamp", snapshot.timestamp.formatted(date: .omitted, time: .standard))
                row("SOC", Format.percent(snapshot.soc))
                row("Battery power", Format.power(snapshot.batteryPowerW, signed: true) + (snapshot.batteryPowerIsDerived ? " (estimated)" : ""))
                row("Voltage", Format.voltage(snapshot.batteryVoltageV))
                row("Current", Format.current(snapshot.batteryCurrentA))
                row("Charging state", snapshot.chargingState.label)
                row("Grid port", Format.power(snapshot.gridPowerW, signed: true))
                row("Off-grid", Format.power(snapshot.offGridPowerW, signed: true))
                row("Temperature", Format.temperature(snapshot.temperatureC))
                row("Remaining", Format.energy(snapshot.remainingCapacityWh))
                row("Rated", Format.energy(snapshot.ratedCapacityWh))
                row("Mode", snapshot.mode ?? "—")
                row("Charge / discharge allowed", "\(flag(snapshot.chargeAllowed)) / \(flag(snapshot.dischargeAllowed))")
                ForEach(snapshot.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(Palette.discharging)
                }
            }
        }
    }

    /// What the firmware actually sends, field by field, with a button to copy it for a report.
    @ViewBuilder
    private var rawAnswersSection: some View {
        let answers = RawBatteryData.latest(from: records)
        if !answers.isEmpty {
            Section {
                ForEach(answers) { answer in
                    DisclosureGroup {
                        ForEach(answer.fields) { field in
                            LabeledContent {
                                Text(field.value)
                                    .font(.system(.footnote, design: .monospaced))
                                    .textSelection(.enabled)
                            } label: {
                                Text(verbatim: field.key)
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(field.key.hasPrefix("bat_") ? Palette.electric : .primary)
                            }
                        }
                    } label: {
                        HStack {
                            Text(verbatim: answer.method)
                                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            Spacer()
                            Text(answer.date.formatted(date: .omitted, time: .standard))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Button {
                    UIPasteboard.general.string = RawBatteryData.report(answers, device: monitor.device)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy raw answers", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .sensoryFeedback(.success, trigger: copied)
            } header: {
                Text("Battery's raw answers")
            } footer: {
                Text("Exactly what the battery sent the last time each method answered. If a value looks wrong or is missing in the app, send this text along.")
            }
        }
    }

    private var logSection: some View {
        Section {
            Toggle("Errors only", isOn: $showErrorsOnly)
            if filteredRecords.isEmpty {
                Text("No requests yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(filteredRecords) { record in
                NavigationLink {
                    ExchangeDetailView(record: record)
                } label: {
                    ExchangeRow(record: record)
                }
            }
        } header: {
            Text("Requests (newest first)")
        } footer: {
            Text("Last \(UserDefaultsSharedStore.maxLogEntries) entries from the app and the widget.")
        }
    }

    // MARK: Helpers

    private var filteredRecords: [ExchangeRecord] {
        let newestFirst = records.reversed()
        return showErrorsOnly ? newestFirst.filter { $0.kind != .success && $0.kind != .note } : Array(newestFirst)
    }

    private func reload() {
        let latest = monitor.exchangeLog.loadLog()
        if latest != records { records = latest }
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent(title) {
            Text(value)
                .font(.system(.subheadline, design: .monospaced))
                .textSelection(.enabled)
        }
        .font(.subheadline)
    }

    private func flag(_ value: Bool?) -> String {
        value.map { $0 ? "yes" : "no" } ?? "—"
    }

    private var exportText: String {
        records.reversed().map { record in
            var lines = ["[\(record.date.formatted(.iso8601))] \(record.origin.rawValue) \(record.kind.rawValue.uppercased()) \(record.method) → \(record.host)"]
            if let request = record.request { lines.append("  > \(request)") }
            if let response = record.response { lines.append("  < \(response)") }
            if let error = record.error { lines.append("  ! \(error)") }
            return lines.joined(separator: "\n")
        }
        .joined(separator: "\n")
    }
}

private struct ExchangeRow: View {
    var record: ExchangeRecord

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.method)
                    .font(.subheadline.weight(.medium))
                HStack(spacing: 6) {
                    Text(record.date.formatted(date: .omitted, time: .standard))
                    Text(record.origin.rawValue)
                        .padding(.horizontal, 5)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                    if let attempt = record.attempt, attempt > 1 {
                        Text("retry")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if let duration = record.durationMs {
                Text("\(duration) ms")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var symbol: String {
        switch record.kind {
        case .success: return "checkmark.circle.fill"
        case .timeout: return "clock.badge.exclamationmark"
        case .failure: return "xmark.octagon.fill"
        case .stray: return "questionmark.diamond"
        case .note: return "info.circle"
        }
    }

    private var tint: Color {
        switch record.kind {
        case .success: return Palette.charging
        case .timeout, .stray: return Palette.discharging
        case .failure: return Palette.warning
        case .note: return Palette.idle
        }
    }
}

private struct ExchangeDetailView: View {
    var record: ExchangeRecord

    var body: some View {
        List {
            Section("Summary") {
                LabeledContent("Method", value: record.method)
                LabeledContent("Result", value: record.kind.rawValue)
                LabeledContent("Host", value: record.host)
                if let id = record.requestID { LabeledContent("Request id", value: String(id)) }
                if let attempt = record.attempt { LabeledContent("Attempt", value: String(attempt)) }
                if let duration = record.durationMs { LabeledContent("Duration", value: "\(duration) ms") }
                LabeledContent("Origin", value: record.origin.rawValue)
                LabeledContent("Time", value: record.date.formatted(date: .abbreviated, time: .standard))
            }
            if let error = record.error {
                Section("Error") {
                    Text(error).font(.footnote)
                }
            }
            if let request = record.request {
                codeSection("Request", request)
            }
            if let response = record.response {
                codeSection("Response", response)
            }
        }
        .navigationTitle(record.method)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func codeSection(_ title: String, _ text: String) -> some View {
        Section {
            Text(prettyJSON(text))
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
        } header: {
            HStack {
                Text(title)
                Spacer()
                Button {
                    UIPasteboard.general.string = text
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                        .labelStyle(.iconOnly)
                }
            }
        }
    }

    /// Pretty-prints JSON for reading (the Copy button copies the exact raw text).
    private func prettyJSON(_ text: String) -> String {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let string = String(data: pretty, encoding: .utf8) else {
            return text
        }
        return string
    }
}

#Preview {
    NavigationStack { DebugView() }
        .dependencies(.preview(settings: ConnectionSettings(host: "192.168.1.50"), snapshot: .sample(.discharging)))
}
