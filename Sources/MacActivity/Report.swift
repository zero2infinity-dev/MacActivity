import SwiftUI

enum RangeKind: String, CaseIterable, Identifiable {
    case day = "Day"
    case week = "Week"
    case month = "Month"
    case year = "Year"
    var id: Self { self }
    /// The calendar period one page of the dashboard covers.
    var period: Calendar.Component {
        switch self {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
    }
    /// Bar chart bucket size.
    var bucketUnit: Calendar.Component {
        switch self {
        case .day: .hour
        case .week, .month: .day
        case .year: .month
        }
    }
}

struct AppUsage: Identifiable {
    var id: String { app }
    let app: String
    let bundleID: String
    let duration: TimeInterval
}

struct TitleUsage: Identifiable {
    let id: String
    let app: String
    let title: String
    let duration: TimeInterval
}

struct BucketUsage: Identifiable {
    // Stable across report reloads, so hover highlighting survives the 5 s refresh.
    var id: String { "\(bucket.timeIntervalSince1970)|\(group)" }
    let bucket: Date
    let group: String
    let duration: TimeInterval
}

struct TimelineBlock: Identifiable {
    var id: String { "\(row)|\(start.timeIntervalSince1970)" }
    /// Index into `Report.rows`.
    let row: Int
    let startHour: Double
    var endHour: Double
    let start: Date
    var end: Date
    let app: String
    let group: String
}

/// Aggregated view of the days in one period.
struct Report {
    static let otherName = "Other"
    static let otherColor = Color.gray.opacity(0.55)
    static let palette: [Color] = [.blue, .orange, .green, .pink, .purple, .teal, .yellow, .red, .indigo, .mint, .brown]
    private static let titleLimit = 40

    let interval: DateInterval
    let kind: RangeKind
    let loadedAt = Date()
    let total: TimeInterval
    let apps: [AppUsage]
    /// Chart series: the top apps plus "Other".
    let groups: [String]
    let groupColors: [Color]
    let buckets: [BucketUsage]
    /// Timeline rows, one per day. Empty for a year, which shows a heatmap instead.
    let rows: [String]
    let blocks: [TimelineBlock]
    let activeDays: Int
    /// Active time per day, keyed by start of day.
    let dailyTotals: [Date: TimeInterval]
    let firstActivity: Date?
    let lastActivity: Date?
    let previous: PreviousPeriod?
    private let topApps: Set<String>
    private let topTitles: [TitleUsage]
    private let topTitlesByApp: [String: [TitleUsage]]

