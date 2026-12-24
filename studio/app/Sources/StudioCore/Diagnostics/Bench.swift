// Studio vs single agent: the same fixed tasks run (a) through the role pipeline and (b) as one Claude or Codex session with the
// same studio MCP tools and no roles. Each run records fresh/cached/output tokens, wall time, owner interventions and whether the
// result held up on a device (the owner marks it), so the table answers whether the role pipeline earns its cost.
// Results live in <GAME_STUDIO_HOME>/bench/results.json, newest `bench.keep` (default 50) kept.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Bench {
    static func dir() -> String { Files.join(Config.gsHome(), "bench") }
    static func resultsPath() -> String { Files.join(dir(), "results.json") }
    static func tasksPath() -> String { Files.join(dir(), "tasks.json") }

    /// The three fixed tasks. Generic seeds: the owner rewrites them once for the app under test (tasks.json), then never changes
    /// them, so runs stay comparable.
    static let seed: JSON = [
        "ui": ["kind": "feature", "title": "Add a one-button UI change",
               "instructions": "Add a single button to the main screen that toggles an existing setting, with an accessible label.",
               "acceptance": ["The button is visible on the main screen and toggles the setting.", "Existing tests pass."]],
        "device": ["kind": "fix", "title": "Fix a bug that only shows on a real device",
                   "instructions": "Describe a real bug here that reproduces only on a physical iPhone or iPad (e.g. a notification or alarm).",
                   "acceptance": ["The reported behaviour works on a real device.", "A regression test covers the cause."]],
        "feature": ["kind": "feature", "title": "Add a small feature",
                    "instructions": "Describe a small self-contained feature here (one screen or one setting, under ~150 lines).",
                    "acceptance": ["The feature works as described.", "Tests cover the new logic."]],
    ]

    public static func tasks() throws -> JSON {
        if let t = JSON.parse(Files.read(tasksPath()) ?? ""), !t.obj.isEmpty { return t }
        try Files.mkdir(dir())
        try Files.write(tasksPath(), seed.dump(indent: 2))
        return seed
    }

    static func load() -> [JSON] { JSON.parse(Files.read(resultsPath()) ?? "")?.arr ?? [] }

    static func save(_ runs: [JSON]) throws {
        try Files.mkdir(dir())
        let keep = max(1, Config.get("bench")["keep"].optInt ?? 50)
        try Files.write(resultsPath(), JSON.array(Array(runs.suffix(keep))).dump(indent: 1))
    }

    static func newId() -> String { "b\(Int(now()))-\(randomHex(2))" }

    /// Start one run. studio: queue the task as a work item (the scheduler or `studio run --drain` runs it; report reads its spans).
    /// single: run it now as one agent session on a `bench/<id>` branch from the current commit, then return to the branch it was on.
    public static func start(project: String, task: String, mode: String, provider: String?) throws -> JSON {
        guard let p = try DB.project(project) else { throw StudioError.value("unknown project \(project)") }
        let t = try tasks()[task]
        guard t.truthy else { throw StudioError.value("unknown task \(task): one of \(try tasks().obj.keys.sorted().joined(separator: ", ")) (edit \(tasksPath()))") }
        let cwd = p["workdir"].s, id = newId(), base = Git.head(cwd)
        var run: JSON = ["id": J(id), "project": J(project), "task": J(task), "mode": J(mode), "base": J(base), "started": .double(now()), "device": "?"]
        switch mode {
        case "studio":
            var payload: JSON = ["instructions": t["instructions"], "acceptance": t["acceptance"], "bench": J(id)]
            if let pr = provider { payload["provider"] = J(pr) }
            run["work"] = .int(try Projects.enqueue(project, t["kind"].s, "[bench] " + t["title"].s, payload: payload))
            run["provider"] = J(provider ?? "routed")
        case "single":
            guard Git.changed(cwd).isEmpty else { throw StudioError.value("the app's working tree has changes: commit or stash them first") }
            let prov = provider ?? Providers.names().first { $0 != "sim" } ?? "claude", back = Git.run(cwd, "rev-parse", "--abbrev-ref", "HEAD")
            try Git.check(cwd, "checkout", "-B", "bench/\(id)", base)
            defer { _ = Git.run(cwd, "checkout", back) }
            var spec = RunSpec(prompt: "TASK: \(t["title"].s)\n\n\(t["instructions"].s)\n\nACCEPTANCE CRITERIA:\n"
                               + t["acceptance"].strings.map { "- \($0)" }.joined(separator: "\n")
                               + "\n\nWork in this repository with the studio tools: change the code, build and test it (apple_build, apple_test, "
                               + "apple_install_launch on a connected device, ui_* to drive the app). Stop when every criterion is proven or you are "
                               + "blocked, and reply with what you changed and how each criterion was proven.", cwd: cwd)
            spec.role = "single"; spec.project = project; spec.node = "bench"; spec.tools = ["read", "write"]; spec.mcpRole = "engineer"
            spec.timeoutS = Config.get("bench")["timeout_s"].optDbl ?? 3600; spec.name = "\(p["name"].s): bench \(task)"
            let t0 = now(), span = Spans.open("agent", "bench:\(task)", project: project, provider: prov, ref: "bench:\(id)")
            let res = try Providers.get(prov).run(spec, onSession: nil)
            Spans.tools(res.tools, parent: span, work: nil, project: project, provider: prov)
            Spans.close(span, ok: res.ok, error: res.error, usage: res.usage, cost: res.costUsd, model: res.model)
            if !Git.changed(cwd).isEmpty { _ = Git.run(cwd, "add", "-A"); _ = Git.run(cwd, "commit", "-qm", "bench \(id): \(t["title"].s)") }
            run["provider"] = J("\(prov)/\(res.model)")
            run["branch"] = J("bench/\(id)")
            run["state"] = J(res.ok ? "done" : "failed")
            run["error"] = J(res.error.cut(200))
            run["fresh"] = .int(res.usage["input"].int + res.usage["output"].int)
            run["cached"] = .int(res.usage["cached"].int); run["output"] = .int(res.usage["output"].int)
            run["wall_s"] = .int(Int(now() - t0)); run["owner"] = 0
            run["tool_calls"] = .int(res.tools.count); run["tool_fails"] = .int(res.tools.filter { $0["error"].truthy }.count)
        default: throw StudioError.value("mode must be studio or single")
        }
        try save(load() + [run])
        try DB.audit("bench.start", project: project, ref: "bench:\(id)", ["task": J(task), "mode": J(mode), "work": run["work"]])
        return run
    }

    /// Fill a studio run's numbers from its work item: tokens from its steps, wall time from first start to finish, owner actions
    /// (anything an owner did to the item: retries, approvals, verifications, edits), tool calls and failures from its spans.
    static func refresh(_ r: JSON) -> JSON {
        guard r["mode"].s == "studio", let wid = r["work"].optInt, let w = try? DB.work(wid) else { return r }
        var r = r
        let c = Spans.workCost(wid)["total"]
        r["state"] = w["state"]
        r["fresh"] = c["fresh"]; r["cached"] = c["cached"]; r["output"] = c["output"]
        func one(_ q: String) -> JSON { let r: JSON? = try? DB.one(q, wid); return r ?? .null }
        let first = one("SELECT MIN(started) s FROM spans WHERE work_id=?")["s"].optDbl ?? w["created"].dbl
        r["wall_s"] = .int(Int((["done", "failed", "cancelled"].contains(w["state"].s) ? w["updated"].dbl : now()) - first))
        r["owner"] = .int(one("SELECT COUNT(*) n FROM audit WHERE work_id=? AND actor NOT IN ('studio','scheduler') AND actor NOT LIKE 'agent%'")["n"].int)
        let tc = one("SELECT COUNT(*) n, SUM(ok=0) bad FROM spans WHERE work_id=? AND kind='tool'")
        r["tool_calls"] = .int(tc["n"].int); r["tool_fails"] = .int(tc["bad"].int)
        return r
    }

    /// The owner's verdict after trying the result on a device: held or broke.
    public static func mark(_ id: String, _ verdict: String) throws {
        guard ["held", "broke"].contains(verdict) else { throw StudioError.value("verdict must be held or broke") }
        var runs = load()
        guard let i = runs.firstIndex(where: { $0["id"].s == id }) else { throw StudioError.value("no bench run \(id)") }
        runs[i]["device"] = J(verdict)
        try save(runs)
    }

    /// The ratio of the medians, and whether it says anything: two runs of one task never cost the same, so a ratio counts only
    /// from three runs of each on, and when the two ranges do not overlap. Nil without a run on both sides.
    static func compare(_ a: [Double], _ b: [Double]) -> String? {
        func median(_ v: [Double]) -> Double { let s = v.sorted(), n = s.count; return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2 }
        guard let low = a.min(), let high = a.max(), let low2 = b.min(), let high2 = b.max(), median(a) > 0, median(b) > 0 else { return nil }
        let ratio = String(format: "%.1fx", median(a) / median(b)), runs = min(a.count, b.count)
        if runs < 3 { return "\(ratio) (too few runs to tell: \(a.count) and \(b.count), 3 of each needed)" }
        return low > high2 || low2 > high ? ratio : "\(ratio) (no clear difference: the runs overlap)"
    }

    /// One table: a row per run, then per task the studio/single ratio of fresh tokens and wall time.
    public static func report() throws -> [String] {
        let runs = load().map(refresh)
        try save(runs)
        func k(_ n: Int) -> String { n >= 1000 ? "\(n / 1000)k" : "\(n)" }
        var out = ["run\ttask\tmode\tprovider\tstate\tfresh\tcached\toutput\twall\towner\ttools failed\tdevice"]
        out += runs.map { r in
            [r["id"].s, r["task"].s, r["mode"].s, r["provider"].s, firstNonEmpty(r["state"].s, "queued"), k(r["fresh"].int), k(r["cached"].int),
             k(r["output"].int), "\(r["wall_s"].int / 60)m", "\(r["owner"].int)", "\(r["tool_fails"].int)/\(r["tool_calls"].int)", r["device"].s].joined(separator: "\t")
        }
        for task in Set(runs.map { $0["task"].s }).sorted() {
            let done = runs.filter { $0["task"].s == task && $0["state"].s == "done" }
            func values(_ m: String, _ f: String) -> [Double] { done.filter { $0["mode"].s == m }.map { $0[f].dbl } }
            let held = { (m: String) in done.filter { $0["mode"].s == m && $0["device"].s == "held" }.count }
            guard let tokens = compare(values("studio", "fresh"), values("single", "fresh")) else { continue }
            let time = compare(values("studio", "wall_s"), values("single", "wall_s"))
            out.append("\(task): studio vs a single agent: fresh tokens \(tokens)" + (time.map { ", time \($0)" } ?? "")
                       + "; held on device studio \(held("studio")), single \(held("single"))")
        }
        return out
    }
}
