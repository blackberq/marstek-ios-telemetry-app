import MarstekFeatures
import MarstekKit
import SwiftUI

struct OverviewView: View {
    @Environment(BatteryMonitor.self) private var monitor
    @Environment(SettingsRepository.self) private var settings
    @Environment(HistoryRepository.self) private var history
    @Environment(OutageScheduleRepository.self) private var outages
    @State private var pullCount = 0
    /// History-derived figures, computed off the main thread whenever a sample is recorded.
    @State private var digest = HistoryDigest.empty

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    Color.clear.frame(height: 0).id(ScrollAnchor.top)
                    if !monitor.isConfigured {
                        OnboardingCard()
                    } else if let snapshot = monitor.snapshot {
                        // Cheap per refresh: only runtime / time to full depend on the live snapshot.
                        let summary = DashboardSummary(digest: digest, snapshot: snapshot, samples: history.samples,
                                                       reservePercent: settings.settings.dischargeReservePercent)
                        if let error = monitor.lastError {
                            RefreshErrorBanner(error: error, snapshot: snapshot)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                        HeroCard(snapshot: snapshot, summary: summary, dimmed: monitor.isShowingStaleData,
                                 reservePercent: settings.settings.dischargeReservePercent)
                            .staggeredAppear(0)
                        if settings.settings.outage.isActive {
                            // Re-evaluated every minute too, so the card switches to "in progress"
                            // and away again on time even while the battery is unreachable.
                            TimelineView(.everyMinute) { context in
                                if outages.current?.isEmergency(at: context.date) == true {
                                    EmergencyOutageCard(label: settings.settings.outage.displayLabel,
                                                        runtime: summary.runtime, snapshot: snapshot)
                                } else if let plan = OutagePlanner.plan(schedule: settings.settings.outage, published: outages.current,
                                                                 snapshot: snapshot, runtime: summary.runtime,
                                                                 now: context.date) {
                                    OutageCard(plan: plan, label: settings.settings.outage.displayLabel, now: context.date)
                                }
                            }
                            .staggeredAppear(1)
                        }
                        PowerFlowView(snapshot: snapshot, dimmed: monitor.isShowingStaleData)
                            .staggeredAppear(2)
                        TodayCard(summary: summary)
                            .staggeredAppear(3)
                        BatteryDetailsCard(snapshot: snapshot)
                            .staggeredAppear(4)
                        UpdatedFooter(snapshot: snapshot)
                            .id(ScrollAnchor.bottom)
                    } else if let error = monitor.lastError {
                        ConnectionProblemCard(error: error)
                    } else {
                        LoadingCard()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
                .animation(.spring(duration: 0.5), value: monitor.lastError)
            }
            .refreshable {
                async let schedule: Void = outages.refreshIfNeeded()
                await monitor.refresh()
                await schedule
                pullCount += 1
            }
            #if DEBUG
            .task { await autoScrollIfRequested(proxy) }
            #endif
            }
            .sensoryFeedback(.success, trigger: pullCount)
            .task(id: history.version) {
                let samples = history.samples
                digest = await Task.detached(priority: .userInitiated) { HistoryDigest(samples: samples) }.value
            }
            .background(CanvasBackground(tint: tint))
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { StatusIndicator() }
            }
        }
    }

    private enum ScrollAnchor: Hashable {
        case top
        case bottom
    }

    #if DEBUG
    /// `-MarstekAutoScroll YES`: scrolls up and down continuously, for measuring scroll frame rate.
    private func autoScrollIfRequested(_ proxy: ScrollViewProxy) async {
        guard UserDefaults.standard.bool(forKey: "MarstekAutoScroll") else { return }
        var down = true
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1.3))
            withAnimation(.easeInOut(duration: 1.2)) {
                proxy.scrollTo(down ? ScrollAnchor.bottom : ScrollAnchor.top, anchor: down ? .bottom : .top)
            }
            down.toggle()
        }
    }
    #endif

    private var title: String {
        monitor.device?.displayModel
            ?? monitor.snapshot?.deviceModel.map { DeviceInfo(model: $0).displayModel }
            ?? String(localized: "Venus")
    }

    private var tint: Color {
        guard let snapshot = monitor.snapshot, !monitor.isShowingStaleData else { return Palette.idle }
        return snapshot.chargingState.color
    }
}

