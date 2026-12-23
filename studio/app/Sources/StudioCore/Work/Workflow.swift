// The product pipeline's steps, helpers and owner actions (reopen, rerun, owner verification). The graph itself (steps, routes,
// entry) is in ProductPipeline.swift and runs on SwilChain's StateGraph.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Workflow {
    /// A step: reads and updates the run state, returns the next step's name (nil = finished).
    public typealias Node = StateGraph.Node

    static let defaultTopics = ["competitors, prices and monetization", "audience and recurring review themes"]

    /// Remove only completed work branches whose tip is already reachable from the
    /// project's studio branch. Diverged branches are deliberately retained and audited.
    @discardableResult
    public static func cleanupWorkBranches(_ workId: Int, _ p: JSON) throws -> [String] {
        let repo = p["repo"].s.isEmpty ? p["workdir"].s : p["repo"].s
        let studio = Sync.branch(p), prefix = "work-\(workId)-"
        var kept: [String] = []
        for branch in Git.branches(repo, prefix: prefix) {
            guard Sh.run(["git", "-C", repo, "merge-base", "--is-ancestor", branch, studio]).ok else {
                kept.append(branch)
                continue
            }
            try Git.check(repo, "branch", "-D", branch)
        }
        if !kept.isEmpty {
            try DB.audit("work.branch_kept", project: p["slug"].s, work: workId,
                         ["branches": J(kept), "reason": J("work changes are not fully contained in (studio)")])
        }
        return kept
    }

    // ---------------------------------------------------------------- helpers
    static func ctx(_ s: JSON) throws -> (JSON, JSON) {
        guard let w = try DB.work(s["work_id"].int), let p = try DB.project(w["project"].str) else { throw StudioError.value("unknown work \(s["work_id"].int)") }
        return (w, p)
    }

    static func stage(_ s: JSON, _ node: String, _ nextAction: String = "") throws {
        try DB.workSet(s["work_id"].int, ["stage": node, "next_action": nextAction])
        try Experts.control(s["work_id"].int)
    }

    @discardableResult
    static func commit(_ p: JSON, _ s: inout JSON, _ node: String, _ route: JSON, _ message: String) throws -> String? {
        let wd = p["workdir"].s, wid = s["work_id"].int
        guard try OwnerEdits.pending(p, work: wid) else { return nil }
        if let found = try OwnerEdits.commit(p, work: wid), !found.taken, s["base"].s == found.head { s["base"] = J(found.commit) }     // QA reviews what follows
        let sha = try Git.commit(wd, message, trailers: [("Studio-Work", "\(wid)"), ("Studio-Node", node),
                                                         ("Studio-Route", route["id"].optInt.map(String.init) ?? "reused"),
                                                         ("Studio-Provider", route["provider"].s)])
        if let sha = sha { try DB.audit("git.commit", project: p["slug"].str, work: wid, ref: sha, ["node": J(node)]) }
        OwnerEdits.committed(p, work: wid)
        return sha
    }

    /// Add a file of the item's to the app's folder, such as a report. Like an agent's, it is not the owner's.
    static func write(_ p: JSON, _ wid: Int, _ rel: String, _ text: String) throws {
        try OwnerEdits.turn(p, work: wid) { try Files.write(Files.join(p["workdir"].s, rel), text) }
    }

    /// The route that produced the code currently being verified. Keeping this separate from `build.route` prevents a failed
    /// build from being trained as a success merely because a later debug route repaired it.
    static func setCandidateRoute(_ s: inout JSON, _ r: JSON) {
        guard r["id"].optInt != nil else { return }                 // a resumed completed step has no new route row
        s["candidate_route"] = ["id": r["id"], "provider": r["provider"], "model": r["model"], "tier": r["tier"],
                                "specialist": r["specialist"]]
    }

    static func candidateOutcome(_ s: inout JSON, _ outcome: String, _ detail: String) throws {
        var route = s["candidate_route"]
        if route.isNull || !route.truthy { route = ["id": s["build"]["route"]] }       // existing checkpoints
        try Experts.outcome(route["id"].optInt, outcome, detail)
        route["outcome"] = J(outcome)
        s["candidate_route"] = route
    }

    /// Product platforms -> Apple.xcode targets. Unit tests run on macOS; iOS/iPadOS run them on an iOS Simulator (runChecks
    /// falls back to an unsigned compile when none is ready; config apple.simulator = off always compiles only). Device install
    /// and launch are separate evidence (Apple.installLaunch). Override: policy apple.checks.
    static func checkTargets(_ p: JSON) -> [(String, String)] {
        let custom = p["policy"]["apple"]["checks"].arr
        if !custom.isEmpty { return custom.map { ($0[0].s, $0[1].s) } }
        let plats = Set(p["platforms"].strings)
        if plats.isDisjoint(with: ["ios", "ipados"]) { return [("macos", "test")] }
        return [("macos", "test"), Config.get("apple.simulator").s == "off" ? ("ios-build", "build") : ("ios-sim", "test")]
    }

    /// One check target. A Simulator that is missing or whose host service is down is not the code's fault: compile instead.
    static func runTarget(_ slug: String, _ workId: Int, _ t: (String, String)) throws -> JSON {
        let r = try Apple.xcode(slug, workId, t.0, t.1)
        guard t.0 == "ios-sim", r["simulator"].truthy else { return r }
        Activity.append(workId, "iOS Simulator not ready (\(r["simulator"]["detail"].s.cut(120))): compile-checking iOS instead")
        return try Apple.xcode(slug, workId, "ios-build", "build")
    }

    /// Market report as reviewable markdown: evidence vs inference, sources with access dates, unknowns.
    static func renderReport(_ d: JSON, _ topic: String, _ when: String) -> String {
        var out = ["# Market report: \(topic)", "", "Generated \(when) by the market research specialist. Recommendation: **\(d["recommendation"].s)**.", "",
                   d["summary"].s, "", "**Audience:** \(d["audience"].s)", "", "**Differentiator:** \(d["differentiator"].s)", "", "## Competitors", "",
                   "| Name | Positioning | Price | Monetization | Source |", "|---|---|---|---|---|"]
        out += d["competitors"].arr.map { "| \($0["name"].s) | \($0["positioning"].s) | \($0["price"].s) | \($0["monetization"].s) | \($0["source_url"].s) |" }
        out += ["", "## Recurring review themes", ""] + d["review_themes"].arr.map { "- **\($0["theme"].s)** (\($0["sentiment"].s)): \($0["evidence"].s) (\($0["source_url"].s))" }
        out += ["", "## Claims", ""] + d["claims"].arr.map { c in
            "- [\(c["basis"].s), \(c["impact"].s)] \(c["text"].s)" + (c["sources"].arr.isEmpty ? "" : " (\(c["sources"].strings.joined(separator: ", ")))")
        }
        out += ["", "## MVP scope", ""] + d["mvp_scope"].strings.map { "- \($0)" } + ["", "## Unknowns", ""] + d["unknowns"].strings.map { "- \($0)" }
        out += ["", "## Rationale", "", d["rationale"].s, "", "## Sources", ""] + d["sources"].arr.map {
            "- \($0["title"].s): \($0["url"].s) (accessed \($0["accessed"].s)\($0["primary"].truthy ? ", primary" : ""))"
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// Deterministic verification: build and test on every target platform. `workflow.checks = sim` reads kv `sim_checks`.
    /// It takes minutes: when the owner stops the work meanwhile, nothing is committed or undone on its result, and what they change is checked too.
    public static func runChecks(_ workId: Int, _ p: JSON) throws -> JSON {
        while true { let results = try check(workId, p); if try !Experts.control(workId) { return results } }
    }
    private static func check(_ workId: Int, _ p: JSON) throws -> JSON {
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
            let results = try Checks.run(p, workId)
            return ["ok": .bool(results.allSatisfy { $0["result"].s == "pass" }), "results": .array(results)]
        }
        let results = try checkTargets(p).map { try runTarget(p["slug"].s, workId, $0) }
        if let blk = results.first(where: { $0["result"].s == "blocked" }) { throw StudioError.blocked(blk["blocker"].s) }
        return ["ok": .bool(results.allSatisfy { $0["result"].s == "pass" }),
                "results": .array(results.map { ["target": $0["target"], "result": $0["result"], "summary": $0["summary"], "errors": $0["errors"]] })]
    }

    // ---------------------------------------------------------------- steps
    /// Acceptance criteria from the plan, else from the payload (a list or one text).
    static func acceptance(_ s: JSON, _ w: JSON) -> [String] {
        var out = s["plan"]["acceptance"].strings
        for c in requestedCriteria(w) where !out.contains(c) { out.append(c) }
        if out.isEmpty, !s["feature_brief"].s.isEmpty { out = [s["feature_brief"].s] }
        if w["kind"].s == "fix" {
            for c in Verification.fixCriteria(w["id"].int) where !out.contains(c) { out.append(c) }
        }
        for c in Verification.repeatCriteria(s["repeat_of"].arr) where !out.contains(c) { out.append(c) }
        return out
    }

    static func requestedCriteria(_ w: JSON) -> [String] {
        let a = w["payload"]["acceptance"]
        return (a.str.map { [$0] } ?? a.strings).filter { !$0.trimmed.isEmpty }
    }

    /// Topics are independent, so they run in parallel (at most `research_parallel` at once). Each finished topic is saved at
    /// once, so a resume after a failure only re-runs the topics that did not finish.
    static func research(_ s: inout JSON) throws -> String? {
        let (w, p) = try ctx(s), wid = s["work_id"].int
        let topics = w["payload"]["topics"].strings.isEmpty ? defaultTopics : w["payload"]["topics"].strings
        try stage(s, "research", "market research")
        let done = Box(s["research_done"].obj), firstError = Box<Error?>(nil), lock = NSLock(), base = s
        let todo = topics.indices.filter { done.v[String($0)] == nil }
        let gate = DispatchSemaphore(value: max(1, Config.get("research_parallel").int)), g = DispatchGroup()
        for i in todo {
            gate.wait()
            DispatchQueue.global().async(group: g) {
                defer { gate.signal() }
                do {
                    let topic = topics[i]
                    let (data, r) = try Experts.dispatch(wid, "research:\(i)", "research", "Market research: \(topic)",
                                                         "Research this product idea: \(Verification.brief(w)). Focus: \(topic).", Schemas.marketReport)
                    let cited = data["claims"].arr.filter { $0["basis"].s == "evidence" && $0["impact"].s == "high" }.allSatisfy { !$0["sources"].arr.isEmpty }
                    try write(p, wid, "docs/research/work-\(wid)-\(i).md", renderReport(data, topic, fmtTime(now(), "yyyy-MM-dd")))
                    try Experts.outcome(r["id"].optInt, cited ? "verified" : "rejected", cited ? "" : "high-impact claim without a source")
                    lock.lock(); defer { lock.unlock() }
                    done.v[String(i)] = ["topic": J(topic), "route": r["id"], "provider": r["provider"], "cited": .bool(cited), "data": data]
                    var snap = base
                    snap["research_done"] = .object(done.v)
                    try save(wid, "research", snap)
                } catch {
                    lock.lock(); if firstError.v == nil { firstError.v = error }; lock.unlock()
                }
            }
        }
        g.wait()
        s["research_done"] = .object(done.v)
        if let e = firstError.v { throw e }
        s["research"] = .array(topics.indices.compactMap { done.v[String($0)] })
        s["research_done"] = .null
        return "decide"
    }

    static func decide(_ s: inout JSON) throws -> String? {
        try stage(s, "decide", "second expert reviews the research")
        let (_, p) = try ctx(s), wid = s["work_id"].int, res = s["research"].arr
        guard let first = res.first else { return "research" }    // "Run this step" on an item that skipped it
        let recs = res.map { $0["data"]["recommendation"].s }
        let (op, r) = try Experts.dispatch(wid, "decide", "review", "Second opinion on the research",
                                           "Independently review these research reports and say whether to build:\n" + JSON.array(res.map { $0["data"] }).dump().cut(12000),
                                           Schemas.opinion, avoidProvider: first["provider"].str, secondOf: first["route"].optInt, specialist: "product_planning")
        let go = ["build", "narrow", "accept"].contains(op["recommendation"].s) && recs.filter { $0 == "stop" }.count < recs.count
        let status = go ? "accepted" : "stopped", rel = "docs/decisions/work-\(wid).md"
        try write(p, wid, rel, "# Decision: build \(p["name"].s)?\n\nStatus: \(status)\n\nResearch recommendations: \(recs.joined(separator: ", "))\n\n"
            + "Second opinion (\(r["provider"].s)): \(op["recommendation"].s); agrees: \(op["agrees"].truthy)\n\nReasons:\n"
            + op["reasons"].strings.map { "- \($0)\n" }.joined() + "\nRisks:\n" + op["risks"].strings.map { "- \($0)\n" }.joined()
            + "\nEvidence: " + res.map { $0["topic"].s }.joined(separator: ", ") + "\n")
        let sha = try commit(p, &s, "decide", r, "docs: market research and decision for \(p["name"].s) (\(status))")
        let did = try DB.x("INSERT INTO decisions(ts,project,work_id,kind,title,status,path,commit_sha,data) VALUES(?,?,?,?,?,?,?,?,?)",
                           now(), p["slug"], wid, "product", "Build \(p["name"].s)?", status, rel, sha ?? "",
                           (["research": J(recs), "opinion": op, "second_provider": r["provider"]] as JSON).dump()).lastRowId
        try Experts.outcome(r["id"].optInt, "verified", status)
        s["decision"] = ["id": .int(did), "status": J(status), "path": J(rel)]
        return go ? "plan" : nil
    }

    static func plan(_ s: inout JSON) throws -> String? {
        try stage(s, "plan", "write the product plan")
        let (w, p) = try ctx(s), wid = s["work_id"].int
        let scope = JSON.array(s["research"].arr.map { $0["data"]["mvp_scope"] }).dump()
        let (data, r) = try Experts.dispatch(wid, "plan", "plan", "Plan: \(w["title"].s)",
                                             "Write the smallest shippable plan for: \(Verification.brief(w)). Research scope: \(scope)",
                                             Schemas.productPlan, acceptance: requestedCriteria(w))
        try write(p, wid, "docs/plan/work-\(wid).json", data.dump(indent: 1))
        try commit(p, &s, "plan", r, "docs: plan for work \(wid)")
        try Experts.outcome(r["id"].optInt, !data["acceptance"].arr.isEmpty || data["mvp_features"].arr.isEmpty ? "verified" : "rejected")
        s["plan"] = ["acceptance": data["acceptance"], "route": r["id"]]
        return "build"
    }

    /// Work 22: every round reviewed only the current diff, while the owner's iPhone still held a repeating notification the
    /// first build scheduled under an identifier the current code never clears. Both the fixer and QA are told to look for it.
    static let staleState = "The owner sees the symptom on a device that ran earlier builds: check state those builds left behind (scheduled "
        + "notifications or alarms, saved settings, files, keychain items) that the current code no longer creates or clears; "
        + "`git log -S'<identifier>'` finds identifiers earlier versions used."

    static func build(_ s: inout JSON) throws -> String? {
        try stage(s, "build", "implement")
        let (w, p) = try ctx(s), wid = s["work_id"].int
        if s["repeat_of"].isNull {                               // the same symptom closed before: criteria, brief and tier change
            let linked = Verification.repeats(wid)
            s["repeat_of"] = .array(linked)
            if !linked.isEmpty { Activity.append(wid, "↻ repeats " + linked.map { "#\($0["id"].int)" }.joined(separator: ", ") + ": history search, failing test first, device cleanup proof") }
        }
        let acc = acceptance(s, w)
        if s["base"].s.isEmpty { s["base"] = .string(try OwnerEdits.base(p, work: wid)) }
        let ask = Verification.brief(w)
        let fixing = w["kind"].s == "fix"
        if !Proof.probeHint(w, p, acc).isEmpty { try OwnerEdits.turn(p, work: wid) { Proof.ensureProbe(p) } }      // criteria need hardware proof: give the app the probe helper
        let task = Verification.repeatPrompt(s["repeat_of"].arr) + (fixing
            ? "FIX DISCIPLINE: reproduce the symptom or establish its cause from concrete evidence before editing. Restore the requested behavior; never make an error disappear by ignoring it, swallowing it, or silently substituting weaker behavior. Keep failures observable. "
                + staleState + "\n\n" + ask
            : ask)
        let (data, r) = try Experts.dispatch(wid, "build", fixing ? "fix" : "build", w["title"].s.components(separatedBy: "\n")[0].cut(150), task,
                                             fixing ? Schemas.fixResult : Schemas.buildResult, risk: Verification.risk(wid, kind: w["kind"].s, linked: s["repeat_of"].arr), acceptance: acc)
        if data["status"].s == "blocked" {
            try Experts.outcome(r["id"].optInt, "failed", data["blocked_reason"].s)
            try DB.x("UPDATE steps SET state='blocked' WHERE work_id=? AND key='build:0' AND state='done'", wid)     // a retry re-runs it
            try OwnerEdits.undo(p, OwnerEdits.changed(p, work: wid), work: wid)      // a partial fix must not stay in the way of the next try
            throw StudioError.blocked(firstNonEmpty(data["blocked_reason"].s, "builder reported blocked"))
        }
        if fixing, data["diagnosis"].s == "not-established" || data["root_cause"].s.trimmed.isEmpty {
            try Experts.outcome(r["id"].optInt, "rejected", "fix changed code without an established root cause")
            try DB.x("UPDATE steps SET state='blocked' WHERE work_id=? AND key='build:0' AND state='done'", wid)
            try OwnerEdits.undo(p, OwnerEdits.changed(p, work: wid), work: wid)
            throw StudioError.blocked("root cause was not established; provisional code changes were discarded and the fix was not committed")
        }
        let sha = try commit(p, &s, "build", r, "\(fixing ? "fix" : "feat"): \(w["title"].s)") ?? Git.head(p["workdir"].s)
        s["candidate_sha"] = J(sha)
        s["build"] = ["route": r["id"], "provider": r["provider"], "summary": J(data["summary"].s.cut(1500)), "files": data["files_changed"],
                      "root_cause": data["root_cause"], "behavior_evidence": data["behavior_evidence"]]
        s["latest_cause"] = data["root_cause"]
        // the files it changed can reveal a repeat the title did not: the repeat criteria then apply from QA on
        let linked = Verification.repeats(wid, files: data["files_changed"].strings)
        if linked.count > s["repeat_of"].arr.count {
            s["repeat_of"] = .array(linked)
            Activity.append(wid, "↻ changed the same files as " + linked.map { "#\($0["id"].int)" }.joined(separator: ", ") + ": treated as a repeat")
        }
        setCandidateRoute(&s, r)
        s["session"] = r["session"]
        s["debug_round"] = 0
        return "verify"
    }

    /// Shown in diagnostics and the Guide. Work 11–21 (pilot-app one-line fixes) each ran builder + independent QA for ~67k fresh
    /// and ~740k cached tokens; the small path targets ≤40k fresh and ≤3 min.
    public static let smallFixRule = "small fix = kind fix, request ≤ small_fix.max_chars, low risk (<2 similar earlier fixes), no device-proof "
        + "criteria, payload pipeline≠full (small can override size and risk) → quick_fix: one agent, standard tier (medium effort), symptom + "
        + "repo-search hits, studio runs build+tests, QA for explicit criteria; 2nd failure (or blocked/no root cause) → full pipeline from build"

    /// Whether a work item takes the small-fix path, and why (for activity and diagnostics).
    public static func smallFix(_ w: JSON) -> (ok: Bool, why: String) {
        let pl = w["payload"].str.flatMap(JSON.parse) ?? w["payload"], cfg = Config.get("small_fix")
        guard w["kind"].s == "fix" else { return (false, "not a fix") }
        if pl["pipeline"].s == "full" { return (false, "owner asked for the full pipeline") }
        var work = w
        work["payload"] = pl
        if Proof.requirements(work, requestedCriteria(work), [:]).contains(where: { $0["needs"].strings.contains("real-device") }) {
            return (false, "criteria need device proof")
        }
        if pl["pipeline"].s == "small" { return (true, "owner asked for the small path") }
        guard cfg["enabled"].truthy else { return (false, "small_fix.enabled is off") }
        let ask = [pl["instructions"].s, pl["details"].s, w["title"].s].filter { !$0.isEmpty }.joined(separator: "\n")
        if ask.count > max(1, cfg["max_chars"].int) { return (false, "request longer than \(cfg["max_chars"].int) chars") }
        if Verification.risk(w["id"].int, kind: "fix") == "high" { return (false, "high risk: similar fixes failed before") }
        return (true, "short low-risk fix")
    }

    /// Files most likely involved: words from the symptom searched with `git grep`, ranked by hit count. No full repo read.
    static func likelyFiles(_ cwd: String, _ text: String, limit: Int) -> [String] {
        let stop: Set<String> = ["the", "and", "when", "that", "this", "with", "from", "into", "should", "does", "doesn", "button", "after", "before", "screen", "work", "fix", "not"]
        let words = Array(Set(text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "_" }.map(String.init)
            .filter { $0.count >= 4 && !stop.contains($0) })).sorted().prefix(12)
        guard !words.isEmpty else { return [] }
        var hits: [String: Int] = [:]
        for w in words {
            for l in Git.run(cwd, "grep", "-c", "-i", "-F", "-I", w).lines {
                let parts = l.split(separator: ":"); guard parts.count >= 2, let n = Int(parts.last!) else { continue }
                let f = parts.dropLast().joined(separator: ":")
                hits[f, default: 0] += 1000 + min(n, 50)       // files matching more distinct words first
            }
        }
        return hits.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(limit).map(\.key)
    }

    /// Small-fix path: one agent turn with the symptom and the likely files, then the studio's own build and tests.
    static func quickFix(_ s: inout JSON) throws -> String? {
        let n = s["quick_round"].int, wid = s["work_id"].int, cfg = Config.get("small_fix")
        try stage(s, "quick_fix", n == 0 ? "small fix" : "small fix, retry \(n)")
        let (w, p) = try ctx(s), cwd = p["workdir"].s
        if s["base"].s.isEmpty { s["base"] = .string(try OwnerEdits.base(p, work: wid)) }
        func escalate(_ why: String) throws -> String {
            try OwnerEdits.undo(p, OwnerEdits.changed(p, work: wid), work: wid)
            s["pipeline"] = "full"; s["quick_escalated"] = .string(why)
            Activity.append(wid, "↑ small fix escalated to the full pipeline: \(why)")
            return "build"
        }
        let ask = Verification.brief(w)
        if n == 0 {
            s["pipeline"] = "small"
            Activity.append(wid, "→ small-fix path (\(smallFix(w).why)); rule: \(smallFixRule)")
        }
        let files = likelyFiles(cwd, w["title"].s + " " + ask, limit: max(1, cfg["max_files"].int))
        let failed = n == 0 ? "" : "\nYOUR PREVIOUS ATTEMPT FAILED THE STUDIO'S CHECKS:\n" + s["verify"]["results"].arr.map { $0["summary"].s.cut(400) }.joined(separator: "\n") + "\n"
        let task = "SMALL FIX (one pass, no plan). Symptom: \(ask)\n"
            + (files.isEmpty ? "Locate the code with rg; " : "Likely files (repo search): \(files.joined(separator: ", ")). Read these first; ")
            + "search further only if they do not explain the symptom. Do not read the whole repo. Establish the cause from the code, make the "
            + "smallest correct change, and add or adjust a regression test when a test target exists. Never hide an error to make it pass. "
            + "The studio builds and runs the tests after you." + failed
        let (data, r) = try Experts.dispatch(wid, "quick_fix", "fix", w["title"].s.components(separatedBy: "\n")[0].cut(150), task, Schemas.fixResult,
                                             acceptance: requestedCriteria(w), tier: "standard", attempt: n, timeoutS: max(60, cfg["timeout_s"].dbl),
                                             continueSession: n > 0 && s["session"].truthy ? s["session"] : nil)
        if r["session"].truthy { s["session"] = r["session"] }
        if data["status"].s == "blocked" || data["diagnosis"].s == "not-established" || data["root_cause"].s.trimmed.isEmpty {
            try Experts.outcome(r["id"].optInt, "rejected", "small fix: blocked or no root cause")
            return try escalate("agent was blocked or found no root cause")
        }
        guard try OwnerEdits.pending(p, work: wid) else {
            try Experts.outcome(r["id"].optInt, "rejected", "small fix produced no change")
            return try escalate("no change to verify")
        }
        let before = try DB.one("SELECT MAX(id) m FROM evidence WHERE work_id=?", wid)?["m"].int ?? 0
        let checks = try runChecks(wid, p)
        s["verify"] = checks
        s["build"] = ["route": r["id"], "provider": r["provider"], "summary": J(data["summary"].s.cut(1500)), "files": data["files_changed"],
                      "root_cause": data["root_cause"], "behavior_evidence": data["behavior_evidence"]]
        if !checks["ok"].truthy {
            try Experts.outcome(r["id"].optInt, "rejected", "small fix failed checks")
            s["quick_round"] = .int(n + 1)
            return n + 1 >= max(1, cfg["fails_to_escalate"].int) ? try escalate("build or tests failed \(n + 1) times") : "quick_fix"
        }
        let sha = try commit(p, &s, "quick_fix", r, "fix: \(w["title"].s)") ?? Git.head(cwd)
        s["candidate_sha"] = J(sha)
        s["verified_sha"] = J(sha)
        try DB.x("UPDATE evidence SET commit_sha=? WHERE work_id=? AND id>? AND kind IN ('simulated','simulator','mac','build-only','command')", sha, wid, before)
        try Experts.outcome(r["id"].optInt, "verified", "small fix passed checks")
        // Explicit acceptance criteria still get an independent review of the checked change.
        return requestedCriteria(w).isEmpty ? nil : "qa"
    }

    static func verify(_ s: inout JSON) throws -> String? {
        try stage(s, "verify", "build and test")
        let (_, p) = try ctx(s)
        let res = try runChecks(s["work_id"].int, p)
        s["verify"] = res
        if s["debug_round"].int == 0 { Lessons.outcome(s["work_id"].int, passed: res["ok"].truthy) }   // memory learns from the first try
        if res["ok"].truthy {
            s["verified_sha"] = J(Git.state(p["workdir"].s))
            try candidateOutcome(&s, "verified", "checks passed")
            Lessons.confirm(&s, p["slug"].s, "verify")
            return "qa"
        }
        try candidateOutcome(&s, "rejected", "checks failed: " + res["results"].arr.map { $0["summary"].s.cut(160) }.joined(separator: "; "))
        // rounds spent on QA findings have their own budget (see qa), so they do not use up the rounds for failing checks
        return s["debug_round"].int - s["qa_fix_round"].int < Config.get("debug_rounds").int ? "debug" : "give_up"
    }

    static func debug(_ s: inout JSON) throws -> String? {
        let rnd = s["debug_round"].int + 1, wid = s["work_id"].int
        try stage(s, "debug", "debug round \(rnd)")
        let (w, p) = try ctx(s)
        let failing = s["verify"]["results"].truthy ? s["verify"]["results"] : s["qa"]["findings"]
        // Candidate generation and ranking are free and compact. A new failure fingerprint or an overgrown continued session
        // starts a fresh narrow repair context; otherwise the agent keeps the useful local context from the last repair turn.
        let fromQA = s["qa"]["passed"] == .bool(false) && s["verify"]["results"] == s["qa"]["findings"]
        let brief = RepairBrief.make(wid, state: s, failing: failing, round: rnd)
        let problem = fromQA ? "qa: " + failing.arr.map { "\($0["severity"].s) \($0["title"].s)" }.sorted().joined(separator: "; ") : brief["fingerprint"].s
        let fresh = (fromQA && problem != s["session_problem"].s) || brief["fresh"].truthy
        let orient = fresh ? "You are starting a compact repair pass. Start with `git diff --stat \(s["base"].s.isEmpty ? "HEAD~1" : s["base"].s)..HEAD`, then read "
            + "only the code the findings point at. Builder's summary: \(s["build"]["summary"].s.cut(600))\n" : ""
        if fresh { Activity.append(wid, "↺ \(brief["reason"].s): debugging in a fresh session (compact brief)") }
        s["repair"] = brief
        let (data, r) = try Experts.dispatch(wid, "debug", "debug", "Fix failing checks for \(w["title"].s)",
                                             orient + RepairBrief.prompt(brief) + "Reproduce, find the root cause, make the smallest fix. If a check hangs or times out, do not rerun it "
                                             + "or work around it: report where it stopped.",
                                             Schemas.debugResult, tier: brief["tier"].s, attempt: rnd, specialist: s["session"]["specialist"].str,
                                             continueSession: s["session"].truthy && !fresh ? s["session"] : nil)
        s["session_problem"] = .string(problem)                // after the run: a blocked or throttled round retries fresh
        if data["fix_summary"].s.trimmed.isEmpty {
            // A round that cannot say what it fixed fixed nothing: no commit, no re-verify/QA (its edits stay for the owner).
            if r["session"].truthy { s["session"] = r["session"] }
            s["debug_changed"] = false
            var repair = s["repair"]; repair["outcome"] = "empty-summary"; s["repair"] = repair
            try candidateOutcome(&s, "rejected", "debug round \(rnd) reported no fix summary")
            Activity.append(wid, "debug round \(rnd) reported no fix: counted as failed")
            return fromQA || s["proof_failure"].truthy ? "qa_unresolved" : "give_up"
        }
        let touched = try OwnerEdits.pending(p, work: wid)               // what the round really changed, not what it reported
        if !touched {
            // No diff fixed nothing: it is not a round, and rerunning verify/QA/debug on the same commit can only repeat itself
            // (work 22 looped QA 17x, debug 10x). Findings go to the owner; failing checks give up.
            if r["session"].truthy { s["session"] = r["session"] }
            s["debug_changed"] = false
            var repair = s["repair"]; repair["outcome"] = "no-diff"; s["repair"] = repair
            Activity.append(wid, "debug round \(rnd) changed no files: not repeating it")
            return fromQA || s["proof_failure"].truthy ? "qa_unresolved" : "give_up"
        }
        // From this point this route owns the changed worktree. Set it before the pre-commit check so a failed QA repair
        // cannot later overwrite the older, already-verified candidate's label.
        setCandidateRoute(&s, r)
        // A debug fix is provisional until the complete project suite passes. Keeping it
        // uncommitted lets the next round see the failure and prevents a bad fix landing.
        let checks = try runChecks(wid, p)
        if !checks["ok"].truthy {
            try candidateOutcome(&s, "rejected", "repair candidate did not pass checks: " + checks["results"].arr.map { $0["summary"].s.cut(160) }.joined(separator: "; "))
            var repair = s["repair"]; repair["outcome"] = "rejected"; s["repair"] = repair
            s["verify"] = checks
            s["debug_round"] = .int(rnd)
            if r["session"].truthy { s["session"] = r["session"] }
            s["debug_changed"] = .bool(!data["files_changed"].arr.isEmpty)
            Lessons.pending(&s, checks["results"], data, changed: touched)
            return "verify"
        }
        s["candidate_sha"] = J(try commit(p, &s, "debug", r, "fix: debug round \(rnd) for work \(wid)") ?? Git.head(p["workdir"].s))
        if !data["root_cause"].s.trimmed.isEmpty { s["latest_cause"] = data["root_cause"] }
        try candidateOutcome(&s, "verified", "repair candidate passed checks")
        var repair = s["repair"]; repair["outcome"] = "verified"; s["repair"] = repair
        s["debug_round"] = .int(rnd)
        if r["session"].truthy { s["session"] = r["session"] }
        s["debug_changed"] = .bool(!data["files_changed"].arr.isEmpty)
        Lessons.pending(&s, failing, data, changed: touched)
        return "verify"
    }

    static func giveUp(_ s: inout JSON) throws -> String? {
        let (_, p) = try ctx(s), wid = s["work_id"].int, rounds = s["debug_round"].int
        let fid = try Scheduler.recordFailure(p["slug"].s, wid, "verify", s["verify"]["results"].dump(), attempts: "[\(rounds)]",
                                              verification: "build and test on every target platform", next: "owner review: the bounded debug loop did not converge")
        try candidateOutcome(&s, "rejected", "checks still failing after the debug loop")
        s["blocked"] = .string("checks still failing after \(rounds) debug rounds (failure \(fid))")
        return nil
    }

    static func qa(_ s: inout JSON) throws -> String? {
        try stage(s, "qa", "independent QA")
        let (w, p) = try ctx(s), wid = s["work_id"].int
        let candidate = firstNonEmpty(s["candidate_sha"].s, Git.head(p["workdir"].s))
        // QA on an unchanged candidate can only repeat its verdict (work 22 ran QA 17x on the same code): reuse it.
        if s["qa"]["commit"].s == candidate, !s["qa"]["passed"].isNull {
            Activity.append(wid, "QA already judged \(candidate.cut(10)): reusing its verdict")
            return s["qa"]["passed"].truthy ? "acceptance_gate" : "qa_unresolved"
        }
        let acc = acceptance(s, w)
        // Round cap: after qa.max_rounds QA runs, once automated proof is complete (QA's last verdict passed, or only the proof gate
        // failed it since; the candidate's checks pass; QA's report meets every criterion's automated need), another QA can only
        // re-read the code. What is left is device or owner evidence, which the proof gate collects (work 23: QA 6x on opus, ~45k each).
        let cap = Config.get("qa")["max_rounds"].optInt ?? 2, qaPassed = s["qa"]["passed"].truthy || s["proof_failure"].truthy
        if cap > 0, s["qa_runs"].int >= cap, qaPassed, try automatedProofComplete(w, acc, s["qa"], candidate) {
            Activity.append(wid, "QA ran \(s["qa_runs"].int)x and automated proof is complete for \(candidate.cut(10)): no further QA round")
            if !s["qa"]["findings"].arr.isEmpty { s["qa"]["carried_findings"] = s["qa"]["findings"] }
            s["qa"]["findings"] = []
            s["qa"]["passed"] = true
            s["qa"]["capped"] = true
            s["qa"]["commit"] = J(candidate)
            s["verify"] = ["ok": true, "results": []]
            return "acceptance_gate"
        }
        s["proof_failure"] = .null                               // findings from here on are QA's own
        // Every QA after the first reviews only the diff since the last report plus its open findings, at qa.recheck_tier.
        let since = firstNonEmpty(s["qa"]["head"].s, s["qa"]["commit"].s), cause = firstNonEmpty(s["latest_cause"].s, s["build"]["root_cause"].s)
        let pick = qaRoute(prior: s["qa"], diff: since.isEmpty ? (0, 0) : diffSize(p["workdir"].s, since, candidate))
        Activity.append(wid, "QA: \(pick.why)")
        let methods = Verification.inferredMethods(w, acc)
        let fixing = w["kind"].s == "fix"
        let problem = Verification.brief(w)
        let report = fixing ? "REPORTED PROBLEM: " + problem.cut(800)
            + "\nFor this fix, also look beyond the diff for anything that could still cause the reported problem. " + staleState + " " : ""
        let checked = s["verified_sha"].s == candidate
        let checkAdvice = checked ? "Studio already ran the configured suite at this commit: "
            + s["verify"]["results"].arr.map { "\($0["target"].s) \($0["result"].s) \($0["summary"].s.cut(120))" }.joined(separator: "; ")
            + ". Reuse these results. Run focused checks for uncovered behavior or tests you add. "
            : "Run the configured checks once. "
        let scope = "SCOPE: judge this change and \(fixing ? "the reported problem" : "its acceptance criteria") only. Set scope out-of-scope on "
            + "anything else you notice (pre-existing or unrelated code, improvements): it becomes follow-up work and does not fail this item. "
        s["qa_runs"] = .int(s["qa_runs"].int + 1)
        let (data, r) = try Experts.dispatch(wid, "qa", "qa", "Independent QA: \(w["title"].s)",
                                             pick.recheck ? recheckPrompt(s["qa"], since: since, acc: acc)
                                                + (fixing ? "\nREPORTED PROBLEM: \(problem.cut(300))\n" : "\n") + scope : scope + (s["reopened"].truthy
                                              ? "This item was reopened for a fresh check. Judge the "
                                                + "acceptance criteria against the current code (locate it with rg, read only what the criteria need). "
                                              : "Review the change, not the repo: start with `git diff \(s["base"].s.isEmpty ? "HEAD~1" : s["base"].s)..HEAD` "
                                                + "(stat first, then the hunks you need) and read only code it touches. ") + checkAdvice + "If a check hangs or "
                                             + "times out, report it as a P1 finding with its last output instead of rerunning or working around it. "
                                             + (Checks.commands(p).isEmpty ? "" : "This project is verified by project_check only (it has no Xcode project): "
                                                + "the apple_* and ui_* tools do not apply here, so do not call them and do not fail the verdict for their absence. ")
                                             + "Check every acceptance criterion and copy it exactly into acceptance_checks with fresh evidence and its provenance. "
                                             + "A simulator is not real-device evidence. Do not fail otherwise-correct code only because an owner/device observation is unavailable; mark that check not passed and say what is needed. "
                                             + (methods.isEmpty ? "" : "This task requires these evidence classes before completion: \(methods.sorted().joined(separator: ", ")). ")
                                             + "Mark each finding: kind defect (a code change would fix it) or proof-gap (only device/owner evidence is missing), and "
                                             + "explains_report when it alone could cause the reported problem. " + report
                                             + "Add regression tests for behavior the existing tests miss; never a test that only searches the source text.\nBuilder's root cause: \(s["build"]["root_cause"].s)\nBuilder's summary: \(s["build"]["summary"].s)\n"
                                             + "Files changed: \(s["build"]["files"].strings.joined(separator: ", "))", Schemas.qaReport,
                                             risk: Verification.risk(wid, kind: w["kind"].s), acceptance: acc, avoidProvider: s["build"]["provider"].str,
                                             tier: pick.tier, attempt: s["debug_round"].int)
        try commit(p, &s, "qa", r, "test: QA for work \(wid)")
        let qaHead = Git.head(p["workdir"].s)                    // QA's own test commit: the next re-check diffs from here
        // Proof gaps are not code defects: the proof gate collects device runs and owner checks for them, so a debug round
        // could only change nothing (work 22 spent its rounds that way). A defect that could cause the reported problem blocks a
        // fix whatever its severity (work 22's P2 "legacy notification never cleared" was the real cause, and was dropped).
        // Out-of-scope findings never fail the item: they are saved as follow-up work that suggest_work offers (work 23's QA
        // round 105 reviewed beyond its diff). A defect that could cause the reported problem is always in scope.
        let all = data["findings"].arr
        let outOfScope = all.filter { $0["scope"].s == "out-of-scope" && $0["kind"].s != "proof-gap" && !(fixing && $0["explains_report"].truthy) }
        if !outOfScope.isEmpty {
            try AppState.addFollowUps(p["slug"].s, wid, outOfScope)
            Activity.append(wid, "QA: \(outOfScope.count) out-of-scope finding(s) saved as follow-up work (suggest_work)")
        }
        let inScope = all.filter { !outOfScope.contains($0) }
        let defects = inScope.filter { $0["kind"].s != "proof-gap" }
        let gapsOnly = defects.isEmpty && !inScope.isEmpty
        // Binding: when every finding is a proof gap QA judged the code correct, so its unpassed acceptance checks are the same
        // gaps; the proof gate turns them into the owner checklist with no debug, verify, device or audit step.
        // An unpassed acceptance check on a criterion that needs hardware or a person is a proof gap, not a defect: work 23's
        // QA said "the fix is correct" but marked the AlarmKit criterion simulator/not passed, which started 4 debug rounds.
        let hw = Set(Proof.requirements(w, acc, data).filter { !Set($0["needs"].strings).isDisjoint(with: ["real-device", "owner"]) }.map { $0["id"].s })
        let accFindings = Verification.qaFindings(acc, data)
        let accGaps = accFindings.filter { f in hw.contains { f["detail"].s.hasPrefix("\($0):") } }
        let awaitingObservation = !accGaps.isEmpty || data["acceptance_checks"].arr.contains {
            !$0["passed"].truthy && ["owner", "real-device"].contains($0["method"].s)
        }
        let blocking = gapsOnly ? [] : defects.filter { ["P0", "P1"].contains($0["severity"].s) || (fixing && $0["explains_report"].truthy) }
            + accFindings.filter { f in !accGaps.contains(f) }
        let passed = (data["verdict"].s == "pass" || (defects.isEmpty && (!all.isEmpty || awaitingObservation))) && blocking.isEmpty
        let titles = { (f: [JSON]) in Set(f.map { Verification.norm($0["title"].s) }) }
        let repeated = !passed && s["qa"]["passed"] == .bool(false) && s["qa"]["commit"].s != candidate && !blocking.isEmpty
            && titles(blocking) == titles(s["qa"]["findings"].arr)
        try Experts.outcome(r["id"].optInt, "verified", passed ? "pass" : "fail")
        s["qa"] = ["passed": .bool(passed), "provider": r["provider"], "findings": .array(blocking), "acceptance_checks": data["acceptance_checks"],
                   "proof_gaps": .array(inScope.filter { $0["kind"].s == "proof-gap" } + accGaps), "follow_ups": .array(outOfScope),
                   "gaps_only": .bool(gapsOnly), "commit": J(candidate), "head": J(qaHead), "cause": J(cause), "recheck": .bool(pick.recheck)]
        s["verify"] = ["ok": .bool(passed), "results": .array(blocking)]
        if passed { Lessons.confirm(&s, p["slug"].s, "qa") }
        if !passed {
            // QA findings get their own fix rounds: rounds spent earlier on failing checks must not leave a finding with no fix
            // attempt at all. Only when a fix round changed nothing, or the QA rounds are used up, does the owner get it.
            // The same findings after a fix round: another round would repeat itself, so the owner gets them.
            let fixes = s["qa_fix_round"].int
            if repeated || fixes >= Config.get("debug_rounds").int || (fixes > 0 && s["debug_changed"] == .bool(false)) { return "qa_unresolved" }
            s["qa_fix_round"] = .int(fixes + 1)
            return "debug"
        }
        return "acceptance_gate"
    }

    /// Lines and files changed between two commits (numstat; binary files count as one line).
    static func diffSize(_ cwd: String, _ from: String, _ to: String) -> (lines: Int, files: Int) {
        let rows = Git.run(cwd, "diff", "--numstat", "\(from)..\(to)").lines.filter { !$0.trimmed.isEmpty }
        return (rows.reduce(0) { n, l in let c = l.split(separator: "\t"); return n + (Int(c.first ?? "") ?? 1) + (c.count > 1 ? Int(c[1]) ?? 0 : 0) }, rows.count)
    }

    /// QA model choice. The first QA (or one after the owner reopened the item) is a full review at the routed tier (one up for
    /// high risk). Every later QA is a re-check: only the diff since the last report plus its open findings, at qa.recheck_tier
    /// (default standard: sonnet/medium on Claude) and never bumped for risk. Work 23 ran six full top-tier QAs (opus/high, ~45k fresh each).
    static func qaRoute(prior: JSON, diff: (lines: Int, files: Int)) -> (recheck: Bool, tier: String?, why: String) {
        guard !prior["commit"].s.isEmpty, !prior["passed"].isNull else { return (false, nil, "first review of this change") }
        guard diff.files > 0 else { return (false, nil, "full review: nothing to diff against the last report") }
        let tier = Config.get("qa")["recheck_tier"].str ?? "standard"
        return (true, tier, "re-check of \(diff.lines) lines in \(diff.files) file(s) since the last QA report, at the \(tier) tier")
    }

    /// The candidate's automated proof is complete: its checks pass and `report` meets every criterion's automated need.
    static func automatedProofComplete(_ w: JSON, _ acc: [String], _ report: JSON, _ candidate: String) throws -> Bool {
        let l = try Proof.ledger(w, criteria: acc, report: report, candidate: candidate)
        return l["checks_pass"].truthy && l["failed"].arr.isEmpty && !l["items"].arr.contains { $0["missing"].strings.contains("automated") }
    }

    /// Prompt for a re-check: the earlier report, and only the diff since it.
    static func recheckPrompt(_ prior: JSON, since: String, acc: [String]) -> String {
        let open = prior["findings"].arr.prefix(8).map { "- \($0["severity"].s) \($0["title"].s.cut(160))" + ($0["file"].s.isEmpty ? "" : " (\($0["file"].s))") }
        let checks = prior["acceptance_checks"].arr.prefix(12).map { c in
            "- \(c["criterion"].s.cut(100)): \(c["passed"].truthy ? "passed" : "not passed") [\(c["method"].s)] \(c["evidence"].s.cut(160))"
        }
        return "RE-CHECK. QA already reviewed this work at \(prior["commit"].s.cut(10)) and its report stands except where the fix since then changes it. "
            + "Review only `git diff \(since.cut(12))..HEAD`; do not re-read the rest of the change.\nEarlier open findings:\n"
            + (open.isEmpty ? "- none\n" : open.joined(separator: "\n") + "\n")
            + "Earlier acceptance checks:\n" + (checks.isEmpty ? "- none\n" : checks.joined(separator: "\n") + "\n")
            + "Say for each earlier finding whether the diff fixes it; report only new defects the diff introduces. The studio's build and tests "
            + "already passed at this commit: do not rerun the full suite; run only a test that covers the diff when it needs fresh evidence. "
            + "Re-check with fresh evidence only the acceptance criteria this diff can affect; copy every other check from the earlier report unchanged, "
            + "its evidence prefixed 'carried from QA at \(prior["commit"].s.cut(10)):'. A simulator is not real-device evidence. Mark each finding kind "
            + "defect or proof-gap, and explains_report when it alone could cause the reported problem."
    }

    /// Proof gate. A passing agent verdict is not completion: every criterion needs evidence of the classes it requires, recorded
    /// by the studio for this exact candidate (Proof). In order: run the project's checks if this commit has no passing record;
    /// collect hardware evidence itself (`device`) when a device or this Mac can run it; have an independent agent audit agent-made
    /// proof where it decides the outcome (`audit`); only then ask the owner — one list of quick checks for what only a person can
    /// observe. Failed proof is a defect and goes back to the bounded debug loop with the runtime evidence that shows it.
    static func acceptanceGate(_ s: inout JSON) throws -> String? {
        try stage(s, "acceptance_gate", "verify completion evidence")
        let (w, p) = try ctx(s), wid = s["work_id"].int, acc = acceptance(s, w)
        let candidate = firstNonEmpty(s["candidate_sha"].s, Git.head(p["workdir"].s))
        let extra = Set(s["audit_owner"].strings)
        let gapsOnly = s["qa"]["gaps_only"].truthy && s["qa"]["commit"].s == candidate   // QA: code correct, only evidence missing
        let ownerProven = s["owner_proven"].s == candidate        // the owner's answers completed the proof: no device run or audit
        var ledger = try Proof.ledger(w, criteria: acc, report: s["qa"], candidate: candidate, extraOwner: extra)
        _ = try? Adaptive.recordLedger(ledger, work: w, project: p) // telemetry cannot block proof or an owner decision
        if !ledger["checks_pass"].truthy, s["gate_checks"].s != candidate {     // e.g. reopened after a hand fix: check this commit, free
            s["gate_checks"] = J(candidate)
            let before = try DB.one("SELECT MAX(id) m FROM evidence")?["m"].int ?? 0
            let res = try runChecks(wid, p)
            // the tree is the candidate plus QA's test commit: a pass here proves the candidate's code (as a device run does)
            try DB.x("UPDATE evidence SET commit_sha=? WHERE work_id=? AND id>?", candidate, wid, before)
            if !res["ok"].truthy {
                return proofFailure(&s, res["results"].arr.map { ["severity": "P1", "title": J("Check fails at the candidate: \($0["target"].s)"),
                                                                  "detail": J($0["summary"].s.cut(600)), "file": ""] }, origin: "checks")
            }
            ledger = try Proof.ledger(w, criteria: acc, report: s["qa"], candidate: candidate, extraOwner: extra)
            _ = try? Adaptive.recordLedger(ledger, work: w, project: p)
        }
        s["proof"] = ["commit": J(candidate), "lines": J(Proof.lines(ledger))]
        // A check that still fails at this candidate (the gate already ran them here) is a defect, not a proof gap: "owner
        // confirms" answers need passing checks, so the owner would get a list that no answer can settle.
        if !ledger["checks_pass"].truthy {
            var seen = Set<[String]>()
            let failing = try DB.q("SELECT kind, check_name, target, result, summary FROM evidence WHERE work_id=? AND commit_sha=? ORDER BY id DESC", wid, candidate)
                .filter { Proof.checkKinds.contains($0["kind"].s) && $0["check_name"].s != "launch"
                    && seen.insert([$0["kind"].s, $0["check_name"].s, $0["target"].s]).inserted && $0["result"].s == "fail" }
            if !failing.isEmpty {
                return proofFailure(&s, failing.prefix(3).map { ["severity": "P1", "title": J("Check fails at the candidate: \($0["target"].s)"),
                                                                  "detail": J($0["summary"].s.cut(600)), "file": ""] }, origin: "checks")
            }
        }
        let findings = Proof.findings(ledger)
        // QA passed this candidate and nothing failed: what is missing is evidence, which another QA/debug round cannot make
        // (work 23 ran 5 QA + 4 debug rounds that each said "fix correct, needs device/owner"). Device step once, then the owner.
        if !findings.isEmpty { return proofFailure(&s, findings, origin: "device") }
        let hardware = ledger["items"].arr.contains { $0["missing"].strings.contains("real-device") }
        if hardware, !gapsOnly, !ownerProven, s["device_run"]["commit"].s != candidate, Config.get("proof.device") != .bool(false),
           Config.get("workflow.checks").s == "sim" || (Checks.commands(p).isEmpty && !Apple.xcproject(p).0.isEmpty) {
            return "device"
        }
        if ledger["proven"].truthy, !gapsOnly, !ownerProven, Proof.auditNeeded(w, ledger), s["audit"]["commit"].s != candidate { return "audit" }
        if ledger["proven"].truthy {
            for it in ledger["items"].arr where it["why"]["real-device"].s == "QA" {     // QA saw a hardware need the rules missed: weak label
                Learn.label(it["criterion"].s, device: true, owner: it["why"]["owner"].s == "QA", weight: 0.5, source: "qa")
            }
            Lessons.confirm(&s, p["slug"].s, "proof", proof: firstNonEmpty(s["device_run"]["summary"].s, "owner check"))
            Lessons.repeatCase(s, w, p["slug"].s)
            s["proof_failure"] = .null
            s["verification"] = ["status": "passed", "commit": J(candidate)]
            s["blocked"] = .null
            return ["product", "release"].contains(w["kind"].s) || w["payload"]["package"].truthy ? "package" : nil
        }
        // Only a person can supply what is still missing.
        let checks = Proof.quickChecks(ledger)
        var need = ledger["items"].arr.filter { $0["status"].s == "missing" }.map { it in
            "\(it["id"].s) (" + it["missing"].strings.map { $0 == "owner" ? "owner check" : $0 == "automated" ? "owner confirms" : "physical device" }.joined(separator: ", ") + ")"
        }
        if gapsOnly, need.isEmpty { need = s["qa"]["proof_gaps"].arr.map { $0["title"].s.cut(120) } }
        s["verification"] = ["status": "human-needed", "commit": J(candidate), "missing": J(need), "checks": J(checks.map { $0["check"].s }),
                             "ids": J(checks.map { $0["id"].s })]
        s["blocked"] = J("verification needed: " + need.joined(separator: "; "))
        try DB.workSet(wid, ["next_action": Proof.ownerAction(checks, candidate: candidate, mac: Proof.onMac(p, w), deviceRun: s["device_run"])])
        return nil
    }

    /// Failed proof is a real defect: like a QA finding it gets its own fix rounds (the owner gets it when a round changed nothing
    /// or the rounds are used up). The lesson from its fix is saved only once the proof gate passes.
    static func proofFailure(_ s: inout JSON, _ findings: [JSON], origin: String) -> String {
        s["qa"]["passed"] = false
        s["qa"]["findings"] = .array(findings)
        s["verify"] = ["ok": false, "results": .array(findings)]
        s["proof_failure"] = J(origin)
        // Missing proof alone is not a model-quality failure; only a failing check or device run is a reliable negative label.
        if ["checks", "device"].contains(origin) {
            try? candidateOutcome(&s, "rejected", "proof failed (\(origin)): " + findings.map { $0["title"].s.cut(120) }.joined(separator: "; "))
        }
        let fixes = s["qa_fix_round"].int
        if fixes >= Config.get("debug_rounds").int || (fixes > 0 && s["debug_changed"] == .bool(false)) { return "qa_unresolved" }
        s["qa_fix_round"] = .int(fixes + 1)
        return "debug"
    }

    /// The criterion an id names (AC0 = the reported behavior).
    static func criterion(_ s: JSON, _ w: JSON, _ id: String) -> String {
        if id == Proof.reportedId { return Proof.requirements(w, [], [:]).first?["criterion"].s ?? w["title"].s }
        let acc = acceptance(s, w), i = (Int(id.dropFirst(2)) ?? 0) - 1
        return acc.indices.contains(i) ? acc[i] : ""
    }

    /// Hardware evidence the studio collects itself, without an agent: DeviceRun on a ready iPhone/iPad (this Mac for a macOS app).
    static func deviceStep(_ s: inout JSON) throws -> String? {
        try stage(s, "device", "run on real hardware")
        let (w, p) = try ctx(s), wid = s["work_id"].int
        let candidate = firstNonEmpty(s["candidate_sha"].s, Git.head(p["workdir"].s))
        let r = try DeviceRun.run(p, w, candidate: candidate)
        s["device_run"] = ["commit": J(candidate), "result": r["result"], "summary": J(r["summary"].s.cut(400)), "device": r["device"],
                           "blocker": J(r["blocker"].s.cut(300)), "probes": r["probes"], "crash": J(r["crash"]["signature"].s.cut(300))]
        Activity.append(wid, "📱 hardware run \(r["result"].s): \(r["summary"].s.cut(160))")
        guard r["result"].s == "fail" else { return "acceptance_gate" }
        for pr in r["probes"].arr where !pr["pass"].truthy {           // it failed only on hardware: that criterion needs hardware proof
            let c = criterion(s, w, pr["id"].s)
            if !c.isEmpty { Learn.label(c, device: true, owner: false, weight: 1, source: "device") }
        }
        return proofFailure(&s, r["findings"].arr, origin: "device")
    }

    /// The costly stage, only where agent-made proof decides the outcome (Proof.auditNeeded): an agent independent of the builder
    /// reads the ledger and the code each probe or test lives in and says, per criterion, whether the evidence really shows it.
    /// It can only take a pass away: unproven criteria become owner checks (only a person can observe them) or findings for the
    /// debug loop (a better test or probe could prove them).
    static func audit(_ s: inout JSON) throws -> String? {
        try stage(s, "audit", "independent evidence audit")
        let (w, p) = try ctx(s), wid = s["work_id"].int, acc = acceptance(s, w)
        let candidate = firstNonEmpty(s["candidate_sha"].s, Git.head(p["workdir"].s))
        let ledger = try Proof.ledger(w, criteria: acc, report: s["qa"], candidate: candidate, extraOwner: Set(s["audit_owner"].strings))
        let (data, r) = try Experts.dispatch(wid, "audit", "qa", "Evidence audit: \(w["title"].s)",
            "Audit the proof below for commit \(candidate.cut(10)). For each criterion id decide whether its recorded evidence actually "
            + "demonstrates the criterion, not merely that code ran: a probe that checks something weaker than the criterion (a request was "
            + "scheduled, but the criterion says it rings), a test that does not exercise it, or evidence from another device class does not prove "
            + "it. Read only the code the evidence names (file_search for StudioProbe.check(\"<id>\" or the test name; at most ~150 lines each); do "
            + "not build, run tests or change files. Owner-confirmed criteria are proven. Return one item per criterion id.\n\nPROOF LEDGER:\n"
            + Proof.lines(ledger).joined(separator: "\n"),
            Schemas.proofAudit, risk: Verification.risk(wid, kind: w["kind"].s), avoidProvider: s["build"]["provider"].str,
            attempt: s["debug_round"].int, write: [], specialist: "qa_debug")
        try Experts.outcome(r["id"].optInt, "verified", data["verdict"].s)
        let known = Set(ledger["items"].arr.map { $0["id"].s })
        let bad = data["items"].arr.filter { !$0["proven"].truthy && known.contains($0["id"].s.uppercased()) }
        let toOwner = bad.filter { $0["next"].s == "owner-check" }.map { $0["id"].s.uppercased() }
        s["audit"] = ["commit": J(candidate), "verdict": data["verdict"], "summary": J(data["summary"].s.cut(400)), "items": data["items"], "provider": r["provider"]]
        if !toOwner.isEmpty {
            s["audit_owner"] = J(Array(Set(s["audit_owner"].strings + toOwner)).sorted())
            for id in toOwner { Learn.label(criterion(s, w, id), device: true, owner: true, weight: 0.5, source: "audit") }
            Activity.append(wid, "🔎 audit: \(toOwner.joined(separator: ", ")) can only be confirmed by a person")
        }
        let fixes = bad.filter { $0["next"].s != "owner-check" }
        if !fixes.isEmpty {
            return proofFailure(&s, fixes.map { ["severity": "P1", "title": J("Evidence does not prove \($0["id"].s.uppercased())"),
                                                 "detail": J($0["reason"].s.cut(600)), "file": ""] }, origin: "audit")
        }
        return "acceptance_gate"
    }

    /// QA findings that debugging cannot fix (device, store or business checks only the owner can do) become open failure
    /// records. A product still gets a reviewable package whose manifest lists them as unresolved; other kinds stop as blocked.
    static func qaUnresolved(_ s: inout JSON) throws -> String? {
        let (w, p) = try ctx(s), wid = s["work_id"].int
        let ids = try Array(Set(s["qa"]["findings"].arr.map { f in
            try Scheduler.recordFailure(p["slug"].s, wid, "QA \(f["severity"].s): \(f["title"].s)", f["detail"].s,
                                        attempts: J(["debug rounds: \(s["debug_round"].int)"]).dump(), verification: "independent QA", next: "owner check or decision")
        })).sorted()
        if ["product", "release"].contains(w["kind"].s) {
            // Only here, where the run goes on. Other kinds stop, and the owner hears that they are blocked at once.
            try Notify.send(p["slug"].str, "QA findings need you", Notify.body(
                "\(ids.count) QA finding(s) on '\(w["title"].s)' could not be fixed by the debug loop.", evidence: ids.map { "failure \($0)" },
                recommended: "review them in the Studio app or with `studio status`; device and store checks need you",
                costOfWaiting: "the release package lists them as unresolved; nothing ships without your approval"), urgency: "normal")
            s["qa"]["unresolved"] = J(ids)
            return "package"
        }
        s["blocked"] = .string("QA findings need the owner (failures \(ids.map(String.init).joined(separator: ", ")))")
        return nil
    }

    static func package(_ s: inout JSON) throws -> String? {
        try stage(s, "package", "prepare the listing and release manifest")
        let (w, p) = try ctx(s), wid = s["work_id"].int
        let (data, r) = try Experts.dispatch(wid, "package", "release", "Release package for \(p["name"].s)",
                                             "Prepare the App Store listing, privacy answers, review notes and screenshot plan.", Schemas.releasePackage)
        let listing = data.dump(indent: 1)
        try write(p, wid, "store/listing.json", listing)
        try commit(p, &s, "package", r, "store: listing for \(p["name"].s)")
        let pay = w["payload"]
        let m = try Release.manifest(p["slug"].s, wid, pay["version"].isNull ? "1.0" : pay["version"].description,
                                     pay["build"].isNull ? "1" : pay["build"].description, .string(sha256Hex(listing).cut(12)))
        try Experts.outcome(r["id"].optInt, data["listing"]["name"].truthy ? "verified" : "rejected")
        s["package"] = ["manifest": m["path"], "scope": m["scope"], "attestations": data["attestations_needed"]]
        return "gate"
    }

    static func gate(_ s: inout JSON) throws -> String? {
        try stage(s, "gate", "owner approval")
        guard s["package"].truthy else { return "package" }
        let (_, p) = try ctx(s), wid = s["work_id"].int
        if try Release.policy(p["slug"].s)["mode"].s == "prepare" {
            s["approval"] = ["state": "not-requested", "reason": "policy is prepare-only"]
            return nil
        }
        let sc = s["package"]["scope"]
        var aid = s["gate_approval"].s
        // A request that expired unanswered is asked again (the owner chose "try again"); a denial or a used approval stands.
        if !aid.isEmpty, try DB.one("SELECT state FROM approvals WHERE id=?", aid)?["state"].s == "expired" { aid = "" }
        if aid.isEmpty {
            aid = try Approvals.request(p["slug"].s, "upload", sc, workId: wid, summary: "Upload \(p["name"].s) \(sc["version"].s) (\(sc["build"].s))",
                                        evidence: [s["package"]["manifest"].s], recommended: "approve if the manifest and evidence look right",
                                        deferConsequence: "the build stays prepared; nothing is uploaded").0
            s["gate_approval"] = .string(aid)                    // saved with the checkpoint: a re-run asks about the same request
        }
        let state = try DB.one("SELECT state FROM approvals WHERE id=?", aid)?["state"].s ?? "missing"
        if state == "pending" {
            try DB.workSet(wid, ["next_action": "owner: answer approval \(aid) in the Studio app (or `studio approve <code>`)"])
            throw StudioError.awaitingApproval(aid)
        }
        s["approval"] = ["id": J(aid), "state": J(state)]
        return state == "approved" ? "release" : nil
    }

    static func releaseNode(_ s: inout JSON) throws -> String? {
        try stage(s, "release", "upload")
        guard s["package"].truthy else { return "package" }
        let (_, p) = try ctx(s)
        guard let m = JSON.parse(Files.read(s["package"]["manifest"].s)) else { throw StudioError.runtime("release manifest is missing") }
        var svc: ReleaseService?
        if Config.get("workflow.release_service").s == "sim" {
            let mode = try DB.kvGet("sim_release_mode").str ?? "ok"      // one-shot fault injection (soak)
            try DB.kvSet("sim_release_mode", .null)
            svc = SimService(mode)
        }
        // TODO: Select ASCService here after the live upload path has been validated end to end; Studio releases stay dry-run until then.
        s["release"] = try Release.execute(p["slug"].s, "upload", m, approvalId: s["approval"]["id"].str, service: svc)
        return nil
    }

    // ---------------------------------------------------------------- run
    static func save(_ workId: Int, _ next: String, _ state: JSON) throws {
        try Wiring.checkpointer.save(workId, Checkpoint(next: next, state: state))
    }

    /// The owner chose "I have fixed it: try again": a run that ended blocked (QA findings or failing checks) gets one fresh
    /// check. Without this the finished checkpoint would only report the old block again. The round number moves on so the
    /// earlier QA result (cached per round) is not reused.
    /// Returns whether there was a blocked, finished run to reopen.
    @discardableResult
    public static func reopen(_ workId: Int) throws -> Bool {
        guard let row = try DB.one("SELECT next, state FROM wf WHERE work_id=?", workId), row["next"].s.isEmpty,
              var st = JSON.parse(row["state"].str), st["blocked"].truthy else { return false }
        let next = st["blocked"].s.hasPrefix("verification needed:") ? "acceptance_gate" : st["blocked"].s.hasPrefix("QA findings") ? "qa" : "verify"
        st["blocked"] = .null
        st["debug_changed"] = .null
        if st["device_run"]["result"].s != "pass" { st["device_run"] = .null }   // a blocked or missing device run is tried again
        st["qa_fix_round"] = .null                               // a fresh start: QA findings that remain get fix rounds again
        st["qa_runs"] = .null                                   // and QA its round cap
        st["reopened"] = true
        st["qa"]["commit"] = .null                               // the owner asked for a fresh check: QA may judge this commit again
        st["debug_round"] = .int(st["debug_round"].int + 1)
        try save(workId, next, st)
        return true
    }

    /// Point work `workId`'s run at step `key`, keeping its state. This step and all that follow run fresh: earlier results of its steps are
    /// kept under a key of their own, a finished block and QA's verdict on this commit are cleared, and QA's round cap restarts.
    static func rerun(_ workId: Int, from key: String) throws {
        guard var st = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", workId)?["state"].str) else {
            guard let w = try DB.work(workId) else { throw StudioError.value("unknown work \(workId)") }
            return try save(workId, key, ["work_id": .int(workId), "project": w["project"]])
        }
        try DB.x("UPDATE steps SET key=key||'.'||id, state=CASE state WHEN 'done' THEN state ELSE 'cancelled' END WHERE work_id=? AND state IN ('done','running','paused')", workId)
        let asked = key == "release" ? [] : ["gate_approval", "approval"]          // the owner was asked about the earlier result
        if !asked.isEmpty { try Approvals.withdraw(workId, "an earlier step runs again") }
        for old in ["blocked", "debug_changed", "qa_fix_round", "qa_runs"] + asked { st[old] = .null }
        if !["verify", "debug"].contains(key) { st["qa"]["commit"] = .null }      // the same code after those two: its verdict stands
        if ["qa", "acceptance_gate", "device", "audit"].contains(key) { st["reopened"] = true }
        if st["device_run"]["result"].s != "pass" { st["device_run"] = .null }
        st["debug_round"] = .int(st["debug_round"].int + 1)
        try save(workId, key, st)
    }

    /// Record the owner's quick-check answers for the candidate: one owner-observed evidence row per check. `failed` names the
    /// checks (ids like AC2) that still fail; empty means every check took `passed`. All passing rechecks only the zero-token proof
    /// gate; any failure returns the same work item to the bounded debug loop with the observation, preserving its history.
    /// What the owner can answer for a stopped run, whatever stopped it (proof gate, token budget, a failure): the candidate
    /// and the quick checks of every criterion still missing owner or real-device evidence. nil = nothing a person can add.
    public static func ownerPending(_ workId: Int) throws -> JSON? {
        guard let w = try DB.work(workId), let row = try DB.one("SELECT state FROM wf WHERE work_id=?", workId),
              let st = JSON.parse(row["state"].s) else { return nil }
        if st["blocked"].s.hasPrefix("verification needed:") {
            return ["candidate": st["verification"]["commit"], "checks": st["verification"]["checks"], "ids": st["verification"]["ids"], "gate": true]
        }
        let candidate = firstNonEmpty(st["candidate_sha"].s, st["proof"]["commit"].s, st["verification"]["commit"].s)
        guard !candidate.isEmpty else { return nil }              // nothing built yet: there is nothing to test on a device
        let ledger = try Proof.ledger(w, criteria: acceptance(st, w), report: st["qa"], candidate: candidate, extraOwner: Set(st["audit_owner"].strings))
        let checks = Proof.quickChecks(ledger)
        guard !checks.isEmpty else { return nil }
        return ["candidate": J(candidate), "checks": J(checks.map { $0["check"].s }), "ids": J(checks.map { $0["id"].s }), "gate": false]
    }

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

    /// Run or resume one work item to completion and return its final state. A finished step is never run again: after a crash
    /// or an error the run continues at the step that did not finish. Throws `.awaitingApproval`, `.waitForQuota`, `.blocked`,
    /// `.paused`, `.cancelled`.
    @discardableResult
    public static func run(_ workId: Int) throws -> JSON {
        guard let w = try DB.work(workId) else { throw StudioError.value("unknown work \(workId)") }
        var state: JSON = ["work_id": .int(workId), "project": w["project"]]
        var next = entry(w)
        if let saved = try Wiring.checkpointer.load(workId) {
            if !saved.state.isNull { state = saved.state }
            next = saved.next
        } else {
            if w["kind"].s == "feature", requestedCriteria(w).isEmpty {
                state["feature_brief"] = J(Verification.brief(w).lines.joined(separator: " "))
            }
            try save(workId, next, state)
        }
        let root = Spans.workRoot(workId, w["project"].s, w["title"].str ?? "work \(workId)")
        Spans.push(root)
        defer { Spans.pop() }
        do {
            state = try pipeline().run(thread: workId, from: Checkpoint(next: next, state: state), attrs: SpanAttributes(run: workId, scope: w["project"].s))
        } catch {
            // a wait keeps the root open for the resumed run; anything else ends this attempt (a retry opens a new root)
            if !Spans.waiting(error) { Spans.close(root, ok: false, error: "\(error)") }
            throw error
        }
        Spans.close(root, ok: !state["blocked"].truthy, error: state["blocked"].s)
        if state["blocked"].truthy { throw StudioError.blocked(state["blocked"].s) }
        return state
    }
}
