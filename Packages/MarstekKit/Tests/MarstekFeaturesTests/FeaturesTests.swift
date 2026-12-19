import Foundation
import MarstekKit
import XCTest
@testable import MarstekFeatures

// MARK: - Test doubles

private final class FakeService: MarstekService, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [Result<BatterySnapshot, MarstekError>]
    private(set) var fetchCount = 0
    var deviceResult: Result<DeviceInfo, MarstekError> = .success(DeviceInfo(model: "VenusE", firmware: 154))

    init(_ results: [Result<BatterySnapshot, MarstekError>]) {
        queue = results
    }

    func fetchDeviceInfo() async throws -> DeviceInfo {
        try deviceResult.get()
    }

    func fetchSnapshot(options: FetchOptions) async throws -> BatterySnapshot {
        try next().get()
    }

    private func next() -> Result<BatterySnapshot, MarstekError> {
        lock.lock()
        defer { lock.unlock() }
        fetchCount += 1
        return queue.count > 1 ? queue.removeFirst() : (queue.first ?? .failure(.timeout))
    }
}

private final class SlowService: MarstekService, @unchecked Sendable {
    let delay: Duration
    let snapshot: BatterySnapshot

    init(delay: Duration, snapshot: BatterySnapshot) {
        self.delay = delay
        self.snapshot = snapshot
    }

    func fetchDeviceInfo() async throws -> DeviceInfo { DeviceInfo(model: "VenusE") }

    func fetchSnapshot(options: FetchOptions) async throws -> BatterySnapshot {
        // Like the real client: an answer that already arrived is returned even if cancelled.
        try? await Task.sleep(for: delay)
        return snapshot
    }
}

private final class FakeFactory: MarstekServiceMaking, @unchecked Sendable {
    private let lock = NSLock()
    var services: [String: any MarstekService] = [:]
    private(set) var made: [(ConnectionSettings, Bool)] = []

    func makeService(settings: ConnectionSettings, origin: ExchangeRecord.Origin, persistent: Bool) -> any MarstekService {
        lock.lock()
        defer { lock.unlock() }
        made.append((settings, persistent))
        return services[settings.trimmedHost] ?? FakeService([.failure(.timeout)])
    }
}

private final class CountingReloader: WidgetReloading, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func reloadAllTimelines() { lock.lock(); count += 1; lock.unlock() }
    var reloads: Int { lock.lock(); defer { lock.unlock() }; return count }
}

/// History store whose first read returns the state before a 300 ms pause (a slow file read).
private final class SlowFirstReadHistoryStore: HistoryStoring, @unchecked Sendable {
    private let base = InMemoryHistoryStore()
    private let lock = NSLock()
    private var started = false

    var firstReadStarted: Bool { lock.lock(); defer { lock.unlock() }; return started }

    func samples() -> [HistorySample] {
        let snapshot = base.samples()
        lock.lock()
        let isFirst = !started
        started = true
        lock.unlock()
        if isFirst { Thread.sleep(forTimeInterval: 0.3) }
        return snapshot
    }

    func record(_ snapshot: BatterySnapshot) -> Bool { base.record(snapshot) }
    func replaceAll(_ samples: [HistorySample]) { base.replaceAll(samples) }
    func clear() { base.clear() }
}

// MARK: - Settings & history

@MainActor
final class SettingsRepositoryTests: XCTestCase {
    func testSaveNotifiesObserversOnlyOnChange() {
        let repository = SettingsRepository(store: InMemorySharedStore(), isSharedWithWidget: true)
        var changes: [(String, String)] = []
        repository.addObserver { old, new in changes.append((old.host, new.host)) }

        repository.save(ConnectionSettings(host: "10.0.0.2"))
        repository.save(ConnectionSettings(host: "10.0.0.2"))
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes.first?.1, "10.0.0.2")
    }

    func testTargetDiffers() {
        let base = ConnectionSettings(host: "10.0.0.2")
        XCTAssertFalse(base.targetDiffers(from: ConnectionSettings(host: " 10.0.0.2 ", dischargeReservePercent: 20)))
        XCTAssertTrue(base.targetDiffers(from: ConnectionSettings(host: "10.0.0.3")))
        XCTAssertTrue(base.targetDiffers(from: ConnectionSettings(host: "10.0.0.2", port: 30001)))
    }
}

