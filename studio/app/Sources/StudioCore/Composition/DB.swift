// The studio's SQLite state: schema, hash-chained audit log, expiring leases, key-value settings, project and work rows.
// The schema is the one the Python engine used, so an existing studio.db keeps working. `wf` (workflow checkpoints) is new.
// Connections, queries and transactions are SwilChainStore's SQLiteDatabase (`Wiring.store`); DB forwards to it.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
import Foundation

/// A connection opened and prepared like every DB connection (AdaptiveTests opens one to rerun the migration).
typealias Conn = SQLiteConnection

extension SQLiteConnection {
    convenience init(path: String) throws { try self.init(path: path, prepare: DB.prepare) }
}

public enum DB {
    static let schema = """
    CREATE TABLE IF NOT EXISTS projects(
      slug TEXT PRIMARY KEY, name TEXT, repo TEXT, kind TEXT, platforms TEXT, bundle_id TEXT, state TEXT DEFAULT 'active',
      workdir TEXT, workspace TEXT, chats TEXT DEFAULT '{}', policy TEXT DEFAULT '{}', created REAL, updated REAL, served REAL DEFAULT 0);
    CREATE TABLE IF NOT EXISTS work(
      id INTEGER PRIMARY KEY AUTOINCREMENT, project TEXT, kind TEXT, title TEXT, payload TEXT DEFAULT '{}', state TEXT DEFAULT 'queued',
      priority INTEGER DEFAULT 0, stage TEXT DEFAULT '', last_result TEXT DEFAULT '', next_action TEXT DEFAULT '', blocker TEXT DEFAULT '',
      attempts INTEGER DEFAULT 0, not_before REAL DEFAULT 0, created REAL, updated REAL);
    CREATE TABLE IF NOT EXISTS steps(
      id INTEGER PRIMARY KEY AUTOINCREMENT, work_id INTEGER, project TEXT, node TEXT, role TEXT, provider TEXT, model TEXT, session_id TEXT,
      state TEXT, started REAL, ended REAL, tokens TEXT DEFAULT '{}', cost_usd REAL, summary TEXT DEFAULT '', key TEXT, result TEXT);
    CREATE TABLE IF NOT EXISTS routing(
      id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, work_id INTEGER, project TEXT, node TEXT, inputs TEXT, specialist TEXT, provider TEXT,
      model TEXT, reason TEXT, scores TEXT, second_of INTEGER, outcome TEXT DEFAULT 'pending', outcome_detail TEXT DEFAULT '');
    CREATE TABLE IF NOT EXISTS evidence(
      id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, project TEXT, work_id INTEGER, kind TEXT, check_name TEXT, target TEXT, sdk TEXT, os TEXT,
      device TEXT, result TEXT, summary TEXT, log_path TEXT, commit_sha TEXT, detail TEXT DEFAULT '{}');
    CREATE TABLE IF NOT EXISTS approvals(
      id TEXT PRIMARY KEY, project TEXT, work_id INTEGER, action TEXT, scope TEXT, digest TEXT, code_hash TEXT, state TEXT DEFAULT 'pending',
      urgency TEXT DEFAULT 'normal', summary TEXT, evidence TEXT, recommended TEXT, defer_consequence TEXT, requested REAL, expires REAL,
      decided REAL, decided_by TEXT, decision_channel TEXT, default_action TEXT DEFAULT '');
    CREATE TABLE IF NOT EXISTS notifications(
      id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, channel TEXT, urgency TEXT, project TEXT, subject TEXT, body TEXT, approval_id TEXT,
      state TEXT DEFAULT 'queued', sent REAL, ref TEXT DEFAULT '');
    CREATE TABLE IF NOT EXISTS audit(
      seq INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, actor TEXT, event TEXT, project TEXT, work_id INTEGER, ref TEXT, data TEXT,
      prev_hash TEXT, hash TEXT);
    CREATE TABLE IF NOT EXISTS leases(resource TEXT PRIMARY KEY, holder TEXT, acquired REAL, expires REAL);
    CREATE TABLE IF NOT EXISTS quota(
      id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, pool TEXT, win TEXT, used_pct REAL, resets_at REAL, label TEXT, source TEXT, plan TEXT,
      detail TEXT DEFAULT '{}');
    CREATE TABLE IF NOT EXISTS external_actions(
      key TEXT PRIMARY KEY, project TEXT, action TEXT, state TEXT, attempts INTEGER DEFAULT 0, request TEXT, response TEXT DEFAULT '{}',
      created REAL, updated REAL);
    CREATE TABLE IF NOT EXISTS decisions(
      id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, project TEXT, work_id INTEGER, kind TEXT, title TEXT, status TEXT, path TEXT,
      commit_sha TEXT, data TEXT);
    CREATE TABLE IF NOT EXISTS failures(
      id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, project TEXT, work_id INTEGER, check_name TEXT, symptoms TEXT, attempts TEXT DEFAULT '[]',
      verification TEXT DEFAULT '', next_action TEXT DEFAULT '', state TEXT DEFAULT 'open');
    CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT);
    CREATE TABLE IF NOT EXISTS prefs(project TEXT DEFAULT '', key TEXT, value TEXT, updated REAL, PRIMARY KEY(project, key));
    CREATE TABLE IF NOT EXISTS decision_features(
      id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, work_id INTEGER, project TEXT, stage TEXT, schema_version TEXT,
      policy_version TEXT, features TEXT, redacted INTEGER DEFAULT 1);
    CREATE TABLE IF NOT EXISTS decision_predictions(
      id INTEGER PRIMARY KEY AUTOINCREMENT, feature_id INTEGER, route_id INTEGER, action TEXT, p_verified REAL, token_p50 REAL, token_p90 REAL,
      wall_p50 REAL, wall_p90 REAL, p_owner REAL, utility REAL, confidence REAL, selected INTEGER DEFAULT 0,
      shadow INTEGER DEFAULT 1, policy_version TEXT, outcome TEXT DEFAULT 'pending');
    CREATE TABLE IF NOT EXISTS criterion_outcomes(
      id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, work_id INTEGER, project TEXT, commit_sha TEXT, criterion_id TEXT,
      criterion_hash TEXT, state TEXT, automated INTEGER, device INTEGER, owner INTEGER, regressed_7d INTEGER,
      evidence TEXT, policy_version TEXT);
    CREATE TABLE IF NOT EXISTS model_runs(
      id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, name TEXT, schema_version TEXT, data_cutoff REAL, samples INTEGER,
      split TEXT, metrics TEXT, calibration TEXT, artifact_checksum TEXT, policy_version TEXT, state TEXT);
    CREATE TABLE IF NOT EXISTS context_selections(
      id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, work_id INTEGER, project TEXT, criterion_hash TEXT, cache_key TEXT,
      candidate TEXT, selected_rank INTEGER, token_count INTEGER, outcome TEXT DEFAULT 'pending', policy_version TEXT);
    CREATE TABLE IF NOT EXISTS board(
      id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, project TEXT, work_id INTEGER, node TEXT, provider TEXT, kind TEXT, file TEXT,
      lines TEXT, blob TEXT, text TEXT);
    CREATE TABLE IF NOT EXISTS deliveries(
      id INTEGER PRIMARY KEY AUTOINCREMENT, project TEXT, issue INTEGER, work_id INTEGER, title TEXT DEFAULT '', state TEXT, branch TEXT,
      head TEXT DEFAULT '', pr INTEGER, url TEXT DEFAULT '', rounds INTEGER DEFAULT 0, followup INTEGER, approval TEXT DEFAULT '',
      merged TEXT DEFAULT '', note TEXT DEFAULT '', label TEXT DEFAULT '', heard TEXT DEFAULT '', green TEXT DEFAULT '',
      start TEXT DEFAULT '', built TEXT DEFAULT '', seen TEXT DEFAULT '', told TEXT DEFAULT '', asked INTEGER DEFAULT 0, onto TEXT DEFAULT '', undo TEXT DEFAULT '', fails INTEGER DEFAULT 0,
      waited REAL DEFAULT 0, pushed REAL, created REAL, updated REAL, since REAL);
    CREATE INDEX IF NOT EXISTS deliveries_project ON deliveries(project, state);
    CREATE INDEX IF NOT EXISTS deliveries_work ON deliveries(work_id);
    CREATE INDEX IF NOT EXISTS board_project ON board(project, id);
    CREATE INDEX IF NOT EXISTS work_state ON work(state, not_before);
    CREATE INDEX IF NOT EXISTS quota_pool ON quota(pool, win, ts);
    CREATE INDEX IF NOT EXISTS decision_features_work ON decision_features(work_id, id);
    CREATE INDEX IF NOT EXISTS decision_predictions_feature ON decision_predictions(feature_id, id);
    CREATE INDEX IF NOT EXISTS criterion_outcomes_work ON criterion_outcomes(work_id, id);
    """ + "\n" + SQLiteRetriever.ddl          // rag_docs, rag_fts, rag_vec
        + "\n" + SQLiteTracer.ddl + "\nCREATE INDEX IF NOT EXISTS spans_started ON spans(started);\n" + SQLiteCheckpointer.ddl   // spans (+ index), wf

