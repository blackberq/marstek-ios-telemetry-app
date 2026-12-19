import Foundation
import XCTest
@testable import MarstekKit

final class OutagePlanTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Kyiv") ?? .current
        return calendar
    }()

    private func at(_ hour: Int, _ minute: Int, dayOffset: Int = 0) -> Date {
        let base = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19 + dayOffset, hour: hour, minute: minute)) ?? Date()
        return base
    }

    private let noonToFive = OutageSchedule(isEnabled: true, windows: [OutageWindow(start: (12, 0), end: (17, 0))],
                                            label: "Group 19.1")

    private func reading(at date: Date) -> BatterySnapshot {
        BatterySnapshot(timestamp: date, soc: 64, ratedCapacityWh: 5120)
    }

    private func makePlan(_ schedule: OutageSchedule, _ runtime: RuntimeEstimate?, now: Date, measuredAt: Date? = nil) -> OutagePlan? {
        OutagePlanner.plan(schedule: schedule, snapshot: reading(at: measuredAt ?? now), runtime: runtime, now: now,
                           calendar: calendar)
    }

    /// The usable energy that lasts `seconds` at `load`.
    private func runtime(seconds: TimeInterval, loadW: Double, basis: RuntimeEstimate.Basis = .currentDischarge) -> RuntimeEstimate {
        RuntimeEstimate(seconds: seconds, loadW: loadW, basis: basis, usableWh: loadW * seconds / 3600)
    }

    func testOngoingOutageRunsShortWithAdvice() throws {
        // 13:25, −820 W, empty in 2 h 59 min → 16:24; the power returns at 17:00.
        let plan = try XCTUnwrap(makePlan(noonToFive, runtime(seconds: 10_740, loadW: 820), now: at(13, 25)))
        XCTAssertTrue(plan.isOngoing)
        XCTAssertEqual(plan.emptyAt, at(16, 24))
        XCTAssertEqual(plan.powerReturnsAt, at(17, 0))
        guard case .runsShort(let by, let reduce) = plan.verdict else { return XCTFail("\(plan.verdict)") }
        XCTAssertEqual(by, 36 * 60, accuracy: 1)
        XCTAssertEqual(reduce, 140, "820 W → ≤ 683 W lasts until 17:00, rounded up to 10 W")
    }

    func testOngoingOutageLasts() throws {
        let plan = try XCTUnwrap(makePlan(noonToFive, runtime(seconds: 5 * 3600, loadW: 300), now: at(13, 0)))
        XCTAssertEqual(plan.verdict, .lasts(spare: 3600))
    }

    func testUpcomingOutageWhileChargingStartsDrainingAtTheOutage() throws {
        // 9:00, charging; 24 h average 400 W would last 4 h: from 12:00 to 16:00 → 1 h short.
        let plan = try XCTUnwrap(makePlan(noonToFive, runtime(seconds: 4 * 3600, loadW: 400, basis: .recentAverage), now: at(9, 0)))
        XCTAssertFalse(plan.isOngoing)
        XCTAssertEqual(plan.emptyAt, at(16, 0))
        guard case .runsShort(let by, _) = plan.verdict else { return XCTFail("\(plan.verdict)") }
        XCTAssertEqual(by, 3600, accuracy: 1)
    }

    func testUpcomingOutageWhileDischargingDrainsFromNow() throws {
        let plan = try XCTUnwrap(makePlan(noonToFive, runtime(seconds: 4 * 3600, loadW: 400), now: at(9, 0)))
        XCTAssertEqual(plan.emptyAt, at(13, 0))
    }

    func testWindowCrossingMidnight() throws {
        let night = OutageSchedule(isEnabled: true, windows: [OutageWindow(start: (22, 0), end: (2, 0))])
        // 01:00: the window that started yesterday at 22:00 is in progress.
        let outage = try XCTUnwrap(night.relevantOutage(at: at(1, 0), calendar: calendar))
        XCTAssertEqual(outage.start, at(22, 0, dayOffset: -1))
        XCTAssertEqual(outage.end, at(2, 0))
        // 03:00: next one tonight.
        XCTAssertEqual(night.relevantOutage(at: at(3, 0), calendar: calendar)?.start, at(22, 0))
    }

    func testPicksTheOngoingOrNearestWindow() {
        let schedule = OutageSchedule(isEnabled: true, windows: [OutageWindow(start: (18, 0), end: (22, 0)),
                                                                 OutageWindow(start: (8, 0), end: (12, 0))])
        XCTAssertEqual(schedule.relevantOutage(at: at(9, 0), calendar: calendar)?.start, at(8, 0))
        XCTAssertEqual(schedule.relevantOutage(at: at(13, 0), calendar: calendar)?.start, at(18, 0))
        XCTAssertEqual(schedule.relevantOutage(at: at(23, 0), calendar: calendar)?.start, at(8, 0, dayOffset: 1))
    }

    func testDisabledOrEmptyScheduleHasNoPlan() {
        var schedule = noonToFive
        schedule.isEnabled = false
        XCTAssertNil(makePlan(schedule, runtime(seconds: 3600, loadW: 500), now: at(13, 0)))
        XCTAssertNil(makePlan(OutageSchedule(isEnabled: true), nil, now: at(13, 0)))
    }

    func testNoLoadEstimateIsUnknown() throws {
        let plan = try XCTUnwrap(makePlan(noonToFive, nil, now: at(13, 0)))
        XCTAssertEqual(plan.verdict, .unknown(.noLoad))
        XCTAssertNil(plan.emptyAt)
    }

    func testAtReserveRunsShortForTheRestOfTheOutage() throws {
        let atReserve = RuntimeEstimate(seconds: 0, loadW: 500, basis: .currentDischarge, usableWh: 0)
        let plan = try XCTUnwrap(makePlan(noonToFive, atReserve, now: at(15, 0)))
        guard case .runsShort(let by, let reduce) = plan.verdict else { return XCTFail("\(plan.verdict)") }
        XCTAssertEqual(by, 2 * 3600, accuracy: 1)
        XCTAssertEqual(reduce, 500)
    }

    func testScheduleSurvivesSettingsRoundTripAndOldSettings() throws {
        let settings = ConnectionSettings(host: "10.0.0.2", outage: noonToFive)
        let decoded = try JSONDecoder().decode(ConnectionSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.outage, noonToFive)

        let legacy = #"{"host":"10.0.0.5","port":30000}"#
        XCTAssertEqual(try JSONDecoder().decode(ConnectionSettings.self, from: Data(legacy.utf8)).outage, OutageSchedule())
    }

    func testWindowNormalisesMinutes() {
        let window = OutageWindow(startMinute: 1500, endMinute: -60)
        XCTAssertEqual(window.startMinute, 60)
        XCTAssertEqual(window.endMinute, 1380)
        XCTAssertEqual(OutageWindow(start: (12, 0), end: (12, 0)).durationMinutes, 1440)
    }

    // MARK: Review regressions

    func testWindowKeepsWallClockTimesWhenClocksChange() throws {
        // Kyiv: clocks go forward on 29 March 2026 and back on 25 October 2026.
        for day in [29, 25] {
            let month = day == 29 ? 3 : 10
            let noon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 9)))
            let outage = try XCTUnwrap(noonToFive.relevantOutage(at: noon, calendar: calendar))
            XCTAssertEqual(calendar.component(.hour, from: outage.start), 12, "month \(month)")
            XCTAssertEqual(calendar.component(.hour, from: outage.end), 17, "month \(month)")
        }
        // A window through the night of the change keeps its clock times; its length changes by an hour.
        let night = OutageSchedule(isEnabled: true, windows: [OutageWindow(start: (1, 0), end: (5, 0))])
        let evening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 28, hour: 23)))
        let outage = try XCTUnwrap(night.relevantOutage(at: evening, calendar: calendar))
        XCTAssertEqual(calendar.component(.hour, from: outage.end), 5)
        XCTAssertEqual(outage.duration, 3 * 3600)
    }

    func testLaterMomentKeepsTheEmptyTimeOfTheReading() throws {
        // Reading at 11:10 (discharging, 2 h 59 min left); the plan is shown at 12:00 (a later
        // timeline entry) or 13:10 (stale data): the battery still runs out at 14:09.
        let estimate = runtime(seconds: 10_740, loadW: 820)
        for shownAt in [at(12, 0), at(13, 10)] {
            let result = try XCTUnwrap(makePlan(noonToFive, estimate, now: shownAt, measuredAt: at(11, 10)))
            XCTAssertEqual(result.emptyAt, at(14, 9))
            guard case .runsShort(let by, _) = result.verdict else { return XCTFail("\(result.verdict)") }
            XCTAssertEqual(by, at(17, 0).timeIntervalSince(at(14, 9)), accuracy: 1)
        }
    }

    func testAdviceUsesTheEnergyLeftNow() throws {
        // Reading at 13:25; shown at 14:25 after one more hour at 820 W: 2446 − 820 = 1626 Wh for
        // 2 h 35 min → 630 W affordable → reduce by 190 W.
        let estimate = runtime(seconds: 10_740, loadW: 820)
        let result = try XCTUnwrap(makePlan(noonToFive, estimate, now: at(14, 25), measuredAt: at(13, 25)))
        guard case .runsShort(_, let reduce) = result.verdict else { return XCTFail("\(result.verdict)") }
        XCTAssertEqual(reduce, 200)
    }

    func testPracticallyUnlimitedRuntimeHasNoSpareFigure() throws {
        let capped = RuntimeEstimate(seconds: RuntimeEstimator.maximumSeconds, loadW: 30, basis: .currentDischarge,
                                     usableWh: 5000)
        XCTAssertEqual(try XCTUnwrap(makePlan(noonToFive, capped, now: at(13, 0))).verdict, .lasts(spare: nil))
    }

    func testMissingChargeOrCapacityIsNotCalledNotDischarging() throws {
        let unknownCapacity = BatterySnapshot(timestamp: at(13, 0), soc: 64, batteryPowerW: -800)
        let result = try XCTUnwrap(OutagePlanner.plan(schedule: noonToFive, snapshot: unknownCapacity, runtime: nil,
                                                      now: at(13, 0), calendar: calendar))
        XCTAssertEqual(result.verdict, .unknown(.missingData))
    }

    func testOneBrokenWindowDoesNotEraseTheSchedule() throws {
        let json = #"{"isEnabled":true,"label":"19.1","windows":[{"startMinute":720,"endMinute":1020},{"startMinute":"oops"},{"startMinute":1500,"endMinute":-60}]}"#
        let schedule = try JSONDecoder().decode(OutageSchedule.self, from: Data(json.utf8))
        XCTAssertEqual(schedule.windows.count, 2)
        XCTAssertEqual(schedule.windows[0].startMinute, 720)
        XCTAssertEqual(schedule.windows[1].startMinute, 60, "normalised when read back")
        XCTAssertEqual(schedule.windows[1].endMinute, 1380)
    }

    func testShortfallNeverExceedsTheOutage() throws {
        // 08:00, empty at 10:00, outage 12:00–17:00: short by the whole 5 h outage, not 7 h.
        let result = try XCTUnwrap(makePlan(noonToFive, runtime(seconds: 2 * 3600, loadW: 800), now: at(8, 0)))
        guard case .runsShort(let by, _) = result.verdict else { return XCTFail("\(result.verdict)") }
        XCTAssertEqual(by, 5 * 3600, accuracy: 1)
    }

    func testBackToBackManualPeriodsAreOneOutage() throws {
        let schedule = OutageSchedule(isEnabled: true, windows: [OutageWindow(start: (20, 0), end: (0, 0)),
                                                                 OutageWindow(start: (0, 0), end: (4, 0))])
        let outage = try XCTUnwrap(schedule.relevantOutage(at: at(22, 0), calendar: calendar))
        XCTAssertEqual(outage.start, at(20, 0))
        XCTAssertEqual(outage.end, at(4, 0, dayOffset: 1), "power is back at 04:00, not 00:00")

        let overlapping = OutageSchedule(isEnabled: true, windows: [OutageWindow(start: (12, 0), end: (16, 0)),
                                                                    OutageWindow(start: (15, 0), end: (18, 0))])
        XCTAssertEqual(overlapping.relevantOutage(at: at(13, 0), calendar: calendar)?.end, at(18, 0))
    }
}

