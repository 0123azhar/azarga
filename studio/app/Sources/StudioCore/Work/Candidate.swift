// What a work item has changed: checking it, committing it, and what its owner has made of it meanwhile.
//
// The owner can stop an item at any time, correct, commit or take back what its agents did, and let it go on. The run may have ended by then or
// may not even have noticed. Both go the same way: the step starts again from its checkpoint (`Again`), and the start of every run decides
// from git where the item goes on (`takeNotice`): what was checked and has changed since is checked and reviewed again, and what is gone is
// done again.
@_spi(Internal) import SwilChainCore
import Foundation

extension Workflow {
    /// The owner has stopped the work, changed files and let it go on, all before the run took notice.
    struct Again: Error, CustomStringConvertible { let description = "the owner has changed files meanwhile: this step starts again" }

    /// The studio's last commit for the item ("" before the first).
    static func tip(_ s: JSON) -> String { firstNonEmpty(s["tip"].s, s["qa"]["head"].s, s["candidate_sha"].s) }

    /// Where the item goes on after its owner had the chance to change what its agents did.
    static func takeNotice(_ workId: Int) throws {
        guard let row = try DB.one("SELECT next, state FROM wf WHERE work_id=?", workId), var st = JSON.parse(row["state"].str), let p = try DB.project(st["project"].str) else { return }
        let next = row["next"].s, head = Git.head(p["workdir"].s), answered = st["answered"].truthy
        if answered {                                                // the owner's word counts for the code as it is now
            st["answered"] = .null
            if !["verify", "debug", "qa"].contains(next) { st["tip"] = J(head) }
            try save(workId, next, st)
        }
        let judged = !answered && ["acceptance_gate", "device", "audit", "package"].contains(next), now = try overtaken(p, st)
        if now.gone, judged || ["verify", "debug", "qa"].contains(next) {
            Activity.append(workId, "↻ nothing is left of what this work had committed: it is built again")
            st["tip"] = J(head); st["corrected"] = .null
            try save(workId, next, st)
            try rerun(workId, from: st["pipeline"].s == "small" ? "quick_fix" : "build", asked: false)
        } else if try judged && now.changed || next == "qa" && (now.changed || unchecked(p, workId)) {
            Activity.append(workId, "↻ files of this work have changed since they were checked: they are checked and reviewed again")
            try rerun(workId, from: "verify", asked: false)
        } else if ["quick_fix", "build", "debug"].contains(next), try OwnerEdits.gone(p, work: workId) {
            Activity.append(workId, "↻ nothing is left of what the agent had changed: the step runs again")
            try DB.x("UPDATE steps SET key=key||'.'||id WHERE work_id=? AND node=? AND state='done'", workId, next)
            try OwnerEdits.startOver(p, work: workId)
        }
    }

    private static func overtaken(_ p: JSON, _ s: JSON) throws -> (changed: Bool, gone: Bool) {
        try OwnerEdits.overtaken(p, work: s["work_id"].int, base: s["base"].s, tip: tip(s), corrected: s["corrected"].strings)
    }

    /// Whether QA's commit would take in what nobody has checked: a test of QA's that the owner has corrected or, after a run that was cut off,
    /// a change outside of QA's files.
    private static func unchecked(_ p: JSON, _ workId: Int) throws -> Bool {
        let (corrected, unclear) = try OwnerEdits.altered(p, work: workId)
        return !corrected.isEmpty || !Git.outOfScope(unclear, Experts.writeScope(p, "qa_debug")).isEmpty
    }

    /// Whether something of this item is to be checked and committed: changes of its agents, or what the owner has made of them.
    static func pending(_ p: JSON, _ s: JSON) throws -> Bool { try OwnerEdits.pending(p, work: s["work_id"].int) || overtaken(p, s).changed }

    @discardableResult
    static func commit(_ p: JSON, _ s: inout JSON, _ node: String, _ route: JSON, _ message: String) throws -> String? {
        let wd = p["workdir"].s, wid = s["work_id"].int
        guard try pending(p, s) else { return nil }
        let theirs = try OwnerEdits.corrected(p, work: wid)
        if let found = try OwnerEdits.commit(p, work: wid), theirs.isEmpty, s["base"].s == found.head { s["base"] = J(found.commit) }     // QA reviews what follows
        if !theirs.isEmpty { s["corrected"] = J(Set(s["corrected"].strings).union(theirs).sorted()) }
        let sha = try Git.commit(wd, message, trailers: [("Studio-Work", "\(wid)"), ("Studio-Node", node),
                                                         ("Studio-Route", route["id"].optInt.map(String.init) ?? "reused"),
                                                         ("Studio-Provider", route["provider"].s)]) { try Experts.goOn(wid) }
        if let sha = sha { try DB.audit("git.commit", project: p["slug"].str, work: wid, ref: sha, ["node": J(node)]) }
        OwnerEdits.committed(p, work: wid)
        s["tip"] = J(Git.head(wd))
        return sha
    }

