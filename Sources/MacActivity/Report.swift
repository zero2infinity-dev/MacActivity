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
    private let siteUsage: [DaySummary.SiteKey: TimeInterval]
    private let topTitles: [TitleFilter: [TitleUsage]]

    private struct TitleFilter: Hashable {
        let app: String?
        let category: String?
        let site: String?
    }

    init(days: [DaySummary], interval: DateInterval, kind: RangeKind, grouping: Grouping, categories set: CategorySet, search: SearchQuery = SearchQuery(), previous: PreviousPeriod? = nil, calendar: Calendar = .current) {
        self.interval = interval
        self.kind = kind
        self.grouping = grouping
        self.previous = previous
        self.search = search
        unfilteredTotal = days.reduce(0) { $0 + $1.unfilteredTotal }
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

        // Per-category totals.
        var byCategory: [String: [String: TimeInterval]] = [:]
        for d in days {
            for (id, usage) in d.categories { byCategory[id, default: [:]].merge(usage, uniquingKeysWith: +) }
        }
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

        // Hourly, daily or monthly buckets.
        var acc: [Date: [String: TimeInterval]] = [:]
        for d in days {
            if kind == .day {
                for (hour, usage) in grouping == .app ? d.hours : d.categoryHours {
                    for (key, t) in usage { acc[hour, default: [:]][group(key), default: 0] += t }
                }
            } else {
                guard let bucket = calendar.dateInterval(of: kind.bucketUnit, for: d.day)?.start else { continue }
                let usage = grouping == .app ? d.apps.mapValues(\.duration) : d.categories.mapValues { $0.values.reduce(0, +) }
                for (key, t) in usage { acc[bucket, default: [:]][group(key), default: 0] += t }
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
                for b in grouping == .app ? d.blocks : d.categoryBlocks {
                    blocks.append(TimelineBlock(
                        row: row,
                        startHour: b.start.timeIntervalSince(d.day) / 3600,
                        endHour: b.end.timeIntervalSince(d.day) / 3600,
                        start: b.start,
                        end: b.end,
                        name: grouping == .app ? b.group : group(b.group),
                        group: group(b.group)
                    ))
                }
            }
        }
        self.rows = rows
        self.blocks = blocks

        dailyTotals = Dictionary(uniqueKeysWithValues: days.filter { $0.total > 0 }.map { ($0.day, $0.total) })
        activeDays = dailyTotals.count

        siteUsage = days.reduce(into: [:]) { $0.merge($1.sites, uniquingKeysWith: +) }

        // Window titles, ranked here so redrawing the dashboard doesn't have to. One title can
        // appear on several websites and in several categories. That only makes a difference when
        // looking at one of them; otherwise its time is added up.
        var titles: [DaySummary.TitleKey: TimeInterval] = [:]
        for d in days { titles.merge(d.titles, uniquingKeysWith: +) }
        var topTitles: [TitleFilter: [TitleUsage]] = [:]
        for bySite in [false, true] {
            for byCategory in [false, true] {
                var merged: [DaySummary.TitleKey: (total: TimeInterval, category: String, largest: TimeInterval)] = [:]
                for (key, t) in titles where !bySite || !key.site.isEmpty {
                    let row = DaySummary.TitleKey(app: key.app, title: key.title, site: bySite ? key.site : "",
                                                  category: byCategory ? key.category : "")
                    var usage = merged[row] ?? (0, key.category, 0)
                    usage.total += t
                    if t > usage.largest { (usage.category, usage.largest) = (key.category, t) }
                    merged[row] = usage
                }
                for (row, usage) in merged.filter({ $0.value.total >= 1 }).sorted(by: { $0.value.total > $1.value.total }) {
                    let title = TitleUsage(id: row.app + "\u{1F}" + row.title, app: row.app, title: row.title,
                                           category: usage.category, duration: usage.total)
                    for app in [nil, row.app] {
                        let filter = TitleFilter(app: app, category: byCategory ? row.category : nil, site: bySite ? row.site : nil)
                        if topTitles[filter]?.count ?? 0 < Self.titleLimit { topTitles[filter, default: []].append(title) }
                    }
                }
            }
        }
        self.topTitles = topTitles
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
        var bySite: [String: (duration: TimeInterval, largest: (key: DaySummary.SiteKey, duration: TimeInterval))] = [:]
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
        topTitles[TitleFilter(app: app, category: category, site: site)] ?? []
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