// MARK: - Hero

private struct HeroCard: View {
    var snapshot: BatterySnapshot
    var summary: DashboardSummary
    var dimmed: Bool
    var reservePercent: Double

    var body: some View {
        VStack(spacing: 18) {
            HeroRing(soc: snapshot.soc, state: snapshot.chargingState, dimmed: dimmed) {
                VStack(spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(Format.percentNumber(snapshot.soc))
                            .font(.metric(66, weight: .bold))
                            .contentTransition(.numericText(value: snapshot.soc ?? 0))
                        Text(verbatim: "%")
                            .font(.metric(26, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    if let remaining = snapshot.remainingCapacityWh {
                        Text(capacityLine(remaining))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                    }
                }
            }
            .frame(width: 236, height: 236)

            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: snapshot.chargingState.circleSymbol)
                        .symbolRenderingMode(.hierarchical)
                        .font(.title2)
                        .symbolEffect(.pulse, options: .repeating, isActive: snapshot.chargingState == .charging && !dimmed)
                        .contentTransition(.symbolEffect(.replace))
                    Text(snapshot.stateLine)
                        .font(.metric(20))
                        .contentTransition(.numericText())
                }
                .foregroundStyle(snapshot.chargingState.color)
            }
            .saturation(dimmed ? 0.2 : 1)

            if !dimmed {
                HeroFacts(snapshot: snapshot, summary: summary, reservePercent: reservePercent)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .card(padding: 22)
        .accessibilityElement(children: .combine)
    }

    private func capacityLine(_ remaining: Double) -> String {
        guard let rated = snapshot.ratedCapacityWh else { return Format.energy(remaining) }
        return String(localized: "\(Format.energy(remaining)) of \(Format.energy(rated))")
    }
}

/// Three facts under the ring that answer "what happens next?":
/// discharging → when it runs out, how long that is, at what load;
/// charging → when it is full, how long that is, at what power;
/// idle → energy usable above the reserve, the reserve, the state.
private struct HeroFacts: View {
    var snapshot: BatterySnapshot
    var summary: DashboardSummary
    var reservePercent: Double