    init(days: [DaySummary], interval: DateInterval, kind: RangeKind, previous: PreviousPeriod? = nil, calendar: Calendar = .current) {
        self.interval = interval
        self.kind = kind
        self.previous = previous
        total = days.reduce(0) { $0 + $1.total }
        firstActivity = days.lazy.compactMap(\.first).first
        lastActivity = days.compactMap(\.last).max()

        // Per-app totals.
        var byApp: [String: (bundleID: String, duration: TimeInterval)] = [:]
        for d in days {
            for (app, usage) in d.apps { byApp[app, default: (usage.bundleID, 0)].duration += usage.duration }
        }
        let allApps = byApp
            .map { AppUsage(app: $0.key, bundleID: $0.value.bundleID, duration: $0.value.duration) }
            .sorted { $0.duration > $1.duration }
        // Hide sub-second blips (e.g. system prompts) from the lists…
        apps = allApps.filter { $0.duration >= 1 }

        // …but chart groups must cover every app, or Charts traps on a series
        // value that isn't in the color scale's domain.
        let top = allApps.prefix(Self.palette.count).map(\.app)
        let topSet = Set(top)
        topApps = topSet
        var groups = top
        if allApps.count > top.count { groups.append(Self.otherName) }
        self.groups = groups
        groupColors = groups.enumerated().map { i, g in g == Self.otherName ? Self.otherColor : Self.palette[i] }
        let order = Dictionary(uniqueKeysWithValues: groups.enumerated().map { ($1, $0) })
        func group(_ app: String) -> String { topSet.contains(app) ? app : Self.otherName }

        // Hourly, daily or monthly buckets.
        var acc: [Date: [String: TimeInterval]] = [:]
        for d in days {
            if kind == .day {
                for (hour, perApp) in d.hours {
                    for (app, t) in perApp { acc[hour, default: [:]][group(app), default: 0] += t }
                }
            } else {
                guard let bucket = calendar.dateInterval(of: kind.bucketUnit, for: d.day)?.start else { continue }
                for (app, usage) in d.apps { acc[bucket, default: [:]][group(app), default: 0] += usage.duration }
            }
        }
        buckets = acc
            .flatMap { date, perGroup in perGroup.map { BucketUsage(bucket: date, group: $0.key, duration: $0.value) } }
            .sorted { ($0.bucket, order[$0.group] ?? 0) < ($1.bucket, order[$1.group] ?? 0) }

        // Timeline: one row per day, x = hour of day.
        var rows: [String] = []
        var blocks: [TimelineBlock] = []
        if kind != .year {
            let rowFormat: Date.FormatStyle = .dateTime.weekday(.abbreviated).day().month(.abbreviated)
            for (row, d) in days.enumerated() {
                rows.append(d.day.formatted(rowFormat))
                for b in d.blocks {
                    blocks.append(TimelineBlock(
                        row: row,
                        startHour: b.start.timeIntervalSince(d.day) / 3600,
                        endHour: b.end.timeIntervalSince(d.day) / 3600,
                        start: b.start,
                        end: b.end,
                        app: b.app,
                        group: group(b.app)
                    ))
                }
            }
        }
        self.rows = rows
        self.blocks = blocks

        dailyTotals = Dictionary(uniqueKeysWithValues: days.filter { $0.total > 0 }.map { ($0.day, $0.total) })
        activeDays = dailyTotals.count

        // Window titles, ranked here so redrawing the dashboard doesn't have to.
        var titles: [DaySummary.TitleKey: TimeInterval] = [:]
        for d in days { titles.merge(d.titles, uniquingKeysWith: +) }
        let ranked = titles
            .filter { $0.value >= 1 }
            .sorted { $0.value > $1.value }
            .map { TitleUsage(id: $0.key.app + "\u{1F}" + $0.key.title, app: $0.key.app, title: $0.key.title, duration: $0.value) }
        topTitles = Array(ranked.prefix(Self.titleLimit))
        topTitlesByApp = Dictionary(grouping: ranked, by: \.app).mapValues { Array($0.prefix(Self.titleLimit)) }
    }

    func color(for app: String) -> Color {
        let g = topApps.contains(app) ? app : Self.otherName
        guard let i = groups.firstIndex(of: g) else { return Self.otherColor }
        return groupColors[i]
    }

    /// The most used window titles, of one app or of all apps.
    func titles(for app: String?) -> [TitleUsage] {
        guard let app else { return topTitles }
        return topTitlesByApp[app] ?? []
    }
}

// MARK: - Formatting & icons

func formatDuration(_ t: TimeInterval) -> String {
    let s = Int(t.rounded())
    if s < 60 { return "\(s)s" }
    let m = s / 60
    let h = m / 60
    if h == 0 { return "\(m)m" }
    return "\(h)h \(m % 60)m"
}

/// Hours and minutes only (for the menu bar, so it doesn't tick every second).
func formatShort(_ t: TimeInterval) -> String {
    let m = Int(t) / 60
    return m < 60 ? "\(m)m" : "\(m / 60)h \(m % 60)m"
}

@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for bundleID: String) -> NSImage {
        if let cached = cache[bundleID] { return cached }
        let image: NSImage
        if !bundleID.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            image = NSWorkspace.shared.icon(for: .application)
        }
        cache[bundleID] = image
        return image
    }
}

struct AppIcon: View {
    let bundleID: String
    var size: CGFloat = 20

    var body: some View {
        Image(nsImage: AppIcons.icon(for: bundleID))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

/// Switches the app between menu-bar-only and a regular Dock app while windows are open.
@MainActor
enum WindowActivation {
    private static var openCount = 0

    static func shown() {
        openCount += 1
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func hidden() {
        openCount = max(0, openCount - 1)
        if openCount == 0 { NSApp.setActivationPolicy(.accessory) }
    }
}

/// `@State` is a compiler macro in the newest SDK whose plugin ships only with Xcode.
/// Referring to the property wrapper through a typealias lets this build with just the
/// Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>