@MainActor
final class HistoryRepositoryTests: XCTestCase {
    func testLoadReadsExistingHistory() async {
        let store = InMemoryHistoryStore()
        store.replaceAll(MockProfile.history(days: 1, until: Date()))
        let repository = HistoryRepository(store: store)
        await repository.load()
        XCTAssertEqual(repository.samples.count, store.samples().count)
        XCTAssertFalse(repository.samples.isEmpty)
    }

    func testRecordDuringSlowLoadIsNotOverwritten() async throws {
        let store = SlowFirstReadHistoryStore()
        let repository = HistoryRepository(store: store)
        let loading = Task { await repository.load() }
        // Wait until a load has read the (still empty) store and is stuck in its slow read.
        while !store.firstReadStarted { try await Task.sleep(for: .milliseconds(5)) }

        let stored = await repository.record(BatterySnapshot(timestamp: Date(), soc: 50))
        await loading.value
        XCTAssertTrue(stored)
        XCTAssertEqual(repository.samples.count, 1, "a load that read before the record must not hide the new sample")
    }

    func testRecordUpdatesSamplesAndVersion() async {
        let repository = HistoryRepository(store: InMemoryHistoryStore())
        await repository.load()
        let version = repository.version
        let stored = await repository.record(BatterySnapshot(timestamp: Date(), soc: 50))
        XCTAssertTrue(stored)
        XCTAssertEqual(repository.samples.count, 1)
        XCTAssertGreaterThan(repository.version, version)
    }
}

// MARK: - Battery monitor

@MainActor
final class BatteryMonitorTests: XCTestCase {
    private var store: InMemorySharedStore!
    private var factory: FakeFactory!
    private var reloader: CountingReloader!
    private var settings: SettingsRepository!
    private var history: HistoryRepository!

    private func makeMonitor(host: String = "10.0.0.2", results: [Result<BatterySnapshot, MarstekError>]) -> BatteryMonitor {
        store = InMemorySharedStore(settings: ConnectionSettings(host: host))
        factory = FakeFactory()
        factory.services[host] = FakeService(results)
        reloader = CountingReloader()
        settings = SettingsRepository(store: store, isSharedWithWidget: true)
        history = HistoryRepository(store: InMemoryHistoryStore())
        return BatteryMonitor(settings: settings, history: history, factory: factory, cache: store, log: store,
                              widgets: reloader)
    }

    func testBackgroundAbandonsRefreshInFlightSoTheNextOneStartsAfresh() async throws {
        let monitor = makeMonitor(results: [])
        let late = BatterySnapshot(timestamp: Date(), soc: 11)
        factory.services["10.0.0.2"] = SlowService(delay: .milliseconds(400), snapshot: late)
        // The service is made at init; recreate it through a settings change that keeps the target.
        settings.save(ConnectionSettings(host: "10.0.0.2", dischargeReservePercent: 15))

        let suspended = Task { await monitor.refresh() }
        while !monitor.isRefreshing { try await Task.sleep(for: .milliseconds(5)) }
        monitor.didEnterBackground()
        XCTAssertFalse(monitor.isRefreshing)
        await suspended.value
        XCTAssertNil(monitor.snapshot, "the abandoned refresh's late answer is discarded")

        // Back in the foreground: a new refresh runs and its answer is applied.
        await monitor.refresh()
        XCTAssertEqual(monitor.snapshot, late)
        XCTAssertNil(monitor.lastError)
    }

    func testPollRetriesSoonAfterFailures() async throws {
        // Two failures in a row (Wi‑Fi still waking up), then success: both retries come quickly.
        let snapshot = BatterySnapshot.sample(.charging)
        let monitor = makeMonitor(results: [.failure(.networkUnavailable("waking up")),
                                             .failure(.networkUnavailable("still waking up")), .success(snapshot)])
        let polling = Task {
            await monitor.pollWhileActive(interval: .seconds(60), retryIntervals: [.milliseconds(30), .milliseconds(60)])
        }
        defer { polling.cancel() }
        for _ in 0..<100 where monitor.snapshot == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(monitor.snapshot, snapshot, "recovered without waiting the full interval")
        XCTAssertNil(monitor.lastError)
    }