    private struct Fact: Identifiable {
        var id: String { title }
        let title: String
        let value: String
        var detail: String?
        var tint: Color = .primary
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(facts.enumerated()), id: \.element.id) { index, fact in
                if index > 0 {
                    Divider().frame(height: 40)
                }
                VStack(spacing: 2) {
                    Text(fact.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(fact.value)
                        .font(.metric(18))
                        .foregroundStyle(fact.tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .contentTransition(.numericText())
                    if let detail = fact.detail {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 6)
        .background(Palette.ringTrack.opacity(0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var facts: [Fact] {
        if let full = summary.timeToFull, snapshot.chargingState == .charging {
            return [
                Fact(title: String(localized: "Full at"), value: Format.time(snapshot.timestamp.addingTimeInterval(full)),
                     tint: Palette.charging),
                Fact(title: String(localized: "Time to full"), value: Format.duration(full)),
                Fact(title: String(localized: "Charging power"), value: Format.power(snapshot.batteryPowerW)),
            ]
        }
        if let runtime = summary.runtime {
            if runtime.isAtReserve {
                return [
                    Fact(title: String(localized: "Battery"), value: String(localized: "Reserve reached"), tint: Palette.warning),
                    Fact(title: String(localized: "Reserve"), value: Format.percent(reservePercent)),
                ]
            }
            return [
                Fact(title: String(localized: "Runs out at"), value: Format.time(snapshot.emptyAt(runtime)),
                     tint: Palette.discharging),
                Fact(title: String(localized: "Lasts"), value: runtime.durationText),
                Fact(title: String(localized: "Load"), value: Format.power(runtime.loadW), detail: runtime.basisText),
            ]
        }
        var facts: [Fact] = []
        if let usable = usableWh {
            facts.append(Fact(title: String(localized: "Usable now"), value: Format.energy(usable),
                              detail: String(localized: "above the reserve")))
        }
        facts.append(Fact(title: String(localized: "Reserve"), value: Format.percent(reservePercent)))
        facts.append(Fact(title: String(localized: "State"), value: snapshot.chargingState.label,
                          tint: snapshot.chargingState.color))
        return facts
    }

    private var usableWh: Double? {
        guard let soc = snapshot.soc, let rated = snapshot.ratedCapacityWh else { return nil }
        return max(0, rated * (soc - reservePercent) / 100)
    }
}

// MARK: - Today

private struct TodayCard: View {
    @Environment(AppRouter.self) private var router
    var summary: DashboardSummary

    var body: some View {
        let now = Date()
        Button {
            router.selectedTab = .statistics
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                CardHeader(title: "Today", systemImage: "calendar", tint: Palette.charging) {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                HStack(spacing: 12) {
                    FigureView(title: "Charged", value: Format.energy(summary.today.chargedWh), tint: Palette.charging,
                               systemImage: "arrow.down.to.line")
                    FigureView(title: "Discharged", value: Format.energy(summary.today.dischargedWh),
                               tint: Palette.discharging, systemImage: "arrow.up.to.line")
                    if let share = summary.today.batteryShare {
                        FigureView(title: "Battery share", value: Format.ratio(share), tint: Palette.meter,
                                   systemImage: "chart.pie.fill")
                    }
                }
                if summary.hasChart {
                    SocHistoryChart(samples: summary.last24h, range: now.addingTimeInterval(-86_400)...now, compact: true)
                        .frame(height: 72)
                    Text("State of charge, last 24 hours")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Charts fill in as the app records history.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .card()
        }
        .buttonStyle(PressableStyle())
    }
}

// MARK: - Metrics

/// Everything else the battery reports, compactly; values it doesn't report are left out.
/// Taps through to Telemetry.
private struct BatteryDetailsCard: View {
    @Environment(AppRouter.self) private var router
    var snapshot: BatterySnapshot
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .topLeading), count: 3)

    private struct Item: Identifiable {
        var id: String { symbol }
        let title: LocalizedStringKey
        let value: String
        var detail: String?
        let symbol: String
        let tint: Color
    }

    var body: some View {
        Button {
            router.selectedTab = .telemetry
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                CardHeader(title: "Battery", systemImage: "bolt.batteryblock.fill", tint: Palette.electric) {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Label {
                                Text(item.title).lineLimit(1).minimumScaleFactor(0.8)
                            } icon: {
                                Image(systemName: item.symbol).foregroundStyle(item.tint)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            Text(item.value)
                                .font(.metric(17))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .contentTransition(.numericText())
                            if let detail = item.detail {
                                Text(detail)
                                    .font(.caption2)
                                    .foregroundStyle(item.tint == Palette.warning ? Palette.warning : .secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .card()
        }
        .buttonStyle(PressableStyle())
    }

    private var items: [Item] {
        var items: [Item] = []
        if let volts = snapshot.batteryVoltageV {
            items.append(Item(title: "Voltage", value: Format.voltage(volts), symbol: "bolt.fill", tint: Palette.electric))
        }
        if let amps = snapshot.batteryCurrentA {
            items.append(Item(title: "Current", value: Format.current(amps), symbol: "waveform.path", tint: Palette.electric))
        }
        if let temperature = snapshot.temperatureC {
            let hot = temperature >= 45, cold = temperature <= 0
            items.append(Item(title: "Temperature", value: Format.temperature(temperature),
                              detail: hot ? String(localized: "Hot") : cold ? String(localized: "Cold") : String(localized: "Normal"),
                              symbol: "thermometer.medium", tint: hot || cold ? Palette.warning : Palette.thermal))
        }
        if snapshot.gridPowerW != nil {
            items.append(Item(title: "Grid port", value: Format.power(snapshot.gridPowerW), detail: snapshot.gridDirectionLabel,
                              symbol: "powerplug.fill", tint: Palette.grid))
        }
        if let mode = snapshot.mode {
            items.append(Item(title: "Mode", value: mode, symbol: "slider.horizontal.3", tint: .indigo))
        }
        if let cycles = snapshot.cycleEstimate {
            items.append(Item(title: "Cycles", value: Format.number(cycles, digits: 0), symbol: "arrow.triangle.2.circlepath",
                              tint: .teal))
        }
        if let efficiency = snapshot.roundTripEfficiency {
            items.append(Item(title: "Efficiency", value: Format.ratio(efficiency), symbol: "gauge.with.needle", tint: .teal))
        }
        if let rssi = snapshot.wifiRSSI {
            items.append(Item(title: "Wi‑Fi", value: "\(rssi) dBm", symbol: "wifi", tint: Palette.network))
        }
        return items
    }
}

private struct UpdatedFooter: View {
    var snapshot: BatterySnapshot

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            VStack(spacing: 4) {
                Label(String(localized: "Updated \(Format.age(of: snapshot.timestamp, now: context.date))"), systemImage: "clock")
                if !snapshot.warnings.isEmpty {
                    Text(snapshot.warnings.joined(separator: " · "))
                        .multilineTextAlignment(.center)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
        }
    }
}

// MARK: - Banners & empty states

private struct RefreshErrorBanner: View {
    var error: MarstekError
    var snapshot: BatterySnapshot
    @State private var expanded = false

    var body: some View {
        Button {
            withAnimation(.snappy) { expanded.toggle() }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolEffect(.bounce, value: error)
                    Text(String(localized: "\(error.shortMessage) — showing data from \(Format.age(of: snapshot.timestamp))"))
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                if expanded {
                    Text(error.userMessage)
                        .font(.footnote)
                        .multilineTextAlignment(.leading)
                }
            }
            .foregroundStyle(Palette.warning)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.warning.opacity(0.3)))
        }
        .buttonStyle(.plain)
    }
}

private struct OnboardingCard: View {
    @Environment(SettingsRepository.self) private var settings
    @Environment(AppRouter.self) private var router
    @State private var appeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            BrandMark(progress: appeared ? 0.75 : 0.05, glow: 0.4)
                .frame(width: 84, height: 84)
                .background(BrandPalette.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .animation(.spring(duration: 1.4).delay(0.2), value: appeared)
            Text("Connect your Venus E")
                .font(.title2.bold())
            VStack(alignment: .leading, spacing: 12) {
                step(1, "Enable **Open API** for the battery in the Marstek app.")
                step(2, "Give the battery a **fixed IP** in your router.")
                step(3, "Enter that IP in Settings while on your home Wi‑Fi.")
            }
            Button {
                router.selectedTab = .settings
            } label: {
                Text("Set up battery")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.charging)
        }
        .card(padding: 22)
        .padding(.top, 12)
        .onAppear { appeared = true }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: "\(number)")
                .font(.metric(13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Palette.charging.gradient, in: Circle())
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ConnectionProblemCard: View {
    @Environment(BatteryMonitor.self) private var monitor
    @Environment(AppRouter.self) private var router
    var error: MarstekError

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 44))
                .foregroundStyle(Palette.warning)
                .symbolRenderingMode(.hierarchical)
                .symbolEffect(.pulse, options: .repeating)
            Text(error.shortMessage)
                .font(.title3.bold())
            Text(error.userMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button {
                    Task { await monitor.refresh() }
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(monitor.isRefreshing)
                Button {
                    router.selectedTab = .settings
                } label: {
                    Label("Settings", systemImage: "gearshape")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .card(padding: 22)
        .padding(.top, 12)
    }

    private var symbol: String {
        switch error {
        case .networkUnavailable: return "wifi.slash"
        case .localNetworkDenied: return "lock.shield"
        default: return "antenna.radiowaves.left.and.right.slash"
        }
    }
}

private struct LoadingCard: View {
    var body: some View {
        VStack(spacing: 16) {
            BrandMark(progress: 0.75, glow: 0.3)
                .frame(width: 72, height: 72)
                .background(BrandPalette.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .phaseAnimator([false, true]) { view, phase in
                    view.scaleEffect(phase ? 1.05 : 0.95).opacity(phase ? 1 : 0.7)
                } animation: { _ in .easeInOut(duration: 0.9) }
            Text("Reading battery…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 260)
        .card()
        .padding(.top, 12)
    }
}

#Preview("Overview") {
    RootView().dependencies(.preview())
}

#Preview("Onboarding") {
    RootView().dependencies(.preview(settings: ConnectionSettings(), snapshot: nil))
}
