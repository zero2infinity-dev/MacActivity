import Foundation

/// Everything the reports need to know about one day (or part of one), without the raw events.
struct DaySummary {
    struct TitleKey: Hashable {
        let app: String
        let title: String
        let site: String
        let category: String
    }

    struct SiteKey: Hashable {
        let site: String
        let app: String
        let category: String
    }

    struct Block {
        /// App name or category.
        let group: String
        let start: Date
        var end: Date
    }

    let day: Date
    private(set) var total: TimeInterval = 0
    /// Includes the activity a search left out.
    private(set) var unfilteredTotal: TimeInterval = 0
    private(set) var apps: [String: (bundleID: String, duration: TimeInterval)] = [:]
    private(set) var titles: [TitleKey: TimeInterval] = [:]
    private(set) var sites: [SiteKey: TimeInterval] = [:]
    /// Time per app, keyed by start of hour.
    private(set) var hours: [Date: [String: TimeInterval]] = [:]
    /// Stretches in one app, bridging gaps under a minute.
    private(set) var blocks: [Block] = []
    /// Time per app within each category. Rules can spread an app over several.
    private(set) var categories: [String: [String: TimeInterval]] = [:]
    private(set) var categoryHours: [Date: [String: TimeInterval]] = [:]
    private(set) var categoryBlocks: [Block] = []
    private(set) var first: Date?
    private(set) var last: Date?

    /// `events` must be clipped to the day and ordered by start. Only those that `matches` accepts count.
    init(day: Date, events: [ActivityEvent], calendar: Calendar, matches: (ActivityEvent) -> Bool, categorize: (ActivityEvent) -> String) {
        self.day = day
        var hour = DateInterval(start: day, duration: 0)
        // Blocks mustn't run on across activity that was left out.
        var interrupted = false
        for e in events {
            unfilteredTotal += e.duration
            guard matches(e) else {
                interrupted = true
                continue
            }
            let category = categorize(e)
            total += e.duration
            categories[category, default: [:]][e.app, default: 0] += e.duration
            apps[e.app, default: (e.bundleID, 0)].duration += e.duration
            titles[TitleKey(app: e.app, title: e.title, site: e.site, category: category), default: 0] += e.duration
            if !e.site.isEmpty { sites[SiteKey(site: e.site, app: e.app, category: category), default: 0] += e.duration }

            var cursor = e.start
            while cursor < e.end {
                if cursor < hour.start || cursor >= hour.end {
                    guard let h = calendar.dateInterval(of: .hour, for: cursor) else { break }
                    hour = h
                }
                let segEnd = min(e.end, hour.end)
                hours[hour.start, default: [:]][e.app, default: 0] += segEnd.timeIntervalSince(cursor)
                categoryHours[hour.start, default: [:]][category, default: 0] += segEnd.timeIntervalSince(cursor)
                cursor = segEnd
            }

            Self.extend(&blocks, with: e, group: e.app, interrupted: interrupted)
            Self.extend(&categoryBlocks, with: e, group: category, interrupted: interrupted)
            interrupted = false
            first = first ?? e.start
            last = max(last ?? e.end, e.end)
        }
    }

    private static func extend(_ blocks: inout [Block], with e: ActivityEvent, group: String, interrupted: Bool) {
        if !interrupted, let b = blocks.last, b.group == group, e.start.timeIntervalSince(b.end) < 60 {
            blocks[blocks.count - 1].end = e.end
        } else {
            blocks.append(Block(group: group, start: e.start, end: e.end))
        }
    }
}

/// Totals for the period before the one being shown.
struct PreviousPeriod {
    /// Cut off at the same point in time when the shown period is still in progress.
    let interval: DateInterval
    let total: TimeInterval
    let activeDays: Int
    let apps: [String: TimeInterval]
    /// Time per app within each category.
    let categories: [String: [String: TimeInterval]]
    let sites: [DaySummary.SiteKey: TimeInterval]

    var dailyAverage: TimeInterval { activeDays > 0 ? total / Double(activeDays) : 0 }
}

