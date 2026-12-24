// What only a person can say about an item: the checks it waits for, the owner's answers, and an answer taken back.
@_spi(Internal) import SwilChainCore
import Foundation

extension Workflow {
    /// What the owner can answer for a stopped run, whatever stopped it (proof gate, token budget, a failure): the candidate
    /// and the quick checks of every criterion still missing owner or real-device evidence. nil = nothing a person can add.
    public static func ownerPending(_ workId: Int) throws -> JSON? {
        guard let w = try DB.work(workId), let row = try DB.one("SELECT state FROM wf WHERE work_id=?", workId),
              let st = JSON.parse(row["state"].s) else { return nil }
        if st["blocked"].s.hasPrefix("verification needed:") {
            return ["candidate": st["verification"]["commit"], "checks": st["verification"]["checks"], "ids": st["verification"]["ids"], "notes": st["verification"]["notes"], "gate": true]
        }
        let candidate = firstNonEmpty(st["candidate_sha"].s, st["proof"]["commit"].s, st["verification"]["commit"].s)
        guard !candidate.isEmpty else { return nil }              // nothing built yet: there is nothing to test on a device
        let ledger = try Proof.ledger(w, criteria: acceptance(st, w), report: st["qa"], candidate: candidate, extraOwner: Set(st["audit_owner"].strings))
        let checks = Proof.quickChecks(ledger)
        guard !checks.isEmpty else { return nil }
        return ["candidate": J(candidate), "checks": J(checks.map { $0["check"].s }), "ids": J(checks.map { $0["id"].s }), "notes": J(checks.map { $0["how"].s }), "gate": false]
    }

    /// Record the owner's quick-check answers for the candidate: one owner-observed evidence row per check. `failed` names the
    /// checks (ids like AC2) that still fail; empty means every check took `passed`. All passing rechecks only the zero-token proof
    /// gate; any failure returns the same work item to the bounded debug loop with the observation, preserving its history.
    public static func ownerVerification(_ workId: Int, passed: Bool, failed: [String] = [], note: String = "", actor: String) throws {
        guard let w = try DB.work(workId), let row = try DB.one("SELECT next, state FROM wf WHERE work_id=?", workId),
              var st = JSON.parse(row["state"].s), let pend = try ownerPending(workId) else {
            throw StudioError.value("work #\(workId) has no criterion waiting for owner or physical-device evidence")
        }
        let candidate = pend["candidate"].s
        let checks = pend["checks"].strings, ids = pend["ids"].strings
        let failing = Set(failed.map { $0.uppercased() })
        if !failing.isSubset(of: ids) { throw StudioError.value("work #\(workId) has no check named \(failing.subtracting(ids).sorted().joined(separator: ", "))") }
        let extra = note.trimmed.isEmpty ? "" : " (owner: \(note.trimmed.cut(300)))"
        var bad: [String] = []
        if !ids.isEmpty, ids.count == checks.count {
            for (cid, check) in zip(ids, checks) {
                let ok = failing.isEmpty ? passed : !failing.contains(cid)
                if !ok { bad.append("[\(cid)] \(check)") }
                _ = try Verification.recordOwner(w, candidate: candidate, passed: ok, detail: ok ? "" : "owner reports this check still fails: \(check)\(extra)",
                                                 checks: [check], checkId: cid)
                if !ok { Learn.label(check, device: true, owner: true, weight: 1, source: "owner") }
            }
        } else {                                                 // a run saved before checks had ids: one answer for all of them
            if !passed { bad = checks.isEmpty ? ["the reported behavior"] : checks }
            _ = try Verification.recordOwner(w, candidate: candidate, passed: passed,
                                             detail: passed ? "" : "owner reports this check still fails: " + bad.joined(separator: "; ") + extra, checks: checks)
        }
        let observation = "owner reports this check still fails: " + bad.joined(separator: "; ") + extra
        st["blocked"] = .null
        st["answered"] = true
        st["verification"]["commit"] = J(candidate)
        st["verification"]["status"] = J(bad.isEmpty ? "owner-passed" : "owner-failed")
        if bad.isEmpty {
            // Owner evidence that completes the proof closes the work at the zero-token gate: no device run or model audit again.
            let ledger = try Proof.ledger(w, criteria: acceptance(st, w), report: st["qa"], candidate: candidate, extraOwner: Set(st["audit_owner"].strings))
            if ledger["proven"].truthy { st["owner_proven"] = J(candidate) }
            let resume = row["next"].s
            try save(workId, ledger["proven"].truthy || pend["gate"].truthy || resume.isEmpty ? "acceptance_gate" : resume, st)
        } else {
            let finding: JSON = ["severity": "P1", "title": "Physical-device acceptance failed", "detail": J(observation), "file": ""]
            st["qa"]["doubts"] = .array(doubts(st))               // this answer is about something else
            st["qa"]["passed"] = false
            st["qa"]["findings"] = [finding]
            st["verify"] = ["ok": false, "results": [finding]]
            st["qa_fix_round"] = .int(st["qa_fix_round"].int + 1)
            st["debug_changed"] = .null
            st["proof_failure"] = "owner"
            try save(workId, "debug", st)
        }
        try DB.workSet(workId, ["state": "queued", "not_before": 0, "blocker": "", "next_action": "", "attempts": 0])
        try DB.audit("work.owner_verification", actor: actor, project: w["project"].s, work: workId, ["result": J(passed ? "pass" : "fail"), "commit": J(candidate)])
    }

    /// "It works" was a mistake and is on record already (`HeldAnswers` has an Undo for the first seconds only). It counts no longer, and the
    /// finished item goes back to its proof gate, which asks again. The record stays, as withdrawn.
    public static func takeBack(_ workId: Int, actor: String) throws {
        guard let w = try DB.work(workId), w["state"].s == "done", try confirmed(w["project"].s).contains(workId) else {
            throw StudioError.value("#\(workId) is no finished work that you have confirmed")
        }
        guard try !Scheduler.hasRun(w) else { throw StudioError.value("#\(workId) is still finishing its step; try again in a moment") }
        try DB.tx {                                              // all of it or nothing: without its answer the item could not be asked about again
            try DB.x("UPDATE evidence SET kind='owner-withdrawn', result='withdrawn' WHERE work_id=? AND kind='owner-observed' AND result='pass'", workId)
            try rerun(workId, from: "acceptance_gate")
            if let row = try DB.one("SELECT next, state FROM wf WHERE work_id=?", workId), var st = JSON.parse(row["state"].str) {
                st["owner_proven"] = .null
                try save(workId, row["next"].s, st)
            }
            try DB.workSet(workId, ["state": "queued", "not_before": 0, "blocker": "", "next_action": "", "attempts": 0])
            try DB.audit("evidence.owner_withdrawn", actor: actor, project: w["project"].str, work: workId)
        }
        do { try Lessons.withdraw(workId) } catch { Activity.append(workId, "a lesson from this answer stays: \(error)") }     // they have a connection of their own
        Activity.append(workId, "the owner took “it works” back: the question comes again")
    }
    /// The app's work that the owner has confirmed.
    static func confirmed(_ slug: String) throws -> Set<Int> {
        Set(try DB.q("SELECT DISTINCT work_id FROM evidence WHERE project=? AND kind='owner-observed' AND result='pass'", slug).map { $0["work_id"].int })
    }
}