    static let secretKey = Redactor.standard.keys
    static let secretVal = Redactor.standard.values

    /// Run on every new connection: owner-only data folder, the schema, columns added later, and the adaptive label migration.
    static func prepare(_ c: SQLiteConnection) throws {
        if c.path == Config.dbPath() { Security.hardenHome() }                                     // owner-only data folder and database
        guard c.exec(schema) else { throw StudioError.runtime(damage(c.errorMessage) ?? "schema: \(c.errorMessage)") }
        c.exec("ALTER TABLE steps ADD COLUMN effort TEXT DEFAULT ''")                              // added later; fails harmlessly once present
        c.exec("ALTER TABLE decision_predictions ADD COLUMN route_id INTEGER")                     // adaptive-v1: link delayed route labels
        // Earlier versions attached the chosen route's result to every shadow candidate.
        guard c.exec("BEGIN IMMEDIATE; UPDATE decision_predictions SET outcome='pending' WHERE selected=0 AND outcome!='pending' AND NOT EXISTS (SELECT 1 FROM kv WHERE key='adaptive_selected_labels_v1'); INSERT OR IGNORE INTO kv(key,value) VALUES('adaptive_selected_labels_v1','true'); COMMIT;") else {
            c.exec("ROLLBACK")
            throw StudioError.runtime("adaptive label migration failed")
        }
    }

