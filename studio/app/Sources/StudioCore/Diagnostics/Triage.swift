// The live triage: what stops work or puts something at risk now, worst first, each with what to do; and the few repairs that one click does.
// Failures that only cost time are patterns (Patterns.swift), where the time goes is in WorkTime.swift.
@_spi(Internal) import SwilChainCore
import Foundation

extension Diag {
    public struct Finding {
        /// Names the kind of finding, for its button, for tests and for whoever reads two triages side by side.
        public let id: String
        public let level: Int                 // 0 problem: work stops or something is at risk, 1 warning, 2 fine
        public let title: String
        public var detail: [String] = []
        /// What to do about it, in a sentence. Every problem and warning has one.
        public var todo = ""
        /// The repair that `Diag.fix` does, or "".
        public var fix = ""
        public var dig = ""
        public var works: [Int] = []

        init(_ id: String, _ level: Int, _ title: String, detail: [String] = [], todo: String = "", fix: String = "", dig: String = "", works: [Int] = []) {
            self.id = id; self.level = level; self.title = title; self.detail = detail; self.todo = todo; self.fix = fix; self.dig = dig; self.works = works
        }

        var mark: String { ["✗", "!", "✓"][level] }
        /// The query to run next when the live triage names one (`sql: …`).
        public var query: String? { dig.hasPrefix("sql: ") ? String(dig.dropFirst(5)) : nil }
        public var json: JSON {
            ["id": J(id), "level": J(["problem", "warning", "ok"][level]), "title": J(title), "detail": J(detail), "todo": J(todo), "fix": J(fix),
             "dig": J(dig), "query": J(query ?? ""), "works": J(works)]
        }
        private var next: [String] { (todo.isEmpty ? [] : ["    do: \(todo)"]) + (dig.isEmpty ? [] : ["    → \(dig)"]) }
        public var lines: [String] { ["\(mark) \(title)"] + detail.map { "    \($0)" } + next }
        var short: [String] { ["\(mark) \(title)"] + (level < 2 ? detail.prefix(level == 0 ? 1 : 3).map { "    \($0)" } + next : []) }
    }

    /// The first line of the page and of whoever reports about it.
    static func headline(_ f: [Finding]) -> (title: String, more: String, level: Int) { headline(problems: f.filter { $0.level == 0 }.count, warnings: f.filter { $0.level == 1 }.count) }
    public static func headline(problems bad: Int, warnings care: Int) -> (title: String, more: String, level: Int) {
        let look = care == 0 ? "" : care == 1 ? "1 thing to look at" : "\(care) things to look at"
        return bad > 0 ? ("\(bad) problem\(bad == 1 ? " needs" : "s need") you", look, 0) : ("Nothing is stopping work", look, care > 0 ? 1 : 2)
    }

