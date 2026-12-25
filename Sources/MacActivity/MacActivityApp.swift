import ServiceManagement
import SwiftUI

@main
struct MacActivityApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var tracker = Tracker.shared
    @AppStorage("showMenuBarTime") private var showMenuBarTime = true

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environmentObject(tracker)
        } label: {
            MenuBarLabel(tracker: tracker, showTime: showMenuBarTime)
        }
        .menuBarExtraStyle(.window)

        Window("MacActivity", id: "dashboard") {
            DashboardView()
                .environmentObject(tracker)
                .onAppear { WindowActivation.shown() }
                .onDisappear { WindowActivation.hidden() }
        }
        .defaultSize(width: 1060, height: 820)
        .defaultLaunchBehavior(.suppressed)

        Window("MacActivity Settings", id: "settings") {
            SettingsView()
                .environmentObject(tracker)
                .onAppear { WindowActivation.shown() }
                .onDisappear { WindowActivation.hidden() }
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        Window("MacActivity Categories", id: "categories") {
            CategoriesView()
                .environmentObject(tracker)
                .onAppear { WindowActivation.shown() }
                .onDisappear { WindowActivation.hidden() }
        }
        .defaultSize(width: 660, height: 700)
        .defaultLaunchBehavior(.suppressed)
    }
}

extension Notification.Name {
    static let openDashboard = Notification.Name("MacActivity.openDashboard")
}

/// The menu bar label is the only view that is always alive, so it also handles
/// requests to open the dashboard (first launch, re-launching the app from Finder).
private struct MenuBarLabel: View {
    @ObservedObject var tracker: Tracker
    let showTime: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: tracker.paused ? "pause.circle" : "chart.bar.xaxis")
            if showTime {
                Text(formatShort(tracker.todayActive))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openDashboard)) { _ in
            openWindow(id: "dashboard")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = ProcessInfo.processInfo.arguments
        // `open -n -a MacActivity --args --diagnose` works beside a running copy, so it mustn't record.
        if args.contains("--diagnose") {
            Tracker.writeDiagnostics()
            exit(0)
        }
        Tracker.shared.start()

        // `open -a MacActivity --args --enable-launch-at-login` (or --disable-…) from a shell.
        do {
            if args.contains("--enable-launch-at-login") { try SMAppService.mainApp.register() }
            if args.contains("--disable-launch-at-login") { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("MacActivity: launch at login change failed: \(error)")
        }
        // Adds the app to System Settings → Accessibility and opens that pane.
        if args.contains("--request-accessibility") { Tracker.shared.requestAccessibility() }

        if !UserDefaults.standard.bool(forKey: "hasLaunchedBefore") {
            UserDefaults.standard.set(true, forKey: "hasLaunchedBefore")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                NotificationCenter.default.post(name: .openDashboard, object: nil)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NotificationCenter.default.post(name: .openDashboard, object: nil)
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        Tracker.shared.stop()
    }
}