    /// What to do when SQLite says that the file itself is broken, else nil. The studio cannot put a copy back into it; the script can.
    static func damage(_ why: String) -> String? {
        guard why.contains("not a database") || why.contains("malformed") else { return nil }
        let script = Files.join(Config.gsHome(), "backups", "restore_app.sh")
        return "studio.db is damaged (\(why)). To put a saved copy back, quit Game Studio and run in Terminal: \(script) list, then again with NAME --data instead of list"
    }

    static func bind(_ st: OpaquePointer?, _ args: [JSONable?], from: Int32 = 1) { SQLiteDatabase.bind(st, args, from: from) }

    /// Run a statement whose first parameter is a BLOB (the rest are `args`).
    static func blobPut(_ sql: String, _ blob: Data, _ args: JSONable?...) throws { try Wiring.store.blobPut(sql, blob, args: args) }

    /// Visit rows of (integer, BLOB) without copying the BLOB; the bytes are valid only inside `each`.
    static func blobScan(_ sql: String, _ args: [JSONable?], _ each: (Int, UnsafeRawBufferPointer) -> Void) throws {
        try Wiring.store.blobScan(sql, args, each)
    }

    static func run(_ sql: String, _ args: [JSONable?]) throws -> ([JSON], Exec) { try Wiring.store.run(sql, args) }

    public static func q(_ sql: String, _ args: JSONable?...) throws -> [JSON] { try run(sql, args).0 }
    public static func q(_ sql: String, args: [JSONable?]) throws -> [JSON] { try run(sql, args).0 }
    public static func one(_ sql: String, _ args: JSONable?...) throws -> JSON? { try run(sql, args).0.first }
    @discardableResult
    public static func x(_ sql: String, _ args: JSONable?...) throws -> Exec { try run(sql, args).1 }
    @discardableResult
    public static func x(_ sql: String, args: [JSONable?]) throws -> Exec { try run(sql, args).1 }

    /// Re-entrant write transaction (BEGIN IMMEDIATE serialises writers across threads and processes).
    public static func tx<T>(_ body: () throws -> T) throws -> T { try Wiring.store.tx(body) }

    public static func kvGet(_ key: String) throws -> JSON { try Wiring.store.get(key) }

    public static func kvSet(_ key: String, _ value: JSON) throws { try Wiring.store.set(key, value) }

    /// Read, change and write one stored value in a single write transaction; `edit` gets {} when there is none. For state that several
    /// processes change (the app, the CLI, the remote server, the phone service): writing back a copy read earlier undoes their changes.
    @discardableResult
    static func kvChange<T>(_ key: String, _ edit: (inout JSON) throws -> T) throws -> T {
        try tx {
            let stored = try kvGet(key), before: JSON = stored.isNull ? [:] : stored
            var value = before
            let result = try edit(&value)
            if value != before { try kvSet(key, value) }
            return result
        }
    }

    /// Mask secrets before anything is written to the audit log, notifications or the knowledge index.
    public static func redact(_ v: JSON, key: String = "") -> JSON { Redactor.standard.redact(v, key: key) }

    public static func redact(_ s: String) -> String { Redactor.standard.redact(s) }

    private static func auditBody(_ ts: JSON, _ actor: JSON, _ event: JSON, _ project: JSON, _ work: JSON, _ ref: JSON, _ data: JSON) -> String {
        JSON.object(["ts": ts, "actor": actor, "event": event, "project": project, "work": work, "ref": ref, "data": data]).dump()
    }

