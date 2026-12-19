import Foundation

/// Where the outage schedule comes from.
public enum OutageSource: Codable, Sendable, Equatable, Hashable {
    /// Daily periods the user enters.
    case manual
    /// The distribution operator's published schedule (YASNO) for a group, e.g. "1.1".
    case published(ScheduleProvider, group: String)
}

/// A published schedule feed: YASNO region and distribution-operator ids.
public struct ScheduleProvider: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(regionID)/\(dsoID)" }
    public let regionID: Int
    public let dsoID: Int
    /// Groups the operator uses, in display order.
    public let groups: [String]

    public init(regionID: Int, dsoID: Int, groups: [String]) {
        self.regionID = regionID
        self.dsoID = dsoID
        self.groups = groups
    }

    /// Kyiv city: DTEK Kyiv Electric Networks (ДТЕК Київські електромережі), groups 1.1…60.1.
    public static let kyiv = ScheduleProvider(regionID: 25, dsoID: 902, groups: (1...60).map { "\($0).1" })

    public static let all: [ScheduleProvider] = [.kyiv]

    public var url: URL? {
        URL(string: "https://app.yasno.ua/api/blackout-service/public/shutdowns/regions/\(regionID)/dsos/\(dsoID)/planned-outages")
    }
}

/// One group's published outages for today and (once announced) tomorrow.
public struct PublishedOutages: Codable, Sendable, Equatable {
    public struct Day: Codable, Sendable, Equatable {
        public enum Status: String, Codable, Sendable {
            /// The schedule below applies.
            case scheduled
            /// No outages this day.
            case noOutages
            /// Emergency shutdowns: the schedule doesn't apply, outages can come at any time.
            case emergency
            /// Not published yet (usually tomorrow, in the evening).
            case waiting
            case unknown
        }

        /// Local midnight of the day.
        public var date: Date
        public var status: Status
        /// Definite outages, merged.
        public var outages: [DateInterval]
        /// Possible outages (announced as "may happen"), merged.
        public var possible: [DateInterval]

        public init(date: Date, status: Status, outages: [DateInterval], possible: [DateInterval]) {
            self.date = date
            self.status = status
            self.outages = outages
            self.possible = possible
        }
    }

    public var provider: ScheduleProvider
    public var group: String
    public var days: [Day]
    /// When the operator last changed the schedule.
    public var updatedAt: Date?
    /// When the app fetched it.
    public var fetchedAt: Date

    public init(provider: ScheduleProvider, group: String, days: [Day], updatedAt: Date?, fetchedAt: Date) {
        self.provider = provider
        self.group = group
        self.days = days
        self.updatedAt = updatedAt
        self.fetchedAt = fetchedAt
    }

    /// All definite outages, ordered.
    public var outages: [DateInterval] { days.flatMap(\.outages).sorted { $0.start < $1.start } }

    /// The outage in progress at `now`, else the next one starting within `horizon`. Back-to-back
    /// periods across midnight count as one.
    public func relevantOutage(at now: Date, horizon: TimeInterval = 24 * 3600) -> DateInterval? {
        let merged = Self.merge(outages)
        if let ongoing = merged.first(where: { $0.start <= now && now < $0.end }) { return ongoing }
        return merged.first { $0.start > now && $0.start.timeIntervalSince(now) <= horizon }
    }

    /// True when the operator announced emergency shutdowns for the day containing `date`: the
    /// schedule doesn't apply and outages can come at any time.
    public func isEmergency(at date: Date) -> Bool {
        day(containing: date)?.status == .emergency
    }

    /// The day containing `date`, if published.
    public func day(containing date: Date) -> Day? {
        days.first { Self.kyiv.isDate($0.date, inSameDayAs: date) }
    }

    static func merge(_ intervals: [DateInterval]) -> [DateInterval] {
        var merged: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, interval.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                merged.append(interval)
            }
        }
        return merged
    }

    /// Schedules are in Kyiv time whatever the phone's time zone.
    static let kyiv: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Kyiv") ?? .current
        return calendar
    }()
}

// MARK: - YASNO format