    /// Add a file of the item's to the app's folder, such as a report. Like an agent's, it is not the owner's. When the step runs again and the
    /// owner has changed the file since, theirs stays. Returns what it says now.
    @discardableResult
    static func write(_ p: JSON, _ wid: Int, _ rel: String, _ text: String) throws -> String {
        let path = Files.join(p["workdir"].s, rel)
        if try OwnerEdits.tookOver(p, work: wid, rel) { return Files.read(path) ?? "" }
        try OwnerEdits.turn(p, work: wid) { try Files.write(path, text) }
        return text
    }

    /// Deterministic verification: build and test on every target platform. `workflow.checks = sim` reads kv `sim_checks`.
    /// It takes minutes: when the owner stops the work meanwhile, no further check starts, and nothing is committed or undone on the results.
    public static func runChecks(_ workId: Int, _ p: JSON) throws -> JSON {
        let before = try lastEvidence(workId)
        defer {                                                              // what `Proof.ledger` takes as one
            _ = try? DB.x("UPDATE evidence SET detail=json_set(CASE WHEN json_valid(detail) THEN detail ELSE '{}' END, '$.round', ?) WHERE work_id=? AND id>?", randomHex(6), workId, before)
        }
        let results = try check(workId, p) { if let why = try Experts.halted(workId).why { throw why } }
        try Experts.goOn(workId)
        return results
    }
    private static func check(_ workId: Int, _ p: JSON, _ before: @escaping () throws -> Void) throws -> JSON {
        if Config.get("workflow.checks").s == "sim" {
            var seq = try DB.kvGet("sim_checks").arr
            let res = seq.isEmpty ? "pass" : seq.removeFirst().s
            try DB.kvSet("sim_checks", .array(seq))
            if res == "blocked" { throw StudioError.blocked("device disconnected (simulated): reconnect and unlock the device") }
            try DB.x("INSERT INTO evidence(ts,project,work_id,kind,check_name,target,result,summary,commit_sha) VALUES(?,?,?,?,?,?,?,?,?)",
                     now(), p["slug"], workId, "simulated", "xcode.test", "sim", res, "simulated check: \(res)", Git.head(p["workdir"].s))
            return ["ok": .bool(res == "pass"), "results": [["target": "sim", "result": J(res), "summary": J(res)]]]
        }
        if !Checks.commands(p).isEmpty {                          // non-Xcode project: owner-defined command checks
            let results = try Checks.run(p, workId, before: before)
            return ["ok": .bool(results.allSatisfy { $0["result"].s == "pass" }), "results": .array(results)]
        }
        let targets = checkTargets(p), one = { (i: Int) in Result { try before(); return try runTarget(p["slug"].s, workId, targets[i]) } }
        // The runs of one platform share a folder of products, so they go one after the other. A check in the simulator can become a compile for iOS.
        let platforms = Dictionary(grouping: targets.indices) { targets[$0].0.hasPrefix("ios") ? "ios" : targets[$0].0 }.values
        let done = ProcessInfo.processInfo.physicalMemory < TestRuns.roomy ? targets.indices.map { ($0, one($0)) } : together(platforms.map { list in { list.map { ($0, one($0)) } } }).flatMap { $0 }
        let results = try done.sorted { $0.0 < $1.0 }.map { try $0.1.get() }
        if let blk = results.first(where: { $0["result"].s == "blocked" }) { throw StudioError.blocked(blk["blocker"].s) }
        return ["ok": .bool(results.allSatisfy { $0["result"].s == "pass" }),
                "results": .array(results.map { ["target": $0["target"], "result": $0["result"], "summary": $0["summary"], "errors": $0["errors"]] })]
    }

    /// The end of the item's evidence so far.
    static func lastEvidence(_ workId: Int) throws -> Int { try DB.one("SELECT MAX(id) m FROM evidence WHERE work_id=?", workId)?["m"].int ?? 0 }
    /// The checks since then ran on what is now this commit.
    static func proves(_ workId: Int, since before: Int, _ sha: String) throws {
        try DB.x("UPDATE evidence SET commit_sha=? WHERE work_id=? AND id>? AND kind IN ('simulated','simulator','mac','build-only','command')", sha, workId, before)
    }
}
