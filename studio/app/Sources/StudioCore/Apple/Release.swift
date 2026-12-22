// Release packaging, approval-gated external actions and reconciliation.
//
// Default policy: prepare a reviewable build and listing only. Every external action (upload, submit for review, release) goes
// through `execute()`, which re-checks the owner's approval against recomputed state, records the action under an idempotency key
// before calling the service, and on an ambiguous outcome asks the service what happened before any retry. Nothing is uploaded
// twice. The default service is a dry run; `SimService` proves reconciliation in tests, and the App Store Connect service stays
// disconnected from Workflow until the live upload path is validated end to end.
@_spi(Internal) import SwilChainCore
import Foundation

public protocol ReleaseService: AnyObject {
    var name: String { get }
    func perform(_ action: String, _ m: JSON) throws -> JSON
    func find(_ action: String, _ m: JSON) throws -> JSON?
}

/// Records what would be sent. Used until an App Store Connect key and paid membership exist.
public final class DryRunService: ReleaseService {
    public let name = "dry-run"
    public init() {}
    public func perform(_ action: String, _ m: JSON) throws -> JSON { ["dry_run": true, "action": J(action), "build": m["scope"]["build"]] }
    public func find(_ action: String, _ m: JSON) throws -> JSON? { nil }
}

/// Simulated App Store Connect for reconciliation tests. Its record of performed actions lives in kv `sim_asc`, like a real
/// service's state, so a new instance (after a crash) still finds earlier uploads.
/// modes: ok | fail | ambiguous_after_success | ambiguous_before.
public final class SimService: ReleaseService {
    public let name = "sim"
    public var mode: String
    public var calls = 0
    public init(_ mode: String = "ok") { self.mode = mode }

    func key(_ action: String, _ m: JSON) -> String { "\(m["project"].s):\(action):\(m["scope"]["build"].s)" }

    public func perform(_ action: String, _ m: JSON) throws -> JSON {
        calls += 1
        try DB.kvSet("sim_asc_calls", .int(try DB.kvGet("sim_asc_calls").int + 1))
        if mode == "fail" { throw StudioError.release("service rejected the request") }
        if mode == "ambiguous_before" {
            mode = "ok"
            throw StudioError.transport("connection reset before the request was read")
        }
        var done = try DB.kvGet("sim_asc")
        let k = key(action, m)
        if !done[k].isNull { throw StudioError.release("duplicate upload: build already exists") }     // what the real service would say
        done[k] = ["id": J("sim-\(action)-\(m["scope"]["build"].s)")]
        try DB.kvSet("sim_asc", done)
        if mode == "ambiguous_after_success" {
            mode = "ok"
            throw StudioError.transport("timed out waiting for the response")
        }
        return done[k]
    }

    public func find(_ action: String, _ m: JSON) throws -> JSON? {
        let v = try DB.kvGet("sim_asc")[key(action, m)]
        if v.isNull { return nil }       // not a ternary: `nil` there would become JSON.null, which reads as "found"
        return v
    }
}

public enum Release {
    static let actions = ["upload", "submit_review", "release"]
    static let nonCode = ["docs/", "store/", ".game/", "README", "AGENTS.md", "CLAUDE.md"]

    // What is watched after each stage, how often, and when it becomes a blocking notification.
    static let monitoring = JSON.parse("""
    {"testflight": {"every_h": 24, "watch": ["processing state", "crashes", "tester feedback"], "blocking": "build processing failed"},
     "in_review": {"every_h": 6, "watch": ["review status", "resolution center messages"], "blocking": "rejected or metadata rejected"},
     "live": {"every_h": 24, "watch": ["crash-free sessions", "new crash signatures", "rating", "reviews"],
              "blocking": "crash-free below monitor.crash_free_min_pct, or a new crash seen monitor.new_crash_min_count times"}}
    """)!

    // Stage -> options, in the order the studio recommends them.
    static let recovery = JSON.parse("""
    {"upload": ["re-run the upload: the idempotency key and find_build() prevent a duplicate", "bump the build number when the service rejected the binary"],
     "processing": ["wait (processing can take up to a few hours)", "re-upload with a new build number when processing failed"],
     "in_review": ["answer the reviewer in the Resolution Center", "fix and resubmit with a new build", "withdraw the submission (owner approval)"],
     "rejected": ["fix the cited guideline issue, rebuild, re-test, request a new approval", "appeal (owner decision)"],
     "live": ["expedited fix release (new approval)", "remove from sale (owner approval)", "phased release pause (owner approval)"]}
    """)!

