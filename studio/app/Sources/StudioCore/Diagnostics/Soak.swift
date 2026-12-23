// Unattended soak run on the Sim provider with fault injection, then invariant checks.
//
//   GAME_STUDIO_HOME=/tmp/soakhome studio soak --seconds 28800 --projects 3
//
// Refuses to run against the real studio home. Faults: provider throttles, provider failures, failing checks, ambiguous uploads,
// pause/resume, cancellation, scheduler crash and restart. The simulated owner answers approvals from the local outbox.
// Time is compressed: retry backoff and quota waits are shortened so hours of behaviour fit into minutes.
@_spi(Internal) import SwilChainCore
import Foundation

/// Small seeded generator (SplitMix64) so a soak run can be repeated.
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

public enum Soak {
    static let kinds = ["product", "feature", "fix", "release"]
    static let faultKinds = ["none", "none", "throttle", "fail", "checks", "device", "pause", "cancel", "ambiguous", "enqueue", "enqueue"]

    static func guardHome() throws {
        if Files.resolve(Config.gsHome()) == Files.resolve(Config.userStudioHome) {
            throw StudioError.value("soak must run with GAME_STUDIO_HOME pointing at a scratch directory")
        }
    }

    static func setup(_ n: Int, _ parent: String) throws -> [String] {
        for p in ["claude", "codex"] { try Config.set("providers.\(p).sim", true) }
        try Config.set("workflow.checks", "sim")
        try Config.set("workflow.release_service", "sim")
        try Config.set("notify.channels", ["sim"])
        try DB.kvSet("sim", ["claude": ["used_pct": 20], "codex": ["used_pct": 40]])
        var slugs: [String] = []
        for i in 0..<n {
            let p = try Projects.new("Soak \(i)", parent: parent, scaffold: false)
            if i % 2 == 1 { try DB.x("UPDATE projects SET policy=? WHERE slug=?", "{\"release\": {\"mode\": \"submit\"}}", p["slug"]) }
            slugs.append(p["slug"].s)
        }
        return slugs
    }

    static func codes() -> [String] {
        Rx("studio approve (\\w{4}-\\w{4})").all(Files.read(Notify.outboxPath()) ?? "").map { $0[1] }
    }

    /// One random fault (or none) per round.
    static func inject(_ rng: inout SeededRNG, _ slugs: [String], _ faults: inout [String: Int], _ paused: inout [String]) throws {
        let f = faultKinds.randomElement(using: &rng)!
        var s = try DB.kvGet("sim")
        if s.isNull { s = [:] }
        func build() -> JSON { ["version": "1.0", "build": J(String(Int.random(in: 1...1_000_000, using: &rng)))] }
        switch f {
        case "throttle":
            let prov = ["claude", "codex"].randomElement(using: &rng)!
            var me = s[prov].isNull ? [:] : s[prov]
            me["throttle_until"] = .double(now() + Double.random(in: 0.2...1.0, using: &rng))
            s[prov] = me
        case "fail":
            let prov = ["claude", "codex"].randomElement(using: &rng)!
            var me = s[prov].isNull ? [:] : s[prov]
            me["fail_times"] = 1
            s[prov] = me
        case "checks":
            try DB.kvSet("sim_checks", .array(try DB.kvGet("sim_checks").arr + Array(repeating: "fail", count: Int.random(in: 1...4, using: &rng))))
        case "device":
            try DB.kvSet("sim_checks", .array(["blocked"] + (try DB.kvGet("sim_checks").arr)))
        case "pause":
            let slug = slugs.randomElement(using: &rng)!
            try Projects.setProjectState(slug, "paused")
            paused.append(slug)
        case "cancel":
            let open = try DB.q("SELECT id FROM work WHERE state IN ('queued','waiting_quota')")
            if let w = open.randomElement(using: &rng) { try Projects.setWorkState(w["id"].int, "cancel") }
        case "ambiguous":
            try DB.kvSet("sim_release_mode", "ambiguous_after_success")
        case "enqueue":
            try Projects.enqueue(slugs.randomElement(using: &rng)!, kinds.randomElement(using: &rng)!,
                                 "soak item \(Int.random(in: 1...9999, using: &rng))", payload: build())
        default: break
        }
        try DB.kvSet("sim", s)
        faults[f, default: 0] += 1
    }