    func testDeviceCachedForAnotherHostIsIgnored() {
        let store = InMemorySharedStore(settings: ConnectionSettings(host: "10.0.0.2"))
        store.saveDevice(CachedDevice(info: MockMarstekService.device, host: "mock"))
        let settings = SettingsRepository(store: store, isSharedWithWidget: true)
        let monitor = BatteryMonitor(settings: settings, history: HistoryRepository(store: InMemoryHistoryStore()),
                                     factory: FakeFactory(), cache: store, log: store, widgets: NoWidgetReloading())
        XCTAssertNil(monitor.device, "e.g. the former demo mode's device must not show up as the real battery")

        store.saveDevice(CachedDevice(info: MockMarstekService.device, host: "10.0.0.2"))
        let second = BatteryMonitor(settings: settings, history: HistoryRepository(store: InMemoryHistoryStore()),
                                    factory: FakeFactory(), cache: store, log: store, widgets: NoWidgetReloading())
        XCTAssertEqual(second.device, MockMarstekService.device)
    }

    func testSuccessfulRefreshUpdatesStateHistoryAndWidgets() async {
        let snapshot = BatterySnapshot.sample(.charging)
        let monitor = makeMonitor(results: [.success(snapshot)])
        await monitor.refresh()

        XCTAssertEqual(monitor.snapshot, snapshot)
        XCTAssertNil(monitor.lastError)
        XCTAssertEqual(monitor.refreshCount, 1)
        XCTAssertFalse(monitor.isRefreshing)
        XCTAssertEqual(history.samples.count, 1)
        XCTAssertEqual(reloader.reloads, 0, "no widget reloads while the app is in the foreground")
        monitor.didEnterBackground()
        XCTAssertEqual(reloader.reloads, 1, "…they are refreshed when the app leaves")
    }

    func testFailureKeepsLastSnapshotAndMarksStale() async {
        let monitor = makeMonitor(results: [.success(.sample(.charging)), .failure(.timeout)])
        await monitor.refresh()
        await monitor.refresh()
        XCTAssertNotNil(monitor.snapshot)
        XCTAssertEqual(monitor.lastError, .timeout)
        XCTAssertTrue(monitor.isShowingStaleData)
    }

    func testConcurrentRefreshesShareOneFetch() async {
        let monitor = makeMonitor(results: [.success(.sample(.idle))])
        async let first: Void = monitor.refresh()
        async let second: Void = monitor.refresh()
        _ = await (first, second)
        XCTAssertEqual((factory.services["10.0.0.2"] as? FakeService)?.fetchCount, 1)
    }

    func testUnconfiguredReportsNotConfigured() async {
        let monitor = makeMonitor(host: "", results: [])
        await monitor.refresh()
        XCTAssertEqual(monitor.lastError, .notConfigured)
    }

    func testChangingTargetResetsStateAndRebuildsService() async {
        let monitor = makeMonitor(results: [.success(.sample(.charging))])
        await monitor.refresh()
        XCTAssertNotNil(monitor.snapshot)

        let reloadsBefore = reloader.reloads
        factory.services["10.0.0.9"] = FakeService([.success(.sample(.idle))])
        settings.save(ConnectionSettings(host: "10.0.0.9"))
        XCTAssertNil(monitor.snapshot, "data belonged to the previous battery")
        XCTAssertEqual(factory.made.last?.0.host, "10.0.0.9")
        XCTAssertEqual(reloader.reloads, reloadsBefore, "widgets wait for the new battery's first refresh")

        await monitor.refresh()
        XCTAssertEqual(reloader.reloads, reloadsBefore + 1, "…and reload right after it, despite the throttle")
    }

    func testPendingWidgetReloadAlsoHappensWhenFirstRefreshFails() async {
        let monitor = makeMonitor(results: [.success(.sample(.charging))])
        await monitor.refresh()
        let reloadsBefore = reloader.reloads
        settings.save(ConnectionSettings(host: "10.0.0.8")) // no fake → times out
        await monitor.refresh()
        XCTAssertEqual(monitor.lastError, .timeout)
        XCTAssertEqual(reloader.reloads, reloadsBefore + 1)
    }

