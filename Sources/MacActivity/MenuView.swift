import SwiftUI

struct MenuView: View {
    @EnvironmentObject private var tracker: Tracker
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @ViewState private var report: Report?

    private static let loader = ReportLoader()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Today").font(.headline)
                Spacer()
                Text(formatDuration(tracker.todayActive))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            }

            status

            if let report, !report.apps.isEmpty {
                Divider()
                let maxDuration = report.apps.first?.duration ?? 1
                ForEach(report.apps.prefix(6)) { app in
                    HStack(spacing: 8) {
                        AppIcon(bundleID: app.bundleID, size: 18)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(app.app).lineLimit(1)
                                Spacer()
                                Text(formatDuration(app.duration))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            UsageBar(fraction: app.duration / maxDuration, color: report.color(for: app.app))
                        }
                    }
                    .font(.callout)
                }
            }

            Divider()

            VStack(spacing: 0) {
                MenuRow("Open Dashboard", systemImage: "chart.bar.xaxis") { open("dashboard") }
                MenuRow(tracker.paused ? "Resume Tracking" : "Pause Tracking",
                        systemImage: tracker.paused ? "play.fill" : "pause.fill") { tracker.paused.toggle() }
                MenuRow("Settings…", systemImage: "gearshape") { open("settings") }
                MenuRow("Quit MacActivity", systemImage: "power") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 320)
        .onAppear(perform: reload)
        .onChange(of: tracker.revision) { reload() }
    }

    @ViewBuilder
    private var status: some View {
        if tracker.paused {
            Label("Tracking paused", systemImage: "pause.circle").foregroundStyle(.secondary)
        } else if tracker.isAway {
            Label("Away", systemImage: "moon.zzz").foregroundStyle(.secondary)
        } else if tracker.isExcluded {
            Label("Not recording this app or window", systemImage: "eye.slash").foregroundStyle(.secondary)
        } else if let current = tracker.current {
            HStack(spacing: 8) {
                AppIcon(bundleID: current.bundleID, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(current.app).fontWeight(.medium).lineLimit(1)
                    if !current.title.isEmpty {
                        Text(current.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
    }

    private func reload() {
        guard let today = Calendar.current.dateInterval(of: .day, for: Date()) else { return }
        let generation = tracker.dataGeneration
        Task {
            if let r = await Self.loader.load(kind: .day, interval: today, generation: generation, grouping: .app, categories: .standard, compare: false) { report = r }
        }
    }

    private func open(_ id: String) {
        dismiss()
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct UsageBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(color).frame(width: max(3, geo.size.width * min(1, fraction)))
            }
        }
        .frame(height: 4)
    }
}

private struct MenuRow: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    @ViewState private var hovering = false

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Color.primary.opacity(0.1) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
