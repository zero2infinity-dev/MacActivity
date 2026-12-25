import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var tracker: Tracker
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var exclusions = Exclusions.shared
    @AppStorage("trackTitles") private var trackTitles = true
    @AppStorage("trackSites") private var trackSites = true
    @AppStorage("afkMinutes") private var afkMinutes = 3.0
    @AppStorage("countMedia") private var countMedia = true
    @AppStorage("showMenuBarTime") private var showMenuBarTime = true
    @ViewState private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @ViewState private var confirmDelete = false

    var body: some View {
        Form {
            Section("Tracking") {
                Toggle("Record window titles", isOn: $trackTitles)
                Toggle(isOn: $trackSites) {
                    Text("Record websites")
                    Text("Only the site, such as example.com, never the full address.")
                }
                if (trackTitles || trackSites) && !tracker.accessibilityGranted {
                    HStack {
                        Label("Needs Accessibility permission", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Grant Access…") { tracker.requestAccessibility() }
                    }
                }
                Stepper(value: $afkMinutes, in: 1...30, step: 1) {
                    Text("Mark as away after \(Int(afkMinutes)) min without input")
                }
                Toggle(isOn: $countMedia) {
                    Text("Count calls and video as active")
                    Text("While a video plays in the app in front, or you're on a call.")
                }
            }

            Section {
                Picker("Private browser windows", selection: $exclusions.privateWindows) {
                    Text("Record normally").tag(TrackingRule.full)
                    Text("Don't record titles or sites").tag(TrackingRule.noTitle)
                    Text("Don't track").tag(TrackingRule.ignore)
                }
                ForEach($exclusions.apps) { $entry in
                    HStack(spacing: 8) {
                        AppIcon(bundleID: entry.bundleID, size: 20)
                        Text(entry.name).lineLimit(1)
                        Spacer()
                        Picker("Rule for \(entry.name)", selection: $entry.rule) {
                            Text("Don't track").tag(TrackingRule.ignore)
                            Text(AutomaticCategory.browsers.contains(entry.bundleID) ? "Don't record titles or sites" : "Don't record titles").tag(TrackingRule.noTitle)
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button {
                            exclusions.apps.removeAll { $0.id == entry.id }
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove \(entry.name)")
                        .accessibilityLabel("Remove \(entry.name)")
                    }
                }
                Menu("Add App…") {
                    ForEach(addableApps, id: \.bundleIdentifier) { app in
                        Button(app.localizedName ?? "") {
                            exclusions.add(bundleID: app.bundleIdentifier ?? "", name: app.localizedName ?? "")
                        }
                    }
                    Divider()
                    Button("Choose Another App…", action: chooseApp)
                }
                .fixedSize()
            } header: {
                Text("Exclusions")
            } footer: {
                Text("Applies from now on; activity already recorded is kept. Private windows are recognised in Safari, Chrome, Edge, Brave and Firefox, and only with Accessibility permission.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("General") {
                LabeledContent("Categories") {
                    Button("Edit…") { openWindow(id: "categories") }
                }
                Toggle("Show today's time in the menu bar", isOn: $showMenuBarTime)
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            NSLog("MacActivity: launch at login failed: \(error)")
                        }
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
            }

            Section("Data") {
                LabeledContent("Database") {
                    Text(Database.fileURL.path(percentEncoded: false))
                        .font(.caption)
                        .textSelection(.enabled)
                        .lineLimit(2)
                }
                HStack {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Database.fileURL])
                    }
                    Spacer()
                    Button("Delete All Data…", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog("Delete all recorded activity?", isPresented: $confirmDelete) {
            Button("Delete All Data", role: .destructive) { tracker.deleteAllData() }
        } message: {
            Text("This permanently removes every recorded event. It cannot be undone.")
        }
    }

    private var addableApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { app in
                app.activationPolicy == .regular && app.localizedName != nil && app.bundleIdentifier != nil
                    && !exclusions.apps.contains { $0.bundleID == app.bundleIdentifier }
            }
            .sorted { $0.localizedName!.localizedStandardCompare($1.localizedName!) == .orderedAscending }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        exclusions.add(bundleID: id, name: FileManager.default.displayName(atPath: url.path))
    }
}
