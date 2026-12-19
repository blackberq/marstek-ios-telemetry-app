import Charts
import MarstekFeatures
import MarstekKit
import SwiftUI

struct StatisticsView: View {
    @Environment(HistoryRepository.self) private var history
    @Environment(BatteryMonitor.self) private var monitor

    enum Period: Hashable {
        case day
        case week
        case month
    }

    @State private var period = Period.day
    @State private var dayOffset = 0
    /// Presenter results, computed off the main thread; the previous result stays on screen until
    /// the new one is ready, so switching periods or days never blocks a frame.
    @State private var dayState: DayStatisticsState?
    @State private var rangeState: RangeStatisticsState?

    /// Presenter inputs; `today` makes the results roll over at midnight.
    private struct StatisticsKey: Equatable {
        var historyVersion: Int
        var period: Period
        var dayOffset: Int
        var ratedWh: Double?
        var today: Date
    }

    private var key: StatisticsKey {
        StatisticsKey(historyVersion: history.version, period: period, dayOffset: dayOffset,
                      ratedWh: monitor.snapshot?.ratedCapacityWh, today: Calendar.current.startOfDay(for: Date()))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("Period", selection: $period.animation(.snappy)) {
                        Text("Day").tag(Period.day)
                        Text("Week").tag(Period.week)
                        Text("Month").tag(Period.month)
                    }
                    .pickerStyle(.segmented)

                    if history.samples.count < 2 {
                        EmptyHistoryCard()
                    } else {
                        switch period {
                        case .day:
                            if let dayState {
                                DayStatisticsView(state: dayState, dayOffset: $dayOffset)
                                    .transition(.opacity.combined(with: .move(edge: .leading)))
                            } else {
                                ComputingCard()
                            }
                        case .week, .month:
                            if let rangeState, rangeState.days.count == (period == .week ? 7 : 30) {
                                RangeStatisticsView(state: rangeState, title: period == .week ? "Last 7 days" : "Last 30 days")
                                    .transition(.opacity)
                            } else {
                                ComputingCard()
                            }
                        }
                    }

                    if let snapshot = monitor.snapshot {
                        LifetimeCard(snapshot: snapshot)
                    }

                    Text("History is recorded on this iPhone while the app is open and when widgets refresh. Energy comes from the battery's counters where available, otherwise it is estimated from power.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .sensoryFeedback(.selection, trigger: period)
            .task(id: key) { await recompute(key) }
            .background(CanvasBackground(tint: Palette.charging))
            .navigationTitle("Statistics")
        }
    }
}

extension StatisticsView {
    private func recompute(_ key: StatisticsKey) async {
        let samples = history.samples
        switch key.period {
        case .day:
            let offset = key.dayOffset
            let state = await Task.detached(priority: .userInitiated) {
                DayStatisticsState(samples: samples, dayOffset: offset)
            }.value
            withAnimation(.snappy) { dayState = state }
        case .week, .month:
            let dayCount = key.period == .week ? 7 : 30
            let rated = key.ratedWh
            let state = await Task.detached(priority: .userInitiated) {
                RangeStatisticsState(samples: samples, dayCount: dayCount, ratedWh: rated)
            }.value
            withAnimation(.snappy) { rangeState = state }
        }
    }
}

/// Placeholder while the first statistics are computed (a few milliseconds).
private struct ComputingCard: View {
    var body: some View {
        ProgressView()
            .frame(maxWidth: .infinity, minHeight: 240)
            .card()
    }
}

// MARK: - Day

private struct DayStatisticsView: View {
    var state: DayStatisticsState
    @Binding var dayOffset: Int
    @State private var selection: Date?

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Button {
                    withAnimation(.snappy) { dayOffset += 1 }
                } label: {
                    Image(systemName: "chevron.left.circle.fill").font(.title2)
                }
                .disabled(!state.canGoBack)
                Spacer()
                Text(dayTitle(state.dayStart))
                    .font(.headline)
                    .contentTransition(.numericText())
                Spacer()
                Button {
                    withAnimation(.snappy) { dayOffset -= 1 }
                } label: {
                    Image(systemName: "chevron.right.circle.fill").font(.title2)
                }
                .disabled(!state.canGoForward)
            }
            .symbolRenderingMode(.hierarchical)
            .sensoryFeedback(.selection, trigger: dayOffset)

            let range = state.dayStart...state.dayEnd
            let selected = selection.flatMap(state.nearest(to:))

            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "State of charge", systemImage: "battery.75percent", tint: Palette.socHigh) {
                    if let selected {
                        Text(verbatim: "\(Format.time(selected.date)) · \(Format.percent(selected.soc))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                SocHistoryChart(samples: state.points, range: range, selection: selection)
                    .chartXSelection(value: $selection)
                    .frame(height: 180)
            }
            .card()

            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Battery power", systemImage: "bolt.fill", tint: Palette.discharging) {
                    if let selected {
                        Text(verbatim: "\(Format.time(selected.date)) · \(Format.power(selected.batteryPowerW, signed: true))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                PowerHistoryChart(samples: state.points, range: range, selection: selection)
                    .chartXSelection(value: $selection)
                    .frame(height: 150)
            }
            .card()

            EnergyCard(title: "Energy", totals: state.totals)

            if let summary = state.summary {
                VStack(alignment: .leading, spacing: 14) {
                    CardHeader(title: "Highlights", systemImage: "sparkles", tint: .orange)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
                        GridRow {
                            FigureView(title: "SOC range", value: "\(Format.percent(summary.socMin)) – \(Format.percent(summary.socMax))",
                                       systemImage: "arrow.up.and.down")
                            FigureView(title: "Temperature", value: temperatureRange(summary), systemImage: "thermometer.medium")
                        }
                        GridRow {
                            FigureView(title: "Peak charge", value: Format.power(summary.peakChargeW), tint: Palette.charging,
                                       systemImage: "arrow.down.to.line")
                            FigureView(title: "Peak discharge", value: Format.power(summary.peakDischargeW),
                                       tint: Palette.discharging, systemImage: "arrow.up.to.line")
                        }
                    }
                }
                .card()
            }
        }
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private func temperatureRange(_ summary: PeriodSummary) -> String {
        guard let low = summary.temperatureMin, let high = summary.temperatureMax else { return "—" }
        return "\(Format.temperature(low)) – \(Format.temperature(high))"
    }
}

