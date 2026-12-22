// Live, read-only diagnostics of the studio itself (`studio diag`, owner tool `studio_diagnostics`) and the parts of the debug
// bundle (`studio dump`): guarded read-only SQL, schema, a computed triage that says where to dig, logs, span export (Chrome
// trace for Perfetto, OTLP/JSON for OpenTelemetry and Jaeger) and the environment needed to reproduce a run. Output is redacted.
@_spi(Internal) import SwilChainCore
import Foundation
import SQLite3

public enum Diag {
    static let page = 20

    // MARK: redaction

    /// Key names that hold a secret (JSON keys, key/value rows, environment): DB.secretKey plus HMAC keys, cookies and credentials.
    static let secretName = Rx("(\(secretWords)|(^|[_-])code$)", ci: true)
    /// The same names as they stand in a JSON text: only a text with one of them is parsed to find what to hide.
    static let secretInJSON = Rx("(\(secretWords)|[\"_-]code\")", ci: true)
    private static let secretWords = "token|secret|password|passwd|api[_-]?key|authorization|private[_-]?key|hmac|cookie|credential"
    static let pem = Rx("-----BEGIN [A-Z ]*PRIVATE KEY-----[\\s\\S]*?-----END [A-Z ]*PRIVATE KEY-----")
    static let approvalCode = Rx("(?<=approve )[A-Z0-9]{4}-?[A-Z0-9]{4}\\b")
    static let ansi = Rx("\u{1b}\\[[0-9;?]*[A-Za-z]")

    /// Free text: whole PEM private keys, the token formats DB.redact knows and one-time approval codes.
    public static func scrub(_ s: String) -> String { approvalCode.sub(DB.redact(pem.sub(s, "<redacted>")), "<redacted>") }

    /// JSON: values under secret-named keys, the value of a {key, value} pair whose key names a secret, then `scrub` on all text.
    public static func clean(_ v: JSON, key: String = "") -> JSON {
        switch v {
        case .object(let o):
            let pair = o["key"]?.str.map { secretName.test($0) } ?? false
            return .object(Dictionary(uniqueKeysWithValues: o.map { k, x in (k, pair && k == "value" ? JSON.string("<redacted>") : clean(x, key: k)) }))
        case .array(let a): return .array(a.map { clean($0, key: key) })
        case .string(let s): return .string(!s.isEmpty && !key.isEmpty && secretName.test(key) ? "<redacted>" : scrub(s))
        default: return v
        }
    }

    /// One text cell: JSON that may hold a secret-named key is cleaned structurally, anything else scrubbed as text.
    static func cell(_ s: String) -> String {
        if let f = s.first, f == "{" || f == "[", secretInJSON.test(s), let j = JSON.parse(s) {
            let c = clean(j)
            if c != j { return c.dump() }
        }
        return scrub(s)
    }

    /// One output line: terminal control sequences removed, newlines and tabs escaped, at most `n` characters.
    static func flat(_ s: String, _ n: Int = 400) -> String {
        let t = ansi.sub(s, "").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t")
        return t.count > n ? t.cut(n) + "…(+\(t.count - n))" : t
    }

    // MARK: guarded SQLite connection

    static let pragmas: Set<String> = ["table_info", "table_xinfo", "table_list", "index_list", "index_info", "index_xinfo", "foreign_key_list",
                                       "page_count", "page_size", "freelist_count"]

    /// Authorizer of read-only handles: reads, functions and the pragmas above; no ATTACH (other files), writes or settings.
    /// The `value` column of a `shadowed` key/value table is read only through its redacting temp view (`a4` = that view).
    static func authorize(_ action: Int32, _ arg: UnsafePointer<CChar>?, _ a2: UnsafePointer<CChar>? = nil, _ db: UnsafePointer<CChar>? = nil,
                          _ via: UnsafePointer<CChar>? = nil, shadowed: Set<String> = []) -> Int32 {
        switch action {
        case SQLITE_READ:
            guard let t = arg.map({ String(cString: $0) }), shadowed.contains(t), a2.map({ String(cString: $0) }) == "value",
                  db.map({ String(cString: $0) }) == "main" else { return SQLITE_OK }
            return via.map { String(cString: $0) } == t ? SQLITE_OK : SQLITE_DENY
        case SQLITE_SELECT, SQLITE_FUNCTION, SQLITE_RECURSIVE: return SQLITE_OK
        case SQLITE_PRAGMA: return pragmas.contains(arg.map { String(cString: $0).lowercased() } ?? "") ? SQLITE_OK : SQLITE_DENY
        default: return SQLITE_DENY
        }
    }

    /// A connection of its own: read-only and guarded (authorizer, one statement, row cap, time limit), or read-write for a bundle's copy.
    final class Handle {
        private var h: OpaquePointer?
        let readOnly: Bool, guarded: Bool

        /// `guarded: false` only for the studio's own fixed queries (PRAGMA quick_check runs internal statements the authorizer refuses).
        init(_ path: String, write: Bool = false, guarded: Bool = true) throws {
            readOnly = !write
            self.guarded = !write && guarded
            guard Files.exists(path) else { throw StudioError.value("no database at \(path)") }
            if sqlite3_open_v2(path, &h, write ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY, nil) != SQLITE_OK {
                sqlite3_close(h)
                h = nil
                throw StudioError.runtime("cannot open \(path)")
            }
            sqlite3_busy_timeout(h, 5000)
            if self.guarded {
                try shadowSecrets()
                sqlite3_set_authorizer(h, { ctx, action, a1, a2, a3, a4 in
                    Diag.authorize(action, a1, a2, a3, a4, shadowed: Unmanaged<Handle>.fromOpaque(ctx!).takeUnretainedValue().shadowed)
                }, Unmanaged.passUnretained(self).toOpaque())
            }
        }

        private(set) var shadowed: Set<String> = []

        /// Every table with `key` and `value` columns gets a same-named temp view (temp resolves first) whose `value` is
        /// `<redacted>` where the key names a secret, and redacted inside elsewhere (a sign-in code within the state of remote
        /// access), so no alias, function or join over it can return the secret.
        private func shadowSecrets() throws {
            sqlite3_create_function_v2(h, "studio_secret_key", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { c, _, v in
                let k = sqlite3_value_text(v![0]).map { String(cString: $0) } ?? ""
                sqlite3_result_int(c, Diag.secretName.test(k) ? 1 : 0)
            }, nil, nil, nil)
            sqlite3_create_function_v2(h, "studio_clean", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { c, _, v in
                guard sqlite3_value_type(v![0]) == SQLITE_TEXT, let t = sqlite3_value_text(v![0]) else { return sqlite3_result_value(c, v![0]) }
                sqlite3_result_text(c, Diag.cell(String(cString: t)), -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))    // -1: SQLite copies it
            }, nil, nil, nil)
            for t in try rows("SELECT name FROM main.sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'").rows.map({ $0[0].s }) {
                let q = { (n: String) in "\"" + n.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
                let cols = try rows("PRAGMA main.table_info(\(q(t)))").rows.map { $0[1].s }
                guard cols.contains("key"), cols.contains("value") else { continue }
                let sel = cols.map { $0 == "value" ? "CASE WHEN studio_secret_key(key) THEN '<redacted>' ELSE studio_clean(value) END AS value" : q($0) }
                guard sqlite3_exec(h, "CREATE TEMP VIEW \(q(t)) AS SELECT \(sel.joined(separator: ", ")) FROM main.\(q(t))", nil, nil, nil) == SQLITE_OK else {
                    throw StudioError.runtime("sql: cannot guard \(t): \(String(cString: sqlite3_errmsg(h)))")
                }
                shadowed.insert(t)
            }
        }

        deinit { sqlite3_close(h) }

        static func value(_ st: OpaquePointer?, _ i: Int32) -> JSON {
            switch sqlite3_column_type(st, i) {
            case SQLITE_INTEGER: return .int(Int(sqlite3_column_int64(st, i)))
            case SQLITE_FLOAT: return .double(sqlite3_column_double(st, i))
            case SQLITE_NULL: return .null
            case SQLITE_BLOB: return .string("<blob \(sqlite3_column_bytes(st, i)) bytes>")
            default: return .string(String(cString: sqlite3_column_text(st, i)))
            }
        }

