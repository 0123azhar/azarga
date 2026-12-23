// Owner approvals bound to an exact request. Enforced by the code that acts (Release.execute), never by the caller.
//
// A request covers one project, one action and one scope (bundle id, version, build, commit, metadata revision...). Its digest is
// the SHA-256 of the scope as canonical JSON. The owner answers with a one-time code. Only an HMAC of the code is stored, and the
// code goes to the local outbox only (never to the assistant session). Approval is single-use, expires, and is re-checked against
// recomputed state at action time.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Approvals {
    static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")      // no 0/O/1/I
    static let maxFailsPerHour = 10

    public static func digest(_ scope: JSON) -> String { sha256Hex(scope.dump()) }

    static func key() throws -> Data {
        try DB.tx {                                              // first requests made at once must not each create a key
            var k = try DB.kvGet("approval_hmac_key").s
            if k.isEmpty {
                k = randomHex(32)
                try DB.kvSet("approval_hmac_key", .string(k))
            }
            return hexData(k)
        }
    }

    static func hash(_ code: String) throws -> String {
        hmacHex(key: try key(), code.trimmed.uppercased().replacingOccurrences(of: "-", with: ""))
    }

    /// The identity a channel must present for the owner. `local` = the macOS user running the studio.
    public static func ownerIdentity(_ channel: String) -> String? {
        let owner = Config.get("notify.owner")
        if channel == "local" { return owner["local"].str ?? NSUserName() }
        if channel == "remote" { return owner["remote"].str ?? "remote" }
        return owner[channel].str
    }

    static func policyAllows(_ project: String, _ action: String) throws -> Bool {
        (try DB.project(project))?["policy"]["authorize"].strings.contains(action) ?? false
    }

    /// Create (or return the open) approval for this exact request. Returns (approval id, code or nil).
    /// The code is returned only when the request is new; it is written to the local outbox and nowhere else.
    public static func request(_ project: String, _ action: String, _ scope: JSON, workId: Int? = nil, summary: String = "",
                               evidence: [String] = [], recommended: String = "", deferConsequence: String = "", urgency: String = "blocking",
                               ttlS: Double? = nil) throws -> (String, String?) {
        let d = digest(scope)
        if try policyAllows(project, action) {
            let aid = "pol-\(randomHex(5))"
            try DB.x("INSERT INTO approvals(id,project,work_id,action,scope,digest,code_hash,state,summary,requested,decided,decided_by,decision_channel) "
                + "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)", aid, project, workId, action, scope.dump(), d, "", "approved", summary, now(), now(), "policy", "policy")
            try DB.audit("approval.policy", project: project, work: workId, ref: aid, ["action": J(action), "digest": J(d)])
            return (aid, nil)
        }
        try expire()
        if let cur = try DB.one("SELECT id FROM approvals WHERE project=? AND action=? AND digest=? AND COALESCE(work_id,0)=COALESCE(?,0) "
            + "AND state IN ('pending','approved')", project, action, d, workId) {
            return (cur["id"].s, nil)
        }
        let code = String((0..<8).map { _ in alphabet.randomElement()! })
        let aid = "apr-\(randomHex(5))"
        let ttl = ttlS ?? Config.get("approval_ttl_s").dbl
        try DB.x("INSERT INTO approvals(id,project,work_id,action,scope,digest,code_hash,urgency,summary,evidence,recommended,defer_consequence,"
            + "requested,expires) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)", aid, project, workId, action, scope.dump(), d, try hash(code), urgency,
            summary, J(evidence).dump(), recommended, deferConsequence, now(), now() + ttl)
        try DB.audit("approval.requested", project: project, work: workId, ref: aid, ["action": J(action), "digest": J(d)])
        try Notify.send(project, "Approval needed: \(action)",
                        Notify.body(summary, evidence: evidence, recommended: recommended, costOfWaiting: deferConsequence,
                                    extra: "Request \(aid), digest \(d.cut(12)), expires in \(Int(ttl / 3600)) h."),
                        urgency: urgency, approvalId: aid,
                        secret: "Approve on the Mac: studio approve \(code.prefix(4))-\(code.suffix(4))   (deny: --deny)")
        return (aid, code)
    }

    /// Wrong codes of the last hour. Throws once there are too many.
    private static func recentFails() throws -> [JSON] {
        let fails = try DB.kvGet("approval_fails").arr.filter { $0.dbl > now() - 3600 }
        if fails.count >= maxFailsPerHour { throw StudioError.approval("too many wrong codes in the last hour; try again later") }
        return fails
    }

    /// Owner's answer. Checks rate limit, identity for the channel, expiry and single use. Requeues the work item that waits for it.
    @discardableResult
    public static func respond(_ code: String, _ decision: String, _ identity: String, channel: String = "local") throws -> JSON {
        guard ["approve", "deny"].contains(decision) else { throw StudioError.approval("decision must be approve or deny") }
        _ = try recentFails()
        guard let expected = ownerIdentity(channel), !expected.isEmpty, identity == expected else {
            try DB.audit("approval.identity_refused", actor: identity, ["channel": J(channel)])
            throw StudioError.approval("identity '\(identity)' is not the owner on channel '\(channel)'")
        }
        try expire()
        let h = try hash(code)
        // Limit, lookup and count in one write transaction: guesses sent at once (app, CLI, remote server) must each be counted.
        let row: JSON? = try DB.tx {
            let fails = try recentFails()
            let row = try DB.q("SELECT * FROM approvals WHERE code_hash<>''").first { sameDigest($0["code_hash"].s, h) }
            if row?["state"].s != "pending" { try DB.kvSet("approval_fails", .array(fails + [.double(now())])) }
            return row
        }
        guard let r = row, r["state"].s == "pending" else {
            try DB.audit("approval.bad_code", actor: identity, ["channel": J(channel), "state": J(row?["state"].s ?? "unknown")])
            throw StudioError.approval(row == nil ? "unknown, used or expired code" : "approval is \(row!["state"].s)")
        }
        let state = decision == "approve" ? "approved" : "denied"
        try DB.tx {
            let n = try DB.x("UPDATE approvals SET state=?, decided=?, decided_by=?, decision_channel=? WHERE id=? AND state='pending'",
                             state, now(), identity, channel, r["id"]).changes
            if n == 0 { throw StudioError.approval("approval was decided concurrently") }
            if let w = r["work_id"].optInt, try DB.work(w)?["state"].s == "waiting_approval" { try DB.workSet(w, ["state": "queued", "not_before": 0, "blocker": ""]) }
        }
        try DB.audit("approval.\(state)", actor: identity, project: r["project"].str, work: r["work_id"].optInt, ref: r["id"].str,
                     ["channel": J(channel), "digest": r["digest"]])
        return ["id": r["id"], "state": J(state), "project": r["project"], "action": r["action"], "work_id": r["work_id"]]
    }

    /// Called by the acting code right before the action. Throws unless an unused approval matches the recomputed scope.
    @discardableResult
    public static func check(_ approvalId: String?, _ project: String, _ action: String, _ scope: JSON) throws -> JSON {
        guard let id = approvalId, let row = try DB.one("SELECT * FROM approvals WHERE id=?", id) else {
            throw StudioError.approval("no approval for this action")
        }
        if row["project"].s != project || row["action"].s != action { throw StudioError.approval("approval is for a different project or action") }
        if row["state"].s != "approved" { throw StudioError.approval("approval is \(row["state"].s)") }
        if row["expires"].dbl != 0, row["expires"].dbl < now(), row["decided_by"].s != "policy" { throw StudioError.approval("approval expired") }
        if !sameDigest(row["digest"].s, digest(scope)) {
            try DB.audit("approval.digest_mismatch", project: project, ref: id, ["action": J(action)])
            throw StudioError.approval("current state differs from what was approved (digest mismatch)")
        }
        return row
    }

    public static func consume(_ approvalId: String) throws {
        try DB.x("UPDATE approvals SET state='used' WHERE id=? AND state='approved'", approvalId)
        try DB.audit("approval.used", ref: approvalId)
    }

    public static func expire() throws {
        let lapsed = try DB.q("SELECT id, work_id FROM approvals WHERE state='pending' AND expires<?", now())
        let n = try DB.x("UPDATE approvals SET state='expired' WHERE state='pending' AND expires<?", now()).changes
        if n > 0 { try DB.audit("approval.expired", ["count": .int(n)]) }
        // Work waiting on a request nobody answered would otherwise wait forever, shown nowhere: hand it to the owner as blocked
        // ("try again" asks again with a new request).
        for a in lapsed {
            guard let w = a["work_id"].optInt, w != 0, let row = try DB.work(w), row["state"].s == "waiting_approval",
                  row["blocker"].s == "approval \(a["id"].s)" else { continue }
            try DB.workSet(w, ["state": "blocked", "blocker": "the approval request \(a["id"].s) expired unanswered; choose try again to be asked again"])
        }
        // an approved-but-unused request past its expiry would otherwise be returned by request() forever and never re-asked
        let m = try DB.x("UPDATE approvals SET state='expired' WHERE state='approved' AND decided_by<>'policy' AND expires<?", now()).changes
        if m > 0 { try DB.audit("approval.expired", ["count": .int(m), "approved": true]) }
    }

    /// The work item was cancelled: nobody can answer its request, or use an answer, any more.
    static func withdraw(_ workId: Int, _ why: String = "work cancelled") throws {
        let n = try DB.x("UPDATE approvals SET state='expired' WHERE work_id=? AND state IN ('pending','approved')", workId).changes
        if n > 0 { try DB.audit("approval.expired", work: workId, ["count": .int(n), "why": J(why)]) }
    }

    /// Open requests for status views and the assistant role. Never includes code material.
    public static func pending(_ project: String? = nil) throws -> [JSON] {
        try expire()
        let sql = "SELECT id,project,work_id,action,digest,urgency,summary,recommended,defer_consequence,requested,expires FROM approvals "
            + "WHERE state='pending'" + (project != nil ? " AND project=?" : "") + " ORDER BY requested"
        return try DB.q(sql, args: project.map { [$0] } ?? [])
    }
}