// MARK: - Week / month

private struct RangeStatisticsView: View {
    var state: RangeStatisticsState
    var title: LocalizedStringKey
    @State private var selection: Date?

    var body: some View {
        let selected = selection.flatMap { state.day(matching: $0) }
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Energy per day", systemImage: "chart.bar.fill", tint: Palette.charging) {
                    if let selected {
                        Text(verbatim: "\(selected.day.formatted(.dateTime.day().month(.abbreviated))) · ↓\(Format.energy(selected.totals.chargedWh)) ↑\(Format.energy(selected.totals.dischargedWh))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                DailyEnergyChart(days: state.days, selection: selected?.day)
                    .chartXSelection(value: $selection)
                    .frame(height: 210)
            }
            .card()

            EnergyCard(title: title, totals: state.totals)

            VStack(alignment: .leading, spacing: 14) {
                CardHeader(title: "Averages", systemImage: "divide", tint: .indigo)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
                    GridRow {
                        FigureView(title: "Charged per day", value: Format.energy(state.chargedPerDay), tint: Palette.charging)
                        FigureView(title: "Discharged per day", value: Format.energy(state.dischargedPerDay),
                                   tint: Palette.discharging)
                    }
                    GridRow {
                        FigureView(title: "Cycles", value: Format.number(state.cycles, digits: 1),
                                   systemImage: "arrow.triangle.2.circlepath")
                        FigureView(title: "Days with data", value: "\(state.activeDays)", systemImage: "calendar")
                    }
                }
            }
            .card()
        }
        .sensoryFeedback(.selection, trigger: selected?.day)
    }
}

// MARK: - Shared cards

private struct EnergyCard: View {
    var title: LocalizedStringKey
    var totals: EnergyTotals

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardHeader(title: title, systemImage: "bolt.batteryblock.fill", tint: Palette.charging) {
                if totals.isEstimated {
                    Text("estimated").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
                GridRow {
                    FigureView(title: "Charged", value: Format.energy(totals.chargedWh), tint: Palette.charging,
                               systemImage: "arrow.down.to.line")
                    FigureView(title: "Discharged", value: Format.energy(totals.dischargedWh), tint: Palette.discharging,
                               systemImage: "arrow.up.to.line")
                }
                if totals.meterImportWh != nil || totals.meterExportWh != nil {
                    GridRow {
                        FigureView(title: "From grid", value: Format.energy(totals.meterImportWh), tint: Palette.meter,
                                   systemImage: "arrow.down.right")
                        FigureView(title: "To grid", value: Format.energy(totals.meterExportWh), tint: Palette.meter,
                                   systemImage: "arrow.up.right")
                    }
                }
            }
            if let share = totals.batteryShare {
                ShareBar(share: share)
            }
        }
        .card()
    }
}

/// "Battery covered 42 % of what the home drew" bar.
private struct ShareBar: View {
    var share: Double
    @State private var shown = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Battery share of home demand")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(Format.ratio(share))
                    .font(.metric(15))
                    .foregroundStyle(Palette.charging)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.meter.opacity(0.2))
                    Capsule().fill(LinearGradient(colors: [Palette.charging, Palette.socHigh], startPoint: .leading, endPoint: .trailing))
                        .frame(width: proxy.size.width * shown)
                }
            }
            .frame(height: 10)
        }
        .onAppear { withAnimation(.spring(duration: 1.1).delay(0.2)) { shown = share } }
        .onChange(of: share) { _, value in withAnimation(.spring) { shown = value } }
    }
}

private struct LifetimeCard: View {
    var snapshot: BatterySnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardHeader(title: "Lifetime", systemImage: "infinity", tint: .teal)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
                GridRow {
                    FigureView(title: "Charged", value: Format.energy(snapshot.totalChargedWh), tint: Palette.charging)
                    FigureView(title: "Discharged", value: Format.energy(snapshot.totalDischargedWh), tint: Palette.discharging)
                }
                GridRow {
                    FigureView(title: "Cycles", value: Format.number(snapshot.cycleEstimate, digits: 0),
                               systemImage: "arrow.triangle.2.circlepath")
                    FigureView(title: "Efficiency", value: Format.ratio(snapshot.roundTripEfficiency),
                               systemImage: "gauge.with.needle")
                }
            }
        }
        .card()
    }
}

private struct EmptyHistoryCard: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 40))
                .foregroundStyle(Palette.charging)
                .symbolEffect(.pulse, options: .repeating)
            Text("No history yet")
                .font(.headline)
            Text("Keep the app open for a few minutes or add a widget — statistics build up automatically.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .card(padding: 24)
    }
}

#Preview {
    StatisticsView().dependencies(.preview(tab: .statistics))
}
