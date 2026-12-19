import Foundation

/// Every failure the kit can surface, each with a message fit for the UI.
public enum MarstekError: Error, Equatable, Sendable {
    /// No IP address saved yet.
    case notConfigured
    /// The host or port can't be used to open a UDP connection.
    case invalidAddress(String)
    /// The battery did not answer in time (after retries).
    case timeout
    /// iOS blocked the request: Local Network permission not granted (yet).
    case localNetworkDenied
    /// No usable route, typically not on the home Wi‑Fi.
    case networkUnavailable(String)
    /// The device actively rejected the datagram (ICMP port unreachable): wrong port or API disabled.
    case connectionRefused
    /// The device answered with a JSON-RPC error object.
    case rpc(code: Int, message: String)
    /// The device answered, but not with something we can use.
    case invalidResponse(String)
    /// The operation was cancelled (view disappeared, widget budget exceeded, ...).
    case cancelled

    /// Whether repeating the same request might help.
    public var isRetryable: Bool {
        if case .timeout = self { return true }
        return false
    }

    /// Network-level problems that make further requests in the same refresh pointless.
    public var abortsRefresh: Bool {
        switch self {
        case .notConfigured, .invalidAddress, .localNetworkDenied, .networkUnavailable, .connectionRefused, .cancelled:
            return true
        case .timeout, .rpc, .invalidResponse:
            return false
        }
    }

    /// One line for tight spaces (widgets, banners).
    public var shortMessage: String {
        switch self {
        case .notConfigured: return String(localized: "Open app to set up", bundle: .module)
        case .invalidAddress: return String(localized: "Invalid IP address", bundle: .module)
        case .timeout: return String(localized: "Battery not responding", bundle: .module)
        case .localNetworkDenied: return String(localized: "Local Network access off", bundle: .module)
        case .networkUnavailable: return String(localized: "Not on home Wi‑Fi", bundle: .module)
        case .connectionRefused: return String(localized: "Open API port closed", bundle: .module)
        case .rpc(let code, _): return String(localized: "Device error \(code)", bundle: .module)
        case .invalidResponse: return String(localized: "Unexpected response", bundle: .module)
        case .cancelled: return String(localized: "Cancelled", bundle: .module)
        }
    }

    /// Full explanation with a hint on what to do.
    public var userMessage: String {
        switch self {
        case .notConfigured:
            return String(localized: "Enter your battery's IP address in Settings.", bundle: .module)
        case .invalidAddress(let detail):
            return String(localized: "The address isn't valid (\(detail)). Use the battery's IPv4 address, e.g. 192.168.1.50, and port 30000.", bundle: .module)
        case .timeout:
            return String(localized: "The battery didn't answer. Check the IP address and port, make sure Open API is enabled in the Marstek app and that this iPhone is on the same Wi‑Fi. If another local API client (Home Assistant, Homey) is running, pause it and try again.", bundle: .module)
        case .localNetworkDenied:
            return String(localized: "iOS is blocking access to your home network. If a permission prompt just appeared, tap Allow and retry. Otherwise enable it in Settings › Privacy & Security › Local Network.", bundle: .module)
        case .networkUnavailable(let detail):
            return String(localized: "Your home network isn't reachable (\(detail)). The battery can only be read over your home Wi‑Fi or a VPN to it.", bundle: .module)
        case .connectionRefused:
            return String(localized: "The battery rejected the request. The UDP port is probably wrong or Open API is disabled in the Marstek app.", bundle: .module)
        case .rpc(let code, let message):
            return String(localized: "The battery reported an error: \(message) (code \(code)).", bundle: .module)
        case .invalidResponse(let detail):
            return String(localized: "The battery sent an unexpected response: \(detail). See Diagnostics for the raw data.", bundle: .module)
        case .cancelled:
            return String(localized: "The request was cancelled.", bundle: .module)
        }
    }
}

extension MarstekError: LocalizedError {
    public var errorDescription: String? { userMessage }
}

extension MarstekError {
    /// Wraps any error into a `MarstekError` (cancellations stay cancellations).
    public static func wrap(_ error: Error) -> MarstekError {
        if let error = error as? MarstekError { return error }
        if error is CancellationError { return .cancelled }
        return .invalidResponse(error.localizedDescription)
    }
}
