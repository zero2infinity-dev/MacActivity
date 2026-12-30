import os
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

/// What the charts' colours stand for.
enum Grouping: String, CaseIterable, Identifiable {
    case category
    case app
    var id: Self { self }
}

struct CategoryUsage: Identifiable {
    let id: String
    let name: String
    let color: Color
    let duration: TimeInterval
}

struct AppUsage: Identifiable {
    var id: String { app }
    let app: String
    let bundleID: String
    let duration: TimeInterval
}

struct SiteUsage: Identifiable {
    var id: String { site }
    let site: String
    let color: Color
    let duration: TimeInterval
}

struct TitleUsage: Identifiable {
    let id: String
    let app: String
    let title: String
    let category: String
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
    /// App or category name.
    let name: String
    /// Chart series.
    let group: String
    /// Edges on a numeric axis with a row per day, filled bar a hairline between days.
    let top: Double
    let bottom: Double
}

/// Aggregated view of the days in one period.
struct Report {
    static let otherName = "Other"
    static let otherColor = Color.gray.opacity(0.55)
    static let palette: [Color] = [.blue, .orange, .green, .pink, .purple, .teal, .yellow, .red, .indigo, .mint, .brown]

    let interval: DateInterval
    let kind: RangeKind
    let id = UUID()
    let loadedAt = Date()
    /// What the report was narrowed down to, if not empty.
    let search: SearchQuery
    let total: TimeInterval
    /// Includes the activity the search left out.
    let unfilteredTotal: TimeInterval
    let apps: [AppUsage]
    let categories: [CategoryUsage]
    let grouping: Grouping
    /// Chart series: the categories, or the top apps plus "Other".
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
    private let appsByCategory: [String: [AppUsage]]
    private let appColors: [String: Color]
    private let categoryColors: [String: Color]
    private let siteUsage: [SiteKey: TimeInterval]
    let hasSites: Bool
    private let titleRanking: TitleRanking

