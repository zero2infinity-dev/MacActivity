import Charts
import SwiftUI
import UniformTypeIdentifiers

struct DashboardView: View {
    @EnvironmentObject private var tracker: Tracker
    @Environment(\.openWindow) private var openWindow
    @ViewState private var kind: RangeKind = .day
    @ViewState private var anchor = Date()
    @ViewState private var report: Report?
    @ViewState private var selectedApp: String?
    @ViewState private var selectedCategory: String?
    @ViewState private var selectedSite: String?
    @AppStorage("chartGrouping") private var grouping: Grouping = .category
    @ObservedObject private var categories = CategoryStore.shared
    @ViewState private var exporting = false
    @ViewState private var loading: Task<Void, Never>?
    @ViewState private var pickingDate = false
    @ViewState private var searchText = ""
    @FocusState private var searchFocused: Bool

    private static let loader = ReportLoader()

    private var calendar: Calendar { .current }

    private var interval: DateInterval {
        calendar.dateInterval(of: kind.period, for: anchor)!
    }

    private var isCurrent: Bool { interval.contains(Date()) }

    private var search: SearchQuery { SearchQuery(searchText) }

    /// Arrow keys move the cursor while editing a search.
    private var isEditingSearch: Bool { searchFocused && !searchText.isEmpty }

