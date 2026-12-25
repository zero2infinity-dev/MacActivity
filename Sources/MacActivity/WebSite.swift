import ApplicationServices
import Foundation

/// Finds out which website a browser window shows, through the same Accessibility permission as
/// window titles. Only the site is kept, never the full address.
enum WebSite {
    /// The site shown in `window`; empty if it isn't a web page, nil if the browser didn't say.
    static func current(in window: AXUIElement, bundleID: String) -> String? {
        if let address = string(window, kAXDocumentAttribute) { return site(of: address) }
        // Safari doesn't. Chromium does, except in odd windows, and it builds its
        // whole accessibility tree, slowing every page down, once asked about page contents.
        guard bundleID.hasPrefix("com.apple.Safari") || bundleID.hasPrefix("org.mozilla.") else { return nil }
        return webArea(in: window).flatMap(string).map(site)
    }

    /// "https://www.example.com/a?b" → "example.com". Local servers keep their port, which tells projects apart.
    static func site(of address: String) -> String {
        guard let url = URLComponents(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
              var host = url.host?.lowercased(), !host.isEmpty else { return "" }
        if host.hasPrefix("www."), host.dropFirst(4).contains(".") { host.removeFirst(4) }
        if let port = url.port, port != 80, port != 443 { host += ":\(port)" }
        return host
    }

    /// The page nested in the window's split views, tab views and scroll views. Everything else
    /// is skipped, as there can be hundreds of tab buttons.
    private static func webArea(in window: AXUIElement) -> AXUIElement? {
        let containers: Set = [kAXWindowRole, kAXSplitGroupRole, kAXTabGroupRole, kAXGroupRole, kAXScrollAreaRole]
        var level = [window]
        for _ in 0..<10 {
            var next: [AXUIElement] = []
            for element in level {
                guard let role = string(element, kAXRoleAttribute) else { continue }
                if role == "AXWebArea" { return element }
                guard containers.contains(role) else { continue }
                var children: CFTypeRef?
                AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
                next += children as? [AXUIElement] ?? []
            }
            level = next
        }
        return nil
    }

    private static func string(_ element: AXUIElement) -> String? { string(element, kAXURLAttribute) }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String ?? (value as? URL)?.absoluteString
    }
}