    init(days: [DayLog], windows: WindowTable, sorting: WindowSorting, interval: DateInterval, kind: RangeKind, grouping: Grouping, categories set: CategorySet, search: SearchQuery = SearchQuery(), previous: PreviousPeriod? = nil, calendar: Calendar = .current) {
        self.interval = interval
        self.kind = kind
        self.grouping = grouping
        self.previous = previous
        self.search = search
        let totals = PeriodTotals(
            days: days, end: interval.end, windowCount: windows.count, matches: sorting.matches, bucketUnit: kind.bucketUnit,
            groups: grouping == .app ? windows.apps : sorting.categories,
            groupCount: grouping == .app ? windows.appNames.count : sorting.categoryIDs.count, calendar: calendar)
        let named = NamedUsage(totals, windows: windows, sorting: sorting)
        unfilteredTotal = totals.unfilteredTotal
        total = totals.total
        firstActivity = totals.first
        lastActivity = totals.last

        // Per-app totals.
        let byApp = named.apps
        let allApps = byApp
            .map { AppUsage(app: $0.key, bundleID: $0.value.bundleID, duration: $0.value.duration) }
            .sorted { $0.duration > $1.duration }
        // Hide sub-second blips (e.g. system prompts) from the lists…
        apps = allApps.filter { $0.duration >= 1 }

        // Per-category totals.
        let byCategory = named.categories
        let labels = set.labels
        let allCategories = byCategory
            .map { id, usage in
                CategoryUsage(id: id, name: labels[id] ?? CategorySet.noneName, color: set.color(of: id),
                              duration: usage.values.reduce(0, +))
            }
            .sorted { $0.duration > $1.duration }
        categoryColors = Dictionary(uniqueKeysWithValues: allCategories.map { ($0.id, $0.color) })
        categories = allCategories.filter { $0.duration >= 1 }
        appsByCategory = byCategory.mapValues { usage in
            usage.filter { $0.value >= 1 }
                .map { AppUsage(app: $0.key, bundleID: byApp[$0.key]?.bundleID ?? "", duration: $0.value) }
                .sorted { $0.duration > $1.duration }
        }

        // …but chart groups must cover every app, or Charts traps on a series
        // value that isn't in the color scale's domain.
        let groups: [String]
        let seriesOf: [String: String]
        switch grouping {
        case .app:
            let top = allApps.prefix(Self.palette.count).map(\.app)
            groups = allApps.count > top.count ? top + [Self.otherName] : top
            groupColors = Array(Self.palette.prefix(top.count)) + (allApps.count > top.count ? [Self.otherColor] : [])
            seriesOf = Dictionary(uniqueKeysWithValues: top.map { ($0, $0) })
            appColors = Dictionary(uniqueKeysWithValues: zip(top, Self.palette))
        case .category:
            groups = allCategories.map(\.name)
            groupColors = allCategories.map(\.color)
            seriesOf = labels
            // An app spread over several categories takes the colour of its largest.
            var largest: [String: (category: String, duration: TimeInterval)] = [:]
            for c in allCategories {
                for (app, t) in byCategory[c.id] ?? [:] where t > largest[app]?.duration ?? -1 { largest[app] = (c.id, t) }
            }
            appColors = largest.mapValues { set.color(of: $0.category) }
        }
        self.groups = groups
        let order = Dictionary(uniqueKeysWithValues: groups.enumerated().map { ($1, $0) })
        func group(_ key: String) -> String { seriesOf[key] ?? (grouping == .app ? Self.otherName : CategorySet.noneName) }

        let keys = grouping == .app ? windows.appNames : sorting.categoryIDs

        // Hourly, daily or monthly buckets.
        var acc: [Date: [String: TimeInterval]] = [:]
        for bucket in totals.buckets {
            for (key, t) in zip(keys, bucket.usage) where t > 0 { acc[bucket.start, default: [:]][group(key), default: 0] += t }
        }
        buckets = acc
            .flatMap { date, perGroup in perGroup.map { BucketUsage(bucket: date, group: $0.key, duration: $0.value) } }
            .sorted { ($0.bucket, order[$0.group] ?? 0) < ($1.bucket, order[$1.group] ?? 0) }

        // Timeline: one row per day, x = hour of day.
        var rows: [String] = []
        var blocks: [TimelineBlock] = []
        if kind != .year {
            let gap = kind == .day ? 0.125 : 0.04
            let rowFormat: Date.FormatStyle = .dateTime.weekday(.abbreviated).day().month(.abbreviated)
            for (row, d) in days.enumerated() {
                rows.append(d.day.formatted(rowFormat))
                let day = d.day.timeIntervalSince1970
                for b in Self.stretches(in: d, by: grouping == .app ? windows.apps : sorting.categories, matches: sorting.matches) {
                    let key = keys[Int(b.group)]
                    blocks.append(TimelineBlock(
                        row: row,
                        startHour: (b.start - day) / 3600,
                        endHour: (b.end - day) / 3600,
                        start: Date(timeIntervalSince1970: b.start),
                        end: Date(timeIntervalSince1970: b.end),
                        name: grouping == .app ? key : group(key),
                        group: group(key),
                        top: Double(row) + gap,
                        bottom: Double(row + 1) - gap
                    ))
                }
            }
        }
        self.rows = rows
        self.blocks = blocks

        dailyTotals = totals.days
        activeDays = dailyTotals.count
        siteUsage = named.sites
        hasSites = Dictionary(grouping: named.sites, by: \.key.site).values.contains { $0.reduce(0) { $0 + $1.value } >= 1 }
        titleRanking = TitleRanking(usage: totals.windows, windows: windows, sorting: sorting)
        // Ready for the first time the dashboard is drawn.
        _ = titleRanking.top(app: nil, category: nil, site: nil)
    }

    /// Stretches in one app or category, bridging gaps under a minute.
    private static func stretches(in log: DayLog, by groups: [Int32], matches: [Bool]?) -> [(group: Int32, start: Double, end: Double)] {
        var result: [(group: Int32, start: Double, end: Double)] = []
        // Stretches mustn't run on across activity that was left out.
        var interrupted = false
        for e in log.entries {
            if let matches, !matches[Int(e.window)] {
                interrupted = true
                continue
            }
            let group = groups[Int(e.window)]
            if !interrupted, let b = result.last, b.group == group, e.start - b.end < 60 {
                result[result.count - 1].end = e.end
            } else {
                result.append((group, e.start, e.end))
            }
            interrupted = false
        }
        return result
    }

    /// Colour of an app in the lists, matching the charts.
    func color(for app: String) -> Color { appColors[app] ?? Self.otherColor }

    func color(for title: TitleUsage) -> Color {
        guard grouping == .category else { return color(for: title.app) }
        return categoryColors[title.category] ?? Self.otherColor
    }

    func color(ofGroup group: String) -> Color {
        groups.firstIndex(of: group).map { groupColors[$0] } ?? Self.otherColor
    }

    /// The apps used, or just the time spent in one category.
    func apps(in category: String?) -> [AppUsage] {
        guard let category else { return apps }
        return appsByCategory[category] ?? []
    }