    public static func policy(_ project: String) throws -> JSON {
        var out: JSON = ["mode": "prepare"]
        for (k, v) in (try DB.project(project))?["policy"]["release"].obj ?? [:] { out[k] = v }
        return out
    }

    public static func scopeOf(_ project: String, _ version: String, _ build: String, _ metadataRevision: JSON, commit: String? = nil) throws -> JSON {
        guard let p = try DB.project(project) else { throw StudioError.value("unknown project \(project)") }
        return ["bundle_id": p["bundle_id"], "version": J(version), "build": J(build), "commit": J(commit ?? Git.head(p["workdir"].s)),
                "metadata_revision": metadataRevision]
    }

    /// Evidence from an earlier commit still applies when only docs, store metadata or project state changed since.
    static func sameCode(_ workdir: String, _ evCommit: String, _ head: String) -> Bool {
        if evCommit.isEmpty || evCommit == head { return !evCommit.isEmpty }
        if !Sh.run(["git", "-C", workdir, "merge-base", "--is-ancestor", evCommit, head]).ok { return false }
        return Git.names(workdir, "diff", "--name-only", "--no-renames", evCommit, head)      // code moved into docs/ is a change of the code
            .allSatisfy { f in nonCode.contains { f.hasPrefix($0) } }
    }

    /// Everything a reviewer needs to judge this build; written to the artifacts folder and returned.
    public static func manifest(_ project: String, _ workId: Int?, _ version: String, _ build: String, _ metadataRevision: JSON,
                                toolchain: JSON? = nil) throws -> JSON {
        guard let p = try DB.project(project) else { throw StudioError.value("unknown project \(project)") }
        let wd = p["workdir"].s, commit = Git.head(wd)
        let tc = try toolchain ?? Apple.toolchain()
        let ev = try DB.q("SELECT kind, check_name, target, os, device, result, commit_sha FROM evidence WHERE project=? ORDER BY id", project)
            .filter { sameCode(wd, $0["commit_sha"].s, commit) }
        var byKind: [String: [String]] = [:]
        for e in ev { byKind[e["kind"].s, default: []].append("\(e["check_name"].s) on \(e["target"].s): \(e["result"].s) @ \(e["commit_sha"].s)") }
        let devices = Set(ev.filter { $0["kind"].s == "real-device" && $0["device"].truthy && $0["result"].s == "pass" && $0["check_name"].s.contains("launch") }
            .map { "\($0["device"].s) (\($0["os"].s))" }).sorted()
        var m: JSON = ["project": J(project), "work_id": J(workId), "scope": try scopeOf(project, version, build, metadataRevision, commit: commit),
                       "toolchain": tc, "evidence": J(byKind), "tested_devices": J(devices),
                       "unresolved": J(try DB.q("SELECT check_name, symptoms FROM failures WHERE project=? AND state='open'", project)
                           .map { "\($0["check_name"].s): \($0["symptoms"].s.cut(120))" }),
                       "policy": try policy(project), "monitoring": monitoring, "recovery": recovery, "created": .double(now())]
        let path = Files.join(Config.artifacts(project, workId), "release-\(version)-\(build).json")
        try Files.write(path, m.dump(indent: 1))
        m["path"] = .string(path)
        try DB.audit("release.manifest", project: project, work: workId, ref: path, ["scope": m["scope"]])
        return m
    }

