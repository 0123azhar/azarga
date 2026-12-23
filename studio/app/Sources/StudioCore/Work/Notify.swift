// Owner notifications. Blocking items go out at once; the rest are batched every `batch_interval_s`.
//
// Channels (config `notify.channels`, default ["local"]):
//   local      append to $GAME_STUDIO_HOME/studio/outbox.md (mode 600). The only place approval codes are written.
//   claude-rc  mark ready for the Remote Control assistant session, which reads them through the MCP `assistant` role.
//   ntfy       direct phone push: HTTPS POST to an ntfy server (`notify.ntfy`: server, topic, token). Never carries codes.
//   imessage   direct phone push through Messages on this Mac (`notify.imessage.to`). Never carries codes.
//   sim        kv `sim_outbox`, for tests.
// A failed push is queued in kv `notify_retry` and retried on every flush (Scheduler.housekeeping) up to `pushTries` times.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Notify {
    public static let push = ["ntfy", "imessage"]
    static let pushTries = 6
    static let priority = ["blocking": 5, "normal": 3, "digest": 2]       // ntfy: 5 = urgent, 3 = default, 2 = low
    /// Test hooks.
    public static var pusher: (String, JSON) throws -> Void = Notify.deliverPush
    public static var decideLauncher: () -> Void = { Decide.launch() }

    public static func channels() -> [String] {
        let cfg = Config.get("notify.channels").strings
        let ch = (cfg.isEmpty ? [Config.get("notify.channel").str ?? "local"] : cfg).filter { (["local", "claude-rc", "sim"] + push).contains($0) }
        return ch.isEmpty ? ["local"] : ch
    }

    /// Send one notification to the phone. Throws on failure. The body is the redacted database text: never a code.
    public static func deliverPush(_ ch: String, _ row: JSON) throws {
        let title = "\(row["project"].str ?? "studio"): \(row["subject"].s)".cut(200)
        let body = row["body"].s
        let text = body.count <= 3000 ? body : body.cut(3000) + "\n… (full text: `studio status` on the Mac)"
        if ch == "ntfy" {
            let c = Config.get("notify.ntfy")
            guard c["topic"].truthy else { throw StudioError.value("notify.ntfy.topic is not set (run `studio notify-setup ntfy`)") }
            let payload: JSON = ["topic": c["topic"], "title": J(title), "message": J(text), "priority": .int(priority[row["urgency"].s] ?? 3),
                                 "tags": row["urgency"].s == "blocking" ? ["rotating_light"] : []]
            var headers = ["Content-Type": "application/json"]
            if c["token"].truthy { headers["Authorization"] = "Bearer \(c["token"].s)" }
            var server = firstNonEmpty(c["server"].s, "https://ntfy.sh")
            while server.hasSuffix("/") { server.removeLast() }
            let r = try Http.request(server + "/", method: "POST", headers: headers, body: Data(payload.dump().utf8), timeout: 15)
            if r.status >= 300 || r.status == 0 { throw StudioError.transport("ntfy answered HTTP \(r.status)") }
        } else if ch == "imessage" {
            let to = Config.get("notify.imessage.to").s
            guard !to.isEmpty else { throw StudioError.value("notify.imessage.to is not set (run `studio notify-setup imessage --to …`)") }
            let script = "on run {t, m}\ntell application \"Messages\" to send m to participant t of (1st account whose service type = iMessage)\nend run"
            let msg = row["urgency"].s == "blocking" ? "Studio needs you at the Mac: \(title). The Studio app there shows your choices."
                : "Studio update: \(title)\n\n\(text)"
            let r = Sh.run(["osascript", "-e", script, to, msg], timeout: 30)
            if !r.ok { throw StudioError.transport(firstNonEmpty(r.err.trimmed.cut(200), "osascript failed")) }
        }
    }

    /// One audited push attempt. On failure, queue a retry (or give up after `pushTries`). Returns true when delivered.
    static func tryPush(_ ch: String, _ row: JSON, tries: Int = 0) throws -> Bool {
        do {
            try pusher(ch, row)
            try DB.audit("notify.push", project: row["project"].str, ref: "notification:\(row["id"].int)", ["channel": J(ch), "ok": true])
            return true
        } catch {                                             // a push failure must never stop work
            let t = tries + 1
            try DB.audit("notify.push", project: row["project"].str, ref: "notification:\(row["id"].int)",
                         ["channel": J(ch), "ok": false, "tries": .int(t), "error": J(DB.redact("\(error)").cut(200))])
            if t < pushTries {
                try DB.kvChange("notify_retry") { $0 = .array($0.arr + [["id": row["id"], "ch": J(ch), "tries": .int(t)]]) }
            }
            return false
        }
    }

    /// Retry failed pushes. Returns how many were delivered.
    @discardableResult
    public static func retry() throws -> Int {
        let todo = try DB.kvChange("notify_retry") { queue in            // take the whole queue; a push failing meanwhile starts a new one
            defer { queue = [] }
            return queue.arr
        }
        var sent = 0
        for t in todo {
            if let row = try DB.one("SELECT * FROM notifications WHERE id=?", t["id"]), channels().contains(t["ch"].s),
               try tryPush(t["ch"].s, row, tries: t["tries"].int) { sent += 1 }
        }
        return sent
    }

    public static func body(_ summary: String, evidence: [String] = [], recommended: String = "", costOfWaiting: String = "", extra: String = "") -> String {
        var parts = [summary.trimmed]
        if !evidence.isEmpty { parts.append("Evidence: " + evidence.joined(separator: "; ")) }
        if !recommended.isEmpty { parts.append("Recommended: " + recommended) }
        if !costOfWaiting.isEmpty { parts.append("If you wait: " + costOfWaiting) }
        if !extra.isEmpty { parts.append(extra) }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    public static func outboxPath() -> String { Files.join(Config.home(), "outbox.md") }

    static func outbox(_ text: String) throws -> String {
        try Files.appendPrivate(outboxPath(), text)
        return outboxPath()
    }

    static func deliver(_ row: JSON, secret: String? = nil) throws {
        let text = "\n## [\(row["urgency"].s)] \(row["project"].str ?? "studio"): \(row["subject"].s) (\(fmtTime(row["ts"].dbl, "yyyy-MM-dd HH:mm")))\n\n\(row["body"].s)\n"
        let withSecret = text + (secret.map { "\n\($0)\n" } ?? "")
        var refs: [String] = []
        let chs = channels()
        for ch in chs {
            if ch == "local" { refs.append(try outbox(withSecret)) }
            else if ch == "claude-rc" { refs.append("assistant") }           // picked up by the assistant session through MCP
            else if push.contains(ch) { refs.append(try tryPush(ch, row) ? ch : "\(ch):retrying") }
            else if ch == "sim" {
                try DB.kvSet("sim_outbox", .array(try DB.kvGet("sim_outbox").arr
                    + [["subject": row["subject"], "body": row["body"], "urgency": row["urgency"], "project": row["project"]]]))
                refs.append("sim")
            }
        }
        if secret != nil, !chs.contains("local") { refs.append(try outbox(withSecret)) }     // codes only ever go to the local outbox
        try DB.x("UPDATE notifications SET state='sent', sent=?, channel=?, ref=? WHERE id=?", now(), chs.joined(separator: ","),
                 Set(refs).sorted().joined(separator: ","), row["id"])
    }

    /// Queue a notification. `blocking` goes out now; `secret` (an approval code line) is never stored in the database.
    @discardableResult
    public static func send(_ project: String?, _ subject: String, _ text: String, urgency: String = "normal", approvalId: String? = nil,
                            secret: String? = nil) throws -> Int {
        let nid = try DB.x("INSERT INTO notifications(ts,channel,urgency,project,subject,body,approval_id) VALUES(?,?,?,?,?,?,?)",
                           now(), "", urgency, project, subject, DB.redact(text), approvalId).lastRowId
        if urgency == "blocking" || secret != nil { try deliver(try DB.one("SELECT * FROM notifications WHERE id=?", nid)!, secret: secret) }
        return nid
    }

    /// Send queued non-urgent notifications as one digest when the batch interval has passed. Returns how many were sent.
    @discardableResult
    public static func flush(force: Bool = false) throws -> Int {
        try retry()
        let interval = Config.get("batch_interval_s").dbl
        // Taken in one transaction: a scheduler that starts while the app does this (Scheduler.housekeeping) must not send it again.
        let batch: (digest: JSON, count: Int)? = try DB.tx {
            let rows = try DB.q("SELECT * FROM notifications WHERE state='queued' ORDER BY id")
            if try rows.isEmpty || (!force && now() - DB.kvGet("notify_last_batch").dbl < interval) { return nil }
            let text = rows.map { "- \($0["project"].str ?? "studio"): \($0["subject"].s)\n  " + $0["body"].s.replacingOccurrences(of: "\n", with: "\n  ") }
                .joined(separator: "\n\n")
            let did = try DB.x("INSERT INTO notifications(ts,channel,urgency,project,subject,body) VALUES(?,?,?,?,?,?)", now(), "", "digest", nil,
                               "Studio digest (\(rows.count) items)", text).lastRowId
            try DB.x("UPDATE notifications SET state='batched', ref=? WHERE id IN (\(rows.map { _ in "?" }.joined(separator: ",")))",
                     args: ["digest:\(did)"] + rows.map { $0["id"] })
            try DB.kvSet("notify_last_batch", .double(now()))
            return (try DB.one("SELECT * FROM notifications WHERE id=?", did)!, rows.count)
        }
        guard let batch = batch else { return 0 }
        try deliver(batch.digest)
        return batch.count
    }

    static let waitingWords = ["waiting_approval": "waiting for your approval", "blocked": "blocked, needs you", "failed": "failed, needs you",
                               "waiting_quota": "waiting for provider quota (resumes by itself)"]

    /// Everything the studio is waiting on, with the reason, as [{key, line}].
    public static func waiting() throws -> [JSON] {
        let rows = try DB.q("SELECT w.*, p.name pname FROM work w JOIN projects p ON p.slug=w.project WHERE p.state='active' AND w.state IN "
            + "('waiting_approval','blocked','failed','waiting_quota') ORDER BY w.id")
        var out: [JSON] = []
        for w in rows {
            let why = firstNonEmpty(w["blocker"].s, w["last_result"].s, "no reason recorded")
            var todo = w["next_action"].s
            if w["state"].s == "waiting_quota", w["not_before"].dbl != 0 { todo = "resumes about " + AppState.when(w["not_before"].dbl) }
            let head = "\(w["pname"].s) #\(w["id"].int) “\(w["title"].s.cut(60))”"
            let key = "\(w["id"].int):\(w["state"].s):\(w["blocker"].s)"
            if w["state"].s == "waiting_approval",
               let a = try DB.one("SELECT * FROM approvals WHERE id=?", w["blocker"].s.replacingOccurrences(of: "approval ", with: "")) {
                let until = a["expires"].dbl != 0 ? AppState.when(a["expires"].dbl) : "no expiry"     // say what is asked and how to answer
                let lines = ["\(head)\nNeeds your approval to: \(firstNonEmpty(a["summary"].s, a["action"].s))",
                             a["recommended"].truthy ? "Recommended: \(a["recommended"].s)" : "",
                             a["defer_consequence"].truthy ? "If you wait: \(a["defer_consequence"].s)" : "",
                             "To answer: choose in the Studio app on the Mac (or run `studio decide`). Request \(a["id"].s), expires \(until)."]
                out.append(["key": J(key), "outbox": true, "line": J(lines.filter { !$0.isEmpty }.joined(separator: "\n"))])
                continue
            }
            out.append(["key": J(key), "line": J("\(head): \(waitingWords[w["state"].s] ?? w["state"].s)\nWhy: \(why.cut(300))"
                + (todo.isEmpty ? "" : "\nNext: \(todo.cut(200))"))])
        }
        return out
    }

    /// Bring what the studio waits on to the owner's attention, once per new waiting item (config `notify.popup`); `force` shows it
    /// now. Items that need a decision open the Studio app (or the dialogs); the rest raise a stay-open alert. Returns the text shown.
    @discardableResult
    public static func popup(force: Bool = false, show: ((String, String) -> Void)? = nil) throws -> String {
        let items = try waiting()
        let seen = Set(try DB.kvGet("popup_seen").strings), keys = Set(items.map { $0["key"].s })
        if items.isEmpty || !(force || (Config.get("notify.popup").truthy && !keys.subtracting(seen).isEmpty)) {
            if !seen.subtracting(keys).isEmpty { try DB.kvSet("popup_seen", J(seen.intersection(keys).sorted())) }   // resolved items can pop up again
            return ""
        }
        let text = DB.redact(items.map { $0["line"].s }.joined(separator: "\n\n"))
        let title = "Studio is waiting on \(items.count) item\(items.count != 1 ? "s" : "")"
        if let show = show { show(title, text) }
        else if try DB.one("SELECT 1 FROM work w JOIN projects p ON p.slug=w.project WHERE p.state='active' AND w.state IN "
            + "('waiting_approval','blocked','failed')") != nil { decideLauncher() }          // choices spelled out; acts on the answer
        else { alert(title, text) }
        try DB.kvSet("popup_seen", J(keys.sorted()))
        try DB.audit("notify.popup", ["items": .int(items.count)])
        return text
    }

    /// Detached `display alert` with no timeout: it stays on screen until the owner dismisses it, and never blocks the studio.
    static func alert(_ title: String, _ text: String) {
        let script = "on run {t, m}\ndisplay alert t message m as critical buttons {\"Dismiss\"} default button \"Dismiss\"\nend run"
        Sh.detach(["osascript", "-e", script, title, text])
    }

    /// Sent notifications for the assistant session (claude-rc). Bodies never contain codes.
    public static func forAssistant(sinceId: Int = 0) throws -> [JSON] {
        try DB.q("SELECT id, ts, urgency, project, subject, body FROM notifications WHERE state='sent' AND id>? ORDER BY id", sinceId)
    }
}
