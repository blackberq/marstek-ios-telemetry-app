import Foundation
import Network

/// Makes iOS show the Local Network permission prompt on first launch, before any battery
/// address is known. Browsing for a Bonjour service type declared in `NSBonjourServices`
/// triggers the prompt without needing the multicast entitlement.
@MainActor
enum LocalNetworkPermission {
    private static let requestedKey = "localNetworkPromptRequested"
    private static var browser: NWBrowser?

    static func requestOnFirstLaunch() {
        guard !UserDefaults.standard.bool(forKey: requestedKey) else { return }
        UserDefaults.standard.set(true, forKey: requestedKey)
        trigger()
    }

    static func trigger() {
        browser?.cancel()
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjour(type: "_marstek._udp", domain: nil), using: parameters)
        browser.start(queue: .main)
        self.browser = browser
        // The prompt only needs the browse attempt; stop shortly after.
        Task {
            try? await Task.sleep(for: .seconds(8))
            browser.cancel()
            if self.browser === browser { self.browser = nil }
        }
    }
}
