// Owner decisions: the items that wait for the owner, the choices for each, and what each choice does. The Studio app shows
// them as cards; `studio decide` shows the same choices as dialogs when the app is not installed.
//
// An approval still goes through Approvals.respond() with the one-time code, read here from the local outbox (mode 600).
// The code is never returned to a UI/API caller; authenticated remote callers are recorded as such in the audit log.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Decide {
    public static let approve = "✅  Approve: go ahead", deny = "❌  Deny: do not do this", evidence = "📄  Show me the evidence first"
    public static let retry = "🔁  I have fixed it: try again now", cancel = "🛑  Cancel this work", later = "⏰  Decide later"
    public static let verified = "✅  I tested it: it works", stillFails = "❌  I tested it: it still fails"
    /// Per-check answer when the owner was asked several quick checks: "❌  Fails: AC2 — <check>" (ids may be listed: "AC1, AC3").
    public static let failsPrefix = "❌  Fails: "
    /// Test hooks.
    public static var starter: () -> Void = { Decide.startScheduler() }
    public static var opener: (String) -> Void = { Sh.run(["open"] + ($0.hasPrefix("https://") ? [] : ["-t"]) + [$0], timeout: 20) }

    static let askScript = "on run argv\nset opts to items 3 thru -1 of argv\ntell application \"System Events\" to activate\n"
        + "tell application \"System Events\" to set r to choose from list opts with title (item 1 of argv) with prompt (item 2 of argv) "
        + "OK button name \"Choose\" cancel button name \"Decide later\"\nif r is false then return \"\"\nreturn item 1 of r\nend run"
    static let tellScript = "on run {t, m}\ndisplay alert t message m buttons {\"OK\"} default button \"OK\"\nend run"

    /// Blocking dialog; returns the chosen option, or "" when the owner closes it.
    public static func ask(_ title: String, _ text: String, _ options: [String]) -> String {
        Sh.run(["osascript", "-e", askScript, title, text] + options, timeout: 86400).out.trimmed
    }

    public static func tell(_ title: String, _ text: String) { Sh.run(["osascript", "-e", tellScript, title, text], timeout: 86400) }

    /// The Studio app bundle, when one is installed or built.
    public static func appBundle() -> String? {
        let me = Bundle.main.bundlePath
        var cands = [env("STUDIO_APP") ?? "", me.hasSuffix(".app") ? me : "", "/Applications/Game Studio.app",
                     Files.join(NSHomeDirectory(), "Applications", "Game Studio.app")]
        let t = Config.toolkit()
        if !t.isEmpty { cands.append(Files.join(((t as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent, "studio", "app", "dist", "Game Studio.app")) }
        return cands.first { !$0.isEmpty && Files.isDir($0) }
    }

    /// Bring the decisions to the owner: open the Studio app, or fall back to the dialogs (`studio decide --dialogs`).
    public static func launch() {
        var e = environment()
        e["GAME_STUDIO_HOME"] = Config.gsHome()
        if let app = appBundle() { Sh.detach(["/usr/bin/open", app], env: e) } else { Sh.detach([Config.studioBin(), "decide", "--dialogs"], env: e) }
    }

    /// Start the scheduler as its own process; it runs until no work is left that it can do, and survives the app being closed.
    public static func startScheduler() {
        var e = environment()
        e["GAME_STUDIO_HOME"] = Config.gsHome()
        Sh.detach([Config.studioBin(), "run", "--drain", "--wait-quota"], env: e)
    }

    /// The one-time code written under `Request <id>` in the local outbox, or "".
    static func outboxCode(_ approvalId: String) -> String {
        guard !approvalId.isEmpty, let text = Files.read(Notify.outboxPath()) else { return "" }
        return Rx("Request \(NSRegularExpression.escapedPattern(for: approvalId))\\b.*?studio approve ([A-Z0-9]{4}-?[A-Z0-9]{4})", dotAll: true).first(text)?[1] ?? ""
    }

    public static func statusLine() throws -> String {
        if let why = Config.damage() { return "No work starts: \(why)" }
        let n = try DB.one("SELECT COUNT(*) n FROM work WHERE state='running'")!["n"].int
        if Scheduler.isRunning() { return "The studio is running now (\(n) item(s) in progress)." }
        return "The studio is NOT running: nothing is working in the background. After you choose, it starts by itself if there is work to do."
    }

    /// Waiting work that needs an owner decision: [{work, approval, text, options}].
    public static func items() throws -> [JSON] {
        var out: [JSON] = []
        func ask(_ w: JSON, _ a: JSON) {
            let sum = a["summary"].s
            let text = ["\(w["pname"].s)  ·  work #\(w["id"].int): \(w["title"].s.cut(80))",
                        "THE STUDIO ASKS:  may I \(sum.isEmpty ? a["action"].s : sum.prefix(1).lowercased() + sum.dropFirst())?",
                        a["recommended"].truthy ? "Recommended:  \(a["recommended"].s)" : "",
                        a["defer_consequence"].truthy ? "If you decide later:  \(a["defer_consequence"].s)" : ""].filter { !$0.isEmpty }
            let hasEvidence = !(JSON.parse(a["evidence"].str) ?? []).arr.isEmpty
            out.append(["work": w, "approval": a, "text": J(text.joined(separator: "\n\n")),
                        "options": J([approve, deny] + (hasEvidence ? [evidence] : []) + [later])])
        }
        for w in try DB.q("SELECT w.*, p.name pname FROM work w JOIN projects p ON p.slug=w.project WHERE p.state='active' AND w.state IN "
            + "('waiting_approval','blocked','failed') ORDER BY w.id") {
            let head = "\(w["pname"].s)  ·  work #\(w["id"].int): \(w["title"].s.cut(80))"
            let a = w["state"].s == "waiting_approval"
                ? try DB.one("SELECT * FROM approvals WHERE id=? AND state='pending'", w["blocker"].s.replacingOccurrences(of: "approval ", with: "")) : nil
            if let a = a {
                ask(w, a)
            } else if ["blocked", "failed"].contains(w["state"].s) {
                var text = [head, "THE STUDIO IS STUCK (\(w["state"].s)):  \(firstNonEmpty(w["blocker"].s, w["last_result"].s, "no reason recorded").cut(400))",
                            w["next_action"].truthy ? "What it needs:  \(w["next_action"].s.cut(300))" : ""].filter { !$0.isEmpty }
                if Workflow.needsCheck(w) { text = [head, "THE STUDIO ASKS YOU TO CHECK:  \(Question.ask(w["next_action"].s))"] }      // the checks follow, one by one
                // Works / Still fails whenever a criterion lacks owner or real-device evidence, whatever stopped the run (work 22:
                // verified on the phone, but blocked by the token budget). Other blocks keep try again and cancel.
                let pend: JSON? = (try? Workflow.ownerPending(w["id"].int)) ?? nil, verify = pend?["gate"].truthy ?? false
                var options = verify ? [verified, stillFails, later] : [retry, cancel, later]
                if let pend = pend {
                    let ids = pend["ids"].strings, checks = pend["checks"].strings
                    if ids.count == checks.count {
                        let notes = pend["notes"].strings           // none in a question that an earlier version saved
                        text += zip(ids, checks).enumerated().map { i, c in
                            "[\(c.0)] \(c.1)" + (notes.indices.contains(i) && !notes[i].isEmpty ? "\nThe reviewer says: \(notes[i])" : "")
                        }
                    }
                    let answers = ids.count > 1 && ids.count == checks.count       // one answer per quick check
                        ? [verified] + zip(ids, checks).map { failsPrefix + "\($0) — \($1.count > 70 ? $1.cut(69) + "…" : $1)" } : [verified, stillFails]
                    options = answers + (verify ? [] : [retry, cancel]) + [later]
                }
                if verify, let st = try DB.one("SELECT state FROM wf WHERE work_id=?", w["id"]).flatMap({ JSON.parse($0["state"].s) }) {
                    // the studio's own device run was blocked (locked, untrusted): fixing the device and trying again lets it check itself
                    if st["device_run"]["result"].s == "blocked" { options.insert(retry, at: options.count - 1) }
                }
                out.append(["work": w, "approval": nil, "text": J(text.joined(separator: "\n\n")), "options": J(options),
                            "build": J(([pend?["candidate"].s ?? ""] + (pend?["ids"].strings ?? [])).joined(separator: " "))])
            }
        }
        for a in try Factory.asked() {                     // the work is done; its pull request waits for a yes
            if let w = try DB.one("SELECT w.*, p.name pname FROM work w JOIN projects p ON p.slug=w.project WHERE p.state='active' AND w.id=?", a["work_id"]) { ask(w, a) }
        }
        return out
    }

    /// Which question this is. One work item can ask one thing after another, and a finished one asks for its pull request as well. The words
    /// can be the same for the next build, which the owner has not tested, so the build is a part of it.
    static func key(_ item: JSON) -> String { firstNonEmpty(item["approval"]["id"].s, "\(item["build"].s)\n\(item["text"].s)") }

    /// Whether `choice` answers an approval, which only the owner may do.
    static func isApproval(_ choice: String) -> Bool { choice == approve || choice == deny }

    /// Whether the item offers `choice`. The answer to several quick checks may name more than one of them ("❌  Fails: AC1, AC3").
    static func offers(_ item: JSON, _ choice: String) -> Bool {
        let options = item["options"].strings
        return options.contains(choice) || choice.hasPrefix(failsPrefix) && options.contains { $0.hasPrefix(failsPrefix) }
    }

    /// Whether what `apply` returned says that the choice took effect.
    static func recorded(_ message: String) -> Bool { !message.contains("not recorded") && !message.contains("nothing changed") }

    /// Carry out one choice that the item `offers`. Returns a one-line result for the owner ("" for "show evidence").
    public static func apply(_ item: JSON, _ choice: String, actor: String = NSUserName(), channel: String = "local") throws -> String {
        let w = item["work"], a = item["approval"], wid = w["id"].int, user = actor
        let name = "\(w["pname"].s) #\(wid)"
        switch choice {
        case approve, deny:
            let code = outboxCode(a["id"].s)
            if code.isEmpty { return "\(name): could not find the code for \(a["id"].s) in the outbox; nothing changed" }
            do {
                let r = try Approvals.respond(code, choice == approve ? "approve" : "deny", user, channel: channel)
                try DB.audit("approval.via_dialog", actor: user, project: w["project"].str, work: wid, ref: a["id"].str, ["state": r["state"]])
                if a["action"].s == Factory.action { try Factory.lookSoon() }
                return "\(name): \(r["state"].s)"
            } catch StudioError.approval(let e) {
                return "\(name): not recorded (\(e))"
            }
        case evidence:
            for path in (JSON.parse(a["evidence"].str) ?? []).strings.prefix(3) { opener(path) }
            return ""
        case retry:
            try Workflow.reopen(wid)
            try DB.workSet(wid, ["state": "queued", "not_before": 0, "blocker": "", "attempts": 0])
            try DB.audit("work.retry_by_owner", actor: user, project: w["project"].str, work: wid)
            return "\(name): queued to try again"
        case verified, stillFails:
            try Workflow.ownerVerification(wid, passed: choice == verified, actor: user)
            return "\(name): your answer is recorded; " + (choice == verified ? "the evidence gate will finish the work" : "the studio will debug the failed behavior")
        case _ where choice.hasPrefix(failsPrefix):
            let ids = Rx("AC\\d+", ci: true).all(String(choice.dropFirst(failsPrefix.count)).components(separatedBy: " — ")[0]).map { $0[0].uppercased() }
            guard !ids.isEmpty else { return "\(name): name the failing check (e.g. \(failsPrefix)AC2); nothing changed" }
            try Workflow.ownerVerification(wid, passed: false, failed: ids, actor: user)
            return "\(name): \(ids.joined(separator: ", ")) still fail\(ids.count == 1 ? "s" : ""); the other checks are recorded as working and the studio will debug"
        case cancel:
            try Projects.setWorkState(wid, "cancel", actor: user)
            return "\(name): cancelled"
        default:
            return "\(name): left for later; it keeps waiting for your decision"
        }
    }

    private static func count(_ which: String, _ args: JSONable?...) throws -> Int {
        try DB.q("SELECT COUNT(*) n FROM work w JOIN projects p ON p.slug=w.project WHERE p.state='active' AND (\(which))", args: args)[0]["n"].int
    }

    /// Queued work, with what a crash or a restart of the Mac cut off: that is still marked as running, and a start of the studio queues it.
    static func queued() throws -> Int { try count("w.state='queued'" + (Scheduler.isRunning() ? "" : " OR w.state='running'")) }

    /// Queued work plus quota waits that are due or released (not_before passed): what the next round would pick.
    static func runnable() throws -> Int { try count("w.state='queued' OR (w.state='waiting_quota' AND w.not_before<=?)", now()) }

    /// Work that the studio has to get on with, now or later. Quota waits count, because only a running scheduler lifts them, and so does
    /// what is marked as running, which without a scheduler was cut off.
    static func left() throws -> Int { try count("w.state IN ('queued','waiting_quota','running')") }

    /// Start the studio when work is left and nothing is running. While everything is paused, or settings are damaged, a start would end at once.
    static func startIfLeft() throws -> Bool {
        guard try left() > 0, try !DB.kvGet("paused_all").truthy, Config.damage() == nil, !Scheduler.isRunning() else { return false }
        starter()
        return true
    }

    /// The same, as a sentence to append to an answer, or "". It also says why the work of the app `slug` has to wait for the owner.
    public static func maybeStart(_ slug: String? = nil) throws -> String {
        let started = try startIfLeft()
        if let p = try slug.flatMap({ try DB.project($0) }), p["state"].s == "paused" {
            return " \(p["name"].s) is deactivated: its work starts after you reactivate it."
        }
        if try DB.kvGet("paused_all").truthy, try left() > 0 { return " Everything is paused: work starts after Resume everything." }
        if let why = Config.damage(), try left() > 0 { return " No work starts: \(why)" }
        if try left() > 0, let wait = try Quota.allWait() { return " The studio is on, but no agent can start before \(wait)." }
        return started ? " The studio has started working." : ""
    }

    /// Dialog flow: ask about every waiting item, apply the answers, start the scheduler if work is queued, say what happens next.
    @discardableResult
    public static func run(ask: (String, String, [String]) -> String = Decide.ask, tell: (String, String) -> Void = Decide.tell) throws -> [String] {
        let todo = try items()
        var results: [String] = []
        for (i, it) in todo.enumerated() {
            while true {
                let c = ask("Studio needs your decision (\(i + 1) of \(todo.count))", it["text"].s + "\n\n" + (try statusLine()), it["options"].strings)
                let choice = c.isEmpty ? later : c
                let res: String
                do { res = try apply(it, choice) } catch { res = "\(error)" }           // such as an item that was cancelled in the window meanwhile
                if choice != evidence {
                    results.append(res)
                    break
                }
            }
        }
        if todo.isEmpty {
            let waits = try Notify.waiting()
            tell("Studio: nothing needs you", waits.isEmpty ? "No work is waiting. " + (try statusLine()) : waits.map { $0["line"].s }.joined(separator: "\n\n"))
            return results
        }
        let q = try queued(), started = try startIfLeft()
        let nxt = (started ? "The studio has started working on it now."
            : try DB.kvGet("paused_all").truthy ? "Everything is paused: work starts after Resume everything."
            : q == 0 ? "Nothing is queued, so nothing is running."
            : Config.damage().map { "No work starts: \($0)" } ?? "The studio is already running and will pick it up.") + " You are asked again only if it needs you again."
        tell("Studio: done", results.joined(separator: "\n") + "\n\n" + nxt)
        return results
    }
}

/// Everything the Studio app shows, as plain data (also `studio state` for scripts and the assistant).
public enum AppState {
    static let pipe = [("research", "Research"), ("decide", "Decide"), ("plan", "Plan"), ("build", "Build"), ("verify", "Build and test"),
                       ("qa", "Independent QA"), ("package", "Package"), ("gate", "Your approval"), ("release", "Release")]
    static let stageAlias = ["debug": "verify", "give_up": "verify", "acceptance_gate": "qa", "qa_unresolved": "qa", "release_node": "release", "research_one": "research"]
    static let stateWords = ["running": "working on it now", "queued": "queued, starts when the studio runs", "waiting_approval": "waiting for your approval",
                             "blocked": "blocked, needs you", "failed": "failed, needs you", "waiting_quota": "waiting for provider quota", "paused": "paused",
                             "done": "finished", "cancelled": "cancelled"]

    /// The state of an item for its owner. What only waits for them to try it is finished work, not a problem.
    static func words(_ w: JSON) -> String { Workflow.needsCheck(w) ? "built and tested, ready for you to try" : stateWords[w["state"].s] ?? w["state"].s }
    private static func others(_ n: Int) -> String { n < 1 ? "" : n == 1 ? " So does one other item." : " So do \(n) other items." }

    /// Re-run workflow step `key` on work item `id` itself, keeping its history (state, findings, evidence, rounds). Work #24 was
    /// a copy queued this way: it lost #23's QA report and evidence and started its loop from nothing. A running item must be paused
    /// first. A done or blocked run picks up at that step; one that never started starts there.
    public static func runStep(_ id: Int, _ key: String) -> JSON {
        guard let w = try? DB.work(id) else { return ["ok": false, "message": "Unknown work #\(id)."] }
        guard Workflow.nodes[key] != nil else { return ["ok": false, "message": "Unknown workflow step \(key)."] }
        guard w["state"].s != "running" else { return ["ok": false, "message": "#\(id) is running; pause it first."] }
        do {
            guard try !Scheduler.hasRun(w) else { return ["ok": false, "message": "#\(id) is still finishing its step; try again in a moment."] }
            try Workflow.rerun(id, from: key)
            Spans.endRun(id)                                                 // a paused run is still open, and what it has checked would be taken over
            try DB.workSet(id, ["state": "queued", "not_before": 0, "blocker": "", "attempts": 0])
            try DB.audit("work.run_step", project: w["project"].str, work: id, ["step": J(key)])
            let label = pipe.first { $0.0 == key }?.1 ?? key
            return ["ok": true, "id": .int(id), "message": J("#\(id) queued to run \(label) again with its history." + ((try? Decide.maybeStart(w["project"].s)) ?? ""))]
        } catch { return ["ok": false, "message": "\(error)"] }
    }
    public static let platformNames = ["ios": "iOS (iPhone)", "ipados": "iPadOS (iPad)", "macos": "macOS", "python": "Python", "swift": "Swift"]

    /// A time as people say it, past or coming: "19:00" today, "Sun 19:00" less than six days away, else "22 Jan 02:30" or "22 Jan 2027",
    /// because a weekday alone would then name the wrong week. "" for none.
    public static func when(_ ts: Double?, at t: Double? = nil) -> String {
        guard let ts = ts, ts != 0 else { return "" }
        let t = t ?? now(), away = abs(ts - t) / 86400
        if Calendar.current.isDate(Date(timeIntervalSince1970: ts), inSameDayAs: Date(timeIntervalSince1970: t)) { return fmtTime(ts, "HH:mm") }
        return fmtTime(ts, away < 6 ? "EEE HH:mm" : away < 300 ? "d MMM HH:mm" : "d MMM yyyy")
    }

    /// Workflow steps for one work item: done, cur (the one it is at; "cur stuck" when it needs the owner there), cancelled (where it ended),
    /// todo, or skip. Each step also has the `word` to show for that, and says what it did so far: `ran` (short, e.g. "ran 2× · 9m") and
    /// `note` (runs, time, tool calls and failures).
    static func pipeline(_ w: JSON) -> [JSON] {
        let keys = pipe.map { $0.0 }
        let stage = stageAlias[w["stage"].s] ?? w["stage"].s, st = w["state"].s
        let at: Int
        if let i = keys.firstIndex(of: stage) { at = i }
        else if stage.isEmpty, !["done", "cancelled"].contains(st) { at = -1 }       // not started yet: every step is still to do
        else { return [] }
        // A short fix has one step that does the work of Build. Whether a fix is one takes the models of what criteria need, which the chart does not.
        let chosen = (JSON.parse(w["payload"].str) ?? w["payload"])["start"].s, plain = w["kind"].s == "fix" && Workflow.nodes[chosen] == nil
        let first = keys.firstIndex(of: plain ? "build" : Workflow.entry(w)) ?? 2
        let ran = at < 0 ? [:] : stageRuns(w["id"].int)
        return pipe.enumerated().map { i, step in
            let s: String
            if i < first { s = "skip" }
            else if i < at || (i == at && st == "done") { s = "done" }
            else if i == at { s = here(st) }
            else { s = ["done", "cancelled"].contains(st) ? "skip" : "todo" }
            var short = "", note = ""
            if let r = ran[step.0], (r["runs"] ?? 0) > 0 {
                let n = Int(r["runs"] ?? 0), d = r["dur"] ?? 0, t = d < 90 ? "\(Int(d.rounded()))s" : "\(Int((d / 60).rounded()))m"
                short = n > 1 ? "ran \(n)× · \(t)" : t
                note = "Ran \(n == 1 ? "once" : "\(n) times"), \(t) in total"
                    + ((r["calls"] ?? 0) > 0 ? "; \(Int(r["calls"]!)) tool calls, \(Int(r["bad"] ?? 0)) failed" : "") + "."
            }
            return ["label": J(step.1), "state": J(s), "word": J(word(s, st)), "ran": J(short), "note": J(note), "code": ["kind": "stage", "work": w["id"], "key": J(step.0)]]
        }
    }

    /// The state of the step that a work item is at.
    private static func here(_ item: String) -> String {
        item == "cancelled" ? "cancelled" : ["blocked", "failed", "waiting_approval"].contains(item) ? "cur stuck" : "cur"
    }

    /// An item can be at a step without working on it, so only a running one says "now".
    private static func word(_ step: String, _ item: String) -> String {
        switch step {
        case "cur": return ["queued": "next", "waiting_quota": "waiting", "paused": "paused"][item] ?? "now"
        case "cur stuck": return item == "waiting_approval" ? "needs you" : "stuck"
        case "none": return "not run"
        default: return step
        }
    }

    /// The cycle in a work item's flow chart: failing checks or QA findings go to Fix, which goes back to Build and test.
    static func fixLoop(_ w: JSON) -> JSON {
        let r = ((try? DB.one("SELECT COUNT(*) n, SUM(COALESCE(dur_s, ?-started)) dur FROM spans WHERE work_id=? AND kind='step' AND name='debug'",
                              now(), w["id"].int)) ?? nil) ?? [:]
        let n = r["n"].int, d = r["dur"].dbl, t = d < 90 ? "\(Int(d.rounded()))s" : "\(Int((d / 60).rounded()))m"
        let state = w["stage"].s == "debug" && w["state"].s != "done" ? here(w["state"].s) : n > 0 ? "done" : "none"
        return ["label": "Fix failures", "state": J(state), "word": J(word(state, w["state"].s)), "ran": J(n == 0 ? "" : n > 1 ? "ran \(n)× · \(t)" : t),
                "note": J("Runs only when Build and test fails or Independent QA has findings; the fix is then built and tested again."
                          + (n > 0 ? " Ran \(n == 1 ? "once" : "\(n) times"), \(t) in total." : " Not needed so far.")),
                "code": ["kind": "stage", "work": w["id"], "key": "debug"]]
    }

    /// One line that answers "is this run still worth it": time worked, how often each step ran, the fix round against its
    /// limit, what still fails, and what happens next ("" before the first step).
    public static func progress(_ w: JSON) -> String {
        let id = w["id"].int
        let rows = (try? DB.q("SELECT name, COUNT(*) n, SUM(COALESCE(dur_s, ?-started)) dur, MIN(id) first FROM spans WHERE work_id=? AND kind='step' "
            + "GROUP BY name ORDER BY first", now(), id)) ?? []
        if rows.isEmpty { return "" }
        let dur = rows.reduce(0.0) { $0 + $1["dur"].dbl }
        var parts = ["\(dur < 90 ? "\(Int(dur.rounded()))s" : "\(Int((dur / 60).rounded())) min") worked",
                     rows.map { $0["n"].int > 1 ? "\($0["name"].s) ×\($0["n"].int)" : $0["name"].s }.joined(separator: " → ")]
        let st = ((try? DB.one("SELECT state FROM wf WHERE work_id=?", id)) ?? nil).flatMap { JSON.parse($0["state"].str) } ?? [:]
        let max = Config.get("debug_rounds").int, running = w["state"].s == "running"
        for line in [Spans.timeLine(id), Spans.costLine(id)] where !line.isEmpty { parts.append(line) }
        if w["state"].s == "paused", (try? Scheduler.hasRun(w) && DB.one("SELECT 1 FROM steps WHERE work_id=? AND state='paused' AND ended IS NULL LIMIT 1", id) != nil) == true {
            parts.append("its agent still ends this step: change files after that")
        }
        let rnd = st["debug_round"].int + (running && w["stage"].s == "debug" ? 1 : 0)
        guard rnd > 0 else { return parts.joined(separator: "  ·  ") }
        let qaFix = st["qa_fix_round"].int                       // QA findings have their own rounds, counted apart from failing checks
        parts.append(qaFix > 0 ? "QA fix round \(qaFix) of \(max)" : "fix round \(rnd) of \(max)")
        let res = st["verify"]["results"].arr
        if !st["verify"]["ok"].truthy, !res.isEmpty {
            let bad = res.filter { !$0["result"].isNull && $0["result"].s != "pass" }.map { $0["target"].s }
            parts.append(bad.isEmpty ? "\(res.count) QA finding(s) open" : "still failing: " + bad.joined(separator: ", ").cut(80))
        }
        if running {
            if st["debug_changed"] == .bool(false) { parts.append("last round changed no files") }
            parts.append((qaFix > 0 ? qaFix : rnd) >= max ? "last round: it stops and asks you if this fails" : "stops by itself after round \(max)")
        }
        return parts.joined(separator: "  ·  ")
    }

    /// What each workflow step of a work item did so far, from its spans: [step: runs, dur, calls, bad] (debug rounds count as "verify").
    static func stageRuns(_ id: Int) -> [String: [String: Double]] {
        var out: [String: [String: Double]] = [:]
        func add(_ name: String, _ k: String, _ v: Double) { out[stageAlias[name] ?? name, default: [:]][k, default: 0] += v }
        for r in (try? DB.q("SELECT name, COUNT(*) runs, SUM(COALESCE(dur_s, ?-started)) dur FROM spans WHERE work_id=? AND kind='step' GROUP BY name", now(), id)) ?? [] {
            add(r["name"].s, "runs", r["runs"].dbl); add(r["name"].s, "dur", r["dur"].dbl)
        }
        for r in (try? DB.q("SELECT s.name, COUNT(*) calls, SUM(t.ok=0) bad FROM spans s JOIN spans a ON a.parent=s.id AND a.kind='agent' "
            + "JOIN spans t ON t.parent=a.id AND t.kind='tool' WHERE s.work_id=? AND s.kind='step' GROUP BY s.name", id)) ?? [] {
            add(r["name"].s, "calls", r["calls"].dbl); add(r["name"].s, "bad", r["bad"].dbl)
        }
        return out
    }

    /// The work item an app is on (`work` is newest first): the one running; else one that needs the owner; else the next one the
    /// scheduler starts (priority, then oldest); else the latest finished. Never a queued item while another one runs.
    static func current(_ work: [JSON]) -> JSON? {
        if let r = work.last(where: { $0["state"].s == "running" }) { return r }
        if let n = work.first(where: { ["blocked", "failed", "waiting_approval"].contains($0["state"].s) }) { return n }
        return work.filter { !["done", "cancelled"].contains($0["state"].s) }
            .min { a, b in a["priority"].int != b["priority"].int ? a["priority"].int > b["priority"].int : a["id"].int < b["id"].int } ?? work.first
    }

    /// Per-platform progress from the latest evidence of each check: [{name, state, summary, pct, steps: [{label, result, when, note}]}].
    static func platforms(_ p: JSON) throws -> [JSON] {
        var latest: [String: JSON] = [:], commandChecks: [String] = []
        for e in try DB.q("SELECT * FROM evidence WHERE project=? ORDER BY id", p["slug"]) {
            let target = String(e["target"].s.split(separator: " ").first ?? "")
            let key = "\(e["kind"].s)|\(e["check_name"].s)|\(target)"
            latest[key == "real-device|runtime|macOS" ? "ui|launch|this" : key] = e        // the proof gate's run on this Mac launches the app too
            if e["kind"].s == "command", !commandChecks.contains(e["check_name"].s) { commandChecks.append(e["check_name"].s) }
        }
        /// `short`, `icon`: the station as the app's page draws it. `why`: what failed, in words and without the folders of this Mac.
        func step(_ label: String, _ short: String, _ icon: String, _ kind: String, _ check: String, _ target: String?) -> JSON {
            let e = target.map { latest["\(kind)|\(check)|\($0)"] } ?? latest.first { $0.key.hasPrefix("\(kind)|\(check)|") }?.value
            guard let e = e else { return ["label": J(label), "short": J(short), "icon": J(icon), "result": "none", "when": "", "note": "not done yet"] }
            func n(_ of: String) -> JSON { Rx("(\\d+) \(of)").first(e["summary"].s).flatMap { Int($0[1]) }.map { .int($0) } ?? .null }
            let res = ["pass", "done"].contains(e["result"].s) ? "pass" : "fail"
            return ["label": J(label), "short": J(short), "icon": J(icon), "passed": n("passed"), "failed": n("failed"), "place": e["device"],
                    "why": J(res == "pass" ? "" : Track.failure(e["summary"].s)), "result": J(res), "when": J(when(e["ts"].dbl)), "note": J(res == "pass" ? e["device"].s : e["summary"].s.cut(220)),
                    "code": ["kind": "check", "evidence": e["id"]]]
        }
        let own = Checks.commands(p).map { $0["name"].s }
        return p["platforms"].strings.map { raw in
            let fam = Projects.family(raw)
            var steps: [JSON]
            if !own.isEmpty {                                       // the commands that check this app, on whatever it runs
                steps = own.map { step("Check: \($0)", $0, "checklist", "command", $0, nil) }
            } else if fam == "macos" {
                let tests = step("Unit tests pass", "Tests", "checklist", "mac", "test", "macOS")
                var build = step("Builds", "Build", "hammer", "mac", "build", "macOS")
                if build["result"].s == "none", tests["result"].s == "pass" { build = tests; build["label"] = "Builds"; build["short"] = "Build"; build["icon"] = "hammer"; build["passed"] = .null; build["failed"] = .null }   // a passed test run built it
                steps = [build, tests,
                         step("Launches and keeps running on this Mac", "Launch", "play.rectangle", "ui", "launch", "this")]      // `ui_launch` records it for "this Mac"
            } else if fam == "ios" || fam == "ipados" {
                let dev = fam == "ios" ? "iPhone" : "iPad"
                steps = [Workflow.runsOnMac(p) ? step("Unit tests pass (run on this Mac)", "Tests", "checklist", "mac", "test", "macOS")   // shared code: the tests every work item runs
                             : step("Unit tests pass (in the iOS Simulator)", "Tests", "checklist", "simulator", "test", "Simulator"),
                         step("Compiles for iOS and iPadOS", "Compile", "chevron.left.forwardslash.chevron.right", "build-only", "build", "iOS"), step("Builds for a real \(dev)", "Build for \(dev)", "hammer", "real-device", "build", dev),
                         step("Installs and launches on a real \(dev)", "Run on \(dev)", dev == "iPad" ? "ipad" : "iphone", "real-device", "install+launch", dev)]
            } else {
                steps = commandChecks.map { step("Check: \($0)", $0, "checklist", "command", $0, nil) }
                if steps.isEmpty { steps = [["label": "Checks", "short": "Checks", "icon": "checklist", "result": "none", "when": "", "note": "not done yet"]] }
            }
            let res = steps.map { $0["result"].s }, passes = res.filter { $0 == "pass" }.count, fails = res.filter { $0 == "fail" }.count
            let state = fails > 0 ? "fail" : passes == res.count ? "pass" : passes > 0 ? "partial" : "none"
            let summary = ["fail": "\(fails) of \(res.count) checks failing", "pass": "All \(res.count) checks pass",
                           "partial": "\(passes) of \(res.count) checks done", "none": "Not started"][state]!
            return ["name": J(platformNames[fam] ?? raw), "family": J(fam), "state": J(state), "summary": J(summary), "steps": .array(steps),
                    "pct": .int(Int((100 * Double(passes) / Double(res.count)).rounded()))]
        }
    }

    /// One section per project: what it is doing now, the workflow step, and progress per platform it is built for.
    /// With `git` false, what git says about their folders is left out and only the studio's own database is read.
    public static func apps(git: Bool = true) throws -> [JSON] {
        let cutOff = !Scheduler.isRunning(), paused = try DB.kvGet("paused_all").truthy
        let all = try DB.q("SELECT slug FROM projects WHERE state != 'deleted' ORDER BY created").compactMap { try DB.project($0["slug"].str) }
        // Git looks at all folders at the same time: one after another, a disk that is slow or busy made this take seconds.
        if git { _ = together(all.flatMap { p -> [() -> Void] in [{ _ = repos(p) }, { _ = syncInfo(p) }] }) }
        var out: [JSON] = []
        for p in all {
            var work = try DB.q("SELECT * FROM work WHERE project=? ORDER BY id DESC LIMIT 30", p["slug"])
            if cutOff { for i in work.indices where work[i]["state"].s == "running" { work[i]["state"] = "queued" } }     // a start queues it again
            let confirmed = (try? Workflow.confirmed(p["slug"].s)) ?? []
            let cur = current(work), until = p["state"].s == "paused" ? "you reactivate the app" : paused ? "you press Resume everything" : ""
            func words(_ w: JSON) -> String { w["state"].s == "queued" && !until.isEmpty ? "queued until \(until)" : Self.words(w) }
            var nowText = "No work queued yet."
            if let c = cur, Workflow.needsCheck(c) { nowText = "Now: #\(c["id"].int) “\(c["title"].s.cut(90))” is built and tested, and needs your check." + others(work.filter { Workflow.needsCheck($0) }.count - 1) }
            else if let c = cur {
                let st = c["state"].s, open = !["done", "cancelled"].contains(st)
                nowText = "\(open ? "Now" : "Last"): #\(c["id"].int) “\(c["title"].s.cut(90))” is \(words(c))"
                    + (c["blocker"].truthy && st != "done" ? " (\(c["blocker"].s.cut(160)))" : (try Workflow.advisedAgainst(c["id"].int)).map { ": \($0)" } ?? "") + "."
            }
            let trouble = folderTrouble(p)
            if !trouble.isNull { nowText = trouble["why"].s + " " + trouble["fix"].s }
            let fams = Set(p["platforms"].strings.map(Projects.family))
            // Work belongs to the OS it was queued for; work for all OSes counts on every platform.
            let plats = try platforms(p).map { pl -> JSON in
                var pl = pl
                let mine = work.filter { w in
                    let os = Projects.family((JSON.parse(w["payload"].str) ?? [:])["platform"].s)
                    return (os.isEmpty || os == pl["family"].s) && !["done", "cancelled", "failed"].contains(w["state"].s)
                }
                let lead = mine.first { $0["id"].int == cur?["id"].int } ?? mine.last
                pl["open"] = .int(mine.count)
                pl["work"] = J(lead.map { "\(mine.count) open work item\(mine.count == 1 ? "" : "s") · #\($0["id"].int) \(words($0))" } ?? "No open work")
                return pl
            }
            out.append(["slug": p["slug"], "name": p["name"], "kind": p["kind"], "state": p["state"], "now": J(nowText),
                        "repo": p["repo"], "adopted": .bool(Sync.adopted(p)), "trouble": trouble,
                        "choices": .array(Projects.apple.map { ["family": J($0), "name": J(platformNames[$0]!), "on": .bool(fams.contains($0))] }),
                        "building": J(plats.isEmpty ? "No platforms set" : "Building for: " + plats.map { $0["name"].s }.joined(separator: ", ")),
                        "pipeline": .array(cur.map(pipeline) ?? []), "platforms": .array(plats), "factory": try Factory.view(p),
                        "repos": git ? repos(p) : .null, "git_checked": J(git ? gitCheckedAt() : ""),
                        "sync": { var y = git ? syncInfo(p) : [:]; y["in_progress"] = .bool(work.contains { !["done", "cancelled"].contains($0["state"].s) }); return y }(),
                        "work": .array(work.map { w in
                            let pl = JSON.parse(w["payload"].str) ?? [:]
                            let steps = (try? DB.q("SELECT role,provider,model,effort,tokens FROM steps WHERE work_id=? ORDER BY id", w["id"])) ?? []
                            var tok = 0, fresh = 0
                            for s in steps { let t = JSON.parse(s["tokens"].str) ?? [:]; tok += t["input"].int + t["cached"].int + t["output"].int; fresh += t["input"].int + t["output"].int }
                            let last = steps.last, lp = last?["provider"].s ?? ""
                            let head = lp.isEmpty ? JSON.null : ((try? Quota.providerState(lp))?["headroom"] ?? .null)
                            return ["run_role": J(last?["role"].s ?? ""), "run_provider": J(lp), "run_model": J(last?["model"].s ?? ""),
                                    "run_effort": J(last?["effort"].s ?? ""), "tokens": .int(tok), "fresh": .int(fresh), "budget": pl["token_budget"], "steps": .int(steps.count), "headroom": head,
                                    "id": w["id"], "kind": w["kind"], "state": w["state"], "stage": w["stage"], "title": w["title"], "blocker": w["blocker"], "progress": J(progress(w)),
                                    "wait": J(Quota.waitText(w)), "priority": w["priority"], "os": J(Projects.family(pl["platform"].s)), "when": J(when(w["updated"].dbl)),
                                    "current": .bool(w["id"].int == cur?["id"].int), "pipeline": .array(pipeline(w)), "loop": fixLoop(w),
                                    "confirmed": .bool(w["state"].s == "done" && confirmed.contains(w["id"].int)), "by": pl["by"], "attempts": w["attempts"], "provider": J(pl["provider"].s), "model": J(pl["model"].s), "effort": J(pl["effort"].s)]
                        })])
        }
        return out
    }

    /// What the studio does now and what it needs from the owner. With `git` false it asks no other program, so it is there at once.
    static func overview(git: Bool = false) throws -> JSON {
        let apps = try apps(git: git)
        let dec = try Decide.items(), ids = Set(dec.map { $0["work"]["id"].int })
        let told = Set(dec.map { $0["work"] }.filter { $0["blocker"].s.hasPrefix(AppFolder.blocker) }.map { $0["project"].s })
        let lost = apps.filter { $0["state"].s == "active" && !$0["trouble"].isNull && !told.contains($0["slug"].s) }
            .map { J("\($0["name"].s): \($0["now"].s)") }
        let running = Scheduler.isRunning(), paused = try DB.kvGet("paused_all").truthy
        return ["running": .bool(running), "status": J(try Decide.statusLine()), "queued": .int(try Decide.queued()),
                "paused_all": .bool(paused), "can_start": .bool(try !running && !paused && Decide.left() > 0),
                "decisions": .array(dec.map { ["work": $0["work"]["id"], "app": $0["work"]["project"], "text": $0["text"], "options": $0["options"],
                                             "key": J(Decide.key($0))] }),
                "waits": .array((Config.damage().map { [J("Settings: \($0)")] } ?? []) + lost + (try Notify.waiting()).filter { !ids.contains(Int($0["key"].s.split(separator: ":").first ?? "") ?? -1) }.map { $0["line"] }),
                "apps": .array(apps)]
    }

    public static func state() throws -> JSON {
        // `gh` and launchd are asked while git looks at the folders.
        let setup = Beside { Setup.report() }, chat = Beside { ChatBot.status() }
        var s = try overview(git: true)
        let remote = try Remote.status()
        s["models"] = Models.state()
        s["remote"] = remote
        s["connections"] = Connections.board(OwnerMCP.links(remote: remote).arr)
        s["unknown_clients"] = J(Connections.unmatched())
        s["usage"] = try usage()
        s["usage_ask"] = Quota.pendingAsks()
        s["reserve"] = Config.get("reserve")
        s["setup"] = setup.value
        s["chat"] = chat.value
        return s
    }

    /// Plan usage per account and window, for people to read.
    static func usage() throws -> JSON {
        .array(try Quota.grouped { r in
            ["pool": r["pool"], "win": r["win"], "used": J(r["used_pct"].isNull ? "?" : "\(Int(r["used_pct"].dbl.rounded()))%"),
             "pct": r["used_pct"], "resets": J(when(r["resets_at"].optDbl)), "label": r["label"], "throttle": r["throttle"],
             "billing": r["billing"], "members": r["members"], "source": r["source"]]
        })
    }

    /// The studio working copy and its remotes, for the app page. Local git only (no fetch).
    private static let folders = Lately(), syncs = Lately()
    private static let repoLock = NSLock()
    static func repos(_ p: JSON) -> JSON {
        func row(_ path: String, _ label: String, _ note: String, locked: Bool = false) -> JSON {
            var j = repoInfo(path, label: label); j["note"] = J(note); j["locked"] = .bool(locked); return j
        }
        guard Sync.adopted(p) else {
            return [row(p["workdir"].s, "App folder", "The studio and you share this folder. Don't edit while work runs; what you leave uncommitted gets a commit of its own first.")]
        }
        return .array(together([{ row(p["repo"].s, "Your checkout · edit here",
                    "Your own clone on your base branch. Edit, commit and run your Claude/Codex chats here.") },
                { row(p["workdir"].s, "Studio worktree · do not edit",
                    "The studio's private copy on branch \(Sync.branch(p)). Its agents edit and commit here. Don't open it in an editor or start chats in it; stray edits are committed automatically before the next work item.",
                    locked: true) }]))
    }

    /// Local git status is read again after this time, or at once after Refresh and a sync action, so every app stays current without hammering
    /// git on each poll. The window shows the last one meanwhile, with its time. One older than `gitOld`, as after a sleep, is not shown.
    static var gitTTL: TimeInterval = 60
    static let gitOld: TimeInterval = 300

    /// Studio branch vs base for adopted apps.
    static func syncInfo(_ p: JSON) -> JSON {
        let slug = p["slug"].s
        return syncs.value(slug, due: gitTTL, old: gitOld) { before in (try? Sync.status(slug)) ?? before ?? ["adopted": false] }
    }

    private static func forgetFolders() { folders.forget(); syncs.forget() }

    /// An app whose folder the studio cannot use: {kind, why, fix, found: folders that hold its repository now}; null while it can.
    private static var troubleCache: [String: (Date, JSON)] = [:]
    static func folderTrouble(_ p: JSON) -> JSON {
        guard let t = AppFolder.trouble(p) else { return .null }
        let slug = p["slug"].s
        repoLock.lock(); defer { repoLock.unlock() }
        if let (at, j) = troubleCache[slug], Date().timeIntervalSince(at) < gitTTL, j["why"].s == t.why { return j }
        let found = t.kind == .denied ? [] : (try? AppFolder.find(p)) ?? []
        let j: JSON = ["kind": J(t.kind.rawValue), "why": J(t.why), "fix": J(t.fix), "found": J(found)]
        troubleCache[slug] = (Date(), j)
        return j
    }

    /// Continue the work that waited for its app's folder once that folder is back; the window asks on every refresh.
    public static func resumeFolders() throws {
        if try !AppFolder.resume().isEmpty { _ = try Decide.startIfLeft() }
    }

    /// The owner's answer to where an app's folder is now (see AppFolder.move).
    public static func moveFolder(_ slug: String, to folder: String) -> JSON {
        defer { _ = refreshGit() }
        do {
            let (what, lines) = try AppFolder.move(slug, to: folder)
            return ["ok": true, "message": J(([what] + lines).map { $0.prefix(1).uppercased() + $0.dropFirst() + "." }.joined(separator: " ") + (try Decide.maybeStart(slug)))]
        } catch { return ["ok": false, "message": J("The folder was not changed: \(error).")] }
    }

    /// The next state waits for git.
    public static func refreshGit() -> JSON {
        forgetFolders()
        repoLock.withLock { troubleCache = [:] }
        return ["ok": true, "message": "Folder and sync status refreshed."]
    }
    static func gitCheckedAt() -> String {
        guard let t = [folders.oldest, syncs.oldest].compactMap({ $0 }).min() else { return "" }
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: t)
    }

    /// Sync from the app: one-line result for the status bar; refreshes the cached git views.
    /// Commit the owner's changes, merge both ways (see Sync.combine); the app then rebuilds and relaunches.
    public static func combine(_ slug: String) -> JSON {
        defer { forgetFolders() }
        do {
            let (changed, what, lines) = try Sync.combine(slug)
            let ok = changed || what.contains("already")
            return ["ok": .bool(ok), "message": J(what.prefix(1).uppercased() + what.dropFirst() + ". " + lines.prefix(4).joined(separator: "; "))]
        } catch {
            return ["ok": false, "message": J("Not combined: \(error).")]
        }
    }

    /// Switch an app between the shared folder and a separate studio copy (see Sync.setShared).
    public static func setShared(_ slug: String, _ shared: Bool) -> JSON {
        defer { forgetFolders() }
        do {
            let (changed, what, lines) = try Sync.setShared(slug, shared)
            return ["ok": .bool(changed), "message": J(what.prefix(1).uppercased() + what.dropFirst() + ". " + lines.joined(separator: "; "))]
        } catch {
            return ["ok": false, "message": J("Not switched: \(error).")]
        }
    }

    public static func sync(_ slug: String, _ mode: Sync.Mode) -> JSON {
        defer { forgetFolders() }
        do {
            let (changed, what, lines) = try Sync.run(slug, mode)
            let ok = changed || what.contains("up to date")
            return ["ok": .bool(ok), "message": J(what.prefix(1).uppercased() + what.dropFirst() + (ok ? "." : "") + (changed || lines.isEmpty ? "" : " " + lines.prefix(3).joined(separator: "; ")))]
        } catch {
            return ["ok": false, "message": J("Not synced: \(error).")]
        }
    }

    static func repoInfo(_ path: String, label: String) -> JSON {
        folders.value(path, due: gitTTL, old: gitOld) { readFolder(path, label: label, $0) }
    }

    /// Under load (builds, agents holding the index) git can fail or take too long. That is not "no changes" and "no remote": what it could not
    /// say stays as `before`, or is left out.
    private static func readFolder(_ path: String, label: String, _ before: JSON?) -> JSON {
        var j: JSON = ["label": J(label), "path": J(path), "exists": .bool(Files.exists(path))]
        guard Files.exists(path) else { return j }
        let asked = [["status", "--porcelain=v2", "--branch"], ["log", "-1", "--format=%h %s · %cr"], ["remote", "-v"]]
        let said = together(asked.map { a in { Sh.run(["git", "-C", path] + a, timeout: 20) } }), status = said[0], log = said[1], remotes = said[2]
        guard said.contains(where: { $0.ok }) else { return status.code == 124 ? before ?? j : j }
        j["git"] = true
        if status.ok {
            var about: [String: String] = [:], changes = 0
            for line in status.out.lines where !line.isEmpty {
                guard line.hasPrefix("# ") else { changes += 1; continue }
                let f = line.dropFirst(2).split(separator: " ", maxSplits: 1).map(String.init)
                if f.count == 2 { about[f[0]] = f[1] }
            }
            let branch = about["branch.head"] ?? "", apart = (about["branch.ab"] ?? "").split(separator: " ").compactMap { Int($0) }     // "+1 -2"
            j["branch"] = J(branch == "(detached)" ? "detached" : branch)
            j["changes"] = .int(changes)
            j["upstream"] = J(about["branch.upstream"] ?? "")
            if apart.count == 2 { j["ahead"] = .int(apart[0]); j["behind"] = .int(-apart[1]) }
        } else {
            for k in ["branch", "changes", "upstream", "ahead", "behind"] { if let v = before?[k], !v.isNull { j[k] = v } }
        }
        j["head"] = log.code == 124 ? before?["head"] ?? "" : J(log.out.trimmed)
        guard remotes.ok else { j["remotes"] = before?["remotes"] ?? .null; return j }
        var known: Set<String> = []
        j["remotes"] = .array(remotes.out.lines.compactMap { line in                // "origin<tab>URL (fetch)", then the same for push
            let f = line.components(separatedBy: "\t"), rest = f.dropFirst().joined(separator: "\t")
            guard !f[0].isEmpty, known.insert(f[0]).inserted else { return nil }
            let url = rest.range(of: " (", options: .backwards).map { String(rest[..<$0.lowerBound]) } ?? rest, hub = GitHubBridge.slug(url)
            let web = hub.map { "https://github.com/\($0)" } ?? (url.hasPrefix("https://") ? url.hasSuffix(".git") ? String(url.dropLast(4)) : url : "")
            return ["name": J(f[0]), "url": J(url), "web": J(web), "github": J(hub ?? "")]
        })
        return j
    }

    /// The code behind one chart node: commits, changed files, diff, log and agent output.
    /// ref = {kind: "check", evidence: id} (the commit the check ran on, and its log) or {kind: "stage", work, key} (commits made
    /// while that stage's agent steps ran, and what they reported). Read only; output is capped.
    public static func code(_ slug: String, _ ref: JSON) throws -> JSON {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        let repo = Files.exists(Files.join(p["workdir"].s, ".git")) ? p["workdir"].s : p["repo"].s
        func git(_ a: [String]) -> String { Sh.run(["git", "-C", repo, "-c", "core.quotepath=off"] + a, timeout: 60).out }   // "Übersicht.swift" as it is
        var shas: [String] = [], log = "", agent: [String] = [], title = ""
        if ref["kind"].s == "check" {
            guard let e = try DB.one("SELECT * FROM evidence WHERE id=? AND project=?", ref["evidence"].int, slug) else { throw StudioError.value("no such check") }
            title = "\(e["kind"].s) \(e["check_name"].s) · \(e["result"].s)"
            if !e["commit_sha"].s.isEmpty { shas = [e["commit_sha"].s] }
            if let l = Files.read(e["log_path"].s) { log = l.components(separatedBy: "\n").suffix(400).joined(separator: "\n") }
            agent = [e["summary"].s]
        } else {
            let key = ref["key"].s
            let steps = try DB.q("SELECT * FROM steps WHERE work_id=? AND project=? ORDER BY id", ref["work"].int, slug).filter {
                let n = String($0["node"].s.split(separator: ":").first ?? "")
                return (stageAlias[n] ?? n) == key || n == key
            }
            title = "work #\(ref["work"].int) · \(key)"
            let iso = ISO8601DateFormatter()
            for st in steps {
                agent.append("\(st["node"].s) · \(st["role"].s) · \(st["provider"].s)/\(st["model"].s) · \(st["state"].s)"
                             + (st["summary"].s.isEmpty ? "" : "\n\(st["summary"].s)")
                             + (st["result"].s.isEmpty ? "" : "\n" + (JSON.parse(st["result"].s)?.dump(indent: 1) ?? st["result"].s).cut(3000)))
                guard st["started"].dbl > 0 else { continue }
                let from = iso.string(from: Date(timeIntervalSince1970: st["started"].dbl - 5))
                let to = iso.string(from: Date(timeIntervalSince1970: (st["ended"].optDbl ?? now()) + 30))
                for sha in git(["log"] + OwnerEdits.hidden + ["--all", "--format=%H", "--since=\(from)", "--until=\(to)"]).components(separatedBy: "\n").reversed()
                where !sha.isEmpty && !shas.contains(sha) { shas.append(sha) }
            }
            if steps.isEmpty { agent = ["No agent ran this stage for this work item."] }
        }
        var commits: [JSON] = [], files: [String: (Int, Int)] = [:], order: [String] = [], diff = ""
        for sha in shas.prefix(30) {
            let head = git(["show", "-s", "--format=%h%x09%s%x09%an%x09%cr", sha]).trimmed.components(separatedBy: "\t")
            guard head.count >= 4 else { continue }
            commits.append(["sha": J(sha), "short": J(head[0]), "subject": J(head[1]), "author": J(head[2]), "when": J(head[3])])
            var entries = git(["show", "-z", "--numstat", "--format=", sha]).components(separatedBy: "\0").makeIterator()
            while let entry = entries.next() {
                var f = entry.trimmed.components(separatedBy: "\t")
                if f.count == 2 { _ = entries.next(); f.append(entries.next() ?? "") }       // renamed: the old name and the new one follow
                guard f.count == 3 else { continue }
                if files[f[2]] == nil { order.append(f[2]) }
                let o = files[f[2]] ?? (0, 0)
                files[f[2]] = (o.0 + (Int(f[0]) ?? 0), o.1 + (Int(f[1]) ?? 0))
            }
            if diff.count < 400_000 { diff += git(["show", "--format=commit %h  %s", "--patch", "--no-color", sha]) + "\n" }
        }
        if diff.count > 400_000 { diff = String(diff.prefix(400_000)) + "\n… diff cut at 400 KB" }
        return ["title": J(title), "repo": J(repo), "commits": .array(commits),
                "files": .array(order.map { ["path": J($0), "add": .int(files[$0]!.0), "del": .int(files[$0]!.1)] }),
                "diff": J(diff), "log": J(log), "agent": J(agent.joined(separator: "\n\n"))]
    }

    /// Apply one choice from the app; start the studio when that leaves work queued and nothing running.
    /// `asked` is the `Question.key` that the owner saw. Another question that took its place, for instance after an answer from the phone, does
    /// not get this answer.
    public static func act(_ workId: Int, _ choice: String, asked: String? = nil) throws -> JSON {
        guard let it = try Decide.items().first(where: { $0["work"]["id"].int == workId && (asked == nil || Decide.key($0) == asked) }), Decide.offers(it, choice) else {
            return ["ok": false, "message": "That item is no longer waiting, or the choice is not valid for it."]
        }
        let msg = firstNonEmpty(try Decide.apply(it, choice), "Opened the evidence in your text editor")
        try DB.audit("ui.act", project: it["work"]["project"].str, work: workId, ["choice": J(choice.cut(40))])
        return ["ok": .bool(Decide.recorded(msg)), "message": J(msg + "." + (try Decide.maybeStart(it["work"]["project"].s)))]
    }

    public static func setPlatform(_ project: String, _ family: String, _ on: Bool) -> JSON {
        do {
            let cur = try Projects.setPlatform(project, family, on)
            return ["ok": true, "message": J("Now building for: " + cur.map { platformNames[Projects.family($0)] ?? $0 }.joined(separator: ", ")
                + ". It applies from the next build.")]
        } catch {
            return ["ok": false, "message": J("Not changed: \(error).")]
        }
    }

    /// Pause or resume all work. The scheduler ends when everything is paused, so resuming starts it again when work is left.
    public static func pauseAll(_ on: Bool) throws -> JSON {
        try Projects.pauseAll(on)
        return ["ok": true, "message": J(on ? "Everything is paused." : "Resumed." + (try Decide.maybeStart()))]
    }

    /// Activate or deactivate an app; active work goes on without another click.
    public static func setApp(_ slug: String, active: Bool) throws -> JSON {
        try Projects.setProjectState(slug, active ? "active" : "paused")
        let name = try DB.project(slug)?["name"].s ?? slug
        return ["ok": true, "message": J(active ? "Reactivated \(name)." + (try Decide.maybeStart()) : "Deactivated \(name). Its queued work and files were kept.")]
    }

    /// Run a settings change from the app and report it in one sentence.
    public static func change(_ what: String, _ body: () throws -> Void) -> JSON {
        do {
            try body()
            return ["ok": true, "message": J("\(what). It applies from the next agent run.")]
        } catch {
            return ["ok": false, "message": J("Not changed: \(error).")]
        }
    }

    /// Queue owner work; `os` (ios | ipados | macos) marks it as for one OS, so that OS's specialist settings apply. `start` names a workflow step.
    public static func enqueue(_ project: String, _ kind: String, _ title: String, os: String = "", details: String = "",
                               acceptance: [String] = [], priority: Int = 0, start: String = "") -> JSON {
        do {
            guard !title.trimmed.isEmpty else { throw StudioError.value("give the work a title") }
            if !os.isEmpty { try Projects.check(os: os, DB.project(project)) }
            guard start.isEmpty || Workflow.nodes[start] != nil else { throw StudioError.value("unknown workflow step \(start)") }
            var pl: JSON = os.isEmpty ? ["by": "owner"] : ["platform": J(os), "by": "owner"]
            if !details.trimmed.isEmpty { pl["instructions"] = J(details.trimmed); if kind == "product" { pl["idea"] = J(details.trimmed) } }
            if !acceptance.isEmpty { pl["acceptance"] = J(acceptance) }
            if !start.isEmpty { pl["start"] = J(start) }
            let id = try Projects.enqueue(project, kind, title.trimmed, payload: pl, priority: priority)
            return ["ok": true, "message": J("Queued work #\(id)." + (try Decide.maybeStart(project)))]
        } catch {
            return ["ok": false, "message": J("Not queued: \(error).")]
        }
    }

    /// An app's work items (open only unless all), newest first, for chats and editors.
    public static func listWork(_ project: String, all: Bool = false) throws -> [JSON] {
        guard try DB.project(project) != nil else { throw StudioError.value("unknown app \(project)") }
        return try DB.q("SELECT * FROM work WHERE project=?" + (all ? "" : " AND state NOT IN ('done','cancelled','failed')") + " ORDER BY id DESC", project)
    }

    /// Edit a work item: title, details (agent instructions), acceptance criteria and priority while it is not running or finished;
    /// action pause | resume | cancel any time; remove deletes owner-added work that has not started yet;
    /// ask-again takes back the owner's "it works" on finished work. Audited.
    public static func updateWork(_ id: Int, title: String? = nil, details: String? = nil, acceptance: [String]? = nil,
                                  priority: Int? = nil, action: String? = nil) -> JSON {
        do {
            guard let w = try DB.work(id) else { throw StudioError.value("unknown work #\(id)") }
            var done: [String] = []
            if title != nil || details != nil || acceptance != nil || priority != nil {
                guard ["queued", "paused", "blocked"].contains(w["state"].s) else {
                    throw StudioError.value("#\(id) is \(w["state"].s); only queued, paused or blocked work can be edited (pause it first)")
                }
                var pl = w["payload"].str.flatMap(JSON.parse) ?? (w["payload"].isNull ? [:] : w["payload"]), f: [String: JSONable?] = [:]
                if let t = title?.trimmed { guard !t.isEmpty else { throw StudioError.value("title can't be empty") }; f["title"] = t; done.append("title") }
                if let d = details?.trimmed { pl["instructions"] = J(d); if w["kind"].s == "product" { pl["idea"] = J(d) }; done.append("details") }
                if let a = acceptance { pl["acceptance"] = J(a); done.append("acceptance") }
                if let p = priority { f["priority"] = p; done.append("priority") }
                f["payload"] = pl.dump()
                try DB.workSet(id, f)
                try DB.audit("work.edited", project: w["project"].str, work: id, ["fields": J(done)])
            }
            if action == "ask-again" {
                try Workflow.takeBack(id, actor: "owner")
                return ["ok": true, "message": J("#\(id): your “it works” counts no longer. The studio asks you again." + ((try? Decide.maybeStart(w["project"].s)) ?? ""))]
            }
            if let a = action, !a.isEmpty { done.append("now \(try Projects.setWorkState(id, a))") }
            guard !done.isEmpty else { throw StudioError.value("nothing to change") }
            return ["ok": true, "message": J("Updated #\(id): \(done.joined(separator: ", ")).")]
        } catch {
            return ["ok": false, "message": J("Not updated: \(error).")]
        }
    }

    /// Resume (or retry a quota wait) and start the studio so it runs without another click.
    public static func resumeWork(_ id: Int) -> JSON {
        var r = updateWork(id, action: "resume")
        if r["ok"].truthy, let next = try? Decide.maybeStart(DB.work(id)?["project"].s) { r["message"] = J(r["message"].s + next) }
        return r
    }

    public static func start() throws -> String {
        if try DB.kvGet("paused_all").truthy { return "Everything is paused: press Resume everything first." }
        return firstNonEmpty((try Decide.maybeStart()).trimmed, "Nothing to start: no queued work, or already running.")
    }
}
