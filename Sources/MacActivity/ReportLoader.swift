import Foundation

/// The windows seen in the activity loaded so far. Reports refer to them, and to their apps and
/// websites, by index, which keeps totting up hundreds of thousands of events fast.
struct WindowTable {
    // Per window.
    fileprivate(set) var titles: [String] = []
    fileprivate(set) var apps: [Int32] = []
    fileprivate(set) var bundles: [Int32] = []
    fileprivate(set) var sites: [Int32] = []
    /// The first window with the same app and title. Only the website or bundle identifier can differ.
    fileprivate(set) var twins: [Int32] = []
    // What those indices stand for.
    fileprivate(set) var appNames: [String] = []
    fileprivate(set) var bundleIDs: [String] = []
    /// The first one is empty: no website.
    fileprivate(set) var siteNames: [String] = [""]

    var count: Int { titles.count }
}

/// Gives each distinct string a number.
private struct Interner {
    private var indices: [String: Int32] = [:]

    init(_ names: [String] = []) {
        for (i, name) in names.enumerated() { indices[name] = Int32(i) }
    }

    mutating func index(of name: String, in names: inout [String]) -> Int32 {
        if let i = indices[name] { return i }
        let i = Int32(names.count)
        names.append(name)
        indices[name] = i
        return i
    }
}

/// The recorded events of one day.
struct DayLog {
    struct Entry {
        /// Unix seconds, clipped to the day.
        let start: Double
        let end: Double
        /// Index into the `WindowTable`.
        let window: Int32
    }

    let day: Date
    var entries: [Entry] = []
}

/// How windows are to be counted. Every array has one element per window.
struct WindowSorting {
    /// Nil if there's no search.
    var matches: [Bool]?
    /// Index into `categoryIDs`.
    var categories: [Int32]
    var categoryIDs: [String]
}

/// Totals over a period.
struct PeriodTotals {
    /// The categories or apps used in one bucket of the bar chart, by index.
    struct Bucket {
        let start: Date
        var usage: [TimeInterval]
    }

    struct WindowUsage {
        let window: Int32
        let duration: TimeInterval
    }

    private(set) var total: TimeInterval = 0
    /// Includes the activity a search left out.
    private(set) var unfilteredTotal: TimeInterval = 0
    /// In the order in which they were first used.
    private(set) var windows: [WindowUsage] = []
    /// Active time per day, for days that have any.
    private(set) var days: [Date: TimeInterval] = [:]
    private(set) var first: Date?
    private(set) var last: Date?
    private(set) var buckets: [Bucket] = []

    /// Leaves out anything after `end`. Buckets are only worked out if there's a `bucketUnit`.
    init(days logs: [DayLog], end: Date, windowCount: Int, matches: [Bool]?,
         bucketUnit: Calendar.Component? = nil, groups: [Int32] = [], groupCount: Int = 0, calendar: Calendar) {
        let limit = end.timeIntervalSince1970
        var perWindow = [Double](repeating: 0, count: windowCount)
        var order: [Int32] = []
        var latest = -Double.infinity
        var bucket = DateInterval(start: .distantPast, duration: 0)

        for log in logs {
            // All of a day is in the same bucket, unless buckets are hours.
            if let bucketUnit, bucketUnit != .hour, !log.entries.isEmpty, !(bucket.start <= log.day && log.day < bucket.end),
               let next = calendar.dateInterval(of: bucketUnit, for: log.day) {
                bucket = next
                buckets.append(Bucket(start: next.start, usage: Array(repeating: 0, count: groupCount)))
            }
            var dayTotal = 0.0
            for e in log.entries {
                guard e.start < limit else { break }
                let end = min(e.end, limit), duration = end - e.start, window = Int(e.window)
                unfilteredTotal += duration
                if let matches, !matches[window] { continue }
                if order.isEmpty { first = Date(timeIntervalSince1970: e.start) }
                if perWindow[window] == 0 { order.append(e.window) }
                perWindow[window] += duration
                dayTotal += duration
                latest = max(latest, end)

                if bucketUnit == .hour {
                    var cursor = e.start
                    while cursor < end {
                        let date = Date(timeIntervalSince1970: cursor)
                        if date < bucket.start || date >= bucket.end {
                            guard let hour = calendar.dateInterval(of: .hour, for: date) else { break }
                            bucket = hour
                            if buckets.last?.start != hour.start {
                                buckets.append(Bucket(start: hour.start, usage: Array(repeating: 0, count: groupCount)))
                            }
                        }
                        let next = min(end, bucket.end.timeIntervalSince1970)
                        guard next > cursor else { break }
                        buckets[buckets.count - 1].usage[Int(groups[window])] += next - cursor
                        cursor = next
                    }
                } else if bucketUnit != nil {
                    buckets[buckets.count - 1].usage[Int(groups[window])] += duration
                }
            }
            total += dayTotal
            if dayTotal > 0 { days[log.day] = dayTotal }
        }
        if !order.isEmpty { last = Date(timeIntervalSince1970: latest) }
        windows = order.map { WindowUsage(window: $0, duration: perWindow[Int($0)]) }
    }
}

