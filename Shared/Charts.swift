import Charts
import MarstekKit
import SwiftUI

/// State of charge over time: gradient area + line, broken at gaps.
struct SocHistoryChart: View {
    var samples: [HistorySample]
    var range: ClosedRange<Date>
    var compact = false
    /// Highlighted point (interactive charts).
    var selection: Date?

    var body: some View {
        let segments = HistoryStatistics.segments(samples.filter { $0.soc != nil })
        Chart {
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                ForEach(segment, id: \.date) { sample in
                    AreaMark(
                        x: .value("Time", sample.date),
                        yStart: .value("Base", 0),
                        yEnd: .value("SOC", sample.soc ?? 0),
                        series: .value("Segment", index)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(LinearGradient(colors: [Palette.socHigh.opacity(0.35), Palette.socHigh.opacity(0.02)],
                                                    startPoint: .top, endPoint: .bottom))
                    LineMark(
                        x: .value("Time", sample.date),
                        y: .value("SOC", sample.soc ?? 0),
                        series: .value("Segment", index)
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: compact ? 2 : 2.5, lineCap: .round))
                    .foregroundStyle(Palette.socHigh)
                }
            }
            if let selection, let point = nearest(to: selection) {
                RuleMark(x: .value("Selected", point.date))
                    .foregroundStyle(Color.secondary.opacity(0.4))
                PointMark(x: .value("Time", point.date), y: .value("SOC", point.soc ?? 0))
                    .symbolSize(70)
                    .foregroundStyle(Palette.socHigh)
            }
        }
        .chartXScale(domain: range)
        .chartYScale(domain: 0...100)
        .chartYAxis {
            if compact {
                AxisMarks(values: [0, 50, 100]) { _ in AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15)) }
            } else {
                AxisMarks(position: .trailing, values: [0, 25, 50, 75, 100]) { value in
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel { Text(Format.percent(value.as(Double.self))) }
                }
            }
        }
        .chartXAxis {
            if compact {
                AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(0.1))
                }
            } else {
                AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(0.1))
                    AxisValueLabel(format: .dateTime.hour())
                }
            }
        }
    }

    func nearest(to date: Date) -> HistorySample? {
        samples.filter { $0.soc != nil }.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

/// Battery power over time: green above zero (charging), orange below (discharging).
struct PowerHistoryChart: View {
    var samples: [HistorySample]
    var range: ClosedRange<Date>
    var selection: Date?

    var body: some View {
        let segments = HistoryStatistics.segments(samples.filter { $0.batteryPowerW != nil })
        Chart {
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                ForEach(segment, id: \.date) { sample in
                    let power = sample.batteryPowerW ?? 0
                    AreaMark(x: .value("Time", sample.date), y: .value("Power", max(power, 0)),
                             series: .value("Segment", "c\(index)"))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [Palette.charging.opacity(0.7), Palette.charging.opacity(0.15)],
                                                        startPoint: .top, endPoint: .bottom))
                    AreaMark(x: .value("Time", sample.date), y: .value("Power", min(power, 0)),
                             series: .value("Segment", "d\(index)"))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [Palette.discharging.opacity(0.15), Palette.discharging.opacity(0.7)],
                                                        startPoint: .top, endPoint: .bottom))
                }
            }
            RuleMark(y: .value("Zero", 0))
                .foregroundStyle(Color.secondary.opacity(0.3))
            if let selection {
                RuleMark(x: .value("Selected", selection))
                    .foregroundStyle(Color.secondary.opacity(0.4))
            }
        }
        .chartXScale(domain: range)
        .chartYAxis {
            AxisMarks(position: .trailing) { value in
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                AxisValueLabel { Text(Format.power(value.as(Double.self), signed: true)) }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.1))
                AxisValueLabel(format: .dateTime.hour())
            }
        }
    }
}

/// Charged vs discharged energy per day.
struct DailyEnergyChart: View {
    var days: [DayEnergy]
    var selection: Date?

    var body: some View {
        Chart {
            ForEach(days) { day in
                BarMark(
                    x: .value("Day", day.day, unit: .day),
                    y: .value("Energy", day.totals.chargedWh / 1000)
                )
                .foregroundStyle(by: .value("Kind", String(localized: "Charged")))
                .position(by: .value("Kind", String(localized: "Charged")))
                .cornerRadius(3)
                BarMark(
                    x: .value("Day", day.day, unit: .day),
                    y: .value("Energy", day.totals.dischargedWh / 1000)
                )
                .foregroundStyle(by: .value("Kind", String(localized: "Discharged")))
                .position(by: .value("Kind", String(localized: "Discharged")))
                .cornerRadius(3)
            }
            if let selection {
                RuleMark(x: .value("Selected", selection, unit: .day))
                    .foregroundStyle(Color.secondary.opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 18))
                    .zIndex(-1)
            }
        }
        .chartForegroundStyleScale([
            String(localized: "Charged"): Palette.charging,
            String(localized: "Discharged"): Palette.discharging,
        ])
        .chartLegend(position: .top, alignment: .leading)
        .chartYAxis {
            AxisMarks(position: .trailing) { value in
                AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                AxisValueLabel { Text(Format.energy((value.as(Double.self) ?? 0) * 1000)) }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: days.count > 10 ? 7 : 1)) { _ in
                AxisValueLabel(format: days.count > 10 ? .dateTime.day().month(.abbreviated) : .dateTime.weekday(.narrow),
                               centered: true)
            }
        }
    }
}
