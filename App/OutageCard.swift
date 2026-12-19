import MarstekKit
import SwiftUI

/// "Will the battery last until the power is back?" for the outage in progress or the next one.
struct OutageCard: View {
    @Environment(AppRouter.self) private var router
    let plan: OutagePlan
    let label: String
    /// The same moment the plan was made for.
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardHeader(title: "Power outage", systemImage: "bolt.slash.fill", tint: plan.tint) {
                Text(plan.nextEventText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    verdict
                    Spacer(minLength: 4)
                    badge
                }
                VStack(alignment: .leading, spacing: 6) {
                    verdict
                    badge
                }
            }

            OutageBar(plan: plan, now: now, height: 10)

            if let advice = plan.advice {
                Label(advice, systemImage: "lightbulb.fill")
                    .font(.subheadline)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else if let explanation = plan.unknownExplanation {
                Text(explanation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Text(plan.scheduleText(label: label))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("Change") { router.selectedTab = .settings }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(Palette.charging)
            }
        }
        .card()
        .accessibilityElement(children: .combine)
    }

    private var verdict: some View {
        Label(plan.title, systemImage: plan.symbol)
            .font(.title3.weight(.semibold))
            .foregroundStyle(plan.runsShort ? plan.tint : .primary)
            .symbolRenderingMode(.hierarchical)
            .lineLimit(1)
            .fixedSize()
    }

    @ViewBuilder
    private var badge: some View {
        if let badge = plan.badge {
            Text(badge)
                .font(.footnote.weight(.bold))
                .foregroundStyle(plan.tint)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(plan.tint.opacity(0.14), in: Capsule())
        }
    }
}

/// The operator announced emergency shutdowns: the schedule doesn't apply and the power can go at
/// any time, so the useful figure is simply how long the battery lasts.
struct EmergencyOutageCard: View {
    @Environment(AppRouter.self) private var router
    let label: String
    let runtime: RuntimeEstimate?
    let snapshot: BatterySnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: "Power outage", systemImage: "bolt.slash.fill", tint: Palette.warning)
            Label("Emergency shutdowns", systemImage: "exclamationmark.triangle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Palette.warning)
                .symbolRenderingMode(.hierarchical)
            Text("The schedule doesn't apply: the power can go off at any time.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let runtime, !runtime.isAtReserve, snapshot.chargingState != .charging {
                Label(String(localized: "Empty at \(Format.time(snapshot.emptyAt(runtime)))") + " · " + runtime.durationText,
                      systemImage: "hourglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.discharging)
            }
            Divider()
            HStack {
                Text(label).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("Change") { router.selectedTab = .settings }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(Palette.charging)
            }
        }
        .card()
        .accessibilityElement(children: .combine)
    }
}

