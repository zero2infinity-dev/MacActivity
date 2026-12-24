import ApplicationServices
import Foundation

/// Recognises private browser windows. No browser says so outright, so this goes by the
/// labels they show, which are only known for English.
enum PrivateWindows {
    /// What each browser puts at the end of a private window's title.
    private static let titleEndings: [String: [String]] = {
        let chrome = [" (Incognito)"], edge = ["InPrivate", "(InPrivate)"], brave = [" (Private)", "(Private window)"]
        let firefox = ["Private Browsing", "(Private Browsing)"]
        var map = ["com.apple.Safari": [", Private Browsing", "— Private Browsing"],
                   "com.apple.SafariTechnologyPreview": [", Private Browsing", "— Private Browsing"],
                   "org.chromium.Chromium": chrome]
        for channel in ["", ".beta", ".dev", ".canary"] { map["com.google.Chrome" + channel] = chrome }
        for channel in ["", ".Beta", ".Dev", ".Canary"] { map["com.microsoft.edgemac" + channel] = edge }
        for channel in ["", ".beta", ".nightly"] { map["com.brave.Browser" + channel] = brave }
        for id in ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"] { map[id] = firefox }
        return map
    }()

    static func isPrivate(title: String, bundleID: String) -> Bool {
        titleEndings[bundleID]?.contains { title.hasSuffix($0) } ?? false
    }

    static func isPrivate(title: String, bundleID: String, pid: pid_t) -> Bool {
        isPrivate(title: title, bundleID: bundleID)
            || (bundleID.hasPrefix("com.apple.Safari") && safariMenuSaysPrivate(pid: pid))
    }

    /// Safari's Window menu offers "Move Tab to New Private Window" only while a private window is in front.
    private static func safariMenuSaysPrivate(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let bar: AXUIElement = element(app, kAXMenuBarAttribute) else { return false }
        for menu in children(bar) where string(menu, kAXTitleAttribute) == "Window" {
            for item in children(menu).flatMap(children) where string(item, kAXTitleAttribute) == "Move Tab to New Private Window" {
                return true
            }
        }
        return false
    }

    private static func element(_ of: AXUIElement, _ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(of, name as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func children(_ of: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(of, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func string(_ of: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(of, name as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