        /// Columns and rows of one statement; stops after `maxRows` rows (more = true) or, read-only, after `timeout` seconds.
        func rows(_ sql: String, _ args: [JSONable?] = [], maxRows: Int = Int.max, timeout: Double = 10) throws -> (cols: [String], rows: [[JSON]], more: Bool) {
            // Unqualified table_info would describe the redacting temp view (no types, no primary key): read the real table.
            let sql = shadowed.isEmpty ? sql : sql.replacingOccurrences(of: #"^(\s*pragma\s+)(table_x?info\b)"#, with: "$1main.$2",
                                                                        options: [.regularExpression, .caseInsensitive])
            var st: OpaquePointer?, rest = ""
            let rc = sql.withCString { c -> Int32 in                    // the tail points into this buffer: read it while it lives
                var tail: UnsafePointer<CChar>?
                let rc = sqlite3_prepare_v2(h, c, -1, &st, &tail)
                if let t = tail { rest = String(cString: t) }
                return rc
            }
            defer { sqlite3_finalize(st) }
            guard rc == SQLITE_OK else { throw StudioError.value("sql: \(String(cString: sqlite3_errmsg(h)))") }
            guard st != nil else { throw StudioError.value("sql: empty statement") }
            if !rest.trimmingCharacters(in: CharacterSet(charactersIn: "; \n\r\t")).isEmpty { throw StudioError.value("sql: one statement at a time") }
            if guarded && sqlite3_stmt_readonly(st) == 0 { throw StudioError.value("sql: read only (SELECT, WITH or a read-only PRAGMA)") }
            DB.bind(st, args)
            let deadline = UnsafeMutablePointer<Double>.allocate(capacity: 1)
            deadline.pointee = now() + timeout
            defer { sqlite3_progress_handler(h, 0, nil, nil); deadline.deallocate() }
            if readOnly { sqlite3_progress_handler(h, 4000, { p in now() > p!.assumingMemoryBound(to: Double.self).pointee ? 1 : 0 }, deadline) }
            let n = sqlite3_column_count(st)
            let cols = (0..<n).map { String(cString: sqlite3_column_name(st, $0)) }
            var out: [[JSON]] = []
            while true {
                switch sqlite3_step(st) {
                case SQLITE_DONE: return (cols, out, false)
                case SQLITE_ROW:
                    if out.count >= maxRows { return (cols, out, true) }
                    out.append((0..<n).map { Handle.value(st, $0) })
                case SQLITE_INTERRUPT: throw StudioError.value("sql: stopped after \(Int(timeout)) s; narrow it with WHERE or LIMIT")
                default: throw StudioError.value("sql: \(String(cString: sqlite3_errmsg(h)))")
                }
            }
        }

        /// Rows as objects (internal queries; a failing query yields no rows).
        func objects(_ sql: String, _ args: [JSONable?] = []) -> [JSON] {
            guard let r = try? rows(sql, args) else { return [] }
            return r.rows.map { .object(Dictionary(zip(r.cols, $0), uniquingKeysWith: { a, _ in a })) }
        }

        func exec(_ sql: String, _ args: [JSONable?] = []) throws { _ = try rows(sql, args, maxRows: 0) }
    }

    /// One guarded read-only statement on the live database (or `path`), redacted, as display rows from `offset` on.
    public static func sql(_ query: String, offset: Int = 0, limit: Int = 20, path: String? = nil) throws -> (cols: [String], rows: [String], more: Bool) {
        let t = try table(query, offset: offset, limit: limit, path: path)
        return (t.cols, t.rows.map { $0.joined(separator: "\t") }, t.more)
    }

    /// The same as cells (the app's SQL console): text cells redacted and flattened to at most `width` characters.
    public static func table(_ query: String, offset: Int = 0, limit: Int = 20, width: Int = 300, path: String? = nil) throws -> (cols: [String], rows: [[String]], more: Bool) {
        let r = try Handle(path ?? Config.dbPath()).rows(query, maxRows: offset + limit, timeout: 5)
        let ki = r.cols.firstIndex(of: "key"), vi = r.cols.firstIndex(of: "value")
        let rows = r.rows.dropFirst(offset).map { row -> [String] in
            let secret = ki != nil && vi != nil && secretName.test(row[ki!].s)
            return row.enumerated().map { i, v -> String in
                if secret && i == vi { return "<redacted>" }
                switch v {
                case .null: return "NULL"
                case .string(let s): return flat(cell(s), width)
                default: return v.dump()
                }
            }
        }
        return (r.cols, Array(rows), r.more)
    }

    /// Tables of the database at `path` (default: live) with row counts and columns.
    public static func tables(_ path: String? = nil) throws -> [(name: String, rows: Int, cols: [String])] {
        let db = try Handle(path ?? Config.dbPath())
        let names = try db.rows("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'rag_fts_%' ORDER BY name").rows
        return names.map { r in
            let q = r[0].s.replacingOccurrences(of: "\"", with: "\"\"")
            let cols = ((try? db.rows("PRAGMA table_info(\"\(q)\")").rows) ?? []).map { "\($0[1].s) \($0[2].s)".trimmed }
            let n = (try? db.rows("SELECT COUNT(*) FROM \"\(q)\"").rows.first?.first?.int) ?? 0
            return (r[0].s, n, cols)
        }
    }