    func testCancelledRefreshDoesNotEndTheNewerOne() async throws {
        let monitor = makeMonitor(results: [])
        factory.services["10.0.0.2"] = SlowService(delay: .milliseconds(300), snapshot: .sample(.charging))
        factory.services["10.0.0.3"] = SlowService(delay: .milliseconds(600), snapshot: .sample(.idle))
        // Rebuild the service so the slow fake is used.
        settings.save(ConnectionSettings(host: "10.0.0.2", dischargeReservePercent: 13))

        let first = Task { await monitor.refresh() }
        try await Task.sleep(for: .milliseconds(50))
        settings.save(ConnectionSettings(host: "10.0.0.3")) // cancels the first refresh
        let second = Task { await monitor.refresh() }
        try await Task.sleep(for: .milliseconds(400))       // the first one has finished by now
        XCTAssertTrue(monitor.isRefreshing, "the cancelled refresh must not clear the new one's state")
        let countWhileSecondRuns = monitor.refreshCount
        await first.value
        await second.value
        XCTAssertFalse(monitor.isRefreshing)
        XCTAssertEqual(monitor.refreshCount, countWhileSecondRuns + 1)
        XCTAssertEqual(monitor.snapshot?.chargingState, .idle, "only the new battery's data is shown")
    }

    func testPolaritySettingKeepsSnapshot() async {
        let monitor = makeMonitor(results: [.success(.sample(.charging))])
        await monitor.refresh()
        var changed = settings.settings
        changed.polarity.invertBatteryPower = true
        settings.save(changed)
        XCTAssertNotNil(monitor.snapshot, "same battery, snapshot stays until the next refresh")
    }

    func testConnectionTestForUnsavedAddressUsesThrowAwayService() async {
        let monitor = makeMonitor(results: [.success(.sample(.charging))])
        factory.services["10.0.0.7"] = FakeService([])
        let result = await monitor.testConnection(ConnectionSettings(host: "10.0.0.7"))
        XCTAssertEqual(try? result.get().firmware, 154)
        XCTAssertEqual(factory.made.last?.1, false, "not persistent: must not overwrite the cache")
        XCTAssertNil(monitor.device, "device info of another battery isn't adopted")
    }
}

// MARK: - Presenters

final class PresenterTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()

    private let now = Date(timeIntervalSince1970: 1_700_000_000) // Tue 2023-11-14 22:13 UTC

    func testDashboardSummary() {
        let history = MockProfile.history(days: 2, until: now)
        let snapshot = BatterySnapshot(timestamp: now, soc: 60, batteryPowerW: -400, ratedCapacityWh: 5120)
        let summary = DashboardSummary(snapshot: snapshot, samples: history, reservePercent: 12, now: now, calendar: calendar)
        XCTAssertTrue(summary.hasChart)
        XCTAssertLessThanOrEqual(summary.last24h.count, DashboardSummary.maxPoints)
        XCTAssertGreaterThan(summary.today.chargedWh, 0)
        XCTAssertEqual(summary.runtime?.basis, .currentDischarge)
        XCTAssertNil(summary.timeToFull)
    }

    func testDayStatisticsNavigation() {
        let history = MockProfile.history(days: 3, until: now)
        let today = DayStatisticsState(samples: history, dayOffset: 0, now: now, calendar: calendar)
        XCTAssertFalse(today.canGoForward)
        XCTAssertTrue(today.canGoBack)
        XCTAssertNotNil(today.summary)

        let yesterday = DayStatisticsState(samples: history, dayOffset: 1, now: now, calendar: calendar)
        XCTAssertTrue(yesterday.canGoForward)
        XCTAssertEqual(calendar.dateComponents([.day], from: yesterday.dayStart, to: today.dayStart).day, 1)
        XCTAssertGreaterThan(yesterday.totals.dischargedWh, 1000)
    }

    func testRangeStatistics() {
        let history = MockProfile.history(days: 7, until: now)
        let week = RangeStatisticsState(samples: history, dayCount: 7, ratedWh: 5120, now: now, calendar: calendar)
        XCTAssertEqual(week.days.count, 7)
        XCTAssertGreaterThan(week.cycles ?? 0, 2)
        XCTAssertEqual(week.chargedPerDay, week.totals.chargedWh / Double(week.activeDays), accuracy: 0.001)
        XCTAssertNotNil(week.day(matching: now, calendar: calendar))
    }
}

// MARK: - Widget timeline

final class WidgetTimelineTests: XCTestCase {
    private let now = Date()