    /// Perform one external release action. Returns the stored response. Throws `.approval`, `.ambiguous` or `.release`.
    @discardableResult
    public static func execute(_ project: String, _ action: String, _ m: JSON, approvalId: String? = nil, service: ReleaseService? = nil) throws -> JSON {
        guard actions.contains(action) else { throw StudioError.release("unknown action \(action)") }
        let service = service ?? DryRunService()
        let s = m["scope"]
        let current = try scopeOf(project, s["version"].s, s["build"].s, s["metadata_revision"])
        let key = "\(project):\(action):\(s["version"].s):\(s["build"].s):\(service.name)"
        let row = try DB.one("SELECT * FROM external_actions WHERE key=?", key)
        if let r = row, r["state"].s == "done" { return JSON.parse(r["response"].str) ?? [:] }      // already performed: report it, do nothing
        if try policy(project)["mode"].s == "prepare", service.name != "dry-run", approvalId == nil {
            throw StudioError.approval("project policy is 'prepare': external actions need an explicit approval")
        }
        if service.name != "dry-run" || approvalId != nil {
            try Approvals.check(approvalId, project, action, current)        // enforced here, at action time (dry-run too when bound)
        }
        if let r = row, ["attempting", "ambiguous"].contains(r["state"].s) {
            let found = try service.find(action, m)                          // reconcile before any retry
            try DB.audit("release.reconcile", project: project, ref: key, ["found": .bool(found != nil)])
            if let f = found {
                try DB.x("UPDATE external_actions SET state='done', response=?, updated=? WHERE key=?", f.dump(), now(), key)
                try finish(project, action, m, approvalId, service, f)
                return f
            }
        }
        if row == nil {
            try DB.x("INSERT INTO external_actions(key,project,action,state,request,created,updated) VALUES(?,?,?,?,?,?,?)",
                     key, project, action, "attempting", s.dump(), now(), now())
        }
        try DB.x("UPDATE external_actions SET state='attempting', attempts=attempts+1, updated=? WHERE key=?", now(), key)
        try DB.audit("release.attempt", project: project, ref: key, ["action": J(action), "approval": J(approvalId), "service": J(service.name)])
        let resp: JSON
        do { resp = try service.perform(action, m) } catch StudioError.transport(let e) {
            try DB.x("UPDATE external_actions SET state='ambiguous', response=?, updated=? WHERE key=?", (["error": J(e)] as JSON).dump(), now(), key)
            try DB.audit("release.ambiguous", project: project, ref: key, ["error": J(e.cut(200))])
            throw StudioError.ambiguous("\(action) outcome unknown: \(e)")
        } catch StudioError.release(let e) {
            try DB.x("UPDATE external_actions SET state='failed', response=?, updated=? WHERE key=?", (["error": J(e)] as JSON).dump(), now(), key)
            try DB.audit("release.failed", project: project, ref: key, ["error": J(e.cut(200))])
            throw StudioError.release(e)
        }
        try DB.x("UPDATE external_actions SET state='done', response=?, updated=? WHERE key=?", resp.dump(), now(), key)
        try finish(project, action, m, approvalId, service, resp)
        return resp
    }

    static func finish(_ project: String, _ action: String, _ m: JSON, _ approvalId: String?, _ service: ReleaseService, _ resp: JSON) throws {
        if let a = approvalId, service.name != "dry-run" { try Approvals.consume(a) }
        let kind = ["dry-run": "dry-run", "sim": "simulated"][service.name] ?? "real-service"
        try DB.x("INSERT INTO evidence(ts,project,work_id,kind,check_name,target,result,summary,commit_sha,detail) VALUES(?,?,?,?,?,?,?,?,?,?)",
                 now(), project, m["work_id"], kind, "release.\(action)", "app-store-connect", "done",
                 "\(action) build \(m["scope"]["build"].s) via \(service.name)", m["scope"]["commit"], resp.dump())
        try DB.audit("release.done", project: project, ["action": J(action), "service": J(service.name), "build": m["scope"]["build"]])
    }

    /// Sweep: ask the service about every external action left `attempting`/`ambiguous` (for example when its work item was
    /// cancelled or blocked before a retry). Marks found ones done; never performs an action. Returns (found, still unknown).
    public static func reconcilePending(_ service: ReleaseService) throws -> (Int, Int) {
        var found = 0, unknown = 0
        for row in try DB.q("SELECT * FROM external_actions WHERE state IN ('attempting','ambiguous') AND key LIKE ?", "%:\(service.name)") {
            let m: JSON = ["project": row["project"], "scope": JSON.parse(row["request"].str) ?? [:]]
            let hit = try service.find(row["action"].s, m)
            try DB.audit("release.reconcile", project: row["project"].str, ref: row["key"].str, ["found": .bool(hit != nil), "sweep": true])
            if let h = hit {
                try DB.x("UPDATE external_actions SET state='done', response=?, updated=? WHERE key=?", h.dump(), now(), row["key"])
                found += 1
            } else {
                try DB.x("UPDATE external_actions SET state='not_performed', updated=? WHERE key=? AND state='ambiguous'", now(), row["key"])
                unknown += 1
            }
        }
        return (found, unknown)
    }
}