struct SiteKey: Hashable {
    let site: String
    let app: String
    let category: String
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
    let sites: [SiteKey: TimeInterval]

    var dailyAverage: TimeInterval { activeDays > 0 ? total / Double(activeDays) : 0 }

    /// Time per website, in one app or category or in all.
    func sites(app: String?, category: String?) -> [String: TimeInterval] {
        var result: [String: TimeInterval] = [:]
        for (key, t) in sites where (app == nil || key.app == app) && (category == nil || key.category == category) {
            result[key.site, default: 0] += t
        }
        return result
    }
}

/// Builds reports off the main thread, on its own read-only connection. Finished days never
/// change, so their events are kept and a refresh only has to read today's. They are kept as
/// recorded, so another search or other categories don't need the database either.
actor ReportLoader {
    private let fileURL: URL
    private lazy var db = Database(fileURL: fileURL, readOnly: true)
    private var generation = 0
    /// Finished days, by their start.
    private var cache: [Date: DayLog] = [:]

    private var windows = WindowTable()
    /// Database id → index into `windows`.
    private var indices: [Int64: Int32] = [:]
    private var appIndex = Interner()
    private var bundleIndex = Interner()
    private var siteIndex = Interner([""])
    private struct Title: Hashable {
        let title: String
        let app: Int32
    }
    private var firstWindows: [Title: Int32] = [:]
    private var foldedApps: [FoldedText] = []
    private var foldedSites: [FoldedText] = []

    private var search = SearchQuery()
    /// For the first so many windows. New ones are added as they turn up.
    private var matches: [Bool] = []
    private var categories = CategorySet.standard
    private lazy var classifier = CategoryClassifier(categories)
    private var windowCategories: [Int32] = []
    private var categoryIDs: [String] = []
    private var categoryIndex = Interner()
    private var appCategories: [String: Int32] = [:]

    /// The tracker can still move the end of a recent event (e.g. trimming idle time), so a
    /// day only counts as finished some time after midnight. Longer than the maximum away threshold.
    private let settleTime: TimeInterval = 3600

    init(fileURL: URL = Database.fileURL) {
        self.fileURL = fileURL
    }

    /// Returns nil if the calling task was cancelled. A new `generation` drops everything cached.
    func load(kind: RangeKind, interval: DateInterval, generation: Int, grouping: Grouping, categories: CategorySet,
              search: SearchQuery = SearchQuery(), compare: Bool, now: Date = Date()) -> Report? {
        if generation != self.generation {
            cache.removeAll()
            forgetWindows()
            self.generation = generation
        }
        let calendar = Calendar.current
        guard let days = logs(in: interval, now: now, calendar: calendar) else { return nil }
        var before: (interval: DateInterval, days: [DayLog])?
        if compare, let p = Self.previousInterval(of: interval, kind: kind, now: now, calendar: calendar), isRecorded(p, calendar) {
            guard let days = logs(in: p, now: now, calendar: calendar) else { return nil }
            before = (p, days)
        }
        guard let sorting = sortWindows(categories: categories, search: search) else { return nil }

        let previous = before.map { p in
            let totals = PeriodTotals(days: p.days, end: p.interval.end, windowCount: windows.count, matches: sorting.matches, calendar: calendar)
            let usage = NamedUsage(totals, windows: windows, sorting: sorting)
            return PreviousPeriod(interval: p.interval, total: totals.total, activeDays: totals.days.count,
                                  apps: usage.apps.mapValues(\.duration), categories: usage.categories, sites: usage.sites)
        }
        return Report(days: days, windows: windows, sorting: sorting, interval: interval, kind: kind, grouping: grouping,
                      categories: categories, search: search, previous: previous, calendar: calendar)
    }

    /// Every app ever recorded, most used first.
    func allApps() -> [AppUsage] { db.allApps() }

    /// Writes the events that `search` finds in `interval` to a CSV file.
    func exportCSV(of interval: DateInterval, search: SearchQuery, categories: CategorySet, to url: URL) throws {
        func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let iso = ISO8601DateFormatter()
        let classifier = CategoryClassifier(categories), labels = categories.labels
        var csv = "start,end,duration_seconds,app,bundle_id,title,category,website\n"
        /// The end of a window's lines, or nil if the search doesn't match it.
        var endings: [Int64: String?] = [:]
        db.forEachEvent(in: interval) { start, end, id in
            let ending = endings[id] ?? {
                var ending: String?
                if let w = db.window(id), search.matches(app: FoldedText(w.app), title: FoldedText(w.title), site: FoldedText(w.site)) {
                    let key = CategorySet.key(bundleID: w.bundleID, app: w.app)
                    let category = classifier.ruled(key: key, title: w.title, site: w.site) ?? classifier.category(ofApp: key)
                    ending = [w.app, w.bundleID, w.title, labels[category] ?? "", w.site].map(quote).joined(separator: ",") + "\n"
                }
                endings[id] = .some(ending)
                return ending
            }()
            if let ending {
                csv += iso.string(from: Date(timeIntervalSince1970: start)) + "," + iso.string(from: Date(timeIntervalSince1970: end))
                csv += ",\(Int((end - start).rounded()))," + ending
            }
            return true
        }
        try csv.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: Events

    /// The days of `interval`. Those not cached are read in as few queries as possible.
    private func logs(in interval: DateInterval, now: Date, calendar: Calendar) -> [DayLog]? {
        var result: [DayLog] = []
        var missing = 0..<0
        var missingEnd = interval.start
        var day = interval.start
        while day < interval.end {
            let next = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: day)!)
            if let cached = cache[day] {
                guard read(missing, of: &result, until: missingEnd, now: now) else { return nil }
                result.append(cached)
                missing = result.count..<result.count
            } else {
                result.append(DayLog(day: day))
                missing = missing.lowerBound..<result.count
                missingEnd = next
            }
            day = next
        }
        return read(missing, of: &result, until: missingEnd, now: now) ? result : nil
    }

    /// Fills in the days in `range`, which are consecutive. Returns false if cancelled.
    private func read(_ range: Range<Int>, of days: inout [DayLog], until end: Date, now: Date) -> Bool {
        guard !range.isEmpty else { return true }
        let bounds = days[range].map(\.day.timeIntervalSince1970) + [end.timeIntervalSince1970]
        var logs = [[DayLog.Entry]](repeating: [], count: range.count)
        var current = 0, count = 0, cancelled = false
        db.forEachEvent(in: DateInterval(start: days[range.lowerBound].day, end: end)) { start, end, id in
            count += 1
            if count % 4096 == 0, Task.isCancelled {
                cancelled = true
                return false
            }
            guard let window = index(of: id) else { return true }
            while start >= bounds[current + 1] { current += 1 }
            // Usually just the one day, but events can run past midnight.
            var i = current
            while i < logs.count, bounds[i] < end {
                logs[i].append(DayLog.Entry(start: max(start, bounds[i]), end: min(end, bounds[i + 1]), window: window))
                i += 1
            }
            return true
        }
        if cancelled || Task.isCancelled { return false }
        let settled = now.addingTimeInterval(-settleTime).timeIntervalSince1970
        for (i, log) in logs.enumerated() {
            let position = range.lowerBound + i
            days[position].entries = log
            if bounds[i + 1] < settled { cache[days[position].day] = days[position] }
        }
        return true
    }

    // MARK: Windows

    private func index(of id: Int64) -> Int32? {
        if let i = indices[id] { return i }
        // Missing if all data has just been deleted.
        guard let w = db.window(id) else { return nil }
        let i = Int32(windows.count)
        windows.titles.append(w.title)
        windows.apps.append(appIndex.index(of: w.app, in: &windows.appNames))
        windows.bundles.append(bundleIndex.index(of: w.bundleID, in: &windows.bundleIDs))
        windows.sites.append(siteIndex.index(of: w.site, in: &windows.siteNames))
        let title = Title(title: w.title, app: windows.apps[Int(i)])
        if let first = firstWindows[title] {
            windows.twins.append(first)
        } else {
            firstWindows[title] = i
            windows.twins.append(i)
        }
        indices[id] = i
        return i
    }

    private func forgetWindows() {
        firstWindows = [:]
        foldedApps = []
        foldedSites = []
        windows = WindowTable()
        indices = [:]
        appIndex = Interner()
        bundleIndex = Interner()
        siteIndex = Interner([""])
        matches = []
        windowCategories = []
    }

    /// Checks the windows that are new since last time, or all of them if the search or the
    /// categories changed, against those. Returns nil if cancelled.
    private func sortWindows(categories: CategorySet, search: SearchQuery) -> WindowSorting? {
        if !categories.classifiesLike(self.categories) {
            classifier = CategoryClassifier(categories)
            windowCategories.removeAll(keepingCapacity: true)
            appCategories = [:]
            categoryIDs = []
            categoryIndex = Interner()
        }
        self.categories = categories
        if search != self.search {
            matches.removeAll(keepingCapacity: true)
            self.search = search
        }

        for i in windowCategories.count..<windows.count {
            if i % 1024 == 0, Task.isCancelled { return nil }
            let key = CategorySet.key(bundleID: windows.bundleIDs[Int(windows.bundles[i])], app: windows.appNames[Int(windows.apps[i])])
            if let id = classifier.ruled(key: key, title: windows.titles[i], site: windows.siteNames[Int(windows.sites[i])]) {
                windowCategories.append(categoryIndex.index(of: id, in: &categoryIDs))
            } else if let category = appCategories[key] {
                windowCategories.append(category)
            } else {
                let category = categoryIndex.index(of: classifier.category(ofApp: key), in: &categoryIDs)
                appCategories[key] = category
                windowCategories.append(category)
            }
        }
        if !search.isEmpty {
            for name in windows.appNames[foldedApps.count...] { foldedApps.append(FoldedText(name)) }
            for name in windows.siteNames[foldedSites.count...] { foldedSites.append(FoldedText(name)) }
            for i in matches.count..<windows.count {
                if i % 1024 == 0, Task.isCancelled { return nil }
                matches.append(search.matches(app: foldedApps[Int(windows.apps[i])], title: FoldedText(windows.titles[i]),
                                              site: foldedSites[Int(windows.sites[i])]))
            }
        }
        return WindowSorting(matches: search.isEmpty ? nil : matches, categories: windowCategories, categoryIDs: categoryIDs)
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

/// The time spent in a period per app, category and website.
struct NamedUsage {
    private(set) var apps: [String: (bundleID: String, duration: TimeInterval)] = [:]
    /// Time per app within each category. Rules can spread an app over several.
    private(set) var categories: [String: [String: TimeInterval]] = [:]
    private(set) var sites: [SiteKey: TimeInterval] = [:]

    init(_ totals: PeriodTotals, windows: WindowTable, sorting: WindowSorting) {
        struct Site: Hashable {
            let app, category, site: Int32
        }
        // There are far fewer of these than windows, so names only come in at the end.
        let categoryCount = sorting.categoryIDs.count
        var usage = [TimeInterval](repeating: 0, count: windows.appNames.count * categoryCount)
        var siteUsage: [Site: TimeInterval] = [:]
        var bundles = [Int32](repeating: -1, count: windows.appNames.count)
        for w in totals.windows {
            let i = Int(w.window), app = windows.apps[i], category = sorting.categories[i], site = windows.sites[i]
            usage[Int(app) * categoryCount + Int(category)] += w.duration
            if site != 0 { siteUsage[Site(app: app, category: category, site: site), default: 0] += w.duration }
            if bundles[Int(app)] < 0 { bundles[Int(app)] = windows.bundles[i] }
        }
        for (i, t) in usage.enumerated() where t > 0 {
            let app = i / categoryCount, name = windows.appNames[app]
            apps[name, default: (windows.bundleIDs[Int(bundles[app])], 0)].duration += t
            categories[sorting.categoryIDs[i % categoryCount], default: [:]][name] = t
        }
        for (key, t) in siteUsage {
            sites[SiteKey(site: windows.siteNames[Int(key.site)], app: windows.appNames[Int(key.app)],
                          category: sorting.categoryIDs[Int(key.category)])] = t
        }
    }
}
