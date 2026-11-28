import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var tracker: Tracker
    @AppStorage("trackTitles") private var trackTitles = true
    @AppStorage("afkMinutes") private var afkMinutes = 3.0
    @AppStorage("showMenuBarTime") private var showMenuBarTime = true
    @ViewState private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @ViewState private var confirmDelete = false

    var body: some View {
        Form {
            Section("Tracking") {
                Toggle("Record window titles", isOn: $trackTitles)
                if trackTitles && !tracker.accessibilityGranted {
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
            }

            Section("General") {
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
}
