import Foundation

/// Turns samples of the current app and window into events: consecutive identical samples
/// extend one event. Time comes in as arguments, so this doesn't depend on the system clock.
final class EventRecorder {
    private struct Entry {
        let id: Int64
        let start: Date
        var end: Date
    }

    private let db: Database
    /// If two samples are further apart than this (e.g. the Mac slept), don't bridge them.
    private let maxGap: TimeInterval
    /// Events reaching past the last sign of the user, oldest first. All of them have to be
    /// trimmed if the user turns out to be away: a window title can change with nobody there.
    private var recent: [Entry] = []
    /// What the last entry in `recent` records, or nil if no event is open.
    private var openKey: [String]?

    init(db: Database, maxGap: TimeInterval) {
        self.db = db
        self.maxGap = maxGap
    }

    /// Records a sample. Returns true if it started a new event.
    func record(app: String, bundleID: String, title: String, site: String, at now: Date, lastPresence: Date) -> Bool {
        let key = [bundleID, app, title, site]
        if openKey != nil, let open = recent.last, now.timeIntervalSince(open.end) <= maxGap {
            db.updateEnd(id: open.id, end: now)
            recent[recent.count - 1].end = now
            if key == openKey {
                forgetEvents(before: lastPresence)
                return false
            }
        }
        // Something changed (or there's no open event): start a new one.
        openKey = nil
        forgetEvents(before: lastPresence)
        if let id = db.insert(start: now, end: now, app: app, bundleID: bundleID, title: title, site: site) {
            recent.append(Entry(id: id, start: now, end: now))
            openKey = key
        }
        return true
    }

    /// Closes the open event because something that isn't recorded took over. Unlike after
    /// `finish`, its time can still be trimmed if the user turns out to have been away.
    func close(at date: Date) {
        guard openKey != nil, let open = recent.last else { return }
        // Time since the last sample counts too, unless there was a gap.
        let end = max(open.end, min(date, open.end.addingTimeInterval(maxGap)))
        recent[recent.count - 1].end = end
        db.updateEnd(id: open.id, end: end)
        openKey = nil
    }

    /// Closes the open event and removes any time recorded after `date`.
    func finish(at date: Date) {
        close(at: date)
        for e in recent {
            if e.start >= date {
                db.delete(id: e.id)
            } else {
                db.updateEnd(id: e.id, end: min(e.end, date))
            }
        }
        recent.removeAll()
    }

    /// Closed events that ended before the last sign of the user are settled. The open one is always kept.
    private func forgetEvents(before lastPresence: Date) {
        let open = openKey == nil ? nil : recent.last
        recent.removeAll { $0.end <= lastPresence && $0.id != open?.id }
    }
}