    static func count(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(n) \(n == 1 ? one : many ?? one + "s")" }

    /// Why the scheduler stopped, without the JSON around it.
    static func why(_ data: String) -> String {
        guard let d = JSON.parse(data), !d.obj.isEmpty else { return flat(scrub(data), 120) }
        return flat(scrub(firstNonEmpty(d["why"].s, d["error"].s, data)), 120)
    }

    /// Whether a line reports an error. "0 failed" and "no errors" say the opposite.
    public static func isError(_ line: String) -> Bool { errLine.test(fine.sub(line, "")) }
    private static let errLine = Rx("\\b(errors?|fatal|panic|exception|traceback|crash(ed)?|failed|failures?)\\b", ci: true)
    private static let fine = Rx("\\b(0|no|without( an?)?) (unexpected )?(errors?|failures?|failed|exceptions?|crash(es)?)\\b", ci: true)

    /// What looks wrong now, worst first, each with what to do and where to dig: in a bundle (`bundle`) its files and `sqlite3 studio.db`, live this tool's actions.
    public static func triage(bundle: Bool = false) throws -> [Finding] {
        let db: Handle
        do { db = try Handle(Config.dbPath()) } catch {
            return [Finding("database", 0, DB.damage("\(error)") ?? "The studio database cannot be read: \(error)", todo: "Restore it from a restore point, or move the damaged file away: the studio then begins a new one.")]
        }
        let t = now(), day = 86400.0
        func q(_ sql: String, _ args: JSONable?...) -> [JSON] { db.objects(sql, args) }
        func sql(_ s: String) -> String { bundle ? "sqlite3 studio.db \"\(s)\"" : "sql: \(s)" }
        func work(_ id: Int) -> String { bundle ? "works/\(id)/ (trace.txt, diagnose.json, activity.log)" : "trace \(id); diagnose \(id)" }
        func ago(_ ts: Double) -> String { dur(t - ts) + " ago" }
        func ids(_ rows: [JSON], _ k: String = "id") -> [Int] { rows.map { $0[k].int } }
        func list(_ v: [Int]) -> String { v.map(String.init).joined(separator: ",") }
        var f: [Finding] = []
        if let damage = Config.damage() { f.append(Finding("settings", 0, damage, todo: "Repair or remove the file it names. No work starts before that.")) }

        // scheduler, pause, runnable work nobody starts
        let sched = Scheduler.isRunning(), paused = (JSON.parse(q("SELECT value FROM kv WHERE key='paused_all'").first?["value"].str) ?? .null).truthy
        let running = ids(q("SELECT id FROM work WHERE state='running'"))
        if !running.isEmpty && !sched {
            f.append(Finding("dead-run", 0, "\(count(running.count, "work item")) marked as running, but nothing runs: the run died",
                             todo: "Start the studio: it goes on from the last checkpoint.", fix: "start", dig: sql("SELECT id, project, stage, updated FROM work WHERE state='running'"), works: running))
        }
        if paused { f.append(Finding("paused", 1, "Everything is paused: no work starts", todo: "Resume when you want work to go on.", fix: "resume")) }
        let waiting = q("SELECT COUNT(*) n FROM work w JOIN projects p ON p.slug=w.project WHERE w.state IN ('queued','waiting_quota') AND p.state='active'").first?["n"].int ?? 0
        let exit = q("SELECT ts, data FROM audit WHERE event='scheduler.exit' ORDER BY seq DESC LIMIT 1").first
        let stopped = exit.map { "last stopped \(ago($0["ts"].dbl)): \(why($0["data"].s))" } ?? "it has not run yet"
        f.append(Finding("scheduler", sched || waiting == 0 || paused ? 2 : 1,
                         sched ? "The studio is at work" : waiting > 0 ? "\(count(waiting, "item")) waiting, but the studio is not running (\(stopped))" : "Nothing is waiting to run (\(stopped))",
                         todo: sched || waiting == 0 ? "" : "Start the studio.", fix: sched || waiting == 0 || paused ? "" : "start"))
        let due = q("SELECT w.id FROM work w JOIN projects p ON p.slug=w.project WHERE w.state IN ('queued','waiting_quota') AND p.state='active' "
            + "AND w.not_before<=? AND MAX(w.not_before, w.updated)<? ORDER BY w.id", t, t - 900)
        if !due.isEmpty && !paused {
            f.append(Finding("not-started", sched ? 0 : 1, "\(count(due.count, "item")) could run for over 15 min but did not start" + (sched ? ", although the studio runs" : ""),
                             todo: sched ? "Open the item: its diagnosis names what holds it. If it is nothing, quit the studio and start it again." : "Start the studio.", fix: sched ? "" : "start",
                             dig: bundle ? "works/N/diagnose.json" : "diagnose N", works: ids(due)))
        }

        // providers that cannot start work, and quota waits that look stale
        var blocked: [String] = [], free: [String] = []
        for p in Providers.names() {
            let s = (try? Quota.providerState(p)) ?? [:]
            if s["eligible"].truthy { free.append(p) } else { blocked.append("\(p): \(s["reason"].s)" + (s["until"].isNull ? "" : " until \(AppState.when(s["until"].dbl))")) }
        }
        if free.isEmpty && !blocked.isEmpty {
            f.append(Finding("no-provider", waiting > 0 ? 0 : 1, "No provider can start work now", detail: blocked,
                             todo: "Wait for the reset, or lower the reserve on the Usage page. If a number looks old, read the usage again.", fix: "usage", dig: sql("SELECT pool, win, used_pct, resets_at, label, source, ts FROM quota ORDER BY id DESC LIMIT 10")))
        }
        let quotaWait = q("SELECT id FROM work WHERE state='waiting_quota' AND not_before>?", t)
        if !quotaWait.isEmpty && !free.isEmpty {
            f.append(Finding("stale-wait", 1, "\(count(quotaWait.count, "item")) waiting for quota although \(free.joined(separator: " and ")) can start now",
                             todo: "Read the usage again: that ends the wait.", fix: "usage", dig: bundle ? "works/N/diagnose.json" : "diagnose N", works: ids(quotaWait)))
        }

        // failures that keep happening and need somebody (Patterns): they cost time, but stop nothing
        // A bundle is for somebody who cannot open the page: it names the single incidents, too.
        var patterns: [Patterns.Pattern] = []
        do { patterns = try Patterns.find(db: db) } catch {
            f.append(Finding("patterns-unread", 1, "The records of failures could not be read", detail: ["\(error)".cut(200)], todo: "Check again. If it stays, look at the database check below.", dig: sql("PRAGMA quick_check")))
        }
        let repeats = patterns.filter { bundle ? $0.cause.needsFix : $0.attention }
        if !repeats.isEmpty {
            f.append(Finding("patterns", 1, bundle ? "\(count(repeats.count, "failure")) that somebody has to fix" : "\(count(repeats.count, "failure")) keep\(repeats.count == 1 ? "s" : "") happening",
                             detail: repeats.prefix(5).map { "\($0.count)× \($0.title), last \(ago($0.last))" + (bundle ? ": " + ($0.examples.first?["error"].s ?? "").cut(160) : "") },
                             todo: "Open Patterns: each says what it means and gives you a brief for an agent.", dig: bundle ? "sqlite3 studio.db (table spans, ok=0)" : "patterns; brief ID",
                             works: Array(Set(repeats.flatMap(\.works)).sorted().suffix(3))))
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
                f.append(Finding("slow-\(s["id"].int)", 0, "Work #\(s["work_id"].int): \(s["kind"].s) \(Patterns.bare(s["name"].s).cut(60)) has run for \(dur(age))" + (usual > 0 ? ", usually \(dur(usual))" : ""),
                                 todo: "Look at its activity log. If nothing moves, pause the item and resume it: it goes on from the last checkpoint.", dig: work(s["work_id"].int), works: [s["work_id"].int]))
            }
        }
        let orphans = open.filter { $0["wstate"].s != "running" && ($0["kind"].s != "work" || ["done", "failed", "cancelled", ""].contains($0["wstate"].s)) }
        if !orphans.isEmpty {
            f.append(Finding("open-spans", 1, "\(count(orphans.count, "record")) never closed although the work ended",
                             detail: orphans.prefix(3).map { "\($0["kind"].s) \($0["name"].s.cut(50)) of work #\($0["work_id"].int) (\(firstNonEmpty($0["wstate"].s, "no work row"))), opened \(ago($0["started"].dbl))" },
                             todo: "A run was cut off. Close them, or traces show them as running for ever.", fix: "spans",
                             dig: sql("SELECT id, work_id, kind, name, started FROM spans WHERE id IN (\(list(ids(Array(orphans.prefix(50))))))"),
                             works: Array(Set(ids(orphans, "work_id")).sorted().suffix(3))))
        }

        // leases, approvals, notifications, external actions, failure records
        for l in q("SELECT l.resource, l.holder, l.expires, w.id wid, w.state FROM leases l LEFT JOIN work w ON l.holder='work:' || w.id") {
            if l["expires"].dbl <= t {
                f.append(Finding("lease-\(l["resource"].s)", 2, "Expired lease \(l["resource"].s) (\(l["holder"].s)): the next round clears it"))
            } else if !l["wid"].isNull && l["state"].s != "running" {
                f.append(Finding("lease-\(l["resource"].s)", 0, "\(l["resource"].s) is held by work #\(l["wid"].int), which is \(l["state"].s), until \(AppState.when(l["expires"].dbl)): the app's other work cannot start",
                                 todo: "It ends by itself at that time. To go on now, pause and resume that item.", dig: sql("SELECT * FROM leases"), works: [l["wid"].int]))
            }
        }
        let late = q("SELECT id, work_id, action, expires FROM approvals WHERE state='pending' AND expires>0 AND expires<? ORDER BY expires", t)
        if !late.isEmpty {
            f.append(Finding("late-approvals", 0, "\(count(late.count, "approval")) past their deadline, and the default was not applied",
                             detail: late.prefix(3).map { "\($0["id"].s) \($0["action"].s) for work #\($0["work_id"].int), due \(ago($0["expires"].dbl))" },
                             todo: "Answer them on Home, or start the studio: its next round applies the default.",
                             dig: sql("SELECT id, project, work_id, action, expires, default_action FROM approvals WHERE state='pending' ORDER BY expires"), works: ids(late, "work_id")))
        }
        let stale = q("SELECT COUNT(*) n, MIN(ts) first FROM notifications WHERE state='queued' AND ts<?", t - max(600, Config.get("batch_interval_s").dbl + 600)).first
        if let n = stale?["n"].int, n > 0 {
            f.append(Finding("notifications", 1, "\(count(n, "message")) to you not sent, the oldest from \(ago(stale!["first"].dbl))",
                             todo: "Check the channel under Phone chat. They go out with the next round.", dig: sql("SELECT id, ts, channel, urgency, subject, state FROM notifications WHERE state='queued' ORDER BY id")))
        }
        let ext = q("SELECT key, action, state, attempts, updated FROM external_actions WHERE state='ambiguous' OR (state='attempting' AND updated<?)", t - 1800)
        if !ext.isEmpty {
            f.append(Finding("external", 0, "\(count(ext.count, "upload or submission", "uploads or submissions")) may or may not have happened",
                             detail: ext.prefix(3).map { "\($0["action"].s) \($0["state"].s) after \($0["attempts"].int) attempt(s), \(ago($0["updated"].dbl))" },
                             todo: "Look in App Store Connect before you try again, or it may be sent twice.",
                             dig: sql("SELECT * FROM external_actions WHERE state IN ('ambiguous','attempting')")))
        }
        let open2 = q("SELECT f.id, f.work_id, f.check_name, f.symptoms, COALESCE(w.state,'') state FROM failures f LEFT JOIN work w ON w.id=f.work_id WHERE f.state='open' "
            + "AND f.project NOT IN (SELECT slug FROM projects WHERE state='deleted') ORDER BY f.id DESC")
        let live = open2.filter { ["queued", "running", "waiting_quota"].contains($0["state"].s) }, shown = live.isEmpty ? open2 : live
        if !open2.isEmpty {
            let asks = open2.filter { ["blocked", "waiting_approval", "failed"].contains($0["state"].s) }.count
            f.append(Finding("failures", live.isEmpty ? 2 : 1,
                             live.isEmpty ? "\(count(open2.count, "failure record")) on file: \(asks) of items that wait for you, \(open2.count - asks) of items that ended or are paused"
                                          : "\(count(live.count, "failure record")) open in items that are at work",
                             detail: shown.prefix(3).map { "work #\($0["work_id"].int) \($0["check_name"].s): \(flat(scrub($0["symptoms"].s), 140))" },
                             todo: live.isEmpty ? "" : "Nothing yet: the item's next repair takes them up. Open the item if they stay.",
                             dig: sql("SELECT id, ts, work_id, check_name, symptoms, next_action FROM failures WHERE state='open' ORDER BY id DESC"), works: Array(Set(ids(live, "work_id")).sorted().suffix(3))))
        }

        // the last 24 hours: items that go round in circles, calls repeated, providers changed again and again
        let d1 = t - day
        func many(_ rows: [JSON]) -> String { rows.map { "work #\($0["work_id"].int) ×\($0["n"].int)" }.joined(separator: ", ") }
        let storms: [(String, String, String, [JSON], String)] = [
            ("rounds", "Many repair rounds in 24 h", "Open the item: when the same check fails every time, the task or its criteria need a clearer word from you.",
             q("SELECT work_id, COUNT(*) n FROM spans WHERE kind='step' AND name IN ('debug','quick_fix') AND started>=? AND work_id IS NOT NULL GROUP BY work_id HAVING n>=5 ORDER BY n DESC LIMIT 5", d1),
             "SELECT work_id, name, COUNT(*) AS n FROM spans WHERE kind='step' AND started>=\(Int(d1)) GROUP BY 1, 2 HAVING n>=4 ORDER BY n DESC"),
            ("call-retries", "Many calls to a provider had to be repeated in 24 h", "If it goes on, look at the provider's status page or give the step to another one.",
             q("SELECT work_id, COUNT(*) n FROM spans WHERE kind='retry' AND started>=? AND work_id IS NOT NULL GROUP BY work_id HAVING n>=5 ORDER BY n DESC LIMIT 5", d1),
             "SELECT work_id, name, error FROM spans WHERE kind='retry' AND started>=\(Int(d1)) ORDER BY id DESC LIMIT 20"),
            ("switches", "Work changed its provider again and again in 24 h", "Give the item one provider, or wait until the first one has room again.",
             q("SELECT work_id, COUNT(*) n FROM audit WHERE event='provider.switched' AND ts>=? AND work_id IS NOT NULL GROUP BY work_id HAVING n>=3 ORDER BY n DESC LIMIT 5", d1),
             "SELECT work_id, ts, data FROM audit WHERE event='provider.switched' AND ts>=\(Int(d1)) ORDER BY seq DESC LIMIT 20"),
        ]
        for (id, title, todo, rows, dig) in storms where !rows.isEmpty {
            f.append(Finding(id, 1, "\(title): \(many(rows))", todo: todo, dig: sql(dig), works: ids(rows, "work_id")))
        }

        // integrity: audit chain, database, run health, disk
        if let v = try? DB.auditVerify() {
            f.append(v.ok ? Finding("audit", 2, "Audit chain intact (\(v.rows) events)")
                          : Finding("audit", 0, "The audit chain is broken at event \(v.bad ?? 0), after \(v.rows) good ones",
                                    todo: "Somebody wrote to the database directly, or it was changed. Look at the events around it before you trust the history.", dig: sql("SELECT * FROM audit WHERE seq>=\(max(0, (v.bad ?? 0) - 1)) ORDER BY seq LIMIT 3")))
        }
        do {
            let check = try Handle(Config.dbPath(), guarded: false).rows("PRAGMA quick_check", timeout: 60).rows.map { $0.first?.s ?? "" }
            f.append(check == ["ok"] ? Finding("integrity", 2, "Database quick_check ok")
                                     : Finding("integrity", 0, "The database is damaged: " + flat(check.prefix(3).joined(separator: "; "), 200), todo: "Make a debug export now, then go back to a restore point."))
        } catch { f.append(Finding("integrity", 1, "The database could not be checked: \(error)", todo: "Try again. If it stays, close other programs that use the database.")) }
        if let s = try? Spans.stats(days: 7, project: nil), s["step_runs"].int > 0 {
            f.append(Finding("runs", s["failure_rate"].dbl >= 20 ? 1 : 2, "7 days: \(s["step_runs"].int) steps, \(s["failure_rate"].dbl)% failed, \(s["retries"].int) run again, "
                             + "\(count(s["call_retries"].int, "call")) repeated, \(count(s["provider_switches"].int, "change")) of provider, $\(s["cost_usd"].dbl)",
                             todo: s["failure_rate"].dbl >= 20 ? "Open Patterns: it groups these failures by cause." : ""))
        }
        // tool health: a tool of the studio that breaks is overhead on every run (target below 10%); red tests and refused requests are answers
        let calls = q("SELECT COUNT(*) n FROM spans WHERE kind='tool' AND started>=? AND ended IS NOT NULL", t - 7 * day).first?["n"].int ?? 0
        if calls > 0 {
            let broken = patterns.filter { $0.kind == "tool" && $0.cause.needsFix }, n = broken.reduce(0) { $0 + $1.count }, rate = Double(n) * 100 / Double(calls)
            f.append(Finding("tools", rate >= 10 ? 1 : 2, String(format: "7 days: %d tool calls, %.1f%% broke (target below 10%%)", calls, rate),
                             detail: broken.prefix(5).map { "\($0.count)× \($0.title)" }, todo: rate >= 10 ? "Open Patterns and begin with the most frequent one." : "",
                             dig: sql("SELECT work_id, name, provider, error FROM spans WHERE kind='tool' AND ok=0 AND started>=\(Int(t - 7 * day)) ORDER BY id DESC LIMIT 20")))
        }
        let gb = freeBytes(Config.gsHome()) >> 30
        if gb < 20 {
            f.append(Finding("disk", gb < 5 ? 0 : 1, "Only \(gb) GB free on the studio's disk: builds, simulators and snapshots fail when it runs out",
                             todo: "See what fills it, and free the studio's share there.", dig: bundle ? "env.json (disk)" : "disk (what uses space; the app's Diagnostics page can free the studio's share)"))
        }

        // errors near the end of the studio's own logs. An item's activity log is full of red tests: those are its work
        let dir = logDir()
        var hits: [String] = []
        for name in recentLogs().filter({ !$0.hasPrefix("work-") && t - Files.mtime(Files.join(dir, $0)) < 2 * day }).prefix(12) {
            let errs = tail(Files.join(dir, name), 65536).lines.filter(isError)
            if let last = errs.last { hits.append("\(name) (\(errs.count) in its last 64 KB): \(flat(scrub(last.trimmed), 160))") }
        }
        if !hits.isEmpty {
            f.append(Finding("logs", 1, "Errors in \(count(hits.count, "recent log"))", detail: Array(hits.prefix(5)),
                             todo: "Read the lines before the last error; the first one usually says why.", dig: bundle ? "logs/" : "grep FILE error"))
        }
        let sf = q("SELECT COUNT(DISTINCT work_id) n FROM steps WHERE node='quick_fix' AND started>?", t - 7 * 86400).first
        let esc = q("SELECT COUNT(*) n FROM wf WHERE state LIKE '%\"quick_escalated\"%'").first?["n"].int ?? 0
        f.append(Finding("small-fix", 2, "Small-fix routing: \(Config.get("small_fix.enabled").truthy ? "on" : "off"); last 7 days \(count(sf?["n"].int ?? 0, "item")), \(esc) escalated",
                         detail: [Workflow.smallFixRule], dig: sql("SELECT work_id, key, provider, model, effort, state, tokens, ended-started secs FROM steps WHERE node='quick_fix' ORDER BY id DESC LIMIT 20")))
        return f.enumerated().sorted { ($0.element.level, $0.offset) < ($1.element.level, $1.offset) }.map(\.element)
    }

