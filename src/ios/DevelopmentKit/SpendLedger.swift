// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import SQLite3

// All statements are short-lived and synchronous inside SpendLedger's actor.
// This never uses ChatStore.db or opens minis.db for writing.
private final class SpendDB {
    private var handle: OpaquePointer?
    enum Failure: Error { case sqlite, invalidRow }
    init(_ url: URL, readOnly: Bool = false) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else { throw Failure.sqlite }
        sqlite3_busy_timeout(handle, 250)
    }
    deinit { sqlite3_close(handle) }
    func exec(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.sqlite }
    }
    func transaction(_ block: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do { try block(); try exec("COMMIT") }
        catch { try? exec("ROLLBACK"); throw error }
    }
    func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw Failure.sqlite }
        return stmt
    }
    func query(_ sql: String, row: (OpaquePointer) throws -> Void) throws {
        let s = try prepare(sql); defer { sqlite3_finalize(s) }
        while true {
            switch sqlite3_step(s) {
            case SQLITE_ROW: try row(s)
            case SQLITE_DONE: return
            default: throw Failure.sqlite
            }
        }
    }
    func int(_ sql: String) throws -> Int64 {
        var value: Int64 = 0
        try query(sql) { value = sqlite3_column_int64($0, 0) }; return value
    }
    static func text(_ s: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(s, i).map { String(cString: $0) } ?? ""
    }
    func bind(_ s: OpaquePointer, _ i: Int32, _ text: String) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(s, i, text, -1, transient) == SQLITE_OK else { throw Failure.sqlite }
    }
    func insert(_ s: OpaquePointer) throws -> Bool {
        guard sqlite3_step(s) == SQLITE_DONE else { throw Failure.sqlite }
        sqlite3_reset(s); return sqlite3_changes(handle) > 0
    }
}

