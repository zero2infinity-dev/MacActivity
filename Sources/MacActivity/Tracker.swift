import AppKit
import ApplicationServices
import IOKit

struct CurrentActivity: Equatable {
    let app: String
    let bundleID: String
    let title: String
    let site: String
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
    /// The current app or window is excluded, so nothing is being recorded.
    @Published private(set) var isExcluded = false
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
    private lazy var recorder = EventRecorder(db: db, maxGap: 20)
    private var timer: Timer?
    private var screenLocked = false
    private var screensAsleep = false
    /// Last time a call or video was seen while there was no input.
    private var lastMedia = Date.distantPast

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

    private var trackSites: Bool {
        UserDefaults.standard.object(forKey: "trackSites") as? Bool ?? true
    }

    private var countMedia: Bool {
        UserDefaults.standard.object(forKey: "countMedia") as? Bool ?? true
    }

    // MARK: Lifecycle

    func start() {
        guard timer == nil else { return }
        // Browsers and other apps are asked about their windows on the main thread, so don't wait for one that hangs.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
        let t = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t

        let ws = NSWorkspace.shared.notificationCenter
        observe(ws, NSWorkspace.didActivateApplicationNotification) { $0.poll() }
        observe(ws, NSWorkspace.willSleepNotification) { $0.finishEvent(at: $0.lastPresence(now: Date())) }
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
        // Whenever the user is away, recorded time ends when they were last known to be there.
        if !paused, !screenLocked, !screensAsleep, countMedia, Self.idleTime() >= pollInterval,
           let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           MediaPresence.snapshot().isPresent(front: front) {
            lastMedia = now
        }
        let lastPresence = lastPresence(now: now)
        if screenLocked || screensAsleep {
            finishEvent(at: lastPresence)
            setAway(true)
            return
        }
        if paused {
            finishEvent(at: now)
            setAway(false)
            setExcluded(false)
            return
        }
        if now.timeIntervalSince(lastPresence) >= afkThreshold {
            finishEvent(at: lastPresence)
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
            finishEvent(at: lastPresence)
            setAway(true)
            return
        }
        let name = app.localizedName ?? (bundleID.isEmpty ? "Unknown" : bundleID)

        let exclusions = Exclusions.shared
        var rule = exclusions.rule(for: bundleID)
        var title = "", site = ""
        if rule != .ignore, accessibilityGranted, let window = Self.focusedWindow(pid: app.processIdentifier) {
            let windowTitle = Self.title(of: window)
            if exclusions.privateWindows != .full, PrivateWindows.isPrivate(title: windowTitle, bundleID: bundleID, pid: app.processIdentifier) {
                rule = exclusions.privateWindows
            }
            if trackTitles, rule == .full { title = windowTitle }
            if trackSites, rule == .full, AutomaticCategory.browsers.contains(bundleID) {
                // If a busy browser doesn't answer, assume the same window still shows the same site.
                let last = current.flatMap { $0.bundleID == bundleID && $0.title == title && !title.isEmpty ? $0.site : nil }
                site = WebSite.current(in: window, bundleID: bundleID) ?? last ?? ""
            }
        }
        setExcluded(rule == .ignore)
        if rule == .ignore {
            recorder.close(at: now)
            current = nil
            refreshToday()
            return
        }

        if recorder.record(app: name, bundleID: bundleID, title: title, site: site, at: now, lastPresence: lastPresence) {
            current = CurrentActivity(app: name, bundleID: bundleID, title: title, site: site, since: now)
        }
        refreshToday()
    }

    /// Closes the open event and drops any time recorded after `date`.
    private func finishEvent(at date: Date) {
        recorder.finish(at: date)
        guard current != nil else { return }
        current = nil
        refreshToday()
    }

    private func setExcluded(_ excluded: Bool) {
        if excluded != isExcluded { isExcluded = excluded }
    }

    private func setAway(_ away: Bool) {
        if away { setExcluded(false) }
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

    /// The last keyboard/mouse input, or the last moment of a call or video if that was later.
    private func lastPresence(now: Date) -> Date {
        max(now.addingTimeInterval(-Self.idleTime()), min(lastMedia, now))
    }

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
                if let id = app.bundleIdentifier, AutomaticCategory.browsers.contains(id) {
                    let start = Date()
                    let site = WebSite.current(in: window as! AXUIElement, bundleID: id)
                    lines.append("site of \(id): \(site ?? "nil"), \(Int(Date().timeIntervalSince(start) * 1000)) ms")
                }
            }
            lines.append("\(app.localizedName ?? "?") front=\(app.isActive) winErr=\(winErr.rawValue) \(titleDesc)")
        }
        let url = Database.directory.appendingPathComponent("diagnostics.txt")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// The focused window of `pid` (requires Accessibility permission).
    private static func focusedWindow(pid: pid_t) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        return (window as! AXUIElement)
    }

    private static func title(of window: AXUIElement) -> String {
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success else { return "" }
        return (title as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