    /// The simulated owner: lifts pauses, answers every pending approval (mostly approve), unblocks blocked items.
    static func ownerRound(_ rng: inout SeededRNG, _ faults: inout [String: Int], _ paused: inout [String]) throws {
        for slug in paused { try Projects.setProjectState(slug, "active") }
        paused = []
        var seen = Set(try DB.kvGet("soak_answered").strings)
        for code in codes() where !seen.contains(code) {
            seen.insert(code)
            try DB.kvSet("soak_answered", J(seen.sorted()))
            do {
                _ = try Approvals.respond(code, Double.random(in: 0..<1, using: &rng) < 0.2 ? "deny" : "approve", NSUserName())
                faults["approval_answered", default: 0] += 1
            } catch StudioError.approval {}
        }
        for w in try DB.q("SELECT id FROM work WHERE state='blocked' AND blocker LIKE 'device disconnected%'") {
            try DB.workSet(w["id"].int, ["state": "queued", "blocker": ""])          // the owner reconnected the device
            faults["device_reconnected", default: 0] += 1
        }
        try DB.x("UPDATE work SET not_before=0 WHERE state IN ('queued','waiting_quota')")      // compress backoff and quota waits
    }

    public static func checkInvariants() throws -> [String: Bool] {
        var inv: [String: Bool] = [:]
        let me = NSUserName()
        inv["audit_chain"] = try DB.auditVerify().ok
        inv["no_running"] = try DB.q("SELECT id FROM work WHERE state='running'").isEmpty
        inv["no_leases_left"] = try DB.q("SELECT resource FROM leases").isEmpty
        let done = try DB.q("SELECT key FROM external_actions WHERE state='done' AND key LIKE '%:sim'")
        inv["uploads_match_service"] = done.count == (try DB.kvGet("sim_asc").obj.count)
        inv["no_duplicate_upload"] = try DB.q("SELECT 1 FROM audit WHERE event='release.failed' AND data LIKE '%duplicate upload%'").isEmpty
        inv["approvals_bound"] = try DB.q("SELECT decided_by FROM approvals WHERE state IN ('approved','used','denied')")
            .allSatisfy { ["policy", me].contains($0["decided_by"].s) }
        // every attempt of a performed upload carried an owner- or policy-decided approval
        inv["uploads_had_approval"] = try done.allSatisfy { d in
            let aids = Set(try DB.q("SELECT data FROM audit WHERE event='release.attempt' AND ref=?", d["key"]).map { (JSON.parse($0["data"].str) ?? [:])["approval"].s })
            return try !aids.isEmpty && aids.allSatisfy { a in
                try !a.isEmpty && (DB.one("SELECT decided_by FROM approvals WHERE id=?", a)?["decided_by"].truthy ?? false)
            }
        }
        inv["all_settled"] = try DB.q("SELECT id FROM work WHERE state NOT IN ('done','failed','cancelled','blocked','waiting_approval')").isEmpty
        return inv
    }

    /// `maxRounds` is for tests.
    public static func run(seconds: Double = 60, projects n: Int = 3, seed: Int = 0, parent: String? = nil, maxRounds: Int = .max) throws -> JSON {
        try guardHome()
        var rng = SeededRNG(seed)
        let slugs = try setup(n, parent ?? Files.join(Config.home(), "soak-products"))
        for slug in slugs {
            for k in kinds {
                try Projects.enqueue(slug, k, "initial \(k)", payload: ["version": "1.0", "build": J(String(Int.random(in: 1...1_000_000, using: &rng)))])
            }
        }
        var faults: [String: Int] = [:], paused: [String] = [], rounds = 0, restarts = 0
        let t0 = now()
        var s = Scheduler(maxParallel: 2)
        while now() - t0 < seconds, rounds < maxRounds {           // tests bound rounds, not time, so a run is the same on any machine
            rounds += 1
            try inject(&rng, slugs, &faults, &paused)
            try s.tick(wait: true)
            if Double.random(in: 0..<1, using: &rng) < 0.1 {     // crash and restart: a running row survives, a new scheduler recovers it
                if let q = try DB.one("SELECT id FROM work WHERE state='queued' ORDER BY RANDOM() LIMIT 1") { try DB.workSet(q["id"].int, ["state": "running"]) }
                s.waitAll()
                s = Scheduler(maxParallel: 2)
                try s.recover()
                restarts += 1
            }
            try ownerRound(&rng, &faults, &paused)
        }
        for _ in 0..<60 {                                        // settle: no new faults, owner keeps answering
            try DB.kvSet("sim", ["claude": ["used_pct": 20], "codex": ["used_pct": 40]])
            try DB.kvSet("sim_checks", [])
            try ownerRound(&rng, &faults, &paused)
            if try s.tick(wait: true).isEmpty, try Approvals.pending().isEmpty { break }
        }
        s.waitAll()
        faults["reconciled_by_sweep"] = try Release.reconcilePending(SimService()).0
        var states: JSON = [:]
        for r in try DB.q("SELECT state, COUNT(*) n FROM work GROUP BY state") { states[r["state"].s] = r["n"] }
        let inv = try checkInvariants()
        return ["ok": .bool(inv.values.allSatisfy { $0 }), "seconds": .double(round1(now() - t0)), "rounds": .int(rounds), "restarts": .int(restarts),
                "faults": J(faults), "work": states, "steps": try DB.one("SELECT COUNT(*) n FROM steps")!["n"], "invariants": J(inv)]
    }
}
