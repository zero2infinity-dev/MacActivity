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
    let row: String
    let startHour: Double
    var endHour: Double
    let start: Date
    var end: Date
    let app: String
    let group: String
}

/// Aggregated view of the events in a day or week.
struct Report {
    static let otherName = "Other"
    static let otherColor = Color.gray.opacity(0.55)
    static let palette: [Color] = [.blue, .orange, .green, .pink, .purple, .teal, .yellow, .red, .indigo, .mint, .brown]

    let interval: DateInterval
    let kind: RangeKind
    let events: [ActivityEvent]
    let total: TimeInterval
    let apps: [AppUsage]
    /// Chart series: the top apps plus "Other".
    let groups: [String]
    let groupColors: [Color]
    let buckets: [BucketUsage]
    let rows: [String]
    let blocks: [TimelineBlock]
    let activeDays: Int
    /// Active time per day, keyed by start of day.
    let dailyTotals: [Date: TimeInterval]
    private let topApps: Set<String>

    init(events: [ActivityEvent], interval: DateInterval, kind: RangeKind, calendar: Calendar = .current) {
        self.interval = interval
        self.kind = kind
        self.events = events
        total = events.reduce(0) { $0 + $1.duration }

        // Per-app totals.
        var byApp: [String: (bundleID: String, duration: TimeInterval)] = [:]
        for e in events {
            byApp[e.app, default: (e.bundleID, 0)].duration += e.duration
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

        // Hourly (day view) or daily (week view) buckets, split at bucket boundaries.
        let unit = kind.bucketUnit
        var acc: [Date: [String: TimeInterval]] = [:]
        for e in events {
            var cursor = e.start
            while cursor < e.end {
                guard let b = calendar.dateInterval(of: unit, for: cursor) else { break }
                let segEnd = min(e.end, b.end)
                acc[b.start, default: [:]][group(e.app), default: 0] += segEnd.timeIntervalSince(cursor)
                cursor = segEnd
            }
        }
        buckets = acc
            .flatMap { date, perGroup in perGroup.map { BucketUsage(bucket: date, group: $0.key, duration: $0.value) } }
            .sorted { ($0.bucket, order[$0.group] ?? 0) < ($1.bucket, order[$1.group] ?? 0) }

        // Timeline: one row per day, x = hour of day.
        var rows: [String] = []
        var dayStarts: [Date] = []
        var dayIndex: [Date: Int] = [:]
        let rowFormat: Date.FormatStyle = .dateTime.weekday(.abbreviated).day().month(.abbreviated)
        var day = calendar.startOfDay(for: interval.start)
        while day < interval.end {
            dayIndex[day] = dayStarts.count
            dayStarts.append(day)
            rows.append(day.formatted(rowFormat))
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        self.rows = rows

        var blocks: [TimelineBlock] = []
        var daily: [Date: TimeInterval] = [:]
        for e in events {
            var cursor = e.start
            while cursor < e.end {
                let dayStart = calendar.startOfDay(for: cursor)
                let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)!
                let segEnd = min(e.end, dayEnd)
                if let idx = dayIndex[dayStart] {
                    daily[dayStart, default: 0] += segEnd.timeIntervalSince(cursor)
                    let row = rows[idx]
                    let endHour = segEnd.timeIntervalSince(dayStart) / 3600
                    if let last = blocks.last, last.row == row, last.app == e.app, cursor.timeIntervalSince(last.end) < 60 {
                        blocks[blocks.count - 1].end = segEnd
                        blocks[blocks.count - 1].endHour = endHour
                    } else {
                        blocks.append(TimelineBlock(
                            row: row,
                            startHour: cursor.timeIntervalSince(dayStart) / 3600,
                            endHour: endHour,
                            start: cursor,
                            end: segEnd,
                            app: e.app,
                            group: group(e.app)
                        ))
                    }
                }
                cursor = segEnd
            }
        }
        self.blocks = blocks
        dailyTotals = daily
        activeDays = daily.count
    }

    var firstActivity: Date? { events.first?.start }
    var lastActivity: Date? { events.map(\.end).max() }
    var switches: Int { max(0, blocks.count - 1) }

    func color(for app: String) -> Color {
        let g = topApps.contains(app) ? app : Self.otherName
        guard let i = groups.firstIndex(of: g) else { return Self.otherColor }
        return groupColors[i]
    }

    func titles(for app: String?, limit: Int = 40) -> [TitleUsage] {
        var acc: [String: TitleUsage] = [:]
        for e in events where app == nil || e.app == app {
            let key = e.app + "\u{1F}" + e.title
            let prev = acc[key]?.duration ?? 0
            acc[key] = TitleUsage(id: key, app: e.app, title: e.title, duration: prev + e.duration)
        }
        return Array(acc.values.filter { $0.duration >= 1 }.sorted { $0.duration > $1.duration }.prefix(limit))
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
