import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// One continuous stretch of time spent in a single app + window title.
struct ActivityEvent: Identifiable, Hashable {
    let id: Int64
    var start: Date
    var end: Date
    let app: String
    let bundleID: String
    let title: String
    /// Website shown, e.g. "example.com". Empty for anything but a browser.
    let site: String

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    /// What was in front, regardless of when.
    struct Window: Hashable {
        let app: String
        let bundleID: String
        let title: String
        let site: String
    }
    var window: Window { Window(app: app, bundleID: bundleID, title: title, site: site) }
}

/// Minimal SQLite store: a single `events` table.
final class Database {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("MacActivity", isDirectory: true)
    }()
    static var fileURL: URL { directory.appendingPathComponent("activity.sqlite") }

    /// No event is ever longer than this, so range queries can use the `start` index.
    private static let maxEventLength: TimeInterval = 86_400

    private var db: OpaquePointer?

    /// A read-only connection expects the database to exist already.
    init(fileURL: URL = Database.fileURL, readOnly: Bool = false) {
        let path = fileURL.path
        if !readOnly {
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let access = readOnly ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(path, &db, access | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            fatalError("MacActivity: could not open database at \(path)")
        }
        sqlite3_busy_timeout(db, 1000)
        if readOnly {
            // SQLITE_OPEN_READONLY can't open a WAL database unless another connection has it open.
            exec("PRAGMA query_only=ON")
            return
        }
        exec("PRAGMA journal_mode=WAL")
        exec("""
            CREATE TABLE IF NOT EXISTS events (
                id        INTEGER PRIMARY KEY AUTOINCREMENT,
                start     REAL NOT NULL,
                end       REAL NOT NULL,
                app       TEXT NOT NULL,
                bundle_id TEXT NOT NULL DEFAULT '',
                title     TEXT NOT NULL DEFAULT '',
                site      TEXT NOT NULL DEFAULT ''
            )
            """)
        // Databases from before websites were tracked. Fails harmlessly if the column is there.
        exec("ALTER TABLE events ADD COLUMN site TEXT NOT NULL DEFAULT ''")
        exec("CREATE INDEX IF NOT EXISTS events_start ON events(start)")
    }

    deinit { sqlite3_close(db) }

    private func exec(_ sql: String) {
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        return stmt
    }

    @discardableResult
    func insert(start: Date, end: Date, app: String, bundleID: String, title: String, site: String) -> Int64? {
        guard let s = prepare("INSERT INTO events (start, end, app, bundle_id, title, site) VALUES (?, ?, ?, ?, ?, ?)") else { return nil }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_double(s, 1, start.timeIntervalSince1970)
        sqlite3_bind_double(s, 2, end.timeIntervalSince1970)
        sqlite3_bind_text(s, 3, app, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(s, 4, bundleID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(s, 5, title, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(s, 6, site, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(s) == SQLITE_DONE else { return nil }
        return sqlite3_last_insert_rowid(db)
    }

    func updateEnd(id: Int64, end: Date) {
        guard let s = prepare("UPDATE events SET end = ? WHERE id = ?") else { return }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_double(s, 1, end.timeIntervalSince1970)
        sqlite3_bind_int64(s, 2, id)
        sqlite3_step(s)
    }

    func delete(id: Int64) {
        guard let s = prepare("DELETE FROM events WHERE id = ?") else { return }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_int64(s, 1, id)
        sqlite3_step(s)
    }

    /// Events overlapping `interval`, clipped to it, ordered by start.
    func events(in interval: DateInterval) -> [ActivityEvent] {
        let sql = "SELECT id, start, end, app, bundle_id, title, site FROM events WHERE start >= ? AND start < ? AND end > ? ORDER BY start"
        guard let s = prepare(sql) else { return [] }
        defer { sqlite3_finalize(s) }
        let lo = interval.start.timeIntervalSince1970
        let hi = interval.end.timeIntervalSince1970
        sqlite3_bind_double(s, 1, lo - Self.maxEventLength)
        sqlite3_bind_double(s, 2, hi)
        sqlite3_bind_double(s, 3, lo)

        var result: [ActivityEvent] = []
        while sqlite3_step(s) == SQLITE_ROW {
            let start = max(sqlite3_column_double(s, 1), lo)
            let end = min(sqlite3_column_double(s, 2), hi)
            guard end > start else { continue }
            result.append(ActivityEvent(
                id: sqlite3_column_int64(s, 0),
                start: Date(timeIntervalSince1970: start),
                end: Date(timeIntervalSince1970: end),
                app: Self.text(s, 3),
                bundleID: Self.text(s, 4),
                title: Self.text(s, 5),
                site: Self.text(s, 6)
            ))
        }
        return result
    }

    /// Total active seconds inside `interval`.
    func totalDuration(in interval: DateInterval) -> TimeInterval {
        let sql = "SELECT SUM(MIN(end, ?2) - MAX(start, ?1)) FROM events WHERE start >= ?3 AND start < ?2 AND end > ?1"
        guard let s = prepare(sql) else { return 0 }
        defer { sqlite3_finalize(s) }
        let lo = interval.start.timeIntervalSince1970
        sqlite3_bind_double(s, 1, lo)
        sqlite3_bind_double(s, 2, interval.end.timeIntervalSince1970)
        sqlite3_bind_double(s, 3, lo - Self.maxEventLength)
        guard sqlite3_step(s) == SQLITE_ROW else { return 0 }
        return sqlite3_column_double(s, 0)
    }

    func firstEventStart() -> Date? {
        guard let s = prepare("SELECT MIN(start) FROM events") else { return nil }
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW, sqlite3_column_type(s, 0) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(s, 0))
    }

    /// Every app ever recorded, most used first.
    func allApps() -> [AppUsage] {
        // With MAX, SQLite takes the bare `app` column from the row holding the maximum.
        let sql = """
            SELECT app, bundle_id, SUM(total), MAX(total) FROM
                (SELECT app, bundle_id, SUM(end - start) AS total FROM events GROUP BY bundle_id, app)
            GROUP BY CASE bundle_id WHEN '' THEN app ELSE bundle_id END ORDER BY 3 DESC
            """
        guard let s = prepare(sql) else { return [] }
        defer { sqlite3_finalize(s) }
        var result: [AppUsage] = []
        while sqlite3_step(s) == SQLITE_ROW {
            result.append(AppUsage(app: Self.text(s, 0), bundleID: Self.text(s, 1), duration: sqlite3_column_double(s, 2)))
        }
        return result
    }

    func deleteAll() {
        exec("DELETE FROM events")
        exec("VACUUM")
    }

    private static func text(_ s: OpaquePointer, _ col: Int32) -> String {
        guard let c = sqlite3_column_text(s, col) else { return "" }
        return String(cString: c)
    }
}