    /// The report on screen is for another period or search, while the requested one loads.
    private var isStale: Bool {
        guard let report else { return false }
        return report.kind != kind || report.interval != interval || report.search != search
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                searchBar
                if let report, report.total == 0, !report.search.isEmpty {
                    noMatches(report)
                } else if let report {
                    VStack(alignment: .leading, spacing: 18) {
                        summary(report)
                        if report.kind == .year { HeatmapCard(report: report) { show(.day, at: $0) }.equatable() } else { TimelineCard(report: report).equatable() }
                        DistributionCard(report: report) { show(report.kind == .year ? .month : .day, at: $0) }.equatable()
                        categoriesCard(report)
                        if report.kind != .day { dailyAverages(report) }
                        if report.hasSites { sitesCard(report) }
                        HStack(alignment: .top, spacing: 18) {
                            appsList(report)
                            titlesList(report)
                        }
                    }
                    .allowsHitTesting(!isStale)
                    // The delay keeps quick loads from flickering.
                    .animation(.easeOut(duration: 0.15).delay(isStale ? 0.2 : 0)) { $0.opacity(isStale ? 0.35 : 1) }
                }
            }
            .padding(24)
        }
        .frame(minWidth: 900, minHeight: 640)
        .onAppear {
            reload()
            // The window would otherwise open with the cursor in the search field.
            DispatchQueue.main.async { searchFocused = false }
        }
        .onDisappear { loading?.cancel() }
        .onChange(of: kind) { reload() }
        .onChange(of: interval) { reload() }
        .onChange(of: tracker.dataGeneration) { reload() }
        .onChange(of: categories.set) { reload() }
        .onChange(of: grouping) { reload() }
        // Waits for a pause in typing.
        .onChange(of: search) { reload(after: search.isEmpty ? .zero : .milliseconds(200)) }
        .onChange(of: tracker.revision) { refresh() }
    }

    /// Loads the selected period, replacing any load still running.
    private func reload(after delay: Duration = .zero) {
        loading?.cancel()
        let kind = kind, interval = interval, generation = tracker.dataGeneration, grouping = grouping, set = categories.set, search = search
        loading = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let loaded = await Self.loader.load(kind: kind, interval: interval, generation: generation, grouping: grouping,
                                                categories: set, search: search, compare: true)
            guard !Task.isCancelled else { return }
            loading = nil
            guard let r = loaded else { return }
            if let selectedCategory, !r.categories.contains(where: { $0.id == selectedCategory }) { self.selectedCategory = nil }
            if let selectedApp, !r.apps(in: selectedCategory).contains(where: { $0.app == selectedApp }) { self.selectedApp = nil }
            if let selectedSite, !r.sites(app: selectedApp, category: selectedCategory).contains(where: { $0.site == selectedSite }) {
                self.selectedSite = nil
            }
            report = r
        }
    }

    /// Picks up new activity. A few seconds don't show in the longer views, so they refresh less often.
    private func refresh() {
        guard isCurrent, loading == nil else { return }
        let minAge: TimeInterval = switch kind {
        case .day: 0
        case .week: 15
        case .month, .year: 60
        }
        if let report, Date().timeIntervalSince(report.loadedAt) < minAge { return }
        reload()
    }

    /// Opens the day (or month, from the year view's bars) containing `date`.
    private func show(_ kind: RangeKind, at date: Date) {
        guard date <= Date() else { return }
        anchor = date
        self.kind = kind
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Picker("", selection: $kind) {
                ForEach(RangeKind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)

            Button { step(-1) } label: { Image(systemName: "chevron.left") }
                .keyboardShortcut(isEditingSearch ? nil : KeyboardShortcut(.leftArrow, modifiers: []))
                .help("Previous \(kind.rawValue.lowercased()) (←)")
            Button { step(1) } label: { Image(systemName: "chevron.right") }
                .keyboardShortcut(isEditingSearch ? nil : KeyboardShortcut(.rightArrow, modifiers: []))
                .help("Next \(kind.rawValue.lowercased()) (→)")
                .disabled(isCurrent)
            Button("Today") { anchor = Date() }
                .disabled(isCurrent)

            Button { pickingDate = true } label: {
                HStack(spacing: 6) {
                    Text(rangeTitle).font(.title2.weight(.semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Go to date")
            .padding(.leading, 6)
            .popover(isPresented: $pickingDate, arrowEdge: .bottom) {
                DatePicker("Go to date", selection: $anchor, in: ...Date(), displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .padding(12)
                    .onChange(of: anchor) { pickingDate = false }
            }

            Spacer()

            Picker("Colour by", selection: $grouping) {
                Text("By category").tag(Grouping.category)
                Text("By app").tag(Grouping.app)
            }
            .labelsHidden()
            .fixedSize()
            .help("What the colours stand for")
            Button { exportCSV() } label: { Label("Export CSV", systemImage: "square.and.arrow.up") }
                .disabled(exporting)
                .help(search.isEmpty ? "Export this \(kind.rawValue.lowercased())" : "Export what the search found")
            Button { openWindow(id: "settings") } label: { Image(systemName: "gearshape") }
                .help("Settings")
        }
    }

    // MARK: Search

    private var searchBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search apps, window titles and websites", text: $searchText)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    // Hands the arrow keys back, to step through periods with the search in place.
                    .onSubmit { searchFocused = false }
                    .onExitCommand(perform: clearSearch)
                if !searchText.isEmpty {
                    Button(action: clearSearch) { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Clear search (esc)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(searchFocused ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: searchFocused ? 1.5 : 0.5))
            .background {
                Button("Search") { searchFocused = true }
                    .keyboardShortcut("f")
                    .hidden()
            }
            .help("Search (⌘F)")

            if let report, !report.search.isEmpty, !isStale, report.total > 0 {
                let share = report.total / report.unfilteredTotal < 0.005 ? "under 1%" : percent(report.total, of: report.unfilteredTotal)
                Text("\(formatDuration(report.total)), \(share) of active time")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
    }

    private func clearSearch() {
        searchText = ""
        searchFocused = false
    }

    private func noMatches(_ r: Report) -> some View {
        Card {
            VStack(spacing: 10) {
                Text(isStale ? "Searching…" : "No matches in \(rangeTitle)").font(.headline)
                if !isStale, r.kind != .year {
                    Button("Search All of \(anchor.formatted(.dateTime.year()))") { kind = .year }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        }
    }

    private var rangeTitle: String {
        switch kind {
        case .day:
            return anchor.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
        case .week:
            let last = interval.end.addingTimeInterval(-1)
            return "\(interval.start.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day().year()))"
        case .month:
            return anchor.formatted(.dateTime.month(.wide).year())
        case .year:
            return anchor.formatted(.dateTime.year())
        }
    }

    private func step(_ direction: Int) {
        // Never past today, so switching to a shorter view can't land in the future.
        anchor = min(calendar.date(byAdding: kind.period, value: direction, to: anchor) ?? anchor, Date())
    }

    // MARK: Summary

    private func summary(_ r: Report) -> some View {
        let previous = r.previous
        let average = r.activeDays > 0 ? r.total / Double(r.activeDays) : 0
        return HStack(spacing: 14) {
            StatCard(title: r.search.isEmpty ? "Active time" : "Matching time", value: formatDuration(r.total),
                     change: percentChange(r.total, previous?.total, r), help: comparisonHelp(r, previous?.total))
            if r.kind == .day {
                StatCard(title: "Active span", value: span(r))
            } else {
                StatCard(title: "Daily average", value: formatDuration(average),
                         change: percentChange(average, previous?.dailyAverage, r), help: comparisonHelp(r, previous?.dailyAverage, unit: " a day"))
            }
            StatCard(title: "Top app", value: r.apps.first?.app ?? "—",
                     change: r.apps.first.flatMap { percentChange($0.duration, previous?.apps[$0.app], r) },
                     help: comparisonHelp(r, r.apps.first.flatMap { previous?.apps[$0.app] }))
            StatCard(title: "Apps used", value: "\(r.apps.count)", change: appCountChange(r))
        }
    }

    // MARK: Comparison with the previous period

    private func percentChange(_ now: TimeInterval, _ before: TimeInterval?, _ r: Report) -> String? {
        // Percentages of next to nothing are meaningless.
        guard let before, before >= 60 else { return nil }
        let change = Int(((now / before - 1) * 100).rounded())
        return "\(change > 0 ? "+" : change < 0 ? "−" : "")\(abs(change))% vs \(previousName(r))"
    }

    private func appCountChange(_ r: Report) -> String? {
        guard let previous = r.previous, previous.total > 0 else { return nil }
        let change = r.apps.count - previous.apps.values.filter { $0 >= 1 }.count
        return "\(change > 0 ? "+" : change < 0 ? "−" : "")\(abs(change)) vs \(previousName(r))"
    }

    private func previousName(_ r: Report) -> String {
        let current = r.interval.contains(Date())
        switch r.kind {
        case .day: return current ? "yesterday" : "previous day"
        case .week: return current ? "last week" : "previous week"
        case .month: return current ? "last month" : "previous month"
        case .year: return current ? "last year" : "previous year"
        }
    }

    private func comparisonHelp(_ r: Report, _ before: TimeInterval?, unit: String = "") -> String {
        guard let before, let previous = r.previous else { return "" }
        let soFar = r.interval.contains(Date())
            ? " up to \(previous.interval.end.formatted(date: .abbreviated, time: .shortened))" : ""
        return "\(formatDuration(before))\(unit) in the \(previousPeriodName(r.kind))\(soFar)"
    }

    private func previousPeriodName(_ kind: RangeKind) -> String { "previous \(kind.rawValue.lowercased())" }

    /// Arrow and difference in time for one app or category. Always takes up its column so rows stay aligned.
    @ViewBuilder
    private func change(_ now: TimeInterval, _ r: Report, before: (PreviousPeriod) -> TimeInterval?) -> some View {
        if let previous = r.previous, previous.total > 0 {
            let before = before(previous) ?? 0
            let change = now - before
            Group {
                if before < 1 {
                    Text("New")
                } else if abs(change) >= 60 {
                    Text("\(Image(systemName: change > 0 ? "arrow.up" : "arrow.down")) \(formatDuration(abs(change)))")
                } else {
                    Text("–")
                }
            }
            .font(.caption)
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .frame(width: 72, alignment: .trailing)
            .help(before < 1 ? "Not used in the \(previousPeriodName(r.kind))" : comparisonHelp(r, before))
        }
    }

    private func span(_ r: Report) -> String {
        guard let first = r.firstActivity, let last = r.lastActivity else { return "—" }
        return "\(first.formatted(date: .omitted, time: .shortened)) – \(last.formatted(date: .omitted, time: .shortened))"
    }

    // MARK: Categories

    private func categoriesCard(_ r: Report) -> some View {
        Card {
            HStack {
                Text("Categories").font(.headline)
                Spacer()
                Button("Edit…") { openWindow(id: "categories") }
            }
            if r.categories.isEmpty {
                Text("No activity recorded.").foregroundStyle(.secondary)
            }
            let maxDuration = r.categories.first?.duration ?? 1
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], alignment: .leading, spacing: 4) {
                ForEach(r.categories) { category in
                    let selected = selectedCategory == category.id
                    Button {
                        selectedCategory = selected ? nil : category.id
                        selectedApp = nil
                        selectedSite = nil
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Circle().fill(category.color).frame(width: 8, height: 8)
                                Text(category.name).lineLimit(1)
                                Spacer()
                                change(category.duration, r) { $0.categories[category.id]?.values.reduce(0, +) }
                                Text(formatDuration(category.duration))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Text(percent(category.duration, of: r.total))
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 40, alignment: .trailing)
                            }
                            UsageBar(fraction: category.duration / maxDuration, color: category.color)
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.15) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(selected ? "Show all apps and titles" : "Show only the apps and titles in \(category.name)")
                }
            }
        }
    }

    /// Picks an app's category without going through the Categories window.
    @ViewBuilder
    private func categoryMenu(_ app: AppUsage) -> some View {
        let key = CategorySet.key(bundleID: app.bundleID, app: app.app)
        let set = categories.set
        Picker("Category", selection: Binding { set.apps[key] } set: { categories.set.apps[key] = $0 }) {
            Text("Automatic (\(set.labels[set.automatic(for: key)] ?? ""))").tag(String?.none)
            Divider()
            ForEach(set.categories) { Text(set.labels[$0.id] ?? "").tag(Optional($0.id)) }
            Divider()
            Text(CategorySet.noneName).tag(Optional(CategorySet.none))
        }
        .pickerStyle(.menu)
    }

    // MARK: Websites

    private func sitesCard(_ r: Report) -> some View {
        let sites = r.sites(app: selectedApp, category: selectedCategory)
        let shown = sites.prefix(20)
        let total = sites.reduce(0) { $0 + $1.duration }
        let set = categories.set
        let before = r.previous?.sites(app: selectedApp, category: selectedCategory) ?? [:]
        return Card {
            HStack {
                Text("Websites").font(.headline)
                Spacer()
                let filters = [r.categories.first { $0.id == selectedCategory }?.name, selectedApp].compactMap { $0 }
                Text(filters.joined(separator: ", ")).foregroundStyle(.secondary)
            }
            if sites.isEmpty {
                Text("No websites recorded.").foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], alignment: .leading, spacing: 4) {
                ForEach(shown) { site in
                    let selected = selectedSite == site.site
                    Button {
                        selectedSite = selected ? nil : site.site
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(site.site).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                change(site.duration, r) { _ in before[site.site] }
                                Text(formatDuration(site.duration))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Text(percent(site.duration, of: total))
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 40, alignment: .trailing)
                            }
                            UsageBar(fraction: site.duration / (shown.first?.duration ?? 1), color: site.color)
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.15) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(selected ? "Show all window titles" : "Show only the window titles on \(site.site)")
                    .contextMenu {
                        Picker("Category", selection: Binding { set.assignment(ofSite: site.site) } set: { categories.set.assign(site: site.site, to: $0) }) {
                            Text("Automatic").tag(String?.none)
                            Divider()
                            ForEach(set.categories) { Text(set.labels[$0.id] ?? "").tag(Optional($0.id)) }
                        }
                        .pickerStyle(.menu)
                    }
                }
            }
            if !sites.isEmpty {
                totalRow(hidden: sites.count - shown.count, of: "website") { Text(formatDuration(total)) }
                    .padding(.horizontal, 6)
            }
        }
    }

    // MARK: Daily average per app

    private func dailyAverages(_ r: Report) -> some View {
        let days = Double(max(r.activeDays, 1))
        let shown = Array(r.apps.prefix(16))
        let maxAverage = (shown.first?.duration ?? 1) / days
        return Card {
            HStack(alignment: .firstTextBaseline) {
                Text("Daily average by app").font(.headline)
                Spacer()
                Text("Over \(r.activeDays) \(r.search.isEmpty ? "active" : "matching") day\(r.activeDays == 1 ? "" : "s")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if shown.isEmpty {
                Text("No activity recorded.").foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 28), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                ForEach(shown) { app in
                    HStack(spacing: 10) {
                        AppIcon(bundleID: app.bundleID, size: 20)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(app.app).lineLimit(1)
                                Spacer()
                                Text("\(formatDuration(app.duration / days)) / day")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Text(percent(app.duration, of: r.total))
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 40, alignment: .trailing)
                            }
                            UsageBar(fraction: app.duration / days / maxAverage, color: r.color(for: app.app))
                        }
                    }
                    .font(.callout)
                }
            }
            if !shown.isEmpty {
                totalRow(hidden: r.apps.count - shown.count) { Text("\(formatDuration(r.total / days)) / day") }
            }
        }
    }

    // MARK: Lists

    /// Closes a list. The total covers everything, including what the list leaves out.
    private func totalRow(hidden: Int, of noun: String = "app", @ViewBuilder value: () -> some View) -> some View {
        Group {
            Divider()
            HStack(spacing: 8) {
                Text("Total").fontWeight(.semibold)
                if hidden > 0 {
                    Text("including \(hidden) more \(noun)\(hidden == 1 ? "" : "s")").foregroundStyle(.secondary)
                }
                Spacer()
                value().fontWeight(.semibold).monospacedDigit()
            }
            .font(.callout)
        }
    }

    private func appsList(_ r: Report) -> some View {
        let apps = r.apps(in: selectedCategory)
        let category = r.categories.first { $0.id == selectedCategory }
        let total = category?.duration ?? r.total
        return Card {
            HStack {
                Text("Applications").font(.headline)
                Spacer()
                if let category {
                    Button {
                        selectedCategory = nil
                        selectedApp = nil
                        selectedSite = nil
                    } label: {
                        Label(category.name, systemImage: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                }
            }
            if apps.isEmpty {
                Text("No activity recorded.").foregroundStyle(.secondary)
            }
            let maxDuration = apps.first?.duration ?? 1
            let shown = apps.prefix(30)
            ForEach(shown) { app in
                let selected = selectedApp == app.app
                Button {
                    selectedApp = selected ? nil : app.app
                    selectedSite = nil
                } label: {
                    HStack(spacing: 10) {
                        AppIcon(bundleID: app.bundleID, size: 22)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(app.app).lineLimit(1)
                                Spacer()
                                change(app.duration, r) { previous in
                                    selectedCategory.map { previous.categories[$0]?[app.app] } ?? previous.apps[app.app]
                                }
                                Text(formatDuration(app.duration))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Text(percent(app.duration, of: total))
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 40, alignment: .trailing)
                            }
                            UsageBar(fraction: app.duration / maxDuration, color: category?.color ?? r.color(for: app.app))
                        }
                    }
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.15) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { categoryMenu(app) }
            }
            if !apps.isEmpty {
                totalRow(hidden: apps.count - shown.count) { Text(formatDuration(total)) }
                    .padding(.horizontal, 6)
            }
        }
    }

    private func titlesList(_ r: Report) -> some View {
        Card {
            HStack {
                Text("Window titles").font(.headline)
                Spacer()
                if let filter = selectedSite ?? selectedApp {
                    Button {
                        if selectedSite != nil { selectedSite = nil } else { selectedApp = nil }
                    } label: {
                        Label(filter, systemImage: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                } else {
                    Text(r.categories.first { $0.id == selectedCategory }?.name ?? "All apps").foregroundStyle(.secondary)
                }
            }
            let titles = r.titles(app: selectedApp, category: selectedCategory, site: selectedSite)
            if !tracker.accessibilityGranted {
                Text("Window titles need Accessibility permission. Grant it in Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if titles.isEmpty {
                Text("No titles recorded.").foregroundStyle(.secondary)
            }
            ForEach(titles) { t in
                HStack(spacing: 8) {
                    if selectedApp == nil {
                        Circle().fill(r.color(for: t)).frame(width: 8, height: 8)
                    }
                    Text(t.title.isEmpty ? "\(t.app) (no title)" : t.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(t.title.isEmpty ? t.app : "\(t.app) — \(t.title)")
                    Spacer()
                    Text(formatDuration(t.duration))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .padding(.vertical, 2)
            }
        }
    }

    private func percent(_ part: TimeInterval, of total: TimeInterval) -> String {
        guard total > 0 else { return "" }
        return "\(Int((part / total * 100).rounded()))%"
    }

    // MARK: Export

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        let stamp = interval.start.formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = "macactivity-\(kind.rawValue.lowercased())-\(stamp).csv"
        let search = search
        if !search.isEmpty { panel.message = "Only activity matching “\(search.words.joined(separator: " "))” will be exported." }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let interval = interval, set = categories.set
        exporting = true
        Task {
            // On a connection of its own, so the dashboard stays usable meanwhile.
            do {
                try await ReportLoader().exportCSV(of: interval, search: search, categories: set, to: url)
            } catch {
                NSAlert(error: error).runModal()
            }
            exporting = false
        }
    }
}

// MARK: - Charts
// Views of their own, so that moving the mouse over one doesn't redraw the whole dashboard,
// and equatable, so that they are only redrawn for a new report.

private struct TimelineCard: View, Equatable {
    let report: Report
    /// Passed on but not observed: a month's chart takes too long to redraw on every mouse move.
    @ViewState private var hover = TimelineHover()

    static func == (a: Self, b: Self) -> Bool { a.report.id == b.report.id }

    var body: some View {
        let r = report
        return Card {
            HStack {
                Text("Timeline").font(.headline)
                Spacer()
                TimelineHoverLabel(hover: hover)
            }
            // Drawn as one plot, since a month can have thousands of blocks.
            Chart {
                RectanglePlot(
                    r.blocks,
                    xStart: .value("Start", \.startHour),
                    xEnd: .value("End", \.endHour),
                    yStart: .value("Day", \.top),
                    yEnd: .value("Day", \.bottom)
                )
                .foregroundStyle(by: .value("Group", \.group))
            }
            .chartForegroundStyleScale(domain: r.groups, range: r.groupColors)
            .chartXScale(domain: 0.0...24.0)
            .chartYScale(domain: [Double(r.rows.count), 0])
            .chartXAxis {
                AxisMarks(values: Array(stride(from: 0.0, through: 24.0, by: 2.0))) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let h = value.as(Double.self) { Text("\(Int(h)):00") }
                    }
                }
            }
            .chartYAxis {
                if r.kind != .day {
                    AxisMarks(values: Array(0...r.rows.count)) { _ in AxisGridLine() }
                    AxisMarks(preset: .aligned, position: .leading, values: r.rows.indices.map { Double($0) + 0.5 }) { value in
                        AxisValueLabel {
                            if let y = value.as(Double.self), r.rows.indices.contains(Int(y)) { Text(r.rows[Int(y)]) }
                        }
                    }
                }
            }
            .chartLegend(.hidden)
            .frame(height: timelineHeight(r))
            .chartOverlay { proxy in
                GeometryReader { geo in
                    TimelineOverlay(report: r, hover: hover, proxy: proxy, geo: geo)
                }
            }
        }
        .onChange(of: report.subject) { hover.block = nil }
    }

    /// One thin strip for a day; a row per day for a week or month.
    private func timelineHeight(_ r: Report) -> CGFloat {
        switch r.kind {
        case .day: 56
        case .week: 230
        case .month, .year: CGFloat(r.rows.count) * 20 + 30
        }
    }
}

private final class TimelineHover: ObservableObject {
    @Published var block: TimelineBlock?
}

private struct TimelineHoverLabel: View {
    @ObservedObject var hover: TimelineHover

    var body: some View {
        if let b = hover.block {
            Text("\(b.name)  ·  \(b.start.formatted(date: .omitted, time: .shortened)) – \(b.end.formatted(date: .omitted, time: .shortened))  ·  \(formatDuration(b.end.timeIntervalSince(b.start)))")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// Tracks the mouse and makes the block under it stand out.
private struct TimelineOverlay: View {
    let report: Report
    @ObservedObject var hover: TimelineHover
    let proxy: ChartProxy
    let geo: GeometryProxy

    var body: some View {
        let r = report
        ZStack(alignment: .topLeading) {
            // Fading the rest with a cover leaves the chart itself alone while the mouse moves.
            if let b = hover.block, let plot = proxy.plotFrame, let x0 = proxy.position(forX: b.startHour), let x1 = proxy.position(forX: b.endHour),
               let y0 = proxy.position(forY: b.top), let y1 = proxy.position(forY: b.bottom) {
                let frame = geo[plot]
                Rectangle().fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                Rectangle().fill(r.color(ofGroup: b.group))
                    .frame(width: max(1, x1 - x0), height: abs(y1 - y0))
                    .offset(x: frame.minX + x0, y: frame.minY + min(y0, y1))
            }
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        guard let frame = proxy.plotFrame else { return }
                        let origin = geo[frame].origin
                        let point = CGPoint(x: location.x - origin.x, y: location.y - origin.y)
                        if let (hour, y) = proxy.value(at: point, as: (Double, Double).self) {
                            let row = Int(y.rounded(.down))
                            let block = r.blocks.first { $0.row == row && $0.startHour <= hour && hour <= $0.endHour }
                            if block?.id != hover.block?.id { hover.block = block }
                        } else {
                            hover.block = nil
                        }
                    case .ended:
                        hover.block = nil
                    }
                }
        }
    }
}

private struct HeatmapCard: View, Equatable {
    let report: Report
    let onSelect: (Date) -> Void
    @ViewState private var hoveredDay: Date?

    static func == (a: Self, b: Self) -> Bool { a.report.id == b.report.id }

    var body: some View {
        let r = report
        Card {
            HStack {
                Text("Daily activity").font(.headline)
                Spacer()
                if let d = hoveredDay {
                    Text("\(d.formatted(.dateTime.weekday(.wide).day().month(.wide)))  ·  \(formatDuration(r.dailyTotals[d] ?? 0))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            YearHeatmap(interval: r.interval, totals: r.dailyTotals, hovered: $hoveredDay, onSelect: onSelect)
        }
        .onChange(of: report.subject) { hoveredDay = nil }
    }
}

/// Hourly, daily or monthly bars.
private struct DistributionCard: View, Equatable {
    let report: Report
    let onSelect: (Date) -> Void
    @ViewState private var barHover: BarHover?

    private var calendar: Calendar { .current }

    static func == (a: Self, b: Self) -> Bool { a.report.id == b.report.id }

    var body: some View {
        let r = report
        Card {
            Text(r.kind == .day ? "Activity by hour" : r.kind == .year ? "Activity by month" : "Activity by day").font(.headline)
            Chart(r.buckets) { b in
                BarMark(
                    x: .value("Time", b.bucket, unit: r.kind.bucketUnit),
                    y: .value(r.kind == .day ? "Minutes" : "Hours", r.kind == .day ? b.duration / 60 : b.duration / 3600)
                )
                .foregroundStyle(by: .value("Group", b.group))
                .opacity(barHover == nil || barHover?.segment.id == b.id ? 1 : 0.4)
            }
            .chartForegroundStyleScale(domain: r.groups, range: r.groupColors)
            .chartXScale(domain: r.interval.start...r.interval.end)
            .chartXAxis {
                if r.kind == .day {
                    AxisMarks(values: .stride(by: .hour, count: 2)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour())
                    }
                } else if r.kind == .week {
                    AxisMarks(values: .stride(by: .day)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.weekday(.abbreviated).day(), centered: true)
                    }
                } else if r.kind == .month {
                    AxisMarks(values: .stride(by: .day)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.day(), centered: true)
                    }
                } else {
                    AxisMarks(values: .stride(by: .month)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true)
                    }
                }
            }
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(r.kind == .day ? "\(Int(v))m" : String(format: "%gh", v))
                        }
                    }
                }
            }
            .chartLegend(position: .bottom, alignment: .leading)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                barHover = barSegment(at: location, proxy: proxy, geo: geo, report: r)
                            case .ended:
                                barHover = nil
                            }
                        }
                        .onTapGesture(coordinateSpace: .local) { location in
                            guard r.kind != .day, let bucket = bucket(at: location, proxy: proxy, geo: geo, report: r) else { return }
                            onSelect(bucket)
                        }
                        .pointerStyle(r.kind != .day && barHover != nil ? .link : nil)
                    if let h = barHover {
                        BarTooltip(hover: h, color: r.color(ofGroup: h.segment.group), label: bucketLabel(h.segment.bucket, r.kind))
                            .fixedSize()
                            .position(tooltipPosition(h.location, in: geo.size))
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: 230)
        }
        .onChange(of: report.subject) { barHover = nil }
    }

    /// Start of the bar column under `location` (overlay coordinates), if anything was recorded in it.
    private func bucket(at location: CGPoint, proxy: ChartProxy, geo: GeometryProxy, report r: Report) -> Date? {
        guard let frame = proxy.plotFrame, geo[frame].contains(location),
              let date = proxy.value(atX: location.x - geo[frame].origin.x, as: Date.self),
              let start = calendar.dateInterval(of: r.kind.bucketUnit, for: date)?.start,
              r.buckets.contains(where: { $0.bucket == start }) else { return nil }
        return start
    }

    /// Finds the stacked bar segment under `location` (overlay coordinates).
    private func barSegment(at location: CGPoint, proxy: ChartProxy, geo: GeometryProxy, report r: Report) -> BarHover? {
        guard let frame = proxy.plotFrame else { return nil }
        let origin = geo[frame].origin
        let point = CGPoint(x: location.x - origin.x, y: location.y - origin.y)
        guard let (date, value) = proxy.value(at: point, as: (Date, Double).self), value >= 0,
              let bucket = calendar.dateInterval(of: r.kind.bucketUnit, for: date)?.start else { return nil }

        let segments = r.buckets.filter { $0.bucket == bucket }   // already in stacking order
        let total = segments.reduce(0) { $0 + $1.duration }
        let scale: Double = r.kind == .day ? 60 : 3600
        var cumulative = 0.0
        for seg in segments {
            let top = cumulative + seg.duration / scale
            if value <= top {
                return BarHover(segment: seg, bucketTotal: total, location: location)
            }
            cumulative = top
        }
        return nil
    }

    private func bucketLabel(_ bucket: Date, _ kind: RangeKind) -> String {
        switch kind {
        case .day:
            let end = calendar.date(byAdding: .hour, value: 1, to: bucket) ?? bucket
            return "\(bucket.formatted(date: .omitted, time: .shortened))–\(end.formatted(date: .omitted, time: .shortened))"
        case .week, .month:
            return bucket.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
        case .year:
            return bucket.formatted(.dateTime.month(.wide).year())
        }
    }

    /// Places the tooltip beside the cursor, flipping sides near the edges.
    private func tooltipPosition(_ p: CGPoint, in size: CGSize) -> CGPoint {
        let halfWidth: CGFloat = 110, offset: CGFloat = 16
        let x = p.x + offset + 2 * halfWidth > size.width ? p.x - offset - halfWidth : p.x + offset + halfWidth
        let y = min(max(p.y - 30, 30), size.height - 30)
        return CGPoint(x: x, y: y)
    }
}