/// Parses YASNO's `planned-outages` answer:
/// `{"1.1": {"today": {"date": "2026-12-19T00:00:00+02:00", "status": "ScheduleApplies",
///  "slots": [{"start": 60, "end": 300, "type": "Definite"}, …]}, "tomorrow": {…}, "updatedOn": "…"}, …}`.
/// Slot times are minutes after the day's local midnight (1440 = the next midnight).
public enum YasnoScheduleParser {
    public enum ParseError: Error, Equatable {
        case notJSON
        case groupMissing(String)
    }

    /// Groups present in the answer, sorted naturally ("2.1" before "10.1").
    public static func groups(in data: Data) -> [String] {
        guard let root = JSONValue.parse(data)?.objectValue else { return [] }
        return root.keys.filter(isGroup).sorted { $0.compare($1, options: .numeric) == .orderedAscending }
    }

    public static func parse(_ data: Data, provider: ScheduleProvider, group: String,
                             fetchedAt: Date = Date()) throws -> PublishedOutages {
        guard let root = JSONValue.parse(data)?.objectValue else { throw ParseError.notJSON }
        guard let entry = root[group]?.objectValue else { throw ParseError.groupMissing(group) }
        let days = ["today", "tomorrow"].compactMap { entry[$0].flatMap(day) }
        return PublishedOutages(provider: provider, group: group, days: days,
                                updatedAt: entry["updatedOn"]?.stringValue.flatMap(parseDate),
                                fetchedAt: fetchedAt)
    }

    static func day(_ value: JSONValue) -> PublishedOutages.Day? {
        guard let object = value.objectValue, let dateText = object["date"]?.stringValue,
              let parsed = parseDate(dateText) else { return nil }
        let midnight = PublishedOutages.kyiv.startOfDay(for: parsed)
        let status: PublishedOutages.Day.Status
        switch object["status"]?.stringValue {
        case "ScheduleApplies": status = .scheduled
        case "NoOutages": status = .noOutages
        case "EmergencyShutdowns": status = .emergency
        case "WaitingForSchedule": status = .waiting
        default: status = .unknown
        }
        var outages: [DateInterval] = []
        var possible: [DateInterval] = []
        if status == .scheduled {
            for slot in object["slots"]?.arrayValue ?? [] {
                guard let start = slot["start"]?.intValue, let end = slot["end"]?.intValue, end > start,
                      (0...1440).contains(start), (0...1440).contains(end),
                      let from = time(start, on: midnight), let to = time(end, on: midnight), to > from
                else { continue }
                let type = slot["type"]?.stringValue ?? ""
                if type == "Definite" {
                    outages.append(DateInterval(start: from, end: to))
                } else if type.hasPrefix("Possib") || type.hasPrefix("Probab") {
                    possible.append(DateInterval(start: from, end: to))
                }
            }
        }
        return PublishedOutages.Day(date: midnight, status: status, outages: PublishedOutages.merge(outages),
                                    possible: PublishedOutages.merge(possible))
    }

    /// `minutes` after the Kyiv midnight `midnight`, as wall-clock time (1440 = next midnight).
    static func time(_ minutes: Int, on midnight: Date) -> Date? {
        let calendar = PublishedOutages.kyiv
        if minutes == 1440 { return calendar.date(byAdding: .day, value: 1, to: midnight) }
        return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: midnight)
    }

    static func parseDate(_ text: String) -> Date? {
        plainFormatter.date(from: text) ?? fractionFormatter.date(from: text)
    }

    // ISO8601DateFormatter is thread-safe; creating one is expensive.
    nonisolated(unsafe) private static let plainFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    nonisolated(unsafe) private static let fractionFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func isGroup(_ key: String) -> Bool {
        key.range(of: #"^\d{1,3}\.\d{1,2}$"#, options: .regularExpression) != nil
    }
}

// MARK: - Fetching

/// Downloads a published schedule (injectable for tests).
public protocol OutageScheduleFetching: Sendable {
    func fetch(_ provider: ScheduleProvider, group: String) async throws -> PublishedOutages
}

/// Plain HTTPS GET of YASNO's public schedule. No credentials; sent rarely (see the repositories).
public struct YasnoScheduleFetcher: OutageScheduleFetching {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetch(_ provider: ScheduleProvider, group: String) async throws -> PublishedOutages {
        guard let url = provider.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return try YasnoScheduleParser.parse(data, provider: provider, group: group)
    }
}
