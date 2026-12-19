import MarstekKit
import SwiftUI

// Texts and visuals for "will the battery last until the power is back?", shared by the app and
// the widgets.

extension OutageSchedule {
    /// "Group 1.1 · YASNO" for a published schedule, the user's note for a manual one.
    var displayLabel: String {
        if let followed = publishedGroup {
            return String(localized: "Group \(followed.group)") + " · YASNO"
        }
        return label
    }
}

extension OutagePlan {
    /// Red when it runs short, green when it lasts, grey without an estimate.
    var tint: Color {
        switch verdict {
        case .runsShort: return Palette.warning
        case .lasts: return Palette.charging
        case .unknown: return Palette.idle
        }
    }

    var symbol: String {
        switch verdict {
        case .runsShort: return "exclamationmark.triangle.fill"
        case .lasts: return "checkmark.circle.fill"
        case .unknown: return "questionmark.circle.fill"
        }
    }

    /// "Empty at 16:24" / "Lasts until power returns" / "Not discharging" / "Can't estimate".
    var title: String {
        switch verdict {
        case .runsShort: return emptyAt.map { String(localized: "Empty at \(Format.time($0))") } ?? ""
        case .lasts: return String(localized: "Lasts until power returns")
        case .unknown(.noLoad): return String(localized: "Not discharging")
        case .unknown(.missingData): return String(localized: "Can't estimate")
        }
    }

    /// Why there is no estimate, for the app's card.
    var unknownExplanation: LocalizedStringKey? {
        switch verdict {
        case .unknown(.noLoad):
            return "The battery isn't discharging and no consumption is known yet, so there's nothing to estimate from."
        case .unknown(.missingData):
            return "The battery doesn't report its charge level or capacity, so the time can't be estimated."
        default:
            return nil
        }
    }

    /// "Short by 36 min" / "Spare 1 h 10 min".
    var badge: String? {
        switch verdict {
        case .runsShort(let by, _): return String(localized: "Short by \(Format.duration(by))")
        case .lasts(let spare): return spare.map { String(localized: "Spare \(Format.duration($0))") }
        case .unknown: return nil
        }
    }

    /// "Reduce the load by about 140 W to last until 17:00."
    var advice: String? {
        guard case .runsShort(_, let reduce) = verdict, reduce > 0, let loadW, reduce < loadW else { return nil }
        // A no-break space keeps "140 W" on one line.
        let watts = Format.power(reduce).replacingOccurrences(of: " ", with: "\u{00A0}")
        return String(localized: "Reduce the load by about \(watts) to last until \(Format.time(powerReturnsAt)).")
    }

    /// "Power back at 17:00", or "Outage at 12:00" before it starts.
    var nextEventText: String {
        isOngoing
            ? String(localized: "Power back at \(Format.time(powerReturnsAt))")
            : String(localized: "Outage at \(Format.time(outage.start))")
    }

    /// "Group 19.1 · Outage 12:00–17:00".
    func scheduleText(label: String) -> String {
        let period = String(localized: "Outage \(Format.time(outage.start))–\(Format.time(outage.end))")
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? period : "\(trimmed) · \(period)"
    }
}

/// The outage as a bar: the part already behind (grey), the part the battery covers (orange) and
/// the part it can't (red).
struct OutageBar: View {
    let plan: OutagePlan
    let now: Date
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let total = max(plan.outage.duration, 1)
            let x = { (date: Date) -> CGFloat in
                CGFloat(min(max(date.timeIntervalSince(plan.outage.start) / total, 0), 1)) * width
            }
            let nowX = x(now)
            let emptyX = plan.emptyAt.map(x) ?? nowX
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.ringTrack)
                if plan.emptyAt != nil {
                    segment(from: nowX, to: emptyX, color: Palette.discharging)
                    segment(from: emptyX, to: width, color: Palette.warning)
                }
                segment(from: 0, to: nowX, color: Palette.idle.opacity(0.55))
            }
        }
        .frame(height: height)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func segment(from start: CGFloat, to end: CGFloat, color: Color) -> some View {
        if end - start > 0.5 {
            Rectangle()
                .fill(color)
                .frame(width: end - start)
                .offset(x: start)
        }
    }
}

/// Texts for a published schedule day.
enum PublishedDayText {
    /// "01:00–05:00, 10:00–17:00", "No outages", "Not published yet", "Emergency shutdowns".
    static func summary(_ day: PublishedOutages.Day) -> String {
        switch day.status {
        case .scheduled:
            guard !day.outages.isEmpty else { return String(localized: "No outages") }
            return day.outages
                .map { "\(Format.time($0.start))–\(Format.time($0.end))" }
                .joined(separator: ", ")
        case .noOutages: return String(localized: "No outages")
        case .waiting: return String(localized: "Not published yet")
        case .emergency: return String(localized: "Emergency shutdowns")
        case .unknown: return "—"
        }
    }
}