// MARK: - Building blocks

struct BarHover {
    let segment: BucketUsage
    let bucketTotal: TimeInterval
    let location: CGPoint
}

struct BarTooltip: View {
    let hover: BarHover
    let color: Color
    let label: String

    private var percent: Int {
        hover.bucketTotal > 0 ? Int((hover.segment.duration / hover.bucketTotal * 100).rounded()) : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(hover.segment.group).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength: 8)
                Text("\(percent)%").fontWeight(.semibold).monospacedDigit()
            }
            Text("\(formatDuration(hover.segment.duration)) of \(formatDuration(hover.bucketTotal)) · \(label)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(minWidth: 160, maxWidth: 220, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }
}

/// GitHub-style grid: one column per week, one cell per day, darker = more active time.
struct YearHeatmap: View {
    let interval: DateInterval
    let totals: [Date: TimeInterval]
    @Binding var hovered: Date?
    let onSelect: (Date) -> Void
    @ViewState private var width: CGFloat = 800

    private let calendar = Calendar.current
    private let spacing: CGFloat = 3
    private let labelWidth: CGFloat = 32
    private let headerHeight: CGFloat = 16

    /// Each column holds the 7 day starts of one week.
    private var weeks: [[Date]] {
        var result: [[Date]] = []
        guard var weekStart = calendar.dateInterval(of: .weekOfYear, for: interval.start)?.start else { return [] }
        while weekStart < interval.end {
            result.append((0..<7).map { calendar.date(byAdding: .day, value: $0, to: weekStart)! })
            weekStart = calendar.date(byAdding: .weekOfYear, value: 1, to: weekStart)!
        }
        return result
    }