    private func loader(store: SharedStore, history: InMemoryHistoryStore = InMemoryHistoryStore(),
                        service: FakeService) -> WidgetTimelineLoader {
        let factory = FakeFactory()
        factory.services[store.loadSettings().trimmedHost] = service
        return WidgetTimelineLoader(store: store, history: history, factory: factory,
                                    budget: .seconds(2))
    }

    func testNotConfigured() async {
        let states = await loader(store: InMemorySharedStore(), service: FakeService([])).load(now: now)
        XCTAssertEqual(states.map(\.status), [.notConfigured])
    }

    func testFreshFetchIsLiveRecordsHistoryAndAddsStaleEntry() async {
        let store = InMemorySharedStore(settings: ConnectionSettings(host: "10.0.0.2"))
        let history = InMemoryHistoryStore()
        let snapshot = BatterySnapshot(timestamp: now, soc: 55, batteryPowerW: -300, ratedCapacityWh: 5000)
        let states = await loader(store: store, history: history, service: FakeService([.success(snapshot)])).load(now: now)

        XCTAssertEqual(states.count, 2)
        XCTAssertEqual(states[0].status, .live)
        XCTAssertFalse(states[0].isStale)
        XCTAssertTrue(states[1].isStale, "second entry turns stale if no reload happens")
        XCTAssertEqual(history.samples().count, 1)
        XCTAssertEqual(states[0].runtime?.basis, .currentDischarge)
    }

    func testOutageStartAddsATimelineEntryAndPlan() async throws {
        let calendar = Calendar.current
        let startMinute = (calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now) + 30) % 1440
        let outage = OutageSchedule(isEnabled: true, windows: [OutageWindow(startMinute: startMinute, endMinute: startMinute + 180)])
        let store = InMemorySharedStore(settings: ConnectionSettings(host: "10.0.0.2", outage: outage))
        let snapshot = BatterySnapshot(timestamp: now, soc: 60, batteryPowerW: -500, ratedCapacityWh: 5000)
        let states = await loader(store: store, service: FakeService([.success(snapshot)])).load(now: now)

        let start = try XCTUnwrap(outage.relevantOutage(at: now)).start
        XCTAssertTrue(states.contains { $0.date == start }, "the widget switches to 'outage in progress' on time")
        XCTAssertEqual(states.first?.outage, outage)
        let live = try XCTUnwrap(states.first?.outagePlan())
        let atStart = try XCTUnwrap(states.first { $0.date == start }?.outagePlan())
        XCTAssertNotNil(live.emptyAt)
        XCTAssertEqual(atStart.emptyAt, live.emptyAt, "a later entry doesn't push the empty time later")
        XCTAssertTrue(atStart.isOngoing)
    }

    func testOutageEntriesAlsoWhenTheBatteryIsUnreachable() async throws {
        let calendar = Calendar.current
        let startMinute = (calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now) + 20) % 1440
        let outage = OutageSchedule(isEnabled: true, windows: [OutageWindow(startMinute: startMinute, endMinute: startMinute + 120)])
        let cached = BatterySnapshot(timestamp: now.addingTimeInterval(-600), soc: 60, batteryPowerW: -500, ratedCapacityWh: 5000)
        let store = InMemorySharedStore(settings: ConnectionSettings(host: "10.0.0.2", outage: outage), snapshot: cached)
        let states = await loader(store: store, service: FakeService([.failure(.timeout)])).load(now: now)

        let start = try XCTUnwrap(outage.relevantOutage(at: now)).start
        XCTAssertEqual(states.first?.status, .stale(.timeout))
        XCTAssertTrue(states.contains { $0.date == start }, "switches to 'outage in progress' on time without a connection")
    }

    func testRecentCacheIsReusedWithoutFetching() async {
        let cached = BatterySnapshot(timestamp: now.addingTimeInterval(-30), soc: 70)
        let store = InMemorySharedStore(settings: ConnectionSettings(host: "10.0.0.2"), snapshot: cached)
        let service = FakeService([.failure(.timeout)])
        let states = await loader(store: store, service: service).load(now: now)
        XCTAssertEqual(states.first?.snapshot, cached)
        XCTAssertEqual(service.fetchCount, 0)
    }

    func testFailureWithCacheIsStaleAndLogged() async {
        let cached = BatterySnapshot(timestamp: now.addingTimeInterval(-3600), soc: 70)
        let store = InMemorySharedStore(settings: ConnectionSettings(host: "10.0.0.2"), snapshot: cached)
        let states = await loader(store: store, service: FakeService([.failure(.timeout)])).load(now: now)
        XCTAssertEqual(states.map(\.status), [.stale(.timeout)])
        XCTAssertEqual(store.loadLog().last?.origin, .widget)
    }

    func testFailureWithoutCacheIsUnavailable() async {
        let store = InMemorySharedStore(settings: ConnectionSettings(host: "10.0.0.2"))
        let states = await loader(store: store, service: FakeService([.failure(.networkUnavailable("x"))])).load(now: now)
        XCTAssertEqual(states.map(\.status), [.unavailable(.networkUnavailable("x"))])
    }

    func testCoalescingLoaderReloadsWhenSettingsChange() async {
        let store = InMemorySharedStore()
        let coalescing = CoalescingWidgetLoader(loader: loader(store: store, service: FakeService([])))
        let first = await coalescing.states(now: now)
        XCTAssertEqual(first.map(\.status), [.notConfigured])
        store.saveSettings(ConnectionSettings(host: "10.0.0.2"))
        let second = await coalescing.states(now: now)
        XCTAssertNotEqual(second.first?.status, .notConfigured, "new settings bypass the reuse window")
    }

    func testCoalescingLoaderSharesOneLoad() async {
        let store = InMemorySharedStore(settings: ConnectionSettings(host: "10.0.0.2"))
        let service = FakeService([.success(BatterySnapshot(timestamp: now, soc: 50))])
        let coalescing = CoalescingWidgetLoader(loader: loader(store: store, service: service))
        let now = self.now
        async let a = coalescing.states(now: now)
        async let b = coalescing.states(now: now)
        let (first, second) = await (a, b)
        XCTAssertEqual(first.count, second.count)
        XCTAssertEqual(service.fetchCount, 1)
    }
}

