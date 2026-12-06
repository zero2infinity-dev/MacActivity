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
    @ViewState private var hovered: TimelineBlock?
    @ViewState private var barHover: BarHover?
    @ViewState private var hoveredDay: Date?

    private var calendar: Calendar { .current }

    private var interval: DateInterval {
        calendar.dateInterval(of: kind.period, for: anchor)!
    }

    private var isCurrent: Bool { interval.contains(Date()) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let report {
                    summary(report)
                    if kind == .year { heatmap(report) } else { timeline(report) }
                    distribution(report)
                    if kind != .day { dailyAverages(report) }
                    HStack(alignment: .top, spacing: 18) {
                        appsList(report)
                        titlesList(report)
                    }
                }
            }
            .padding(24)
        }
        .frame(minWidth: 900, minHeight: 640)
        .onAppear(perform: reload)
        .onChange(of: kind) { reload() }
        .onChange(of: anchor) { reload() }
        .onChange(of: tracker.revision) { if isCurrent { reload() } }
    }

    private func reload() {
        let r = Report(events: tracker.db.events(in: interval), interval: interval, kind: kind)
        if let selectedApp, !r.apps.contains(where: { $0.app == selectedApp }) { self.selectedApp = nil }
        report = r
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
            Button { step(1) } label: { Image(systemName: "chevron.right") }
                .disabled(isCurrent)
            Button("Today") { anchor = Date() }
                .disabled(isCurrent)

            Text(rangeTitle)
                .font(.title2.weight(.semibold))
                .padding(.leading, 6)

            Spacer()

            Button { exportCSV() } label: { Label("Export CSV", systemImage: "square.and.arrow.up") }
            Button { openWindow(id: "settings") } label: { Image(systemName: "gearshape") }
                .help("Settings")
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
        anchor = calendar.date(byAdding: kind.period, value: direction, to: anchor) ?? anchor
    }

    // MARK: Summary

    private func summary(_ r: Report) -> some View {
        HStack(spacing: 14) {
            StatCard(title: "Active time", value: formatDuration(r.total))
            if kind == .day {
                StatCard(title: "Active span", value: span(r))
            } else {
                StatCard(title: "Daily average", value: formatDuration(r.activeDays > 0 ? r.total / Double(r.activeDays) : 0))
            }
            StatCard(title: "Top app", value: r.apps.first?.app ?? "—")
            StatCard(title: "Apps used", value: "\(r.apps.count)")
        }
    }

    private func span(_ r: Report) -> String {
        guard let first = r.firstActivity, let last = r.lastActivity else { return "—" }
        return "\(first.formatted(date: .omitted, time: .shortened)) – \(last.formatted(date: .omitted, time: .shortened))"
    }

    // MARK: Timeline

    private func timeline(_ r: Report) -> some View {
        Card {
            HStack {
                Text("Timeline").font(.headline)
                Spacer()
                if let b = hovered {
                    Text("\(b.app)  ·  \(b.start.formatted(date: .omitted, time: .shortened)) – \(b.end.formatted(date: .omitted, time: .shortened))  ·  \(formatDuration(b.end.timeIntervalSince(b.start)))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Chart(r.blocks) { b in
                RectangleMark(
                    xStart: .value("Start", b.startHour),
                    xEnd: .value("End", b.endHour),
                    y: .value("Day", b.row),
                    height: .ratio(0.75)
                )
                .foregroundStyle(by: .value("App", b.group))
                .opacity(hovered == nil || hovered?.id == b.id ? 1 : 0.45)
            }
            .chartForegroundStyleScale(domain: r.groups, range: r.groupColors)
            .chartXScale(domain: 0.0...24.0)
            .chartYScale(domain: r.rows)
            .chartXAxis {
                AxisMarks(values: Array(stride(from: 0.0, through: 24.0, by: 2.0))) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let h = value.as(Double.self) { Text("\(Int(h)):00") }
                    }
                }
            }
            .chartYAxis(kind == .day ? .hidden : .automatic)
            .chartLegend(.hidden)
            .frame(height: timelineHeight(r))
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                guard let frame = proxy.plotFrame else { return }
                                let origin = geo[frame].origin
                                let point = CGPoint(x: location.x - origin.x, y: location.y - origin.y)
                                if let (hour, row) = proxy.value(at: point, as: (Double, String).self) {
                                    hovered = r.blocks.first { $0.row == row && $0.startHour <= hour && hour <= $0.endHour }
                                } else {
                                    hovered = nil
                                }
                            case .ended:
                                hovered = nil
                            }
                        }
                }
            }
        }
    }

    /// One thin strip for a day; a row per day for a week or month.
    private func timelineHeight(_ r: Report) -> CGFloat {
        switch kind {
        case .day: 56
        case .week: 230
        case .month, .year: CGFloat(r.rows.count) * 20 + 30
        }
    }

    // MARK: Year heatmap

    private func heatmap(_ r: Report) -> some View {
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
            YearHeatmap(interval: r.interval, totals: r.dailyTotals, hovered: $hoveredDay)
        }
    }

    // MARK: Hourly / daily distribution

    private func distribution(_ r: Report) -> some View {
        Card {
            Text(kind == .day ? "Activity by hour" : kind == .year ? "Activity by month" : "Activity by day").font(.headline)
            Chart(r.buckets) { b in
                BarMark(
                    x: .value("Time", b.bucket, unit: kind.bucketUnit),
                    y: .value(kind == .day ? "Minutes" : "Hours", kind == .day ? b.duration / 60 : b.duration / 3600)
                )
                .foregroundStyle(by: .value("App", b.group))
                .opacity(barHover == nil || barHover?.segment.id == b.id ? 1 : 0.4)
            }
            .chartForegroundStyleScale(domain: r.groups, range: r.groupColors)
            .chartXScale(domain: r.interval.start...r.interval.end)
            .chartXAxis {
                if kind == .day {
                    AxisMarks(values: .stride(by: .hour, count: 2)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour())
                    }
                } else if kind == .week {
                    AxisMarks(values: .stride(by: .day)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.weekday(.abbreviated).day(), centered: true)
                    }
                } else if kind == .month {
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
                            Text(kind == .day ? "\(Int(v))m" : String(format: "%gh", v))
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
                    if let h = barHover {
                        BarTooltip(hover: h, color: r.color(for: h.segment.group), label: bucketLabel(h.segment.bucket))
                            .fixedSize()
                            .position(tooltipPosition(h.location, in: geo.size))
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: 230)
        }
    }

    /// Finds the stacked bar segment under `location` (overlay coordinates).
    private func barSegment(at location: CGPoint, proxy: ChartProxy, geo: GeometryProxy, report r: Report) -> BarHover? {
        guard let frame = proxy.plotFrame else { return nil }
        let origin = geo[frame].origin
        let point = CGPoint(x: location.x - origin.x, y: location.y - origin.y)
        guard let (date, value) = proxy.value(at: point, as: (Date, Double).self), value >= 0,
              let bucket = calendar.dateInterval(of: kind.bucketUnit, for: date)?.start else { return nil }

        let segments = r.buckets.filter { $0.bucket == bucket }   // already in stacking order
        let total = segments.reduce(0) { $0 + $1.duration }
        let scale: Double = kind == .day ? 60 : 3600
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

    private func bucketLabel(_ bucket: Date) -> String {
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

    // MARK: Daily average per app

    private func dailyAverages(_ r: Report) -> some View {
        let days = Double(max(r.activeDays, 1))
        let shown = Array(r.apps.prefix(16))
        let maxAverage = (shown.first?.duration ?? 1) / days
        return Card {
            HStack(alignment: .firstTextBaseline) {
                Text("Daily average by app").font(.headline)
                Spacer()
                Text("Over \(r.activeDays) active day\(r.activeDays == 1 ? "" : "s")")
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
        }
    }

    // MARK: Lists

    private func appsList(_ r: Report) -> some View {
        Card {
            Text("Applications").font(.headline)
            if r.apps.isEmpty {
                Text("No activity recorded.").foregroundStyle(.secondary)
            }
            let maxDuration = r.apps.first?.duration ?? 1
            ForEach(r.apps.prefix(30)) { app in
                let selected = selectedApp == app.app
                Button {
                    selectedApp = selected ? nil : app.app
                } label: {
                    HStack(spacing: 10) {
                        AppIcon(bundleID: app.bundleID, size: 22)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(app.app).lineLimit(1)
                                Spacer()
                                Text(formatDuration(app.duration))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Text(percent(app.duration, of: r.total))
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 40, alignment: .trailing)
                            }
                            UsageBar(fraction: app.duration / maxDuration, color: r.color(for: app.app))
                        }
                    }
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.15) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func titlesList(_ r: Report) -> some View {
        Card {
            HStack {
                Text("Window titles").font(.headline)
                Spacer()
                if let selectedApp {
                    Button {
                        self.selectedApp = nil
                    } label: {
                        Label(selectedApp, systemImage: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                } else {
                    Text("All apps").foregroundStyle(.secondary)
                }
            }
            let titles = r.titles(for: selectedApp)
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
                        Circle().fill(r.color(for: t.app)).frame(width: 8, height: 8)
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
        guard panel.runModal() == .OK, let url = panel.url else { return }

        func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let iso = ISO8601DateFormatter()
        var csv = "start,end,duration_seconds,app,bundle_id,title\n"
        for e in tracker.db.events(in: interval) {
            csv += [iso.string(from: e.start), iso.string(from: e.end), String(Int(e.duration.rounded())),
                    quote(e.app), quote(e.bundleID), quote(e.title)].joined(separator: ",") + "\n"
        }
        try? csv.write(to: url, atomically: true, encoding: .utf8)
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
                guard case .active(let p) = phase, p.x >= labelWidth, p.y >= headerHeight else { hovered = nil; return }
                let dx = p.x - labelWidth, dy = p.y - headerHeight
                let col = Int(dx / (cellW + spacing))
                let row = Int(dy / (cellH + spacing))
                // Ignore the gaps between cells.
                let inCell = dx.truncatingRemainder(dividingBy: cellW + spacing) < cellW
                    && dy.truncatingRemainder(dividingBy: cellH + spacing) < cellH
                if inCell, weeks.indices.contains(col), (0..<7).contains(row), inRange(weeks[col][row]) {
                    hovered = weeks[col][row]
                } else {
                    hovered = nil
                }
            }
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

    var body: some View {
        Card {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }
}