    /// A bundle's database copy: every text cell redacted, the derived search index emptied, compacted to one file.
    static func redactFile(_ path: String) throws {
        let db = try Handle(path, write: true)
        try db.exec("PRAGMA secure_delete=ON")                       // replaced text is overwritten, not left in free pages
        for t in ["rag_fts", "rag_vec"] { try? db.exec("DELETE FROM \(t)") }
        try db.exec("BEGIN")
        let names = try db.rows("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'rag_fts%' AND name<>'rag_vec'").rows.map { $0[0].s }
        for t in names {
            let q = t.replacingOccurrences(of: "\"", with: "\"\"")
            guard let r = try? db.rows("SELECT rowid AS _rowid, * FROM \"\(q)\"") else { continue }
            let cols = Array(r.cols.dropFirst()), ki = cols.firstIndex(of: "key"), vi = cols.firstIndex(of: "value")
            for row in r.rows {
                let vals = Array(row.dropFirst()), secret = ki != nil && vi != nil && secretName.test(vals[ki!].s)
                var set: [(String, String)] = []
                for (i, v) in vals.enumerated() {
                    guard case .string(let s) = v, !s.isEmpty else { continue }
                    let red = secret && i == vi ? "<redacted>" : cell(s)
                    if red != s { set.append((cols[i], red)) }
                }
                if set.isEmpty { continue }
                let assign = set.map { "\"\($0.0.replacingOccurrences(of: "\"", with: "\"\""))\"=?" }.joined(separator: ", ")
                var args: [JSONable?] = set.map { $0.1 }
                args.append(row[0].int)
                try db.exec("UPDATE \"\(q)\" SET \(assign) WHERE rowid=?", args)
            }
        }
        try db.exec("COMMIT")
        try db.exec("VACUUM")
        try db.exec("PRAGMA journal_mode=DELETE")
    }

    /// schema.md of a bundle: how to read the data, every table with its columns, and queries to start from.
    static func schemaDoc(_ path: String, at t: Double) throws -> String {
        let list = try tables(path).map { "- `\($0.name)` (\($0.rows) rows): \($0.cols.joined(separator: ", "))" }.joined(separator: "\n")
        let week = Int(t - 7 * 86400)
        return """
            # studio.db

            A consistent snapshot of the studio's database: every table and row. Read it with `sqlite3 -readonly studio.db`.

            - Times are Unix seconds (REAL): `datetime(ts,'unixepoch','localtime')`. JSON is stored as TEXT: `json_extract(payload,'$.instructions')`.
            - Joins: `work.project` = `projects.slug`; every `work_id` = `work.id`; `spans.parent` = `spans.id` (a tree: work > step > agent > tool or retry).
            - `work.state`: queued, running, done, failed, cancelled; waits: waiting_quota, waiting_approval, blocked, paused. `wf` is each item's workflow checkpoint.
            - `spans`: `ended` NULL = still open; `ok`=0 with `ended` set = a failure; an `error` starting `waiting:` is a pause, not a failure. `dur_s` seconds; `input`, `cached`, `output` tokens.
            - `steps`: one row per workflow step run (node, role, provider, model, tokens, result). `routing`: why a specialist, provider and model were chosen.
            - `leases`: `repo:<app>` held by `work:<id>`, a `sync:` or a `restore:` until `expires` (one writer per app). `approvals`: owner decisions with deadline and default action.
            - `audit`: append-only and hash-chained by `seq` (`prev_hash` → `hash`). `kv`: studio state (pause, throttles, usage); `prefs`: owner preferences.
            - Redacted: secrets (`<redacted>`: token formats, secret-named keys, approval codes). `rag_fts` (search text) and `rag_vec` (embeddings) are empty here:
              they are derived from the apps' files and rebuilt with `studio rag`; `rag_docs` lists what was indexed.

            ## Tables

            \(list)

            ## Queries to start from (N = a work id)

            ```sql
            SELECT id, project, kind, state, stage, attempts, blocker, last_result FROM work WHERE id=N;
            SELECT id, parent, kind, name, provider, model, datetime(started,'unixepoch','localtime') AS at, dur_s, ok, error FROM spans WHERE work_id=N ORDER BY id;
            SELECT seq, datetime(ts,'unixepoch','localtime') AS at, actor, event, data FROM audit WHERE work_id=N ORDER BY seq;
            SELECT node, specialist, provider, model, reason, outcome, outcome_detail FROM routing WHERE work_id=N ORDER BY id;
            SELECT kind, name, provider, COUNT(*) AS n FROM spans WHERE ok=0 AND ended IS NOT NULL AND started>=\(week) GROUP BY 1, 2, 3 ORDER BY n DESC;
            ```
            """
    }

    // MARK: triage

    public struct Finding {
        public let level: Int                 // 0 problem, 1 warning, 2 fine
        public let title: String
        public var detail: [String] = []
        public var dig = ""
        public var works: [Int] = []

        var mark: String { ["✗", "!", "✓"][level] }
        /// The query to run next when the live triage names one (`sql: …`).
        public var query: String? { dig.hasPrefix("sql: ") ? String(dig.dropFirst(5)) : nil }
        public var json: JSON {
            ["level": J(["problem", "warning", "ok"][level]), "title": J(title), "detail": J(detail), "dig": J(dig), "query": J(query ?? ""), "works": J(works)]
        }
        public var lines: [String] { ["\(mark) \(title)"] + detail.map { "    \($0)" } + (dig.isEmpty ? [] : ["    → \(dig)"]) }
        var short: [String] { ["\(mark) \(title)"] + (level == 0 ? detail.prefix(1).map { "    \($0)" } : []) + (dig.isEmpty ? [] : ["    → \(dig)"]) }
    }

    static func dur(_ s: Double) -> String {
        let m = Int(s / 60), h = m / 60
        if s < 90 { return "\(Int(s)) s" }
        if m < 90 { return "\(m) min" }
        return h < 48 ? "\(h) h \(m % 60) min" : "\(h / 24) d \(h % 24) h"
    }

    /// An error's first line with paths, ids and numbers replaced, so repeats of one failure group together.
    static func signature(_ e: String) -> String {
        var s = e.lines.first { !$0.trimmed.isEmpty } ?? ""
        s = Rx("/[^\\s:'\"]+").sub(s, "/…")
        s = Rx("\\b[0-9a-f]{7,}\\b", ci: true).sub(s, "#")
        return Rx("\\d+(\\.\\d+)?").sub(s, "N").trimmed.cut(120)
    }

    static let errLine = Rx("\\b(error|fatal|panic|exception|traceback|crash(ed)?|failed)\\b", ci: true)

    /// What looks wrong now, worst first, each with where to dig: in a bundle (`bundle`) its files and `sqlite3 studio.db`, live this tool's actions.
    public static func triage(bundle: Bool = false) throws -> [Finding] {
        let db: Handle
        do { db = try Handle(Config.dbPath()) } catch {
            return [Finding(level: 0, title: DB.damage("\(error)") ?? "The studio database cannot be read: \(error)")]
        }
        let t = now(), day = 86400.0
        func q(_ sql: String, _ args: JSONable?...) -> [JSON] { db.objects(sql, args) }
        func sql(_ s: String) -> String { bundle ? "sqlite3 studio.db \"\(s)\"" : "sql: \(s)" }
        func work(_ id: Int) -> String { bundle ? "works/\(id)/ (trace.txt, diagnose.json, activity.log)" : "trace \(id); diagnose \(id)" }
        func ago(_ ts: Double) -> String { dur(t - ts) + " ago" }
        func ids(_ rows: [JSON], _ k: String = "id") -> [Int] { rows.map { $0[k].int } }
        func list(_ v: [Int]) -> String { v.map(String.init).joined(separator: ",") }
        var f: [Finding] = []
        if let damage = Config.damage() { f.append(Finding(level: 0, title: damage)) }

        // scheduler, pause, runnable work nobody starts
        let sched = Scheduler.isRunning(), paused = (JSON.parse(q("SELECT value FROM kv WHERE key='paused_all'").first?["value"].str) ?? .null).truthy
        let running = ids(q("SELECT id FROM work WHERE state='running'"))
        if !running.isEmpty && !sched {
            f.append(Finding(level: 0, title: "\(running.count) work item(s) marked running but no scheduler holds the lock: the run died (start the studio or `studio run` to requeue from the checkpoint)",
                             dig: sql("SELECT id, project, stage, updated FROM work WHERE state='running'"), works: running))
        }
        if paused { f.append(Finding(level: 1, title: "Everything is paused (pause_all): no work starts")) }
        let waiting = q("SELECT COUNT(*) n FROM work w JOIN projects p ON p.slug=w.project WHERE w.state IN ('queued','waiting_quota') AND p.state='active'").first?["n"].int ?? 0
        let exit = q("SELECT ts, data FROM audit WHERE event='scheduler.exit' ORDER BY seq DESC LIMIT 1").first
        let stopped = exit.map { "last stopped \(ago($0["ts"].dbl)): \(flat(scrub($0["data"].s), 120))" } ?? "no recorded stop"
        f.append(Finding(level: sched || waiting == 0 ? 2 : 1,
                         title: sched ? "Scheduler running" : "Scheduler not running (\(stopped))" + (waiting > 0 ? "; \(waiting) item(s) waiting to run" : "")))
        let due = q("SELECT w.id FROM work w JOIN projects p ON p.slug=w.project WHERE w.state IN ('queued','waiting_quota') AND p.state='active' "
            + "AND w.not_before<=? AND MAX(w.not_before, w.updated)<? ORDER BY w.id", t, t - 900)
        if !due.isEmpty && !paused {
            f.append(Finding(level: sched ? 0 : 1, title: "\(due.count) item(s) runnable for over 15 min but not started" + (sched ? " although the scheduler runs" : ""),
                             dig: bundle ? "works/N/diagnose.json" : "diagnose N", works: ids(due)))
        }

        // providers that cannot start work, and quota waits that look stale
        var blocked: [String] = [], free: [String] = []
        for p in Providers.names() {
            let s = (try? Quota.providerState(p)) ?? [:]
            if s["eligible"].truthy { free.append(p) } else { blocked.append("\(p): \(s["reason"].s)" + (s["until"].isNull ? "" : " until \(AppState.when(s["until"].dbl))")) }
        }
        if free.isEmpty && !blocked.isEmpty {
            f.append(Finding(level: waiting > 0 ? 0 : 1, title: "No provider can start work now", detail: blocked, dig: sql("SELECT pool, win, used_pct, resets_at, label, source, ts FROM quota ORDER BY id DESC LIMIT 10")))
        }
        let quotaWait = q("SELECT id FROM work WHERE state='waiting_quota' AND not_before>?", t)
        if !quotaWait.isEmpty && !free.isEmpty {
            f.append(Finding(level: 1, title: "\(quotaWait.count) item(s) wait for quota although \(free.joined(separator: " and ")) can start now (stale wait; a usage refresh lifts it)",
                             dig: bundle ? "works/N/diagnose.json" : "diagnose N", works: ids(quotaWait)))
        }

        // repeated failures (7 days), grouped by step, provider and error shape
        struct Cluster { var ids: [Int] = [], works = Set<Int>(), last = 0.0, kind = "", name = "", provider = "", error = "" }
        var groups: [String: Cluster] = [:], order: [String] = []
        let since = t - 7 * day
        for r in q("SELECT id, work_id, kind, name, COALESCE(provider,'') provider, COALESCE(error,'') error, started FROM spans "
            + "WHERE ended IS NOT NULL AND ok=0 AND started>=? ORDER BY id DESC LIMIT 20000", since) {
            let k = [r["kind"].s, r["name"].s, r["provider"].s, signature(r["error"].s)].joined(separator: "|")
            if groups[k] == nil { order.append(k); groups[k] = Cluster(kind: r["kind"].s, name: r["name"].s, provider: r["provider"].s, error: r["error"].s) }
            groups[k]!.ids.append(r["id"].int)
            groups[k]!.works.insert(r["work_id"].int)
            groups[k]!.last = max(groups[k]!.last, r["started"].dbl)
        }
        let top = order.compactMap { groups[$0] }.sorted { $0.ids.count > $1.ids.count }
        for g in top.prefix(5) {
            let who = "\(g.kind) \(g.name.cut(60))" + (g.provider.isEmpty ? "" : " [\(g.provider)]")
            f.append(Finding(level: g.ids.count >= 3 ? 0 : 1,
                             title: "\(g.ids.count)× \(who) failed in 7 days (\(g.works.count) work item(s), last \(ago(g.last)))",
                             detail: ["error: " + flat(scrub(g.error), 240)],
                             dig: sql("SELECT id, work_id, datetime(started,'unixepoch','localtime') AS at, error FROM spans WHERE id IN (\(list(Array(g.ids.prefix(20))))) ORDER BY id DESC"),
                             works: Array(g.works.sorted().suffix(3))))
        }
        if top.count > 5 {
            f.append(Finding(level: 1, title: "\(top.count - 5) more failure pattern(s) in 7 days",
                             dig: sql("SELECT kind, name, provider, COUNT(*) AS n FROM spans WHERE ok=0 AND ended IS NOT NULL AND started>=\(Int(since)) GROUP BY 1, 2, 3 ORDER BY n DESC")))
        }

        // spans: open far longer than usual (innermost only), and spans left open after their run ended
        let open = q("SELECT s.id, s.parent, s.work_id, s.kind, s.name, s.started, COALESCE(w.state,'') wstate FROM spans s "
            + "LEFT JOIN work w ON w.id=s.work_id WHERE s.ended IS NULL AND s.work_id IS NOT NULL ORDER BY s.id")
        let parents = Set(open.map { $0["parent"].int })
        for s in open where s["wstate"].s == "running" && s["kind"].s != "work" && !parents.contains(s["id"].int) {
            let age = t - s["started"].dbl
            let durs = q("SELECT dur_s FROM spans WHERE kind=? AND name=? AND ended IS NOT NULL AND ok=1 AND started>=? ORDER BY dur_s",
                         s["kind"].s, s["name"].s, t - 30 * day).map { $0["dur_s"].dbl }
            let usual = durs.isEmpty ? 0 : durs[durs.count / 2]
            if age > max(900, 3 * usual) {
                f.append(Finding(level: 0, title: "work #\(s["work_id"].int): \(s["kind"].s) \(s["name"].s.cut(60)) open for \(dur(age)) (usual \(usual > 0 ? dur(usual) : "unknown"))",
                                 dig: work(s["work_id"].int), works: [s["work_id"].int]))
            }
        }
        let orphans = open.filter { $0["wstate"].s != "running" && ($0["kind"].s != "work" || ["done", "failed", "cancelled", ""].contains($0["wstate"].s)) }
        if !orphans.isEmpty {
            f.append(Finding(level: 1, title: "\(orphans.count) span(s) never closed although their work is not running (a crash or a missing close; traces show them as running)",
                             detail: orphans.prefix(3).map { "span \($0["id"].int): \($0["kind"].s) \($0["name"].s.cut(50)) of work #\($0["work_id"].int) (\(firstNonEmpty($0["wstate"].s, "no work row"))), opened \(ago($0["started"].dbl))" },
                             dig: sql("SELECT id, work_id, kind, name, started FROM spans WHERE id IN (\(list(ids(Array(orphans.prefix(50))))))"),
                             works: Array(Set(ids(orphans, "work_id")).sorted().suffix(3))))
        }

        // leases, approvals, notifications, external actions, failure records
        for l in q("SELECT l.resource, l.holder, l.expires, w.id wid, w.state FROM leases l LEFT JOIN work w ON l.holder='work:' || w.id") {
            if l["expires"].dbl <= t {
                f.append(Finding(level: 1, title: "Expired lease \(l["resource"].s) (\(l["holder"].s)) still recorded; the next scheduling round clears it"))
            } else if !l["wid"].isNull && l["state"].s != "running" {
                f.append(Finding(level: 0, title: "Lease \(l["resource"].s) held by work #\(l["wid"].int), which is \(l["state"].s), until \(AppState.when(l["expires"].dbl)): the app's other work cannot start",
                                 dig: sql("SELECT * FROM leases"), works: [l["wid"].int]))
            }
        }
        let late = q("SELECT id, work_id, action, expires FROM approvals WHERE state='pending' AND expires>0 AND expires<? ORDER BY expires", t)
        if !late.isEmpty {
            f.append(Finding(level: 0, title: "\(late.count) pending approval(s) past their deadline (the default action was not applied)",
                             detail: late.prefix(3).map { "\($0["id"].s) \($0["action"].s) for work #\($0["work_id"].int), due \(ago($0["expires"].dbl))" },
                             dig: sql("SELECT id, project, work_id, action, expires, default_action FROM approvals WHERE state='pending' ORDER BY expires"), works: ids(late, "work_id")))
        }
        let stale = q("SELECT COUNT(*) n, MIN(ts) first FROM notifications WHERE state='queued' AND ts<?", t - max(600, Config.get("batch_interval_s").dbl + 600)).first
        if let n = stale?["n"].int, n > 0 {
            f.append(Finding(level: 1, title: "\(n) notification(s) still queued, oldest \(ago(stale!["first"].dbl))",
                             dig: sql("SELECT id, ts, channel, urgency, subject, state FROM notifications WHERE state='queued' ORDER BY id")))
        }
        let ext = q("SELECT key, action, state, attempts, updated FROM external_actions WHERE state='ambiguous' OR (state='attempting' AND updated<?)", t - 1800)
        if !ext.isEmpty {
            f.append(Finding(level: 0, title: "\(ext.count) external action(s) in an uncertain state: an upload or submission may or may not have happened",
                             detail: ext.prefix(3).map { "\($0["action"].s) \($0["state"].s) after \($0["attempts"].int) attempt(s), \(ago($0["updated"].dbl))" },
                             dig: sql("SELECT * FROM external_actions WHERE state IN ('ambiguous','attempting')")))
        }
        let open2 = q("SELECT id, work_id, check_name, symptoms FROM failures WHERE state='open' "
            + "AND project NOT IN (SELECT slug FROM projects WHERE state='deleted') ORDER BY id DESC")
        if !open2.isEmpty {
            f.append(Finding(level: 1, title: "\(open2.count) open failure record(s)",
                             detail: open2.prefix(3).map { "#\($0["id"].int) work #\($0["work_id"].int) \($0["check_name"].s): \(flat(scrub($0["symptoms"].s), 140))" },
                             dig: sql("SELECT id, ts, work_id, check_name, symptoms, next_action FROM failures WHERE state='open' ORDER BY id DESC")))
        }

        // storms in the last 24 hours: call retries, provider switches, steps re-run
        let d1 = t - day
        let storms: [(String, [JSON], String)] = [
            ("call retries", q("SELECT work_id, COUNT(*) n FROM spans WHERE kind='retry' AND started>=? AND work_id IS NOT NULL GROUP BY work_id HAVING n>=5 ORDER BY n DESC LIMIT 5", d1),
             "SELECT work_id, name, error FROM spans WHERE kind='retry' AND started>=\(Int(d1)) ORDER BY id DESC LIMIT 20"),
            ("provider switches", q("SELECT work_id, COUNT(*) n FROM audit WHERE event='provider.switched' AND ts>=? AND work_id IS NOT NULL GROUP BY work_id HAVING n>=3 ORDER BY n DESC LIMIT 5", d1),
             "SELECT work_id, ts, data FROM audit WHERE event='provider.switched' AND ts>=\(Int(d1)) ORDER BY seq DESC LIMIT 20"),
            ("step re-runs", q("SELECT work_id, name, COUNT(*) n FROM spans WHERE kind='step' AND started>=? AND work_id IS NOT NULL GROUP BY work_id, name HAVING n>=4 ORDER BY n DESC LIMIT 5", d1),
             "SELECT work_id, name, COUNT(*) AS n FROM spans WHERE kind='step' AND started>=\(Int(d1)) GROUP BY 1, 2 HAVING n>=4 ORDER BY n DESC"),
        ]
        for (what, rows, dig) in storms where !rows.isEmpty {
            f.append(Finding(level: 1, title: "Many \(what) in 24 h: " + rows.map { "work #\($0["work_id"].int)\($0["name"].s.isEmpty ? "" : " " + $0["name"].s.cut(40)) ×\($0["n"].int)" }.joined(separator: ", "),
                             dig: sql(dig), works: ids(rows, "work_id")))
        }

        // integrity: audit chain, database, run health, disk
        if let v = try? DB.auditVerify() {
            f.append(v.ok ? Finding(level: 2, title: "Audit chain intact (\(v.rows) events)")
                          : Finding(level: 0, title: "Audit chain broken at seq \(v.bad ?? 0) after \(v.rows) verified events (a write outside DB.audit, a migration or tampering)",
                                    dig: sql("SELECT * FROM audit WHERE seq>=\(max(0, (v.bad ?? 0) - 1)) ORDER BY seq LIMIT 3")))
        }
        do {
            let check = try Handle(Config.dbPath(), guarded: false).rows("PRAGMA quick_check", timeout: 60).rows.map { $0.first?.s ?? "" }
            f.append(check == ["ok"] ? Finding(level: 2, title: "Database quick_check ok")
                                     : Finding(level: 0, title: "Database quick_check: " + flat(check.prefix(3).joined(separator: "; "), 200)))
        } catch { f.append(Finding(level: 1, title: "Database quick_check did not run: \(error)")) }
        if let s = try? Spans.stats(days: 7, project: nil), s["step_runs"].int > 0 {
            f.append(Finding(level: s["failure_rate"].dbl >= 20 ? 1 : 2,
                             title: "7 days: \(s["step_runs"].int) step runs, \(s["failure_rate"].dbl)% failed, \(s["retries"].int) re-runs, "
                                 + "\(s["call_retries"].int) call retries, \(s["provider_switches"].int) provider switches, $\(s["cost_usd"].dbl)"))
        }
        // tool health: the studio's own tools failing is overhead on every run (target < 10%); the reason is in the span error
        let tw = t - 7 * day, tt = q("SELECT COUNT(*) n, SUM(ok=0) bad FROM spans WHERE kind='tool' AND started>=? AND ended IS NOT NULL", tw).first
        if let tt, tt["n"].int > 0 {
            let rate = Double(tt["bad"].int) * 100 / Double(tt["n"].int), worst = q("SELECT name, provider, COUNT(*) n, MAX(error) e FROM spans "
                + "WHERE kind='tool' AND ok=0 AND started>=? GROUP BY name, provider ORDER BY n DESC LIMIT 5", tw)
            f.append(Finding(level: rate >= 10 ? 1 : 2, title: String(format: "7 days: %d tool calls, %.1f%% failed (target < 10%%)", tt["n"].int, rate),
                             detail: worst.map { "\($0["name"].s.replacingOccurrences(of: "mcp__studio__", with: "")) [\($0["provider"].s)] ×\($0["n"].int): "
                                 + flat(scrub($0["e"].s), 140) },
                             dig: sql("SELECT work_id, name, provider, error FROM spans WHERE kind='tool' AND ok=0 AND started>=\(Int(tw)) ORDER BY id DESC LIMIT 20")))
        }
        let gb = freeBytes(Config.gsHome()) >> 30
        if gb < 20 {
            f.append(Finding(level: gb < 5 ? 0 : 1, title: "Only \(gb) GB free on the studio's disk (builds, simulators and snapshots fail when it runs out)",
                             dig: bundle ? "env.json (disk)" : "disk (what uses space; the app's Diagnostics page can free the studio's share)"))
        }

        // errors near the end of the most recent logs
        let dir = logDir()
        var hits: [String] = []
        for name in recentLogs().prefix(12) {
            let errs = tail(Files.join(dir, name), 65536).lines.filter { errLine.test($0) }
            if let last = errs.last { hits.append("\(name) (\(errs.count) in its last 64 KB): \(flat(scrub(last.trimmed), 160))") }
        }
        if !hits.isEmpty {
            f.append(Finding(level: 1, title: "Error lines in \(hits.count) recent log(s)", detail: Array(hits.prefix(5)),
                             dig: bundle ? "logs/" : "grep FILE error"))
        }
        let sf = q("SELECT COUNT(DISTINCT work_id) n FROM steps WHERE node='quick_fix' AND started>?", t - 7 * 86400).first
        let esc = q("SELECT COUNT(*) n FROM wf WHERE state LIKE '%\"quick_escalated\"%'").first?["n"].int ?? 0
        f.append(Finding(level: 2, title: "Small-fix routing: \(Config.get("small_fix.enabled").truthy ? "on" : "off"); last 7 days \(sf?["n"].int ?? 0) item(s), \(esc) escalated",
                         detail: [Workflow.smallFixRule], dig: sql("SELECT work_id, key, provider, model, effort, state, tokens, ended-started secs FROM steps WHERE node='quick_fix' ORDER BY id DESC LIMIT 20")))
        return f.enumerated().sorted { ($0.element.level, $0.offset) < ($1.element.level, $1.offset) }.map(\.element)
    }

    // MARK: logs

    static func logDir() -> String { Files.join(Config.gsHome(), "logs") }

    /// Log files, newest first.
    static func recentLogs() -> [String] {
        let dir = logDir()
        return Files.ls(dir).filter { !$0.hasPrefix(".") && !Files.isDir(Files.join(dir, $0)) }
            .map { ($0, Files.mtime(Files.join(dir, $0))) }.sorted { $0.1 > $1.1 }.map { $0.0 }
    }

    /// The last `bytes` of a file as text.
    static func tail(_ path: String, _ bytes: Int) -> String {
        guard let h = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? h.close() }
        let size = Files.size(path)
        if size > bytes { h.seek(toFileOffset: UInt64(size - bytes)) }
        return String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
    }

    /// A log by name in the logs folder, `work:N` (a work item's activity log) or `evidence:ID` (that evidence's log).
    static func logPath(_ name: String) throws -> String {
        let f = name.trimmed
        if f.hasPrefix("work:"), let n = Int(f.dropFirst(5)) { return Activity.path(n) }
        if f.hasPrefix("evidence:"), let n = Int(f.dropFirst(9)) {
            guard let p = try DB.one("SELECT log_path FROM evidence WHERE id=?", n)?["log_path"].s, !p.isEmpty else { throw StudioError.value("evidence \(n) has no log") }
            return p
        }
        guard !f.isEmpty, !f.contains("/"), !f.hasPrefix(".") else { throw StudioError.value("file: a name from logs, work:N or evidence:ID") }
        return Files.join(logDir(), f)
    }

    /// Copy a log with secrets redacted (bytes kept as they are when there is nothing to redact); over `max` bytes only its tail.
    @discardableResult
    static func copyLog(_ src: String, _ dst: String, max: Int) -> Int {
        guard max > 0, Files.exists(src), !Files.isDir(src), let h = FileHandle(forReadingAtPath: src) else { return 0 }
        defer { try? h.close() }
        let size = Files.size(src)
        if size > max { h.seek(toFileOffset: UInt64(size - max)) }
        var data = h.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self), red = scrub(text)
        if red != text { data = Data(red.utf8) }
        try? Files.mkdir((dst as NSString).deletingLastPathComponent)
        return FileManager.default.createFile(atPath: dst, contents: data) ? data.count : 0
    }

    static func freeBytes(_ path: String) -> Int {
        if let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage {
            return Int(v)
        }
        return ((try? FileManager.default.attributesOfFileSystem(forPath: path))?[.systemFreeSize] as? NSNumber)?.intValue ?? 0
    }

    // MARK: span export

    /// Spans as Chrome trace events (https://ui.perfetto.dev or chrome://tracing): one process per work item, its steps on one
    /// track and each agent call (with its tool calls and retries) on its own, since parallel experts overlap.
    static func chromeTrace(_ rows: [JSON], at t: Double) -> JSON {
        let byId = Dictionary(rows.map { ($0["id"].int, $0) }, uniquingKeysWith: { a, _ in a })
        func track(_ r: JSON) -> Int {
            var c: JSON? = r, hops = 0
            while let x = c, hops < 64 { if x["kind"].s == "agent" { return x["id"].int }; c = byId[x["parent"].int]; hops += 1 }
            return 0
        }
        var ev: [JSON] = [], named = Set<Int>()
        for r in rows {
            let w = r["work_id"].int, start = r["started"].dbl, end = r["ended"].optDbl ?? t, tid = track(r)
            if named.insert(w).inserted {
                ev.append(["name": "process_name", "ph": "M", "pid": J(w), "args": ["name": J("work #\(w) \(r["project"].s)")]])
                ev.append(["name": "thread_name", "ph": "M", "pid": J(w), "tid": 0, "args": ["name": "steps"]])
            }
            if r["kind"].s == "agent" { ev.append(["name": "thread_name", "ph": "M", "pid": J(w), "tid": J(tid), "args": ["name": J("agent \(r["name"].s)")]]) }
            var args: [String: JSON] = ["span": r["id"], "kind": r["kind"], "parent": r["parent"]]
            for k in ["provider", "model", "ref", "input", "cached", "output", "cost_usd"] where !r[k].isNull && r[k] != "" { args[k] = r[k] }
            if !r["error"].s.isEmpty { args["error"] = J(scrub(r["error"].s)) }
            if r["ended"].isNull { args["open"] = true } else if !r["ok"].truthy { args["failed"] = true }
            ev.append(["name": J("\(r["kind"].s) \(r["name"].s)"), "cat": r["kind"], "ph": "X", "pid": J(w), "tid": J(tid),
                       "ts": J(Int(start * 1e6)), "dur": J(max(1, Int((end - start) * 1e6))), "args": .object(args)])
        }
        return ["traceEvents": .array(ev), "displayTimeUnit": "ms"]
    }

    /// The same spans as OTLP/JSON resourceSpans (an OpenTelemetry collector, Jaeger): one trace per work item.
    static func otlp(_ rows: [JSON], at t: Double) -> JSON {
        let known = Set(rows.map { $0["id"].int })
        func hex(_ n: Int) -> String { String(format: "%016llx", UInt64(max(0, n))) }
        func attr(_ k: String, _ v: JSON) -> JSON {
            switch v {
            case .int(let i): return ["key": J(k), "value": ["intValue": J(String(i))]]
            case .double(let d): return ["key": J(k), "value": ["doubleValue": J(d)]]
            default: return ["key": J(k), "value": ["stringValue": J(v.s)]]
            }
        }
        let spans: [JSON] = rows.map { r in
            let start = r["started"].dbl, end = r["ended"].optDbl ?? t
            var attrs = [attr("studio.kind", r["kind"]), attr("studio.work_id", r["work_id"]), attr("studio.project", r["project"])]
            for k in ["provider", "model", "ref", "input", "cached", "output", "cost_usd"] where !r[k].isNull && r[k] != "" { attrs.append(attr("studio.\(k)", r[k])) }
            if r["ended"].isNull { attrs.append(attr("studio.open", "true")) }
            var status: JSON = ["code": 0]                                   // unset: still open
            if !r["ended"].isNull { status = r["ok"].truthy ? ["code": 1] : ["code": 2, "message": J(scrub(r["error"].s))] }
            var s: JSON = ["traceId": J(String(sha256Hex("work-\(r["work_id"].int)").prefix(32))), "spanId": J(hex(r["id"].int)),
                           "name": J("\(r["kind"].s) \(r["name"].s)"), "kind": 1, "attributes": .array(attrs), "status": status]
            s["startTimeUnixNano"] = J(String(Int64(start * 1e9)))
            s["endTimeUnixNano"] = J(String(Int64(end * 1e9)))
            if known.contains(r["parent"].int) { s["parentSpanId"] = J(hex(r["parent"].int)) }
            return s
        }
        let scope: JSON = ["scope": ["name": "studio.spans"], "spans": .array(spans)]
        let resource: JSON = ["resource": ["attributes": .array([attr("service.name", "game-studio")])], "scopeSpans": .array([scope])]
        return ["resourceSpans": .array([resource])]
    }

    // MARK: environment

    /// The studio CLI next to this executable (inside the app or a build folder), else the one on PATH.
    public static func cli() -> String {
        let here = Files.join(((Bundle.main.executablePath ?? CommandLine.arguments[0]) as NSString).deletingLastPathComponent, "studio")
        return Files.executable(here) ? here : (Sh.which("studio") ?? "studio")
    }

    /// The commit this build came from: build_app.sh's stamp, else (a development build) the repo it runs from.
    static func commit() -> String {
        if let s = Files.read(Files.join(Bundle.main.resourcePath ?? "/nonexistent", "commit"))?.trimmed, !s.isEmpty { return s }
        let dir = ((Bundle.main.executablePath ?? "") as NSString).deletingLastPathComponent
        let r = Sh.run(["git", "-C", dir, "rev-parse", "--short", "HEAD"], timeout: 10)
        return r.ok ? r.out.trimmed + (Git.changed(dir).isEmpty ? "" : " + uncommitted changes") + " (development build)" : "unknown"
    }

    /// What a run depends on, to reproduce it: studio build, OS and hardware, toolchain and provider CLI versions, the process
    /// environment (redacted), time zone, locale and disk. Probes run in parallel, 20 s each at most.
    public static func env() -> JSON {
        let home = Config.gsHome(), pi = ProcessInfo.processInfo
        var probes: [(String, [String])] = [("xcode", ["xcodebuild", "-version"]), ("xcode_path", ["xcode-select", "-p"]), ("swift", ["swift", "--version"]),
                                            ("git", ["git", "--version"]), ("python3", ["python3", "--version"]), ("gh", ["gh", "--version"]),
                                            ("model", ["sysctl", "-n", "hw.model"]), ("sw_vers", ["sw_vers"]),
                                            ("du", ["du", "-sk"] + Files.ls(home).map { Files.join(home, $0) })]
        for p in Providers.names() where !Config.get("providers.\(p).sim").truthy {
            let bin = Config.findBin(p)
            if !bin.isEmpty { probes.append(("provider:\(p)", [bin, "--version"])) }
        }
        var got: [String: String] = [:]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: probes.count) { i in
            let r = Sh.run(probes[i].1, timeout: 20)
            let s = r.code == 127 ? "not found" : r.code == 124 ? "timed out" : r.text.trimmed
            lock.lock(); got[probes[i].0] = s; lock.unlock()
        }
        func first(_ k: String, _ n: Int = 1) -> JSON { J((got[k] ?? "").lines.filter { !$0.trimmed.isEmpty }.prefix(n).joined(separator: " | ")) }
        var sizes: JSON = [:], providers: JSON = [:], vars: JSON = [:]
        for l in (got["du"] ?? "").lines {
            let p = l.split(separator: "\t", maxSplits: 1)
            if p.count == 2, let kb = Int(p[0]) { sizes[(String(p[1]) as NSString).lastPathComponent] = J(kb / 1024) }
        }
        for p in Providers.names() {
            providers[p] = ["simulated": J(Config.get("providers.\(p).sim").truthy), "binary": J(Config.findBin(p)), "version": got["provider:\(p)"].map { J($0.lines.first ?? "") } ?? "not probed"]
        }
        for (k, v) in pi.environment { vars[k] = J(secretName.test(k) ? "<redacted>" : flat(scrub(v), 600)) }
        let plugin = JSON.parse(Files.read(Files.join(Config.toolkit(), ".claude-plugin", "plugin.json")))?["version"].s ?? ""
        var out: JSON = ["providers": providers, "environment": vars]
        out["studio"] = ["commit": J(commit()), "executable": J(Bundle.main.executablePath ?? CommandLine.arguments[0]), "cli": J(cli()),
                         "plugin_version": J(plugin), "toolkit": J(Config.toolkit()), "home": J(home), "database_mb": J(Files.size(Config.dbPath()) >> 20)]
        out["os"] = ["version": J(pi.operatingSystemVersionString), "sw_vers": first("sw_vers", 3), "model": first("model"), "cpus": J(pi.activeProcessorCount),
                     "memory_gb": J(Int(pi.physicalMemory >> 30)), "uptime_h": J(Int(pi.systemUptime / 3600)),
                     "time_zone": J(TimeZone.current.identifier), "locale": J(Locale.current.identifier)]
        out["toolchain"] = ["xcode": first("xcode", 2), "xcode_path": first("xcode_path"), "swift": first("swift"), "git": first("git"),
                            "python3": first("python3"), "gh": first("gh")]
        out["disk"] = ["free_gb": J(freeBytes(home) >> 30), "studio_home_mb": sizes]
        return out
    }

    // MARK: the app's Diagnostics page

    /// A work item's spans for a waterfall: tree order and depth, start and length relative to its first span, state (ok, failed,
    /// open, waiting), tokens and the error, redacted. At most `limit` spans.
    public static func waterfall(_ work: Int, limit: Int = 400) throws -> [JSON] {
        let rows = try DB.q("SELECT * FROM spans WHERE work_id=? ORDER BY id", work), t = now()
        guard let t0 = rows.map({ $0["started"].dbl }).min() else { return [] }
        let ids = Set(rows.map { $0["id"].int })
        var kids: [Int: [JSON]] = [:], out: [JSON] = []
        for r in rows { kids[ids.contains(r["parent"].int) ? r["parent"].int : 0, default: []].append(r) }
        func walk(_ p: Int, _ depth: Int) {
            for r in kids[p] ?? [] where out.count < limit {
                let err = r["error"].s
                let state = r["ended"].isNull ? "open" : !r["ok"].truthy ? "failed" : err.hasPrefix("waiting:") ? "waiting" : "ok"
                out.append(["id": r["id"], "depth": J(depth), "kind": r["kind"], "name": J(flat(scrub(r["name"].s), 200)), "provider": r["provider"],
                            "model": r["model"], "start": J(r["started"].dbl - t0), "dur": J((r["ended"].optDbl ?? t) - r["started"].dbl), "state": J(state),
                            "error": J(flat(scrub(err), 600)), "tokens": J(r["input"].int + r["cached"].int + r["output"].int), "cost": r["cost_usd"], "ref": r["ref"]])
                walk(r["id"].int, depth + 1)
            }
        }
        walk(0, 0)
        return out
    }

    /// A log for the app's viewer: its last `last` lines, or those matching `filter` (a case-insensitive regular expression),
    /// numbered and redacted. Only the last 8 MB of a big log is read (`partial`).
    public static func logLines(_ file: String, filter: String = "", last: Int = 500) throws -> (lines: [(n: Int, text: String)], total: Int, matched: Int, partial: Bool) {
        let p = try logPath(file), window = 8 << 20
        guard Files.exists(p) else { throw StudioError.value("no log \(file)") }
        var all = tail(p, window).lines
        let partial = Files.size(p) > window
        if partial, !all.isEmpty { all.removeFirst() }                    // the cut first line
        if all.last == "" { all.removeLast() }
        var hits = Array(all.enumerated())
        if !filter.trimmed.isEmpty {
            guard let re = try? NSRegularExpression(pattern: filter, options: [.caseInsensitive]) else { throw StudioError.value("filter must be a regular expression") }
            hits = hits.filter { re.firstMatch(in: $0.element, range: NSRange(location: 0, length: ($0.element as NSString).length)) != nil }
        }
        return (hits.suffix(max(0, last)).map { ($0.offset + 1, flat(scrub($0.element), 2000)) }, all.count, hits.count, partial)
    }

    /// The logs folder's files, newest first, with size and time.
    public static func logNames() -> [(name: String, bytes: Int, at: Double)] {
        recentLogs().map { n in let p = Files.join(logDir(), n); return (n, Files.size(p), Files.mtime(p)) }
    }

    /// The file behind a log name (logs folder, `work:N`, `evidence:ID`), to show it in Finder.
    public static func logFile(_ file: String) throws -> String { try logPath(file) }

    /// One work item's spans as a Chrome trace (Perfetto) and OTLP/JSON in diagnostics/traces/ (the newest 20 files kept).
    public static func exportTrace(_ work: Int) throws -> String {
        let rows = try DB.q("SELECT * FROM spans WHERE work_id=? ORDER BY id", work), t = now()
        guard !rows.isEmpty else { throw StudioError.value("work #\(work) has no spans yet") }
        let dir = Files.join(RunDump.dir(), "traces"), path = Files.join(dir, "work-\(work)-trace.json")
        try Files.mkdir(dir)
        try Files.write(path, chromeTrace(rows, at: t).dump())
        try Files.write(Files.join(dir, "work-\(work)-otlp.json"), otlp(rows, at: t).dump())
        for f in Files.ls(dir).sorted(by: { Files.mtime(Files.join(dir, $0)) > Files.mtime(Files.join(dir, $1)) }).dropFirst(20) {
            try? FileManager.default.removeItem(atPath: Files.join(dir, f))
        }
        return path
    }

    // MARK: disk

    /// Allocated bytes under a path (links not followed).
    static func du(_ path: String) -> Int {
        guard Files.isDir(path), let e = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else {
            return Files.size(path)
        }
        var n = 0
        for case let u as URL in e { n += (try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize ?? 0) ?? 0 }
        return n
    }

    /// What fills the disk, largest first: the studio's own folders (per app: build caches, test results and logs; debug bundles,
    /// backups, logs, database) and, with `xcode`, the Xcode caches its builds fill. `studio` marks what the studio may clear.
    public static func disk(xcode: Bool = true) -> JSON {
        let home = Config.home(), gs = Config.gsHome(), dev = Files.join(NSHomeDirectory(), "Library", "Developer"), art = Files.join(home, "artifacts")
        var rows: [JSON] = []
        func add(_ name: String, _ paths: [String], _ what: String, studio: Bool = true) {
            let found = paths.filter { Files.exists($0) }
            if found.isEmpty { return }
            rows.append(["name": J(name), "path": J(found.count == 1 ? found[0] : (found[0] as NSString).deletingLastPathComponent), "mb": J(found.map(du).reduce(0, +) >> 20),
                         "what": J(what), "studio": J(studio)])
        }
        for app in Files.ls(art) where Files.isDir(Files.join(art, app)) {
            let dir = Files.join(art, app), items = Files.ls(dir).map { Files.join(dir, $0) }
            add("\(app): build caches", items.filter { ($0 as NSString).lastPathComponent.hasPrefix("DerivedData-") }, "Xcode build caches; the next build recreates them (slower once)")
            add("\(app): test results and logs", items.filter { !($0 as NSString).lastPathComponent.hasPrefix("DerivedData-") },
                "build and test logs and test result bundles (an item keeps its newest 3 bundles until 2 days after it ends)")
        }
        add("Debug bundles", [RunDump.dir()], "studio dump bundles and trace exports (the newest 10 bundles are kept)")
        add("Restore points", [Files.join(gs, "backups")], "app and database copies (the newest 5 automatic points are kept)")
        add("Studio logs", [Files.join(gs, "logs")], "activity and run logs")
        add("Studio database", [Config.dbPath(), Config.dbPath() + "-wal"], "studio.db")
        add("Studio worktrees", [Files.join(home, "worktrees")], "the studio's own copy of each app that does not share your folder")
        if !xcode { return ["free_gb": J(freeBytes(gs) >> 30), "rows": .array(rows.sorted { $0["mb"].int > $1["mb"].int })] }
        add("Xcode DerivedData", [Files.join(dev, "Xcode", "DerivedData")], "Xcode's own build caches; safe to delete", studio: false)
        add("iOS DeviceSupport", [Files.join(dev, "Xcode", "iOS DeviceSupport")], "debug symbols per iOS version a device ran; old versions are safe to delete", studio: false)
        add("Simulators", [Files.join(dev, "CoreSimulator", "Devices")], "simulator devices; `xcrun simctl delete unavailable` removes those of removed runtimes", studio: false)
        return ["free_gb": J(freeBytes(gs) >> 30), "rows": .array(rows.sorted { $0["mb"].int > $1["mb"].int })]
    }

    static var lastTidy = 0.0
    private static let tidyLock = NSLock()

    /// Retention for test result bundles (.xcresult, 50-80 MB each, read only during their own run): an item keeps its newest 3 until 2 days
    /// after it ended or its app was deleted. Logs stay. At most hourly (Scheduler.housekeeping); `force` runs it now. Returns bytes freed.
    @discardableResult
    public static func tidyArtifacts(force: Bool = false) -> Int {
        tidyLock.lock()
        let due = force || now() - lastTidy >= 3600
        if due { lastTidy = now() }
        tidyLock.unlock()
        guard due else { return 0 }
        let art = Files.join(Config.home(), "artifacts"), t = now()
        let over = Set(((try? DB.q("SELECT w.id FROM work w LEFT JOIN projects p ON p.slug=w.project WHERE w.updated<? "
            + "AND (w.state IN ('done','failed','cancelled') OR p.state='deleted')", t - 2 * 86400)) ?? []).map { $0["id"].int })
        var freed = 0
        for app in Files.ls(art) {
            for w in Files.ls(Files.join(art, app)) where w.hasPrefix("w") {
                guard let id = Int(w.dropFirst()) else { continue }
                let dir = Files.join(art, app, w)
                let results = Files.ls(dir).filter { $0.hasSuffix(".xcresult") }.map { Files.join(dir, $0) }.sorted { Files.mtime($0) > Files.mtime($1) }
                for r in results.dropFirst(over.contains(id) ? 0 : 3) {
                    let n = du(r)
                    if (try? FileManager.default.removeItem(atPath: r)) != nil { freed += n }
                }
            }
        }
        return freed
    }

    /// The studio's own Xcode build caches (artifacts/<app>/DerivedData-*), deleted at the owner's request; never while work runs.
    public static func clearBuildCaches() throws -> Int {
        if let n = try DB.one("SELECT COUNT(*) n FROM work WHERE state='running'")?["n"].int, n > 0 {
            throw StudioError.value("work is running; clear the build caches once it has finished")
        }
        let art = Files.join(Config.home(), "artifacts")
        var freed = 0
        for app in Files.ls(art) {
            for d in Files.ls(Files.join(art, app)) where d.hasPrefix("DerivedData-") {
                let p = Files.join(art, app, d), n = du(p)
                if (try? FileManager.default.removeItem(atPath: p)) != nil { freed += n }
            }
        }
        return freed
    }

    // MARK: actions (owner tool studio_diagnostics, `studio diag`)

    public static let actions = ["triage", "schema", "sql", "logs", "log", "grep", "trace", "diagnose", "cost", "disk"]
    /// Actions that read raw data (any row, any log line); a remote app gets them only when the owner allows it.
    public static let raw: Set<String> = ["sql", "logs", "log", "grep"]

    /// One action; `a` holds query, file, pattern, work, line and offset. At most `page` lines.
    public static func run(_ action: String, _ a: JSON) throws -> (ok: Bool, head: String, lines: [String]) {
        // Every caller (owner tool, `studio diag`, the app) passes any integer: off + page, count - page - off and sql's offset + limit
        // overflowed near Int.max, so the offset is bounded here like the tool layer bounds it.
        let off = min(max(0, a["offset"].int), MCPServer.offset.upperBound)
        func pageOf(_ all: [String]) -> [String] { Array(all.dropFirst(off).prefix(page)) }
        func more(_ total: Int) -> String { total > off + page ? "; offset \(off + page) for more" : "" }
        func work() throws -> Int {
            let id = a["work"].int
            guard id > 0 else { throw StudioError.value("work is required (a work id)") }
            guard try DB.work(id) != nil else { throw StudioError.value("no work #\(id)") }
            return id
        }
        func file() throws -> (String, [String]) {
            let p = try logPath(a["file"].s)
            guard Files.exists(p) else { throw StudioError.value("no log \(a["file"].s)") }
            return (p, (Files.read(p) ?? "").lines)
        }
        switch action.lowercased() {
        case "triage":
            let f = try triage(), all = f.flatMap(\.short)
            let bad = f.filter { $0.level == 0 }.count, warn = f.filter { $0.level == 1 }.count
            return (true, "\(bad) problem(s), \(warn) warning(s)\(more(all.count)); → names this tool's next action", pageOf(all))
        case "cost":
            let c = Spans.workCost(try work()), t = c["total"]
            func row(_ r: JSON, _ k: String) -> String {
                "\(r[k].s)\t\(r["runs"].int)\t\(r["fresh"].int)\t\(r["cached"].int)\t\(r["output"].int)\t\(r["usd"].isNull ? "-" : String(format: "%.2f", r["usd"].dbl))"
            }
            let all = ["by node\truns\tfresh\tcached\toutput\tusd"] + c["by_node"].arr.map { row($0, "node") }
                + ["by model"] + c["by_model"].arr.map { row($0, "model") } + ["by round"] + c["by_round"].arr.map { row($0, "round") }
            return (true, "work \(a["work"].int): \(t["fresh"].int) fresh, \(t["cached"].int) cached, \(t["output"].int) output tokens in \(t["runs"].int) agent runs"
                    + (t["usd"].isNull ? "" : String(format: ", $%.2f reported", t["usd"].dbl)) + more(all.count), pageOf(all))
        case "schema":
            let all = try tables().map { "\($0.name) (\($0.rows)): \($0.cols.map { $0.split(separator: " ").first.map(String.init) ?? $0 }.joined(separator: ", "))" }
            return (true, "\(all.count) tables; times are Unix seconds, JSON is TEXT (json_extract)\(more(all.count))", pageOf(all).map { flat($0, 300) })
        case "sql":
            guard !a["query"].s.trimmed.isEmpty else { throw StudioError.value("query is required: one SELECT") }
            let r = try sql(a["query"].s, offset: off)
            let span = r.rows.isEmpty ? "no rows" : "rows \(off + 1)-\(off + r.rows.count)\(r.more ? "; offset \(off + r.rows.count) for more" : "")"
            return (true, "\(span) · \(r.cols.joined(separator: "\t"))", r.rows)
        case "logs":
            let all = recentLogs().map { n -> String in
                let p = Files.join(logDir(), n)
                return "\(n)  \(Files.size(p) >> 10) KB  \(fmtTime(Files.mtime(p), "MM-dd HH:mm"))"
            }
            return (true, "\(all.count) logs, newest first (also work:N, evidence:ID)\(more(all.count))", pageOf(all))
        case "log":
            let (_, all) = try file()
            let line = a["line"].int, start = line > 0 ? min(line - 1, all.count) : max(0, all.count - page - off)
            let slice = all[start..<min(all.count, start + page)]
            return (true, "\(a["file"].s): lines \(start + 1)-\(start + slice.count) of \(all.count)", slice.map { flat(scrub($0)) })
        case "grep":
            guard let re = try? NSRegularExpression(pattern: a["pattern"].s, options: [.caseInsensitive]), !a["pattern"].s.isEmpty else {
                throw StudioError.value("pattern must be a regular expression")
            }
            let (_, all) = try file()
            let hits = all.enumerated().filter { re.firstMatch(in: $0.element, range: NSRange(location: 0, length: ($0.element as NSString).length)) != nil }
            let shown = Array(hits.dropLast(off).suffix(page))
            return (true, "\(hits.count) matching line(s) in \(a["file"].s), showing the last\(off > 0 ? " before offset \(off)" : "")",
                    shown.map { "\($0.offset + 1): \(flat(scrub($0.element)))" })
        case "trace":
            let w = try work(), all = try Spans.tree(w)
            return (true, "\(all.count) spans for work #\(w)\(more(all.count))", pageOf(all).map { flat(scrub($0), 300) })
        case "diagnose":
            let r = try AppState.diagnose(try work()), pv = r["providers"]
            let providers = pv.obj.keys.sorted().map { p -> String in "\(p) " + (pv[p]["eligible"].truthy ? "ok" : pv[p]["reason"].s) }
            var out = r["verdict"].strings
            out.append("state \(r["state"].s), wait \(r["wait"].s), attempts \(r["attempts"].int); scheduler \(r["scheduler"].s)")
            out.append("repo lease \(r["repo_lease"].s); providers \(providers.joined(separator: ", "))")
            out += r["trail"].strings.suffix(10)
            return (true, "work #\(r["work"].int) in \(r["app"].s)", out.map { flat(scrub($0), 300) })
        case "disk":
            let d = disk(), all = d["rows"].arr.map { "\($0["mb"].int) MB  \($0["name"].s)\($0["studio"].truthy ? "" : " (outside the studio)"): \($0["what"].s)" }
            return (true, "\(d["free_gb"].int) GB free; what uses space, largest first\(more(all.count))", pageOf(all))
        default:
            throw StudioError.value("action must be one of: \(actions.joined(separator: ", "))")
        }
    }
}

