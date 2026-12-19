import MarstekFeatures
import MarstekKit
import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(SettingsRepository.self) private var settings
    @Environment(BatteryMonitor.self) private var monitor
    @Environment(HistoryRepository.self) private var history
    @Environment(OutageScheduleRepository.self) private var outages

    @State private var host = ""
    @State private var portText = ""
    @State private var invertBattery = false
    @State private var invertGrid = false
    @State private var energyScale = EnergyCounterScale.automatic
    @State private var temperatureScale = TemperatureScale.automatic
    @State private var reserve = ConnectionSettings.defaultReservePercent
    @State private var outageEnabled = false
    @State private var outageWindows: [OutageWindow] = []
    @State private var outageLabel = ""
    /// nil = manual periods; otherwise the published schedule of this group (Kyiv, YASNO).
    @State private var outageGroup: String?
    @State private var loaded = false
    @State private var confirmClearHistory = false
    @State private var savedCount = 0

    @State private var testState = TestState.idle
    @FocusState private var focusedField: Field?

    private enum Field { case host, port }

    enum TestState: Equatable {
        case idle
        case running
        case success(DeviceInfo, Duration)
        case failure(MarstekError)
    }

    var body: some View {
        NavigationStack {
            Form {
                headerSection
                connectionSection
                testSection
                outageSection
                advancedSection
                widgetSection
                historySection
                helpSection
                aboutSection
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save", action: save)
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
            .sensoryFeedback(.success, trigger: savedCount)
            .onAppear(perform: loadIfNeeded)
            .onChange(of: settings.settings) { _, newValue in apply(newValue) }
            .confirmationDialog("Delete recorded history?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
                Button("Delete history", role: .destructive) {
                    Task {
                        await history.clear()
                        monitor.reloadWidgets()
                    }
                }
            } message: {
                Text("Statistics start again from zero. Data on the battery is not affected.")
            }
        }
    }

    // MARK: Sections

    private var headerSection: some View {
        Section {
            HStack(spacing: 14) {
                AppIconArtwork()
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Venus")
                        .font(.title3.bold())
                    Text(monitor.device?.displayModel ?? String(localized: "Marstek battery monitor"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var connectionSection: some View {
        Section {
            LabeledContent("IP address") {
                TextField(text: $host, prompt: Text(verbatim: "192.168.1.50")) { Text("IP address") }
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .host)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .port }
            }
            LabeledContent("UDP port") {
                TextField(text: $portText, prompt: Text(verbatim: "30000")) { Text("UDP port") }
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .focused($focusedField, equals: .port)
            }
        } header: {
            Text("Battery")
        } footer: {
            if let validationMessage {
                Text(validationMessage).foregroundStyle(Palette.warning)
            } else {
                Text("The battery's fixed LAN address and the Open API port set in the Marstek app (default 30000).")
            }
        }
    }

    private var testSection: some View {
        Section {
            Button(action: runTest) {
                HStack {
                    Label("Test connection", systemImage: "antenna.radiowaves.left.and.right")
                        .symbolEffect(.variableColor.iterative, isActive: testState == .running)
                    Spacer()
                    if testState == .running { ProgressView() }
                }
            }
            .disabled(testState == .running || validationMessage != nil || trimmedHost.isEmpty)

            switch testState {
            case .idle, .running:
                EmptyView()
            case .success(let info, let duration):
                DeviceInfoRows(info: info, duration: duration)
            case .failure(let error):
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(error.shortMessage).font(.subheadline.weight(.semibold))
                        Text(error.userMessage).font(.footnote)
                    }
                } icon: {
                    Image(systemName: "xmark.octagon.fill")
                }
                .foregroundStyle(Palette.warning)
            }
        } footer: {
            Text("Sends a read-only Marstek.GetDevice request. Nothing on the battery is changed.")
        }
        .sensoryFeedback(trigger: testState) { _, new in
            switch new {
            case .success: return .success
            case .failure: return .error
            default: return nil
            }
        }
    }

    private var outageSection: some View {
        Section {
            Toggle(isOn: $outageEnabled.animation()) {
                SettingsLabel(title: "Plan for outages", systemImage: "bolt.slash.fill", tint: Palette.warning)
            }
            if outageEnabled {
                Picker(selection: followsPublished.animation()) {
                    Text("Kyiv · YASNO (DTEK)").tag(true)
                    Text("Enter manually").tag(false)
                } label: {
                    SettingsLabel(title: "Schedule", systemImage: "calendar.badge.clock", tint: Palette.grid)
                }
                if outageGroup != nil {
                    Picker(selection: Binding(get: { outageGroup ?? "1.1" }, set: { outageGroup = $0 })) {
                        ForEach(ScheduleProvider.kyiv.groups, id: \.self) { group in
                            Text(verbatim: group).tag(group)
                        }
                    } label: {
                        SettingsLabel(title: "Group", systemImage: "number", tint: .indigo)
                    }
                    publishedStatus
                } else {
                    TextField(text: $outageLabel, prompt: Text("e.g. Group 19.1")) { Text("Group or note") }
                    ForEach($outageWindows) { $window in
                        OutageWindowRow(window: $window)
                    }
                    .onDelete { outageWindows.remove(atOffsets: $0) }
                    Button {
                        withAnimation { outageWindows.append(nextWindow()) }
                    } label: {
                        Label("Add outage period", systemImage: "plus.circle.fill")
                    }
                }
            }
        } header: {
            Text("Power outages")
        } footer: {
            if outageEnabled, outageGroup != nil {
                Text("The published schedule of DTEK Kyiv Electric Networks, from YASNO's public data (unofficial use; updated every 30 minutes while the app is open). Schedules are informational and can change without notice. Find your group on yasno.ua by your address.")
            } else {
                Text("Daily periods without grid power, e.g. from your utility's schedule. Venus shows whether the battery lasts until the power is back at the current consumption, and how much to reduce the load if it doesn't.")
            }
        }
    }

    private func dayTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return String(localized: "Today") }
        if Calendar.current.isDateInTomorrow(date) { return String(localized: "Tomorrow") }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    /// Published schedule vs manual periods; switching back keeps the group picked earlier.
    private var followsPublished: Binding<Bool> {
        Binding {
            outageGroup != nil
        } set: { follows in
            outageGroup = follows ? (settings.settings.outage.publishedGroup?.group ?? ScheduleProvider.kyiv.groups.first) : nil
        }
    }

    /// The fetched schedule for the chosen group: today's outages, whether tomorrow is out, errors.
    @ViewBuilder
    private var publishedStatus: some View {
        let saved = settings.settings.outage.publishedGroup?.group
        if saved != outageGroup || !settings.settings.outage.isEnabled {
            Text("Save to load this group's schedule.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if let published = outages.current {
            VStack(alignment: .leading, spacing: 6) {
                // Labelled by date: a copy cached yesterday must not show yesterday as "Today".
                ForEach(published.days.filter { $0.date >= Calendar.current.startOfDay(for: .now) || Calendar.current.isDateInToday($0.date) },
                        id: \.date) { day in
                    HStack(alignment: .firstTextBaseline) {
                        Text(dayTitle(day.date))
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(PublishedDayText.summary(day))
                            .font(.subheadline)
                            .foregroundStyle(day.outages.isEmpty ? .secondary : .primary)
                            .multilineTextAlignment(.trailing)
                    }
                }
                Text("Updated \(published.fetchedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let error = outages.lastError {
                    Text(error).font(.caption).foregroundStyle(Palette.warning)
                }
            }
        } else if outages.isLoading {
            HStack { ProgressView(); Text("Loading schedule…").foregroundStyle(.secondary) }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("The schedule couldn't be loaded.").foregroundStyle(Palette.warning)
                if let error = outages.lastError { Text(error).font(.caption).foregroundStyle(.secondary) }
                Button("Try again") { Task { await outages.refreshIfNeeded(force: true) } }
            }
            .font(.footnote)
        }
    }

    /// A new period after the last one (4 hours long), or 12:00–16:00.
    private func nextWindow() -> OutageWindow {
        guard let last = outageWindows.last else { return OutageWindow(start: (12, 0), end: (16, 0)) }
        return OutageWindow(startMinute: last.endMinute + 240, endMinute: last.endMinute + 480)
    }

    private var advancedSection: some View {
        Section {
            Toggle(isOn: $invertBattery) {
                SettingsLabel(title: "Invert battery power sign", systemImage: "plusminus", tint: Palette.charging)
            }
            Toggle(isOn: $invertGrid) {
                SettingsLabel(title: "Invert grid power sign", systemImage: "plusminus", tint: Palette.grid)
            }
            Picker(selection: $energyScale) {
                Text("Automatic").tag(EnergyCounterScale.automatic)
                Text(verbatim: "× 1 Wh").tag(EnergyCounterScale.wattHours)
                Text(verbatim: "× 10 Wh").tag(EnergyCounterScale.tenWattHours)
                Text(verbatim: "× 100 Wh").tag(EnergyCounterScale.hundredWattHours)
            } label: {
                SettingsLabel(title: "Energy counter unit", systemImage: "number", tint: .teal)
            }
            Picker(selection: $temperatureScale) {
                Text("Automatic").tag(TemperatureScale.automatic)
                Text(verbatim: "°C").tag(TemperatureScale.celsius)
                Text(verbatim: "0.1 °C").tag(TemperatureScale.tenths)
            } label: {
                SettingsLabel(title: "Temperature unit", systemImage: "thermometer.medium", tint: Palette.thermal)
            }
            Stepper(value: $reserve, in: 5...50, step: 1) {
                HStack {
                    SettingsLabel(title: "Discharge reserve", systemImage: "battery.25percent", tint: Palette.discharging)
                    Spacer()
                    Text(Format.percent(reserve))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        } header: {
            Text("Advanced")
        } footer: {
            Text("The API doesn't document signs or counter units. By default positive battery power means charging and positive grid power means drawing from the grid. Change the counter unit if lifetime energy looks 10× or 100× off. The reserve is the SOC where discharging stops (Marstek default 12 %), used for time estimates.")
        }
    }

    private var widgetSection: some View {
        Section {
            LabeledContent {
                if settings.isSharedWithWidget {
                    Label("Active", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Palette.charging)
                } else {
                    Label("Unavailable", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Palette.discharging)
                }
            } label: {
                SettingsLabel(title: "Data sharing", systemImage: "square.on.square", tint: Palette.network)
            }
            Button {
                monitor.reloadWidgets()
                savedCount += 1
            } label: {
                SettingsLabel(title: "Reload widgets", systemImage: "arrow.clockwise", tint: Palette.network)
            }
            .tint(.primary)
        } header: {
            Text("Widgets")
        } footer: {
            if settings.isSharedWithWidget {
                Text("Widgets refresh about every 15 minutes and only on your home network; outside it they show the last reading.")
            } else {
                Text("The App Group isn't provisioned, so widgets can't see these settings. See README › App Group fallback.")
            }
        }
    }

    private var historySection: some View {
        Section {
            LabeledContent {
                Text(verbatim: "\(history.samples.count)")
                    .monospacedDigit()
            } label: {
                SettingsLabel(title: "Recorded samples", systemImage: "chart.xyaxis.line", tint: Palette.charging)
            }
            Button(role: .destructive) {
                confirmClearHistory = true
            } label: {
                SettingsLabel(title: "Delete history", systemImage: "trash", tint: Palette.warning)
            }
            .tint(Palette.warning)
        } header: {
            Text("History")
        } footer: {
            Text("Kept on this iPhone for 35 days: one point per minute for the last two days, 15-minute averages before that.")
        }
    }

    private var helpSection: some View {
        Section("Help") {
            NavigationLink {
                DebugView()
            } label: {
                SettingsLabel(title: "Diagnostics", systemImage: "ladybug.fill", tint: .gray)
            }
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                LabeledContent {
                    Text(Locale.current.localizedString(forLanguageCode: Bundle.main.preferredLocalizations.first ?? "en")?.capitalized ?? "")
                } label: {
                    SettingsLabel(title: "Language", systemImage: "globe", tint: Palette.network)
                }
            }
            .tint(.primary)
            if let url = URL(string: "https://rweijnen.github.io/marstek-venus-monitor/latest/") {
                Link(destination: url) {
                    SettingsLabel(title: "Enable Open API via Bluetooth", systemImage: "arrow.up.right.square", tint: Palette.grid)
                }
                .tint(.primary)
            }
            Text("Only one local API client should talk to the battery at a time. Pause Home Assistant or Homey integrations if readings are flaky.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: appVersion)
        } footer: {
            Text("Read-only: this app never changes battery settings.")
        }
    }

    // MARK: Logic

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    private var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var port: UInt16? {
        let text = portText.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return ConnectionSettings.defaultPort }
        guard let value = UInt16(text), value > 0 else { return nil }
        return value
    }

    private var validationMessage: String? {
        if !trimmedHost.isEmpty, !HostValidator.isValid(trimmedHost) {
            return String(localized: "Enter a valid IPv4 address such as 192.168.1.50.")
        }
        if port == nil { return String(localized: "The port must be a number between 1 and 65535.") }
        return nil
    }

    private var draft: ConnectionSettings {
        ConnectionSettings(
            host: trimmedHost,
            port: port ?? ConnectionSettings.defaultPort,
            polarity: PowerPolarity(invertBatteryPower: invertBattery, invertGridPower: invertGrid),
            energyCounterScale: energyScale,
            temperatureScale: temperatureScale,
            dischargeReservePercent: reserve,
            outage: OutageSchedule(isEnabled: outageEnabled,
                                   source: outageGroup.map { .published(.kyiv, group: $0) } ?? .manual,
                                   windows: outageWindows,
                                   label: outageLabel.trimmingCharacters(in: .whitespacesAndNewlines))
        )
    }

    private var canSave: Bool {
        loaded && validationMessage == nil && draft != settings.settings
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        apply(settings.settings)
        loaded = true
    }

    private func apply(_ settings: ConnectionSettings) {
        host = settings.host
        portText = settings.port == ConnectionSettings.defaultPort ? "" : String(settings.port)
        invertBattery = settings.polarity.invertBatteryPower
        invertGrid = settings.polarity.invertGridPower
        energyScale = settings.energyCounterScale
        temperatureScale = settings.temperatureScale
        reserve = settings.dischargeReservePercent
        outageEnabled = settings.outage.isEnabled
        outageWindows = settings.outage.windows
        outageLabel = settings.outage.label
        outageGroup = settings.outage.publishedGroup?.group
    }

    private func save() {
        focusedField = nil
        settings.save(draft)
        testState = .idle
        savedCount += 1
    }

    private func runTest() {
        focusedField = nil
        testState = .running
        let candidate = draft
        Task {
            let start = ContinuousClock.now
            let result = await monitor.testConnection(candidate)
            let duration = ContinuousClock.now - start
            withAnimation {
                switch result {
                case .success(let info): testState = .success(info, duration)
                case .failure(let error): testState = .failure(error)
                }
            }
        }
    }
}

/// Settings-app row label with a coloured icon badge.
struct SettingsLabel: View {
    var title: LocalizedStringKey
    var systemImage: String
    var tint: Color

    var body: some View {
        Label {
            Text(title)
        } icon: {
            IconBadge(systemImage: systemImage, tint: tint)
        }
    }
}

private struct DeviceInfoRows: View {
    var info: DeviceInfo
    var duration: Duration

    var body: some View {
        Label {
            Text("Connected to \(info.displayModel)")
                .font(.subheadline.weight(.semibold))
        } icon: {
            Image(systemName: "checkmark.circle.fill")
                .symbolEffect(.bounce, value: info)
        }
        .foregroundStyle(Palette.charging)
        row("Firmware", info.firmware.map(String.init))
        row("Hardware", info.hardware == .v3 ? "v3" : "v2")
        row("Wi‑Fi", info.wifiName)
        row("IP reported", info.ip)
        row("Wi‑Fi MAC", info.wifiMac)
        row("Response time", String(localized: "\(Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)) ms"))
    }

    @ViewBuilder
    private func row(_ title: LocalizedStringKey, _ value: String?) -> some View {
        if let value {
            LabeledContent(title, value: value)
                .font(.subheadline)
        }
    }
}

#Preview {
    SettingsView().dependencies(.preview(settings: ConnectionSettings(), snapshot: nil, tab: .settings))
}

/// One daily outage period: two time pickers.
private struct OutageWindowRow: View {
    @Binding var window: OutageWindow

    var body: some View {
        HStack {
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
            DatePicker("From", selection: minutes(\.startMinute), displayedComponents: .hourAndMinute)
                .labelsHidden()
            Text(verbatim: "–")
                .foregroundStyle(.secondary)
            DatePicker("To", selection: minutes(\.endMinute), displayedComponents: .hourAndMinute)
                .labelsHidden()
            Spacer(minLength: 0)
            Text(Format.duration(TimeInterval(window.durationMinutes * 60)))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// Minutes after midnight as a wall-clock time today (correct on days the clocks change).
    private func minutes(_ keyPath: WritableKeyPath<OutageWindow, Int>) -> Binding<Date> {
        Binding {
            OutageWindow.time(window[keyPath: keyPath], onDayOf: Date(), calendar: .current) ?? Date()
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            window[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
    }
}
