import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// What was in front, regardless of when.
struct RecordedWindow {
    let app: String
    let bundleID: String
    let title: String
    /// Website shown, e.g. "example.com". Empty for anything but a browser.
    let site: String
}

/// SQLite store. Most time is spent in windows seen before, so each distinct app, title and
/// website is stored once, in `windows`, and `log` holds who was in front when. The `events`
/// view puts them back together for anyone querying the file by hand.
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
            // In KB. Reading a year goes through more than the standard 2 MB.
            exec("PRAGMA cache_size=-16000")
            return
        }
        exec("PRAGMA journal_mode=WAL")
        migrate()
        exec(Self.schema)
    }

    /// Window ids are never reused, so that they can be cached.
    private static let schema = """
        CREATE TABLE IF NOT EXISTS windows (
            id        INTEGER PRIMARY KEY AUTOINCREMENT,
            app       TEXT NOT NULL,
            bundle_id TEXT NOT NULL,
            title     TEXT NOT NULL,
            site      TEXT NOT NULL,
            UNIQUE (title, app, site, bundle_id)
        );
        CREATE TABLE IF NOT EXISTS log (
            id        INTEGER PRIMARY KEY AUTOINCREMENT,
            start     REAL NOT NULL,
            end       REAL NOT NULL,
            window_id INTEGER NOT NULL REFERENCES windows(id)
        );
        CREATE INDEX IF NOT EXISTS log_start ON log(start);
        CREATE VIEW IF NOT EXISTS events AS
            SELECT log.id AS id, start, end, app, bundle_id, title, site FROM log JOIN windows ON windows.id = window_id;
        """

    /// Older databases have an `events` table that repeats the app and title in every row.
    private func migrate() {
        let hasTable = "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'events'"
        guard integer(hasTable) == 1 else { return }
        // From before websites were tracked. Fails harmlessly if the column is there.
        exec("ALTER TABLE events ADD COLUMN site TEXT NOT NULL DEFAULT ''")
        let done = exec("BEGIN IMMEDIATE")
            && exec("ALTER TABLE events RENAME TO old_events")
            && exec(Self.schema)
            && exec("""
                INSERT INTO windows (app, bundle_id, title, site)
                    SELECT app, bundle_id, title, site FROM old_events GROUP BY title, app, site, bundle_id ORDER BY MIN(id);
                INSERT INTO log (id, start, end, window_id)
                    SELECT e.id, e.start, e.end, w.id FROM old_events e
                    JOIN windows w ON w.title = e.title AND w.app = e.app AND w.site = e.site AND w.bundle_id = e.bundle_id
                    ORDER BY e.id;
                """)
            && integer("SELECT (SELECT COUNT(*) FROM log) = (SELECT COUNT(*) FROM old_events)") == 1
            && exec("DROP TABLE old_events")
            && exec("COMMIT")
        guard done else {
            let message = String(cString: sqlite3_errmsg(db))
            exec("ROLLBACK")
            // Nothing was changed. Carrying on would silently record nothing.
            fatalError("MacActivity: could not convert the database: \(message)")
        }
        exec("VACUUM")
    }

    deinit {
        for s in statements.values { sqlite3_finalize(s) }
        sqlite3_close(db)
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func integer(_ sql: String) -> Int64? {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(s) }
        return sqlite3_step(s) == SQLITE_ROW ? sqlite3_column_int64(s, 0) : nil
    }

    private var statements: [String: OpaquePointer] = [:]

    /// Statements are kept for reuse, so callers must reset them when done.
    private func prepare(_ sql: String) -> OpaquePointer? {
        if let s = statements[sql] { return s }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        statements[sql] = stmt
        return stmt
    }

    @discardableResult
    func insert(start: Date, end: Date, app: String, bundleID: String, title: String, site: String) -> Int64? {
        let window = RecordedWindow(app: app, bundleID: bundleID, title: title, site: site)
        guard let windowID = id(of: window) ?? add(window),
              let s = prepare("INSERT INTO log (start, end, window_id) VALUES (?, ?, ?)") else { return nil }
        defer { sqlite3_reset(s) }
        sqlite3_bind_double(s, 1, start.timeIntervalSince1970)
        sqlite3_bind_double(s, 2, end.timeIntervalSince1970)
        sqlite3_bind_int64(s, 3, windowID)
        guard sqlite3_step(s) == SQLITE_DONE else { return nil }
        return sqlite3_last_insert_rowid(db)
    }

    private func id(of window: RecordedWindow) -> Int64? {
        guard let s = prepare("SELECT id FROM windows WHERE app = ? AND bundle_id = ? AND title = ? AND site = ?") else { return nil }
        defer { sqlite3_reset(s) }
        Self.bind(window, to: s)
        return sqlite3_step(s) == SQLITE_ROW ? sqlite3_column_int64(s, 0) : nil
    }

    private func add(_ window: RecordedWindow) -> Int64? {
        guard let s = prepare("INSERT INTO windows (app, bundle_id, title, site) VALUES (?, ?, ?, ?)") else { return nil }
        defer { sqlite3_reset(s) }
        Self.bind(window, to: s)
        return sqlite3_step(s) == SQLITE_DONE ? sqlite3_last_insert_rowid(db) : nil
    }

    private static func bind(_ window: RecordedWindow, to s: OpaquePointer) {
        for (i, text) in [window.app, window.bundleID, window.title, window.site].enumerated() {
            sqlite3_bind_text(s, Int32(i + 1), text, -1, SQLITE_TRANSIENT)
        }
    }

    func updateEnd(id: Int64, end: Date) {
        guard let s = prepare("UPDATE log SET end = ? WHERE id = ?") else { return }
        defer { sqlite3_reset(s) }
        sqlite3_bind_double(s, 1, end.timeIntervalSince1970)
        sqlite3_bind_int64(s, 2, id)
        sqlite3_step(s)
    }

    func delete(id: Int64) {
        guard let s = prepare("DELETE FROM log WHERE id = ?") else { return }
        defer { sqlite3_reset(s) }
        sqlite3_bind_int64(s, 1, id)
        sqlite3_step(s)
    }

    /// Calls `body` with the start, end (Unix seconds) and window id of everything overlapping
    /// `interval`, clipped to it, ordered by start. Stops early if `body` returns false.
    func forEachEvent(in interval: DateInterval, _ body: (Double, Double, Int64) -> Bool) {
        guard let s = prepare("SELECT start, end, window_id FROM log WHERE start >= ? AND start < ? AND end > ? ORDER BY start") else { return }
        defer { sqlite3_reset(s) }
        let lo = interval.start.timeIntervalSince1970
        let hi = interval.end.timeIntervalSince1970
        sqlite3_bind_double(s, 1, lo - Self.maxEventLength)
        sqlite3_bind_double(s, 2, hi)
        sqlite3_bind_double(s, 3, lo)
        while sqlite3_step(s) == SQLITE_ROW {
            let start = max(sqlite3_column_double(s, 0), lo)
            let end = min(sqlite3_column_double(s, 1), hi)
            guard end > start else { continue }
            guard body(start, end, sqlite3_column_int64(s, 2)) else { return }
        }
    }

    func window(_ id: Int64) -> RecordedWindow? {
        guard let s = prepare("SELECT app, bundle_id, title, site FROM windows WHERE id = ?") else { return nil }
        defer { sqlite3_reset(s) }
        sqlite3_bind_int64(s, 1, id)
        guard sqlite3_step(s) == SQLITE_ROW else { return nil }
        return RecordedWindow(app: Self.text(s, 0), bundleID: Self.text(s, 1), title: Self.text(s, 2), site: Self.text(s, 3))
    }

    /// Total active seconds inside `interval`.
    func totalDuration(in interval: DateInterval) -> TimeInterval {
        let sql = "SELECT SUM(MIN(end, ?2) - MAX(start, ?1)) FROM log WHERE start >= ?3 AND start < ?2 AND end > ?1"
        guard let s = prepare(sql) else { return 0 }
        defer { sqlite3_reset(s) }
        let lo = interval.start.timeIntervalSince1970
        sqlite3_bind_double(s, 1, lo)
        sqlite3_bind_double(s, 2, interval.end.timeIntervalSince1970)
        sqlite3_bind_double(s, 3, lo - Self.maxEventLength)
        guard sqlite3_step(s) == SQLITE_ROW else { return 0 }
        return sqlite3_column_double(s, 0)
    }

    func firstEventStart() -> Date? {
        guard let s = prepare("SELECT MIN(start) FROM log") else { return nil }
        defer { sqlite3_reset(s) }
        guard sqlite3_step(s) == SQLITE_ROW, sqlite3_column_type(s, 0) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(s, 0))
    }

    /// Every app ever recorded, most used first.
    func allApps() -> [AppUsage] {
        // With MAX, SQLite takes the bare `app` column from the row holding the maximum.
        let sql = """
            SELECT app, bundle_id, SUM(total), MAX(total) FROM
                (SELECT app, bundle_id, SUM(t) AS total
                 FROM (SELECT window_id, SUM(end - start) AS t FROM log GROUP BY window_id) JOIN windows ON windows.id = window_id
                 GROUP BY bundle_id, app)
            GROUP BY CASE bundle_id WHEN '' THEN app ELSE bundle_id END ORDER BY 3 DESC
            """
        guard let s = prepare(sql) else { return [] }
        defer { sqlite3_reset(s) }
        var result: [AppUsage] = []
        while sqlite3_step(s) == SQLITE_ROW {
            result.append(AppUsage(app: Self.text(s, 0), bundleID: Self.text(s, 1), duration: sqlite3_column_double(s, 2)))
        }
        return result
    }

    func deleteAll() {
        exec("DELETE FROM log")
        exec("DELETE FROM windows")
        exec("VACUUM")
    }

    private static func text(_ s: OpaquePointer, _ col: Int32) -> String {
        guard let c = sqlite3_column_text(s, col) else { return "" }
        return String(cString: c)
    }
}