extension CLI {
    static func diag(_ a: Args, _ o: inout Out) throws {
        let p = a.pos, act = p[0].lowercased(), off = try a.int("offset") ?? 0, line = try a.int("line") ?? 0
        var j: JSON = ["offset": J(off), "line": J(line)]
        switch act {
        case "sql": j["query"] = J(p.dropFirst().joined(separator: " "))
        case "log": j["file"] = J(p.count > 1 ? p[1] : "")
        case "grep": j["file"] = J(p.count > 1 ? p[1] : ""); j["pattern"] = J(p.dropFirst(2).joined(separator: " "))
        case "trace", "diagnose", "cost": j["work"] = J(Int(p.count > 1 ? p[1] : "") ?? 0)
        default: break
        }
        let r = try Diag.run(act, j)
        o.set(r.ok, r.head, r.lines)
    }

    static func bench(_ a: Args, _ o: inout Out) throws {
        let p = a.pos
        switch p[0] {
        case "start":
            guard p.count == 3, let mode = a["mode"] else { throw StudioError.value("usage: studio bench start PROJECT TASK --mode studio|single [--provider P]") }
            let r = try Bench.start(project: p[1], task: p[2], mode: mode, provider: a["provider"])
            o.set(r["state"].s != "failed", "bench \(r["id"].s): \(r["task"].s) via \(mode)" + (r["work"].isNull ? ", \(r["fresh"].int) fresh tokens in \(r["wall_s"].int)s"
                                                                     : " queued as work #\(r["work"].int); `studio bench report` once it finishes"))
        case "report": let t = try Bench.report(); o.set(true, "\(t.count - 1) row(s); results in \(Bench.resultsPath())", t)
        case "mark":
            guard p.count == 3 else { throw StudioError.value("usage: studio bench mark RUN held|broke") }
            try Bench.mark(p[1], p[2]); o.set(true, "bench \(p[1]) marked \(p[2])")
        case "tasks": o.set(true, "edit \(Bench.tasksPath()) once for your app, then keep it fixed", (try Bench.tasks()).dump(indent: 1).lines)
        default: throw StudioError.value("bench: start | report | mark | tasks")
        }
    }

    static func dump(_ a: Args, _ o: inout Out) throws {
        let d = try RunDump.make(a.pos.first.flatMap { Int($0) })
        o.set(true, d, RunDump.summary(d) + [RunDump.prompt(d)])
    }

    static func replay(_ a: Args, _ o: inout Out) throws {
        guard let w = Int(a.pos[1]) else { throw StudioError.value("WORK_ID must be a number") }
        let r = try Replay.run(bundle: a.pos[0], work: w, fromStart: a.has("from-start"), ticks: try a.int("ticks") ?? 40)
        o.set(r.ok, r.head, r.lines)
    }
}
