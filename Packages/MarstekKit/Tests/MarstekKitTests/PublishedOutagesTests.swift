import Foundation
import XCTest
@testable import MarstekKit

final class PublishedOutagesTests: XCTestCase {
    private let kyiv = PublishedOutages.kyiv

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        kyiv.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? Date()
    }

    private func group(_ name: String) throws -> PublishedOutages {
        try YasnoScheduleParser.parse(try Fixture.data("yasno_kyiv"), provider: .kyiv, group: name,
                                      fetchedAt: at(19, 9))
    }

    func testParsesDefiniteOutagesInKyivTime() throws {
        let schedule = try group("1.1")
        let today = try XCTUnwrap(schedule.days.first)
        XCTAssertEqual(today.status, .scheduled)
        XCTAssertEqual(today.date, at(19, 0))
        XCTAssertEqual(today.outages, [DateInterval(start: at(19, 1), end: at(19, 5)),
                                       DateInterval(start: at(19, 10), end: at(19, 17)),
                                       DateInterval(start: at(19, 21), end: at(20, 0))])
        XCTAssertNotNil(schedule.updatedAt)
        XCTAssertEqual(YasnoScheduleParser.groups(in: try Fixture.data("yasno_kyiv")), ["1.1", "2.1", "10.1"])
    }

    func testRelevantOutageMergesAcrossMidnight() throws {
        let schedule = try group("1.1")
        // 21:00–24:00 today and 00:00–02:00 tomorrow are one outage.
        XCTAssertEqual(schedule.relevantOutage(at: at(19, 20)), DateInterval(start: at(19, 21), end: at(20, 2)))
        XCTAssertEqual(schedule.relevantOutage(at: at(19, 12)), DateInterval(start: at(19, 10), end: at(19, 17)))
        XCTAssertNil(schedule.relevantOutage(at: at(20, 3)), "nothing more published")
    }

    func testStatusesAndPossibleOutages() throws {
        let quiet = try group("2.1")
        XCTAssertEqual(quiet.days.map(\.status), [.noOutages, .waiting])
        XCTAssertTrue(quiet.outages.isEmpty)

        let possible = try group("10.1")
        XCTAssertEqual(possible.days.first?.possible, [DateInterval(start: at(19, 8), end: at(19, 12))])
        XCTAssertTrue(possible.outages.isEmpty, "possible outages don't count as definite")
        XCTAssertEqual(possible.days.last?.status, .emergency)
    }

    func testMissingGroupOrGarbage() {
        XCTAssertThrowsError(try group("61.1")) { XCTAssertEqual($0 as? YasnoScheduleParser.ParseError, .groupMissing("61.1")) }
        XCTAssertThrowsError(try YasnoScheduleParser.parse(Data("<html>".utf8), provider: .kyiv, group: "1.1"))
    }

    func testScheduleFollowsPublishedGroupOnly() throws {
        let published = try group("1.1")
        let following = OutageSchedule(isEnabled: true, source: .published(.kyiv, group: "1.1"))
        XCTAssertTrue(following.isActive)
        XCTAssertEqual(following.relevantOutage(at: at(19, 9), published: published)?.start, at(19, 10))
        XCTAssertNil(following.relevantOutage(at: at(19, 9), published: nil), "no data yet")

        let other = OutageSchedule(isEnabled: true, source: .published(.kyiv, group: "2.1"))
        XCTAssertNil(other.relevantOutage(at: at(19, 9), published: published), "another group's data is never used")

        // The plan uses it like a manual window.
        let snapshot = BatterySnapshot(timestamp: at(19, 11), soc: 64, ratedCapacityWh: 5120)
        let runtime = RuntimeEstimate(seconds: 3 * 3600, loadW: 800, basis: .currentDischarge, usableWh: 2400)
        let plan = try XCTUnwrap(OutagePlanner.plan(schedule: following, published: published, snapshot: snapshot,
                                                    runtime: runtime, now: at(19, 11), calendar: kyiv))
        XCTAssertEqual(plan.powerReturnsAt, at(19, 17))
        XCTAssertEqual(plan.emptyAt, at(19, 14))
    }

    func testSourceSurvivesSettingsRoundTripAndOldSettings() throws {
        let settings = ConnectionSettings(host: "10.0.0.2",
                                          outage: OutageSchedule(isEnabled: true, source: .published(.kyiv, group: "1.1")))
        let decoded = try JSONDecoder().decode(ConnectionSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.outage.source, .published(.kyiv, group: "1.1"))

        let legacy = #"{"host":"10.0.0.5","outage":{"isEnabled":true,"windows":[{"startMinute":720,"endMinute":1020}]}}"#
        XCTAssertEqual(try JSONDecoder().decode(ConnectionSettings.self, from: Data(legacy.utf8)).outage.source, .manual)
    }

    func testCacheRoundTrip() throws {
        let published = try group("1.1")
        let store = InMemorySharedStore()
        store.savePublishedOutages(published)
        XCTAssertEqual(store.loadPublishedOutages(), published)
        let encoded = try JSONDecoder().decode(PublishedOutages.self, from: JSONEncoder().encode(published))
        XCTAssertEqual(encoded, published)
    }

    func testEmergencyDay() throws {
        let emergency = try group("10.1")
        XCTAssertFalse(emergency.isEmergency(at: at(19, 12)))
        XCTAssertTrue(emergency.isEmergency(at: at(20, 12)), "tomorrow: emergency shutdowns")
    }
}