    /// Append one event to the tamper-evident audit chain and return its sequence number.
    @discardableResult
    public static func audit(_ event: String, actor: String = "studio", project: String? = nil, work: Int? = nil, ref: String? = nil,
                             _ data: JSON = [:]) throws -> Int {
        try tx {
            let prev = try one("SELECT hash FROM audit ORDER BY seq DESC LIMIT 1")?["hash"].str ?? String(repeating: "0", count: 64)
            let ts = now(), red = redact(data)
            let h = sha256Hex(prev + auditBody(.double(ts), .string(actor), .string(event), J(project), J(work), J(ref), red))
            return try x("INSERT INTO audit(ts,actor,event,project,work_id,ref,data,prev_hash,hash) VALUES(?,?,?,?,?,?,?,?,?)",
                         ts, actor, event, project, work, ref, red.dump(), prev, h).lastRowId
        }
    }

    /// Recompute the chain. Returns (ok, rows verified, first bad seq).
    public static func auditVerify() throws -> (ok: Bool, rows: Int, bad: Int?) {
        var prev = String(repeating: "0", count: 64), n = 0
        for r in try q("SELECT * FROM audit ORDER BY seq") {
            let body = auditBody(r["ts"], r["actor"], r["event"], r["project"], r["work_id"], r["ref"], JSON.parse(r["data"].str) ?? [:])
            if r["prev_hash"].s != prev || sha256Hex(prev + body) != r["hash"].s { return (false, n, r["seq"].int) }
            prev = r["hash"].s
            n += 1
        }
        return (true, n, nil)
    }

    /// Take or renew an expiring lease. False when another holder still has it.
    public static func leaseAcquire(_ resource: String, _ holder: String, ttl: Double? = nil) throws -> Bool {
        let ttl = ttl ?? Config.get("lease_ttl_s").dbl
        return try tx {
            if let r = try one("SELECT holder, expires FROM leases WHERE resource=?", resource), r["expires"].dbl > now(), r["holder"].s != holder {
                return false
            }
            try x("INSERT INTO leases(resource,holder,acquired,expires) VALUES(?,?,?,?) ON CONFLICT(resource) DO UPDATE SET "
                + "holder=excluded.holder, acquired=excluded.acquired, expires=excluded.expires", resource, holder, now(), now() + ttl)
            return true
        }
    }

    public static func leaseRelease(_ resource: String, _ holder: String) throws {
        try x("DELETE FROM leases WHERE resource=? AND holder=?", resource, holder)
    }

    /// Drop expired leases and return them so the caller can audit them.
    public static func leasesExpire() throws -> [JSON] {
        try tx {
            let rows = try q("SELECT * FROM leases WHERE expires<=?", now())
            try x("DELETE FROM leases WHERE expires<=?", now())
            return rows
        }
    }

    /// Project row with `platforms`, `chats` and `policy` parsed.
    public static func project(_ slug: String?) throws -> JSON? {
        guard let slug = slug, var p = try one("SELECT * FROM projects WHERE slug=?", slug) else { return nil }
        p["platforms"] = JSON.parse(p["platforms"].str) ?? []
        p["chats"] = JSON.parse(p["chats"].str) ?? [:]
        p["policy"] = JSON.parse(p["policy"].str) ?? [:]
        return p
    }

    /// Work row with `payload` parsed.
    public static func work(_ id: Int) throws -> JSON? {
        guard var w = try one("SELECT * FROM work WHERE id=?", id) else { return nil }
        w["payload"] = JSON.parse(w["payload"].str) ?? [:]
        return w
    }

    public static func workSet(_ id: Int, _ fields: [String: JSONable?]) throws {
        var f = fields
        f["updated"] = now()
        let keys = Array(f.keys)
        try x("UPDATE work SET \(keys.map { $0 + "=?" }.joined(separator: ", ")) WHERE id=?", args: keys.map { f[$0]! } + [id])
    }
}

/// The studio's audit chain as a framework Auditor: `run` is the work id and `scope` the project.
struct StudioAuditor: SyncAuditor {
    func record(_ event: String, actor: String, scope: String?, run: Int?, ref: String?, _ data: JSON) throws {
        try DB.audit(event, actor: actor, project: scope, work: run, ref: ref, data)
    }
}

// async main API
extension StudioAuditor {
    func record(_ event: String, actor: String, scope: String?, run: Int?, ref: String?, _ data: JSON) async throws {
        try await Blocking.run { try self.record(event, actor: actor, scope: scope, run: run, ref: ref, data) }
    }
}