/// Builds reports off the main thread, on its own read-only connection. Finished days never
/// change, so their summaries are kept and a refresh only has to read today's events.
actor ReportLoader {
    private let fileURL: URL
    private lazy var db = Database(fileURL: fileURL, readOnly: true)
    private var cache: [DateInterval: DaySummary] = [:]
    private var generation = 0
    /// Kept apart, so leaving a search is instant.
    private var searchCache: [DateInterval: DaySummary] = [:]
    private var search = SearchQuery()
    private var matchCache: [ActivityEvent.Window: Bool] = [:]
    private var categories = CategorySet.standard
    /// Matching rules is slow next to a lookup, and titles repeat a lot.
    private var categoryCache: [ActivityEvent.Window: String] = [:]

    /// The tracker can still move the end of a recent event (e.g. trimming idle time), so a
    /// day only counts as finished some time after midnight. Longer than the maximum away threshold.
    private let settleTime: TimeInterval = 3600

    init(fileURL: URL = Database.fileURL) {
        self.fileURL = fileURL
    }

    /// Returns nil if the calling task was cancelled. A new `generation` drops the cached days,
    /// as does sorting activity into categories differently.
    func load(kind: RangeKind, interval: DateInterval, generation: Int, grouping: Grouping, categories: CategorySet,
              search: SearchQuery = SearchQuery(), compare: Bool, now: Date = Date()) -> Report? {
        if generation != self.generation || !categories.classifiesLike(self.categories) {
            cache.removeAll()
            searchCache.removeAll()
            categoryCache.removeAll()
            self.generation = generation
        }
        self.categories = categories
        if search != self.search {
            searchCache.removeAll()
            matchCache.removeAll()
            self.search = search
        }
        let calendar = Calendar.current
        guard let days = summaries(in: interval, now: now, calendar: calendar) else { return nil }
        var previous: PreviousPeriod?
        if compare, let p = Self.previousInterval(of: interval, kind: kind, now: now, calendar: calendar), isRecorded(p, calendar) {
            guard let days = summaries(in: p, now: now, calendar: calendar) else { return nil }
            var apps: [String: TimeInterval] = [:]
            var perCategory: [String: [String: TimeInterval]] = [:]
            var sites: [DaySummary.SiteKey: TimeInterval] = [:]
            for d in days {
                for (app, usage) in d.apps { apps[app, default: 0] += usage.duration }
                for (id, usage) in d.categories { perCategory[id, default: [:]].merge(usage, uniquingKeysWith: +) }
                sites.merge(d.sites, uniquingKeysWith: +)
            }
            previous = PreviousPeriod(interval: p, total: days.reduce(0) { $0 + $1.total },
                                      activeDays: days.filter { $0.total > 0 }.count, apps: apps, categories: perCategory, sites: sites)
        }
        return Report(days: days, interval: interval, kind: kind, grouping: grouping, categories: categories,
                      search: search, previous: previous, calendar: calendar)
    }

    private func summaries(in interval: DateInterval, now: Date, calendar: Calendar) -> [DaySummary]? {
        var result: [DaySummary] = []
        var day = interval.start
        while day < interval.end {
            if Task.isCancelled { return nil }
            let next = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: day)!)
            let span = DateInterval(start: day, end: min(next, interval.end))
            if let cached = search.isEmpty ? cache[span] : searchCache[span] {
                result.append(cached)
            } else {
                let summary = DaySummary(day: day, events: db.events(in: span), calendar: calendar,
                                         matches: matches, categorize: category)
                if span.end == next, next < now.addingTimeInterval(-settleTime) {
                    if search.isEmpty { cache[span] = summary } else { searchCache[span] = summary }
                }
                result.append(summary)
            }
            day = next
        }
        return result
    }

    private func matches(_ e: ActivityEvent) -> Bool {
        if search.isEmpty { return true }
        if let cached = matchCache[e.window] { return cached }
        let found = search.matches(e.window)
        matchCache[e.window] = found
        return found
    }

    private func category(of e: ActivityEvent) -> String {
        if let cached = categoryCache[e.window] { return cached }
        let id = categories.category(app: e.app, bundleID: e.bundleID, title: e.title, site: e.site)
        categoryCache[e.window] = id
        return id
    }

    /// Comparing against a period that tracking only partly covered would be misleading.
    private func isRecorded(_ interval: DateInterval, _ calendar: Calendar) -> Bool {
        guard let first = db.firstEventStart() else { return false }
        return calendar.startOfDay(for: first) <= interval.start
    }

    static func previousInterval(of interval: DateInterval, kind: RangeKind, now: Date, calendar: Calendar) -> DateInterval? {
        guard let date = calendar.date(byAdding: kind.period, value: -1, to: interval.start),
              let previous = calendar.dateInterval(of: kind.period, for: date) else { return nil }
        guard interval.start <= now, now < interval.end,
              let sameTime = calendar.date(byAdding: kind.period, value: -1, to: now) else { return previous }
        return DateInterval(start: previous.start, end: min(max(sameTime, previous.start), previous.end))
    }
}
