import Foundation

/// Method names of the Marstek Local API (Rev 3.1.2) used by this app. All are read-only.
public enum MarstekMethod {
    public static let getDevice = "Marstek.GetDevice"
    public static let batteryStatus = "Bat.GetStatus"
    public static let energySystemStatus = "ES.GetStatus"
    public static let energySystemMode = "ES.GetMode"
    public static let energyMeterStatus = "EM.GetStatus"
    public static let wifiStatus = "Wifi.GetStatus"

    /// `params` for status queries: instance 0.
    public static let instanceParams: [String: JSONValue] = ["id": 0]
    /// `params` for `Marstek.GetDevice` per spec §2.2.2 / §3.1.1.
    public static let deviceParams: [String: JSONValue] = ["ble_mac": "0"]
}

/// Builds the request datagram. Key order mirrors the spec examples: `id`, `method`, `params`.
enum RPCRequestEncoder {
    static func encode(id: Int, method: String, params: [String: JSONValue]) -> Data {
        let methodText = JSONValue.string(method).jsonText()
        let paramsText = JSONValue.object(params).jsonText()
        return Data("{\"id\":\(id),\"method\":\(methodText),\"params\":\(paramsText)}".utf8)
    }
}

/// A parsed response datagram.
struct RPCResponse: Sendable {
    let id: Int?
    let source: String?
    let result: JSONValue?
    let error: (code: Int, message: String)?

    /// Returns `nil` when the datagram isn't a JSON object at all.
    init?(data: Data) {
        guard let root = JSONValue.parse(data), let object = root.objectValue else { return nil }
        id = object["id"]?.intValue
        source = object["src"]?.stringValue
        result = object["result"]
        if let errorValue = object["error"], errorValue.objectValue != nil {
            error = (
                code: errorValue["code"]?.intValue ?? 0,
                message: errorValue["message"]?.stringValue ?? "Unknown error"
            )
        } else {
            error = nil
        }
    }
}

/// One successful request/response round trip.
public struct RPCExchange: Sendable {
    public let method: String
    public let requestID: Int
    public let requestText: String
    public let responseText: String
    public let source: String?
    public let result: JSONValue
    public let attempts: Int
    public let duration: Duration
}