    // MARK: repairs

    /// The repairs that lose nothing, by the name in `Finding.fix`. Anything else stays with the person who reads the finding.
    public static func fix(_ id: String) throws -> JSON {
        switch id {
        case "start":
            if try DB.kvGet("paused_all").truthy { return ["ok": false, "message": "Everything is paused: resume first."] }
            if try DB.one("SELECT 1 FROM work WHERE state='running'") != nil, !Scheduler.isRunning() {
                Decide.starter()
                return ["ok": true, "message": "The studio is starting; it goes on from the last checkpoint."]
            }
            return ["ok": true, "message": J(try AppState.start())]
        case "resume": return try AppState.pauseAll(false)
        case "usage":
            let r = try Quota.refresh(force: true), n = try Quota.releaseWaits()
            return ["ok": true, "message": J("Usage: \(Quota.said(r)). \(count(n, "waiting item")) released." + (try Decide.maybeStart()))]
        case "spans":
            // The inner ones first: each ends with the last thing that happened in it, not now, or a crash would count as days of work.
            let lost = try DB.q("SELECT s.id, s.started FROM spans s LEFT JOIN work w ON w.id=s.work_id WHERE \(orphan) ORDER BY s.id DESC")
            for s in lost {
                let last = try DB.one("SELECT MAX(COALESCE(ended,started)) t FROM spans WHERE parent=?", s["id"].int)?["t"].dbl ?? 0
                Spans.close(s["id"].int, ok: false, error: "\(cutOff): its run was cut off", ended: max(last, s["started"].dbl))
            }
            _ = try DB.audit("diagnostics.spans_closed", ["n": .int(lost.count)])
            return ["ok": true, "message": J("\(count(lost.count, "record")) closed.")]
        default: throw StudioError.value("no repair \(id)")
        }
    }

    /// How the error of such a record begins. Patterns leaves them out: the crash is over, and they are its traces.
    static let cutOff = "closed by diagnostics"

    /// A span that is open although its item is not running. The item's own span stays open while the item waits.
    private static let orphan = "s.ended IS NULL AND s.work_id IS NOT NULL AND COALESCE(w.state,'')<>'running' AND (s.kind<>'work' OR COALESCE(w.state,'') IN ('done','failed','cancelled',''))"
}
