import AppKit
import ApplicationServices
import IOKit

struct CurrentActivity: Equatable {
    let app: String
    let bundleID: String
    let title: String
    let since: Date
}

/// Polls the frontmost app / window title and the user's idle time, and records
/// "heartbeats" into the database: consecutive identical samples extend one event.
@MainActor
final class Tracker: ObservableObject {
    static let shared = Tracker()

    let db = Database()

    @Published private(set) var current: CurrentActivity?
    @Published private(set) var isAway = false
    @Published private(set) var revision = 0
    /// Changes when recorded history is deleted, so cached reports must be dropped.
    @Published private(set) var dataGeneration = 0
    @Published private(set) var todayActive: TimeInterval = 0
    @Published private(set) var accessibilityGranted = AXIsProcessTrusted()
    @Published var paused = UserDefaults.standard.bool(forKey: "paused") {
        didSet {
            UserDefaults.standard.set(paused, forKey: "paused")
            poll()
        }
    }

    let pollInterval: TimeInterval = 5
    /// If two samples are further apart than this (e.g. the Mac slept), don't bridge them.
    private let maxGap: TimeInterval = 20

    private var eventID: Int64?
    private var eventStart: Date?
    private var lastBeat: Date?
    private var eventKey: String?
    private var timer: Timer?
    private var screenLocked = false
    private var screensAsleep = false

    /// Apps that mean "nobody is using the Mac".
    private static let ignoredBundles: Set<String> = [
        "com.apple.loginwindow",
        "com.apple.ScreenSaver.Engine",
    ]

    private var afkThreshold: TimeInterval {
        let minutes = UserDefaults.standard.double(forKey: "afkMinutes")
        return (minutes > 0 ? minutes : 3) * 60
    }

    private var trackTitles: Bool {
        UserDefaults.standard.object(forKey: "trackTitles") as? Bool ?? true
    }

    // MARK: Lifecycle

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t

        let ws = NSWorkspace.shared.notificationCenter
        observe(ws, NSWorkspace.didActivateApplicationNotification) { $0.poll() }
        observe(ws, NSWorkspace.willSleepNotification) { $0.finishEvent(at: Date()) }
        observe(ws, NSWorkspace.didWakeNotification) { $0.poll() }
        observe(ws, NSWorkspace.screensDidSleepNotification) { $0.screensAsleep = true; $0.poll() }
        observe(ws, NSWorkspace.screensDidWakeNotification) { $0.screensAsleep = false; $0.poll() }
        observe(ws, NSWorkspace.sessionDidResignActiveNotification) { $0.screenLocked = true; $0.poll() }
        observe(ws, NSWorkspace.sessionDidBecomeActiveNotification) { $0.screenLocked = false; $0.poll() }

        let dnc = DistributedNotificationCenter.default()
        observe(dnc, Notification.Name("com.apple.screenIsLocked")) { $0.screenLocked = true; $0.poll() }
        observe(dnc, Notification.Name("com.apple.screenIsUnlocked")) { $0.screenLocked = false; $0.poll() }

        NSLog("MacActivity: started, accessibility trusted = \(accessibilityGranted)")
        refreshToday()
        poll()
    }

    func stop() {
        finishEvent(at: Date())
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping (Tracker) -> Void) {
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        }
    }

    // MARK: Sampling

    func poll() {
        let granted = AXIsProcessTrusted()
        if granted != accessibilityGranted {
            accessibilityGranted = granted
            NSLog("MacActivity: accessibility trusted = \(granted)")
        }

        let now = Date()
        if paused || screenLocked || screensAsleep {
            finishEvent(at: now)
            setAway(screenLocked || screensAsleep)
            return
        }

        let idle = Self.idleTime()
        if idle >= afkThreshold {
            // Trim the current event back to the last keyboard/mouse input.
            finishEvent(at: now.addingTimeInterval(-idle))
            setAway(true)
            return
        }
        setAway(false)

        guard let app = NSWorkspace.shared.frontmostApplication else {
            finishEvent(at: now)
            return
        }
        let bundleID = app.bundleIdentifier ?? ""
        if Self.ignoredBundles.contains(bundleID) {
            finishEvent(at: now)
            setAway(true)
            return
        }
        let name = app.localizedName ?? (bundleID.isEmpty ? "Unknown" : bundleID)
        let title = (trackTitles && accessibilityGranted) ? Self.windowTitle(pid: app.processIdentifier) : ""
        let key = [bundleID, name, title].joined(separator: "\u{1F}")

        if let id = eventID, let last = lastBeat, now.timeIntervalSince(last) <= maxGap {
            db.updateEnd(id: id, end: now)
            if key == eventKey {
                lastBeat = now
                refreshToday()
                return
            }
        }

        // Something changed (or there's no open event): start a new one.
        eventID = db.insert(start: now, end: now, app: name, bundleID: bundleID, title: title)
        eventStart = now
        lastBeat = now
        eventKey = key
        current = CurrentActivity(app: name, bundleID: bundleID, title: title, since: now)
        refreshToday()
    }

    /// Closes the open event, ending it no later than `date`.
    private func finishEvent(at date: Date) {
        guard let id = eventID, let start = eventStart, let last = lastBeat else { return }
        let end = max(start, min(date, last.addingTimeInterval(maxGap)))
        db.updateEnd(id: id, end: end)
        eventID = nil
        eventStart = nil
        lastBeat = nil
        eventKey = nil
        current = nil
        refreshToday()
    }

    private func setAway(_ away: Bool) {
        if away != isAway { isAway = away }
    }

    private func refreshToday() {
        if let today = Calendar.current.dateInterval(of: .day, for: Date()) {
            todayActive = db.totalDuration(in: today)
        }
        revision &+= 1
    }

    // MARK: Actions

    func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func deleteAllData() {
        finishEvent(at: Date())
        db.deleteAll()
        dataGeneration += 1
        refreshToday()
        poll()
    }

    // MARK: System queries

    /// Seconds since the last keyboard / mouse / trackpad input.
    static func idleTime() -> TimeInterval {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return 0 }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() else { return 0 }
        if let number = value as? NSNumber {
            return number.doubleValue / 1_000_000_000
        }
        return 0
    }

    /// Writes what the tracker can see right now to diagnostics.txt next to the database.
    static func writeDiagnostics() {
        var lines = ["date: \(Date())", "AXIsProcessTrusted: \(AXIsProcessTrusted())",
                     "bundle: \(Bundle.main.bundlePath)", "idle: \(Int(idleTime()))s"]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let el = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.5)
            var window: CFTypeRef?
            let winErr = AXUIElementCopyAttributeValue(el, kAXFocusedWindowAttribute as CFString, &window)
            var titleDesc = "-"
            if winErr == .success, let window, CFGetTypeID(window) == AXUIElementGetTypeID() {
                var title: CFTypeRef?
                let tErr = AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title)
                titleDesc = "titleErr=\(tErr.rawValue) title=\((title as? String) ?? "nil")"
            }
            lines.append("\(app.localizedName ?? "?") front=\(app.isActive) winErr=\(winErr.rawValue) \(titleDesc)")
        }
        let url = Database.directory.appendingPathComponent("diagnostics.txt")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Title of the focused window of `pid` (requires Accessibility permission).
    static func windowTitle(pid: pid_t) -> String {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return "" }
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success else {
            return ""
        }
        return (title as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
