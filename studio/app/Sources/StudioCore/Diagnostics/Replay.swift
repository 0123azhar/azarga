// Replay one work item from a debug bundle on the Sim provider (`studio replay BUNDLE WORK_ID`, run by the bundle's replay.sh):
// the bundle's database in a new scratch studio home; every provider, check, device run, release and notification simulated;
// the app's repo cloned without remotes; other work and apps parked. It tests a theory about an orchestration bug (scheduler,
// workflow, routing, waits, approvals) with no tokens and no access to the owner's data or repos.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Replay {
    static let keep = 3                       // replays kept per bundle (the bundle's own retention removes the rest)

    public static func run(bundle: String, work id: Int, fromStart: Bool = false, ticks: Int = 40) throws -> (ok: Bool, head: String, lines: [String]) {
        let src = Files.join(bundle, "studio.db"), home = Config.gsHome()
        guard Files.exists(src) else { throw StudioError.value("\(bundle) has no studio.db (make a bundle with studio dump)") }
        if Files.resolve(home) == Files.resolve(Files.join(NSHomeDirectory(), ".game-studio")) {
            throw StudioError.value("replay needs GAME_STUDIO_HOME set to a new scratch folder (the bundle's replay.sh does this)")
        }
        guard !Files.exists(Config.dbPath()) else { throw StudioError.value("\(home) already holds a studio; replay into a new folder") }
        prune(home)
        try Files.mkdir(Config.home())
        try FileManager.default.copyItem(atPath: src, toPath: Config.dbPath())

        // the owner's settings with everything that reaches outside simulated
        if let c = Files.read(Files.join(bundle, "config", "overrides.json")) { try Files.write(Files.join(Config.home(), "config.json"), c) }
        try simulate(home)
        try Config.set("workflow.checks", "sim")

        guard let w = try DB.work(id) else { throw StudioError.value("work #\(id) is not in this bundle") }
        let slug = w["project"].s
        guard let p = try DB.project(slug) else { throw StudioError.value("app \(slug) is not in this bundle") }

        // the folder the studio worked in, cloned at its last commit, with no remote to push to
        let (clone, note) = try clone(p, into: home)

        // only this item runs, from its checkpoint (or from the start), with fresh simulated quota and no stale waits
        try DB.tx {
            try DB.x("UPDATE projects SET state='paused' WHERE slug<>?", slug)
            try DB.x("UPDATE projects SET state='active', repo=?, workdir=? WHERE slug=?", clone, clone, slug)
            try DB.x("UPDATE work SET state='cancelled' WHERE id<>? AND state NOT IN ('done','failed','cancelled')", id)
            try DB.x("UPDATE work SET state='queued', not_before=0, attempts=0, blocker='', next_action='', updated=? WHERE id=?", now(), id)
            if fromStart {
                try DB.x("DELETE FROM wf WHERE work_id=?", id)
                try DB.x("DELETE FROM steps WHERE work_id=?", id)
            }
            try DB.x("UPDATE approvals SET state='expired' WHERE state='pending'")
            try DB.x("DELETE FROM leases")
            try DB.x("DELETE FROM kv WHERE key IN ('paused_all','throttle','approval_hmac_key','popup_seen')")
        }
        try freshQuota()

        let spanMark = try DB.one("SELECT COALESCE(MAX(id),0) m FROM spans")?["m"].int ?? 0
        let auditMark = try DB.one("SELECT COALESCE(MAX(seq),0) m FROM audit")?["m"].int ?? 0
        let s = Scheduler()
        try s.lock()
        defer { s.unlock() }
        let why = try s.drain(maxTicks: ticks)

        let end = try DB.work(id) ?? [:], st = end["state"].s
        var lines = ["outcome: \(st)" + (end["blocker"].s.isEmpty ? "" : ": \(end["blocker"].s.cut(200))")
                        + (end["last_result"].s.isEmpty ? "" : "; last result: \(end["last_result"].s.cut(160))"), "scheduler: \(why)", note]
        let events = try DB.q("SELECT event FROM audit WHERE seq>? AND work_id=? ORDER BY seq", auditMark, id).map { $0["event"].s }
        if !events.isEmpty { lines.append("events: " + events.joined(separator: " → ").cut(400)) }
        lines += try DB.q("SELECT kind, name, error FROM spans WHERE id>? AND work_id=? AND ended IS NOT NULL AND ok=0 ORDER BY id LIMIT 5", spanMark, id)
            .map { "failed: \($0["kind"].s) \($0["name"].s): \(Diag.flat($0["error"].s, 200))" }
        let env = "GAME_STUDIO_HOME='\(home)'"
        if st == "waiting_approval", let code = Soak.codes().last {
            lines.append("approve and continue: \(env) studio approve \(code) && \(env) studio run --drain")
        }
        lines.append("inspect: \(env) studio trace \(id)   (also studio diag …; database \(Config.dbPath()))")
        return (["done", "waiting_approval"].contains(st), "work #\(id) replayed on the Sim provider: \(st)", lines)
    }

    /// Settings of this studio home under which no model runs, nothing is uploaded and nobody gets a message; new apps go into it.
    static func simulate(_ home: String) throws {
        for p in Config.get("providers").obj.keys { try Config.set("providers.\(p).sim", true) }
        try Config.set("workflow.release_service", "sim")
        try Config.set("notify.channels", ["sim"])
        try Config.set("notify.popup", false)
        try Config.set("vscode.auto_update", false)
        try Config.set("products_dir", J(Files.join(home, "apps")))
    }

    /// Usage under which every simulated model may work. The copied readings are the owner's, and work waited for the owner's real reset.
    static func freshQuota() throws {
        var sim: JSON = [:]
        try DB.x("DELETE FROM quota")
        for prov in Providers.names() {
            sim[prov] = ["used_pct": 10]
            let pool = Config.get("providers.\(prov).pool").str ?? prov
            for win in ["five_hour", "seven_day"] { try Quota.record(pool, win, 10, now() + 3600, "provider-reported", "replay") }
        }
        try DB.kvSet("sim", sim)
    }

    /// The app's folder at its last commit, in `home`/apps, with no remote to push to.
    static func clone(_ p: JSON, into home: String) throws -> (path: String, note: String) {
        let clone = Files.join(home, "apps", p["slug"].s), from = firstNonEmpty(p["workdir"].s, p["repo"].s)
        if Files.isDir(from), Sh.run(["git", "clone", "-q", "--shared", from, clone], timeout: 600).ok {
            _ = Sh.run(["git", "-C", clone, "remote", "remove", "origin"], timeout: 30)
            return (clone, "repo: a clone of \(from) at its last commit (uncommitted changes are not in it)")
        }
        try? FileManager.default.removeItem(atPath: clone)
        try Files.mkdir(clone)
        try Git.check(clone, "init", "-q")
        try Git.check(clone, "-c", "user.name=studio", "-c", "user.email=studio@localhost", "commit", "-q", "--allow-empty", "-m", "replay: empty stand-in")
        return (clone, "repo: \(from) is not on this Mac; an empty stand-in repo is used")
    }

    /// The bundle's replay.sh for one item, as its own process with this build (the app's Replay button): the scratch home it
    /// makes never mixes with this process's studio. Returns the command's sentinel line and output.
    public static func launch(bundle: String, work: Int, fromStart: Bool = false) -> (ok: Bool, lines: [String]) {
        let script = Files.join(bundle, "replay.sh")
        guard Files.executable(script) else { return (false, ["FAIL: \(bundle) has no replay.sh"]) }
        var env = ProcessInfo.processInfo.environment
        env["STUDIO"] = Diag.cli()
        env.removeValue(forKey: "GAME_STUDIO_HOME")
        let r = Sh.run([script, String(work)] + (fromStart ? ["--from-start"] : []), env: env, timeout: 1800)
        let lines = r.text.lines.map { $0.trimmed }.filter { !$0.isEmpty }
        return (r.ok && lines.first?.hasPrefix("OK") == true, lines.isEmpty ? ["FAIL: replay ended with code \(r.code) and no output"] : lines)
    }

    /// Keep the newest replays next to this one (replay.sh puts each in BUNDLE/replay/).
    static func prune(_ home: String) {
        let parent = (Files.resolve(home) as NSString).deletingLastPathComponent
        guard (parent as NSString).lastPathComponent == "replay" else { return }
        let me = (Files.resolve(home) as NSString).lastPathComponent
        let old = Files.ls(parent).filter { $0 != me }.sorted { Files.mtime(Files.join(parent, $0)) > Files.mtime(Files.join(parent, $1)) }
        for d in old.dropFirst(keep - 1) { try? FileManager.default.removeItem(atPath: Files.join(parent, d)) }
    }
}