    private func inRange(_ d: Date) -> Bool { d >= interval.start && d < interval.end }

    private func day(at p: CGPoint, in weeks: [[Date]], cell: CGFloat) -> Date? {
        guard p.x >= labelWidth, p.y >= headerHeight else { return nil }
        let dx = p.x - labelWidth, dy = p.y - headerHeight
        let pitch = cell + spacing
        // Ignore the gaps between cells.
        guard dx.truncatingRemainder(dividingBy: pitch) < cell, dy.truncatingRemainder(dividingBy: pitch) < cell else { return nil }
        let col = Int(dx / pitch), row = Int(dy / pitch)
        guard weeks.indices.contains(col), (0..<7).contains(row), inRange(weeks[col][row]) else { return nil }
        return weeks[col][row]
    }

    private func color(_ t: TimeInterval, max: TimeInterval) -> Color {
        t <= 0 ? Color.primary.opacity(0.07) : Color.accentColor.opacity(0.2 + 0.8 * min(1, t / max))
    }

    var body: some View {
        let weeks = self.weeks
        let maxTotal = max(totals.values.max() ?? 0, 1)
        // Square cells sized so the columns fill the width; the height follows.
        let cellW = max(4, (width - labelWidth - spacing * CGFloat(weeks.count - 1)) / CGFloat(max(weeks.count, 1)))
        let cellH = cellW
        let height = headerHeight + 7 * cellH + 6 * spacing
        Canvas { ctx, _ in
                let symbols = calendar.shortWeekdaySymbols
                for row in [1, 3, 5] {
                    let name = symbols[(calendar.firstWeekday - 1 + row) % 7]
                    let y = headerHeight + CGFloat(row) * (cellH + spacing) + cellH / 2
                    ctx.draw(Text(name).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: 0, y: y), anchor: .leading)
                }
                for (col, week) in weeks.enumerated() {
                    let x = labelWidth + CGFloat(col) * (cellW + spacing)
                    if let first = week.first(where: { inRange($0) && calendar.component(.day, from: $0) == 1 }) {
                        ctx.draw(Text(first.formatted(.dateTime.month(.abbreviated))).font(.caption2).foregroundStyle(.secondary),
                                 at: CGPoint(x: x, y: 0), anchor: .topLeading)
                    }
                    for (row, day) in week.enumerated() where inRange(day) {
                        // Snap edges to whole points so cells and gaps stay crisp.
                        let y = headerHeight + CGFloat(row) * (cellH + spacing)
                        let rect = CGRect(x: x.rounded(), y: y.rounded(),
                                          width: (x + cellW).rounded() - x.rounded(),
                                          height: (y + cellH).rounded() - y.rounded())
                        let path = Path(roundedRect: rect, cornerRadius: min(3, cellH / 4))
                        ctx.fill(path, with: .color(color(totals[day] ?? 0, max: maxTotal)))
                        if day == hovered { ctx.stroke(path, with: .color(.primary), lineWidth: 1.5) }
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase { hovered = day(at: p, in: weeks, cell: cellW) } else { hovered = nil }
            }
            .onTapGesture(coordinateSpace: .local) { p in
                if let day = day(at: p, in: weeks, cell: cellW) { onSelect(day) }
            }
            .pointerStyle(hovered.map { $0 <= Date() } == true ? .link : nil)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}

struct StatCard: View {
    let title: String
    let value: String
    var change: String?
    var help = ""

    var body: some View {
        Card {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            // Blank rather than absent, so all cards stay the same height.
            Text(change ?? " ").font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }
        .help(help)
    }
}