    /// Websites by time spent, in one app or category or in all.
    func sites(app: String?, category: String?) -> [SiteUsage] {
        var bySite: [String: (duration: TimeInterval, largest: (key: SiteKey, duration: TimeInterval))] = [:]
        for (key, t) in siteUsage where (app == nil || key.app == app) && (category == nil || key.category == category) {
            var usage = bySite[key.site] ?? (0, (key, t))
            usage.duration += t
            if t > usage.largest.duration { usage.largest = (key, t) }
            bySite[key.site] = usage
        }
        return bySite
            .filter { $0.value.duration >= 1 }
            .map { site, usage in
                let key = usage.largest.key
                let color = grouping == .category ? categoryColors[key.category] ?? Self.otherColor : color(for: key.app)
                return SiteUsage(site: site, color: color, duration: usage.duration)
            }
            .sorted { ($1.duration, $0.site) < ($0.duration, $1.site) }
    }

    /// The most used window titles, of one app, category or website or of all.
    func titles(app: String?, category: String?, site: String?) -> [TitleUsage] {
        titleRanking.top(app: app, category: category, site: site)
    }

    /// What the report shows. Stays the same when it's only refreshed.
    struct Subject: Equatable {
        let interval: DateInterval
        let kind: RangeKind
        let grouping: Grouping
        let search: SearchQuery
    }
    var subject: Subject { Subject(interval: interval, kind: kind, grouping: grouping, search: search) }
}

/// Ranks window titles by time spent. There are far more combinations of app, category and website
/// than anyone looks at, so each is worked out when first asked for, and kept for the next redraw.
private final class TitleRanking: Sendable {
    private struct Filter: Hashable {
        let app: String?
        let category: String?
        let site: String?
    }

    private static let limit = 40

    private let usage: [PeriodTotals.WindowUsage]
    private let windows: WindowTable
    private let sorting: WindowSorting
    private let ranked = OSAllocatedUnfairLock(initialState: [Filter: [TitleUsage]]())

    init(usage: [PeriodTotals.WindowUsage], windows: WindowTable, sorting: WindowSorting) {
        self.usage = usage
        self.windows = windows
        self.sorting = sorting
    }

    func top(app: String?, category: String?, site: String?) -> [TitleUsage] {
        let filter = Filter(app: app, category: category, site: site)
        if let known = ranked.withLock({ $0[filter] }) { return known }
        let result = rank(filter)
        ranked.withLock { $0[filter] = result }
        return result
    }

    private func rank(_ filter: Filter) -> [TitleUsage] {
        /// The index of what to look for; nil for anything, -1 if there's no such thing.
        func index(_ name: String?, in names: [String]) -> Int32? { name.map { Int32(names.firstIndex(of: $0) ?? -1) } }
        let app = index(filter.app, in: windows.appNames)
        let category = index(filter.category, in: sorting.categoryIDs)
        let site = index(filter.site, in: windows.siteNames)

        // One title can appear on several websites and in several categories. Its time is added
        // up, and it takes the colour of the category it was in most.
        var rows = [(total: TimeInterval, category: Int32, largest: TimeInterval)](repeating: (0, 0, 0), count: windows.count)
        var used: [Int32] = []
        for w in usage {
            let i = Int(w.window)
            guard app == nil || app == windows.apps[i], site == nil || site == windows.sites[i],
                  category == nil || category == sorting.categories[i] else { continue }
            let row = Int(windows.twins[i])
            if rows[row].total == 0 { used.append(Int32(row)) }
            rows[row].total += w.duration
            if w.duration > rows[row].largest { (rows[row].category, rows[row].largest) = (sorting.categories[i], w.duration) }
        }

        // Only a few make the list, so find the shortest time that does before sorting out the rest.
        let totals = used.map { rows[Int($0)].total }.filter { $0 >= 1 }.sorted(by: >)
        guard let shortest = totals.prefix(Self.limit).last else { return [] }
        return used
            .filter { rows[Int($0)].total >= shortest }
            .map { i in
                let app = windows.appNames[Int(windows.apps[Int(i)])], title = windows.titles[Int(i)], row = rows[Int(i)]
                return TitleUsage(id: app + "\u{1F}" + title, app: app, title: title,
                                  category: sorting.categoryIDs[Int(row.category)], duration: row.total)
            }
            .sorted { ($1.duration, $0.id) < ($0.duration, $1.id) }
            .prefix(Self.limit)
            .map { $0 }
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