actor SpendLedger {
    static let shared = SpendLedger()
    private var database: SpendDB?
    private var calendar = Calendar.current
    private var cache: [Date: SpendDay] = [:]
    private var dirty = Set<Date>()
    private var initialized = false
    private var currentCatalog = SpendPricing.Catalog()
    private var catalogDate: Date?
    private var writeFailed = false
    private var source: URL { ChatStore.shared.dbURL }
    private func db() throws -> SpendDB {
        if let database { return database }
        let path = source.deletingLastPathComponent().appendingPathComponent("local-usage-v1.sqlite")
        let d = try SpendDB(path)
        try d.exec("""
            PRAGMA journal_mode=WAL;
            PRAGMA synchronous=NORMAL;
            CREATE TABLE IF NOT EXISTS usage(id TEXT PRIMARY KEY,t REAL,p TEXT,m TEXT,n TEXT,i INTEGER,o INTEGER,r INTEGER,w INTEGER);
            CREATE INDEX IF NOT EXISTS usage_by_time ON usage(t);
            CREATE TABLE IF NOT EXISTS balances(pool TEXT,t REAL,data TEXT,PRIMARY KEY(pool,t));
            CREATE INDEX IF NOT EXISTS balances_by_time ON balances(t);
            CREATE TABLE IF NOT EXISTS meta(id INTEGER PRIMARY KEY,cursor INTEGER,anchor TEXT,bad INTEGER,start REAL,previous REAL,undo INTEGER);
            INSERT OR IGNORE INTO meta VALUES(1,0,'',0,NULL,NULL,0);
            """)
        database = d; return d
    }
    private func mark(_ t: Date) { dirty.insert(calendar.startOfDay(for: t)) }
    private func insert(_ rows: [SpendEvent], into d: SpendDB) throws {
        guard !rows.isEmpty else { return }
        let stmt = try d.prepare("INSERT OR IGNORE INTO usage VALUES(?,?,?,?,?,?,?,?,?)")
        defer { sqlite3_finalize(stmt) }
        for e in rows {
            try d.bind(stmt, 1, e.id); sqlite3_bind_double(stmt, 2, e.at.timeIntervalSince1970)
            try d.bind(stmt, 3, e.key.provider); try d.bind(stmt, 4, e.key.model); try d.bind(stmt, 5, e.name)
            sqlite3_bind_int64(stmt, 6, Int64(e.usage.input)); sqlite3_bind_int64(stmt, 7, Int64(e.usage.output))
            sqlite3_bind_int64(stmt, 8, Int64(e.usage.read)); sqlite3_bind_int64(stmt, 9, Int64(e.usage.write))
            if try d.insert(stmt) { mark(e.at) }
        }
    }
    func append(_ rows: [SpendEvent]) {
        do {
            let d = try db(); try d.transaction { try insert(rows, into: d) }
            NotificationCenter.default.post(name: .spendDidChange, object: nil)
        } catch { writeFailed = true }
    }
    func save(_ samples: [SpendPoint]) throws {
        guard !samples.isEmpty else { return }
        let d = try db(), enc = JSONEncoder()
        let s = try d.prepare("INSERT OR IGNORE INTO balances VALUES(?,?,?)"); defer { sqlite3_finalize(s) }
        try d.transaction {
            for sample in samples {
                try d.bind(s, 1, sample.pool); sqlite3_bind_double(s, 2, sample.at.timeIntervalSince1970)
                try d.bind(s, 3, String(decoding: try enc.encode(sample), as: UTF8.self))
                if try d.insert(s) { mark(sample.at) }
            }
        }
    }
    func observe(_ samples: [SpendPoint]) {
        do { try save(samples); NotificationCenter.default.post(name: .spendDidChange, object: nil) } catch { writeFailed = true }
    }
    // Page by SQLite rowid, not created_at: imports may be backdated. Validate the
    // anchor after deletes/repacking. Replays are idempotent by message UUID.
    private func catchUp(_ d: SpendDB) throws {
        let src = try SpendDB(source, readOnly: true)
        let upper = try src.int("SELECT IFNULL(MAX(rowid),0) FROM messages")
        var cursor: Int64 = 0, anchor = ""
        try d.query("SELECT cursor,anchor FROM meta") {
            cursor = sqlite3_column_int64($0, 0); anchor = SpendDB.text($0, 1)
        }
        if cursor > 0 {
            var match = false
            try src.query("SELECT id FROM messages WHERE rowid=\(cursor)") { match = SpendDB.text($0, 0) == anchor }
            if !match { cursor = 0; try d.exec("UPDATE meta SET cursor=0,anchor='',bad=0") }
        }
        let decoder = JSONDecoder()
        while cursor < upper {
            try Task.checkCancellation()
            var batch: [SpendEvent] = [], invalid = 0
            let old = cursor
            try src.query("""
                SELECT m.rowid,m.id,m.created_at,m.provider_instance_id,COALESCE(m.model_id,s.model_id),
                       m.model_display_name,m.provider_type,m.token_usage,m.model_id
                FROM messages m LEFT JOIN sessions s ON m.session_id=s.id
                WHERE m.rowid>\(cursor) AND m.rowid<=\(upper) ORDER BY m.rowid LIMIT 192
                """) { s in
                cursor = sqlite3_column_int64(s, 0); anchor = SpendDB.text(s, 1)
                guard sqlite3_column_type(s, 7) != SQLITE_NULL else { return }
                guard sqlite3_column_bytes(s, 7) <= 65536,
                      let usage = try? decoder.decode(StoredTokenUsage.self, from: Data(SpendDB.text(s, 7).utf8))
                else { invalid += 1; return }
                let exact = !SpendDB.text(s, 8).isEmpty
                if let event = SpendEvent(id: anchor, at: Date(timeIntervalSince1970: sqlite3_column_double(s, 2)),
                    provider: exact ? SpendDB.text(s, 3) : nil, model: SpendDB.text(s, 4),
                    label: SpendDB.text(s, 5), kind: SpendDB.text(s, 6), usage: usage) { batch.append(event) }
            }
            guard cursor > old else { break }
            try d.transaction {
                try insert(batch, into: d)
                let stmt = try d.prepare("UPDATE meta SET cursor=?,anchor=?,bad=bad+?")
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, cursor); try d.bind(stmt, 2, anchor)
                sqlite3_bind_int64(stmt, 3, Int64(invalid)); _ = try d.insert(stmt)
            }
        }
    }

    private func loadDay(_ date: Date, _ d: SpendDB, reset: Date?, catalog: SpendPricing.Catalog) throws -> SpendDay {
        guard let end = calendar.date(byAdding: .day, value: 1, to: date) else { throw SpendDB.Failure.invalidRow }
        let clause = "WHERE t>=\(date.timeIntervalSince1970) AND t<\(end.timeIntervalSince1970) ORDER BY t"
        let dec = JSONDecoder()
        var points: [SpendPoint] = []
        try d.query("SELECT data FROM balances " + clause) {
            points.append(try dec.decode(SpendPoint.self, from: Data(SpendDB.text($0, 0).utf8)))
        }
        // Collapse adjacent requests per model within a sample window. Never
        // collapse across a balance observation or the user's reset instant.
        var rows: [SpendPricing.Record] = []
        var window: [SpendKey: Int] = [:], offset = 0, crossed = false
        try d.query("SELECT t,p,m,n,i,o,r,w FROM usage " + clause) { s in
            try Task.checkCancellation()
            let at = Date(timeIntervalSince1970: sqlite3_column_double(s, 0))
            while offset < points.count, at > points[offset].at { window.removeAll(keepingCapacity: true); offset += 1 }
            if !crossed, let reset, at >= reset { window.removeAll(keepingCapacity: true); crossed = true }
            let k = SpendKey(provider: SpendDB.text(s, 1), model: SpendDB.text(s, 2))
            func n(_ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
            let tokens = SpendTokens(input: n(4), output: n(5), read: n(6), write: n(7), count: 1)
            if let i = window[k] { rows[i].tokens.add(tokens) }
            else {
                window[k] = rows.count
                rows.append(.init(at: at, key: k, name: SpendDB.text(s, 3), tokens: tokens))
            }
        }
        return SpendPricing.price(date, rows, points, reset: reset, catalog: catalog)
    }

    func setCounter(since start: Date?) throws {
        let d = try db()
        if let start {
            try d.exec("UPDATE meta SET previous=start,start=\(start.timeIntervalSince1970),undo=1")
        } else {
            try d.exec("UPDATE meta SET start=previous,previous=NULL,undo=0 WHERE undo=1")
        }
        cache.removeAll(); initialized = false
    }

    func report(samples: [SpendPoint], catalog: SpendPricing.Catalog) throws -> SpendReport {
        try Task.checkCancellation()
        let d = try db()
        if calendar != Calendar.current {
            calendar = .current; initialized = false; cache.removeAll(); dirty.removeAll()
        }
        try save(samples)
        try catchUp(d)
        let now = Date(), today = calendar.startOfDay(for: now)
        var reset: Date?, bad = 0, undo = false
        try d.query("SELECT start,bad,undo FROM meta") { s in
            if sqlite3_column_type(s, 0) != SQLITE_NULL { reset = Date(timeIntervalSince1970: sqlite3_column_double(s, 0)) }
            bad = Int(sqlite3_column_int64(s, 1)); undo = sqlite3_column_int(s, 2) == 1
        }
        if !initialized {
            // Jump between occupied days with indexed seeks; don't step through
            // every token event on warm reloads, or through years of empty days.
            var bound = 0.0
            while true {
                try Task.checkCancellation()
                var next: Double?
                try d.query("SELECT min(t) FROM (SELECT min(t) AS t FROM usage WHERE t>=\(bound) UNION ALL SELECT min(t) FROM balances WHERE t>=\(bound))") {
                    if sqlite3_column_type($0, 0) != SQLITE_NULL { next = sqlite3_column_double($0, 0) }
                }
                guard let next, next.isFinite else { break }
                let date = calendar.startOfDay(for: Date(timeIntervalSince1970: next))
                guard let end = calendar.date(byAdding: .day, value: 1, to: date), end.timeIntervalSince1970 > bound else { break }
                dirty.insert(date); bound = end.timeIntervalSince1970
            }
            initialized = true
        }
        // Changing catalog membership alone can turn an estimate back into a
        // pending same-model row. Rebuild instead of adding a correction.
        if currentCatalog != catalog || catalogDate != today {
            if let previous = catalogDate { dirty.insert(previous) }
            currentCatalog = catalog
            catalogDate = today
            dirty.insert(today)
        }
        for date in dirty.sorted(by: >) {
            try Task.checkCancellation()
            cache[date] = try loadDay(date, d, reset: reset, catalog: date == today ? catalog : .init()); dirty.remove(date)
        }
        let days = (0..<30).compactMap { n -> SpendDay? in
            guard let date = calendar.date(byAdding: .day, value: -n, to: today) else { return nil }
            return cache[date] ?? SpendDay(id: date)
        }
        guard days.count == 30 else { throw SpendDB.Failure.invalidRow }
        var history: [SpendKey: SpendLine] = [:], overall = SpendValue()
        for date in cache.keys.sorted() where date <= today {
            guard let day = cache[date] else { continue }
            for (key, row) in day.lines {
                var item = history[key] ?? SpendLine(id: key, name: row.name)
                item.name = row.name; item.value.add(row.value); item.since.add(row.since)
                history[key] = item; overall.add(row.since)
            }
        }
        let order = history.keys.sorted { a, b in
            let lhs = days[0].lines[a]?.value.tokens.total ?? 0, rhs = days[0].lines[b]?.value.tokens.total ?? 0
            return lhs == rhs ? a.model < b.model : lhs > rhs
        }
        return SpendReport(days: days, history: history, reset: reset, all: overall,
                           recent: .sum(days.map(\.value)), skipped: bad, updated: now, canUndo: undo,
                           orderedModels: Dictionary(grouping: order, by: \.provider), writeWarning: writeFailed)
    }
}

extension Notification.Name {
    static let spendDidChange = Notification.Name("minis.localSpend.changed")
}