/// Presenter cost on a realistic, full history (35 days: 15-min buckets + 2 days at 1-min).
final class PresenterPerformanceTests: XCTestCase {
    private static let history: [HistorySample] = {
        let now = Date()
        let old = MockProfile.history(days: 33, until: now.addingTimeInterval(-2 * 86_400))
            .enumerated().filter { $0.offset % 3 == 0 }.map(\.element) // 30-min spacing ≈ bucketed data
        let recent = stride(from: now.addingTimeInterval(-2 * 86_400).timeIntervalSince1970,
                            through: now.timeIntervalSince1970, by: 60)
            .map { HistorySample(snapshot: MockProfile.snapshot(at: Date(timeIntervalSince1970: $0))) }
        return old + recent
    }()

    func testDashboardSummaryCost() {
        let samples = Self.history
        let snapshot = BatterySnapshot.sample(.discharging)
        measure {
            _ = DashboardSummary(snapshot: snapshot, samples: samples, reservePercent: 12)
        }
    }

    /// The part that runs on every 10 s refresh on the main thread must stay well under a frame.
    func testPerRefreshSummaryIsCheap() {
        let samples = Self.history
        let digest = HistoryDigest(samples: samples)
        let snapshot = BatterySnapshot.sample(.discharging)
        let start = ContinuousClock.now
        for _ in 0..<100 {
            _ = DashboardSummary(digest: digest, snapshot: snapshot, samples: samples, reservePercent: 12)
        }
        let perCall = (ContinuousClock.now - start) / 100
        XCTAssertLessThan(perCall, .milliseconds(2), "\(perCall) per refresh")
    }

    func testMonthStatisticsCost() {
        let samples = Self.history
        measure {
            _ = RangeStatisticsState(samples: samples, dayCount: 30, ratedWh: 5120)
        }
    }

    func testDayStatisticsCost() {
        let samples = Self.history
        measure {
            _ = DayStatisticsState(samples: samples, dayOffset: 0)
        }
    }
}

// MARK: - Raw battery data

