import Foundation

/// One entry of the protocol debug log: a request attempt, a stray packet or a service-level error.
public struct ExchangeRecord: Codable, Sendable, Identifiable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case success
        case timeout
        case failure
        case stray
        case note
    }

    /// Which process produced the record.
    public enum Origin: String, Codable, Sendable {
        case app
        case widget
        case test
    }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    public var origin: Origin
    public var method: String
    public var host: String
    public var requestID: Int?
    public var attempt: Int?
    public var request: String?
    public var response: String?
    public var error: String?
    public var durationMs: Int?

    public init(
        id: UUID = UUID(),
        date: Date = Date(),
        kind: Kind,
        origin: Origin = .app,
        method: String,
        host: String,
        requestID: Int? = nil,
        attempt: Int? = nil,
        request: String? = nil,
        response: String? = nil,
        error: String? = nil,
        durationMs: Int? = nil
    ) {
        self.id = id
        self.date = date
        self.kind = kind
        self.origin = origin
        self.method = method
        self.host = host
        self.requestID = requestID
        self.attempt = attempt
        self.request = request
        self.response = response
        self.error = error
        self.durationMs = durationMs
    }
}
