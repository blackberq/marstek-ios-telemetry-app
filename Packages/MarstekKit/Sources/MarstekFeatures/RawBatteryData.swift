import Foundation
import MarstekKit

/// The battery's latest raw answers to the status methods, as key/value fields — what the
/// firmware actually sends, for Diagnostics and for reporting a firmware the app misreads.
public struct RawMethodAnswer: Sendable, Equatable, Identifiable {
    public struct Field: Sendable, Equatable, Identifiable {
        public var id: String { key }
        public let key: String
        /// The value as JSON text: `5230`, `"5230"`, `true`, `null`.
        public let value: String
    }

    public var id: String { method }
    public let method: String
    public let date: Date
    public let origin: ExchangeRecord.Origin
    /// Fields of `result`, sorted by key.
    public let fields: [Field]
    /// The whole response datagram.
    public let responseText: String
}

public enum RawBatteryData {
    /// Methods whose answers matter for decoding the battery's figures.
    public static let methods = [MarstekMethod.batteryStatus, MarstekMethod.energySystemStatus,
                                 MarstekMethod.energySystemMode]

    /// The newest successful answer to each of `methods`, in that order.
    public static func latest(from records: [ExchangeRecord], methods: [String] = RawBatteryData.methods) -> [RawMethodAnswer] {
        methods.compactMap { method in
            records
                .filter { $0.method == method && $0.kind == .success && $0.response != nil }
                .max { $0.date < $1.date }
                .flatMap(answer)
        }
    }

    static func answer(from record: ExchangeRecord) -> RawMethodAnswer? {
        guard let text = record.response, let root = JSONValue.parse(Data(text.utf8)),
              let result = root.objectValue?["result"]?.objectValue else { return nil }
        let fields = result.keys.sorted().map { key in
            RawMethodAnswer.Field(key: key, value: result[key]?.jsonText() ?? "null")
        }
        return RawMethodAnswer(method: record.method, date: record.date, origin: record.origin, fields: fields,
                               responseText: text)
    }

    /// Plain text to paste into a message: device, firmware and the raw answers.
    public static func report(_ answers: [RawMethodAnswer], device: DeviceInfo?) -> String {
        var lines: [String] = []
        if let device {
            lines.append("Device: \(device.model ?? "?") · firmware \(device.firmware.map(String.init) ?? "?")")
        }
        for answer in answers {
            lines.append("")
            lines.append("\(answer.method) (\(answer.date.formatted(date: .omitted, time: .standard))):")
            lines.append(answer.responseText)
        }
        return lines.joined(separator: "\n")
    }
}