final class RawBatteryDataTests: XCTestCase {
    func testLatestSuccessfulAnswerPerMethodAsFields() throws {
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let records = [
            ExchangeRecord(date: old, kind: .success, method: MarstekMethod.batteryStatus, host: "h",
                           response: #"{"id":1,"result":{"soc":50}}"#),
            ExchangeRecord(date: old.addingTimeInterval(10), kind: .success, method: MarstekMethod.batteryStatus, host: "h",
                           response: #"{"id":2,"src":"VenusE 3.0-x","result":{"soc":64,"bat_volt":"5230","bat_temp":255}}"#),
            ExchangeRecord(date: old.addingTimeInterval(20), kind: .timeout, method: MarstekMethod.batteryStatus, host: "h"),
            ExchangeRecord(date: old, kind: .success, method: MarstekMethod.energySystemStatus, host: "h",
                           response: #"{"id":3,"result":{"bat_soc":64,"ongrid_power":-800}}"#),
            ExchangeRecord(date: old, kind: .success, method: MarstekMethod.wifiStatus, host: "h",
                           response: #"{"id":4,"result":{"rssi":-57}}"#),
        ]
        let answers = RawBatteryData.latest(from: records)
        XCTAssertEqual(answers.map(\.method), [MarstekMethod.batteryStatus, MarstekMethod.energySystemStatus])
        let battery = try XCTUnwrap(answers.first)
        XCTAssertEqual(battery.fields.map(\.key), ["bat_temp", "bat_volt", "soc"])
        XCTAssertEqual(battery.fields.first { $0.key == "bat_volt" }?.value, #""5230""#, "strings stay visibly strings")

        let report = RawBatteryData.report(answers, device: DeviceInfo(model: "VenusE 3.0", firmware: 148))
        XCTAssertTrue(report.contains("VenusE 3.0 · firmware 148"))
        XCTAssertTrue(report.contains(#""bat_volt":"5230""#))
    }
}

// MARK: - Published outage schedule

private final class FakeScheduleFetcher: OutageScheduleFetching, @unchecked Sendable {
    private let lock = NSLock()
    var result: Result<PublishedOutages, Error>
    var delay: Duration = .zero
    private(set) var calls = 0

    init(_ result: Result<PublishedOutages, Error>) { self.result = result }

    func fetch(_ provider: ScheduleProvider, group: String) async throws -> PublishedOutages {
        lock.lock(); calls += 1; let result = self.result; let delay = self.delay; lock.unlock()
        if delay > .zero { try? await Task.sleep(for: delay) }
        return try result.get()
    }
}

private struct ManualClock: Clock {
    var now: Date
}

@MainActor
final class OutageScheduleRepositoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func published(group: String = "1.1", fetchedAt: Date) -> PublishedOutages {
        PublishedOutages(provider: .kyiv, group: group,
                         days: [.init(date: fetchedAt, status: .scheduled,
                                      outages: [DateInterval(start: fetchedAt.addingTimeInterval(3600), duration: 7200)],
                                      possible: [])],
                         updatedAt: nil, fetchedAt: fetchedAt)
    }

    private func settings(group: String?, store: InMemorySharedStore) -> SettingsRepository {
        let outage = group.map { OutageSchedule(isEnabled: true, source: .published(.kyiv, group: $0)) } ?? OutageSchedule()
        store.saveSettings(ConnectionSettings(host: "10.0.0.2", outage: outage))
        return SettingsRepository(store: store, isSharedWithWidget: true)
    }

    func testFetchesOnlyWhenDueAndCaches() async {
        let store = InMemorySharedStore()
        let fetcher = FakeScheduleFetcher(.success(published(fetchedAt: now)))
        let repository = OutageScheduleRepository(settings: settings(group: "1.1", store: store), store: store,
                                                  fetcher: fetcher, clock: ManualClock(now: now))
        await repository.refreshIfNeeded()
        await repository.refreshIfNeeded()
        XCTAssertEqual(fetcher.calls, 1, "a fresh copy isn't fetched again")
        XCTAssertEqual(repository.current?.group, "1.1")
        XCTAssertEqual(store.loadPublishedOutages()?.group, "1.1", "shared with the widget")

        await repository.refreshIfNeeded(force: true)
        XCTAssertEqual(fetcher.calls, 2)
    }

    func testFailureKeepsTheCachedCopyAndBacksOff() async {
        let store = InMemorySharedStore()
        store.savePublishedOutages(published(fetchedAt: now.addingTimeInterval(-3 * 3600)))
        let fetcher = FakeScheduleFetcher(.failure(URLError(.notConnectedToInternet)))
        let repository = OutageScheduleRepository(settings: settings(group: "1.1", store: store), store: store,
                                                  fetcher: fetcher, clock: ManualClock(now: now))
        await repository.refreshIfNeeded()
        XCTAssertNotNil(repository.current, "last good copy stays")
        XCTAssertNotNil(repository.lastError)
        await repository.refreshIfNeeded()
        XCTAssertEqual(fetcher.calls, 1, "no retry storm")
    }

    func testCancelledFetchIsNotAFailure() async {
        let store = InMemorySharedStore()
        let fetcher = FakeScheduleFetcher(.failure(URLError(.cancelled)))
        let repository = OutageScheduleRepository(settings: settings(group: "1.1", store: store), store: store,
                                                  fetcher: fetcher, clock: ManualClock(now: now))
        await repository.refreshIfNeeded()
        XCTAssertNil(repository.lastError, "a cancelled download isn't reported")
        fetcher.result = .success(published(fetchedAt: now))
        await repository.refreshIfNeeded()
        XCTAssertEqual(fetcher.calls, 2, "and doesn't block the next attempt")
        XCTAssertNotNil(repository.current)
    }

    func testAnswerForAPreviousGroupDoesNotOverwriteTheCache() async {
        let store = InMemorySharedStore()
        let settings = settings(group: "1.1", store: store)
        let fetcher = FakeScheduleFetcher(.success(published(group: "1.1", fetchedAt: now)))
        let repository = OutageScheduleRepository(settings: settings, store: store, fetcher: fetcher,
                                                  clock: ManualClock(now: now))
        fetcher.delay = .milliseconds(200)
        // The group changes to 2.1 while the 1.1 download is under way.
        let refresh = Task { await repository.refreshIfNeeded(force: true) }
        while !repository.isLoading { try? await Task.sleep(for: .milliseconds(5)) }
        settings.save(ConnectionSettings(host: "10.0.0.2",
                                         outage: OutageSchedule(isEnabled: true, source: .published(.kyiv, group: "2.1"))))
        store.savePublishedOutages(published(group: "2.1", fetchedAt: now))
        await refresh.value
        XCTAssertEqual(store.loadPublishedOutages()?.group, "2.1")
    }

    func testAnotherGroupsCopyIsNotCurrentAndManualNeverFetches() async {
        let store = InMemorySharedStore()
        store.savePublishedOutages(published(group: "2.1", fetchedAt: now))
        let fetcher = FakeScheduleFetcher(.success(published(fetchedAt: now)))
        let repository = OutageScheduleRepository(settings: settings(group: "1.1", store: store), store: store,
                                                  fetcher: fetcher, clock: ManualClock(now: now))
        XCTAssertNil(repository.current)

        let manualStore = InMemorySharedStore()
        let manual = OutageScheduleRepository(settings: settings(group: nil, store: manualStore), store: manualStore,
                                              fetcher: fetcher, clock: ManualClock(now: now))
        await manual.refreshIfNeeded(force: true)
        XCTAssertEqual(fetcher.calls, 0)
    }
}

final class WidgetPublishedScheduleTests: XCTestCase {
    func testWidgetUsesFreshCacheAndFetchesWhenOld() async {
        let now = Date()
        let outage = OutageSchedule(isEnabled: true, source: .published(.kyiv, group: "1.1"))
        let store = InMemorySharedStore(settings: ConnectionSettings(host: "10.0.0.2", outage: outage))
        let fresh = PublishedOutages(provider: .kyiv, group: "1.1", days: [], updatedAt: nil, fetchedAt: now)
        let fetcher = FakeScheduleFetcher(.success(fresh))
        let loader = WidgetTimelineLoader(store: store, history: InMemoryHistoryStore(), factory: FakeFactory(),
                                          outageFetcher: fetcher, budget: .seconds(1))

        store.savePublishedOutages(PublishedOutages(provider: .kyiv, group: "1.1", days: [], updatedAt: nil,
                                                    fetchedAt: now.addingTimeInterval(-600)))
        _ = await loader.publishedOutages(for: store.loadSettings(), now: now)
        XCTAssertEqual(fetcher.calls, 0, "the app's recent copy is enough")

        store.savePublishedOutages(PublishedOutages(provider: .kyiv, group: "1.1", days: [], updatedAt: nil,
                                                    fetchedAt: now.addingTimeInterval(-2 * 3600)))
        let result = await loader.publishedOutages(for: store.loadSettings(), now: now)
        XCTAssertEqual(fetcher.calls, 1)
        XCTAssertEqual(result?.fetchedAt, now)
    }
}
