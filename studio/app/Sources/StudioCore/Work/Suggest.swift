@_spi(Internal) import SwilChainCore
import Foundation

/// Lifecycle-aware work suggestions. Everything here is computed from the studio database and the app's repo (no agent run, no
/// tokens): where the app stands on one OS, and the work that moves it to the next phase. The app's GitHub issues are part of it as they were
/// last read (`issues`).
extension AppState {
    static let phaseLabels = ["idea": "Idea", "building": "Building the first version", "stabilizing": "Stabilizing", "testing": "Testing",
                              "release": "Ready to release", "live": "Released", "updating": "Preparing an update"]
    static let buildKinds = ["product", "feature", "fix"], closedStates = ["done", "cancelled", "failed"]

    /// Everything the suggestions are derived from, for one app on one OS (work for all OSes counts on every OS).
    struct LifecycleFacts {
        var p: JSON = [:], family = "", os = "", mine: [JSON] = [], open: [JSON] = [], done: [JSON] = []
        var steps: [JSON] = [], failing: [JSON] = [], missing: [JSON] = []
        var needsOwner: [JSON] = [], unresolved: [JSON] = []
        var sinceQA: [JSON] = [], sinceRelease: [JSON] = []      // finished builds after the last QA / release (newest first)
        var built = false, qaDone = false, released = false, uploaded = false, lastDone = 0.0
        var phase = "idea"
    }

    static func lifecycleFacts(_ slug: String, _ family: String) throws -> LifecycleFacts {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        var f = LifecycleFacts()
        f.p = p; f.family = family; f.os = platformNames[family] ?? family
        let work = try DB.q("SELECT w.*, json_extract(f.state,'$.qa.passed') AS qa_passed, "
            + "json_extract(f.state,'$.verification.status') AS verification_status FROM work w LEFT JOIN wf f ON f.work_id=w.id "
            + "WHERE w.project=? ORDER BY w.id DESC LIMIT 200", slug)
        f.mine = work.filter { w in
            let os = Projects.family((JSON.parse(w["payload"].str) ?? [:])["platform"].s)
            return os.isEmpty || family.isEmpty || os == family
        }
        f.open = f.mine.filter { !closedStates.contains($0["state"].s) }
        f.done = try f.mine.filter { try $0["state"].s == "done" && ($0["kind"].s != "product" || Workflow.advisedAgainst($0["id"].int) == nil) }
        f.needsOwner = f.mine.filter { ["blocked", "failed", "waiting_approval"].contains($0["state"].s) }
        f.steps = (try platforms(p).first { $0["family"].s == family } ?? [:])["steps"].arr
        f.failing = f.steps.filter { $0["result"].s == "fail" }
        f.missing = f.steps.filter { $0["result"].s == "none" }
        let kinds = f.done.map { $0["kind"].s }
        let build = kinds.firstIndex(where: buildKinds.contains), rel = kinds.firstIndex(of: "release")
        let qa = f.done.firstIndex { $0["kind"].s == "qa" || ($0["qa_passed"].truthy && $0["verification_status"].s == "passed") }
        f.built = build != nil; f.qaDone = qa != nil; f.released = rel != nil
        f.sinceQA = f.done.prefix(qa ?? f.done.count).filter { buildKinds.contains($0["kind"].s) }
        f.sinceRelease = f.done.prefix(rel ?? f.done.count).filter { buildKinds.contains($0["kind"].s) }
        f.lastDone = f.done.first?["updated"].dbl ?? 0
        // A finished release item only prepared a package unless the owner approved an upload (policy "prepare", or a denial).
        f.uploaded = try DB.one("SELECT 1 x FROM evidence WHERE project=? AND check_name LIKE 'release.%' AND kind<>'dry-run' LIMIT 1", slug) != nil
        // A recorded failure is still unresolved when its work item gave up and no build finished after it.
        let lastBuild = f.done.first { buildKinds.contains($0["kind"].s) }?["updated"].dbl ?? 0
        let gaveUp = Set(f.mine.filter { ["failed", "cancelled", "blocked"].contains($0["state"].s) }.map { $0["id"].int })
        f.unresolved = try DB.q("SELECT * FROM failures WHERE project=? AND state='open' ORDER BY id DESC LIMIT 20", slug)
            .filter { gaveUp.contains($0["work_id"].int) && $0["ts"].dbl > lastBuild }
        let firstOpen = f.open.contains { buildKinds.contains($0["kind"].s) }
        if !f.built { f.phase = firstOpen ? "building" : "idea" }
        else if !f.failing.isEmpty || !f.unresolved.isEmpty { f.phase = "stabilizing" }
        else if f.released { f.phase = f.sinceRelease.isEmpty && !firstOpen ? "live" : "updating" }
        else if f.qaDone && f.sinceQA.isEmpty { f.phase = "release" }
        else { f.phase = "testing" }
        return f
    }

    /// Where an app stands on one OS: {phase, label, summary, attention: [what waits for the owner]}.
    public static func lifecycle(_ slug: String, _ family: String) throws -> JSON {
        describe(try lifecycleFacts(slug, family))
    }

    static func describe(_ f: LifecycleFacts) -> JSON {
        var parts: [String] = []
        let checks = f.steps.count, pass = f.steps.filter { $0["result"].s == "pass" }.count
        switch f.phase {
        case "idea": parts.append("nothing built yet")
        case "building": parts.append("first version in progress")
        case "stabilizing":
            if !f.failing.isEmpty { parts.append("\(f.failing.count) of \(checks) checks failing") }
            if !f.unresolved.isEmpty { parts.append("\(f.unresolved.count) unresolved failure\(f.unresolved.count == 1 ? "" : "s")") }
        case "testing": parts.append(f.qaDone ? "\(f.sinceQA.count) change\(f.sinceQA.count == 1 ? "" : "s") since the last QA" : "built, no QA pass yet")
        case "release": parts.append("QA passed on the latest build, not released")
        case "live": parts.append(f.uploaded ? "released, nothing changed since" : "release package prepared and nothing changed since; nothing was uploaded")
        default: parts.append("\(f.sinceRelease.count) change\(f.sinceRelease.count == 1 ? "" : "s") since the last release")
        }
        if checks > 0, f.phase != "stabilizing", f.built { parts.append("\(pass) of \(checks) checks pass") }
        if !f.open.isEmpty { parts.append("\(f.open.count) open work item\(f.open.count == 1 ? "" : "s")") }
        let attention = f.needsOwner.prefix(3).map { "#\($0["id"].int) “\($0["title"].s.cut(60))” is \(stateWords[$0["state"].s] ?? $0["state"].s)" }
        let label = f.phase == "live" && !f.uploaded ? "Release prepared" : phaseLabels[f.phase] ?? f.phase
        return ["phase": J(f.phase), "label": J(label), "os": J(f.family), "uploaded": .bool(f.uploaded),
                "summary": J("\(label): " + parts.joined(separator: ", ") + "."), "attention": J(Array(attention))]
    }

    /// The work that moves one app on one OS forward, best first, from its lifecycle phase: failing checks and unresolved failures
    /// → fix; nothing built → first version; checks never run → verify; changes since the last QA → QA; QA'd and clean → release;
    /// released → an update when changes piled up, features the plan deferred, a health check after a long quiet time; open GitHub
    /// issues, as last read; always a blank own idea last. Never repeats work that is already open.
    /// Each is {kind, title, details, why, score, phase, start?}; queue one with enqueue (the queue_work MCP tool).
    public static func suggestions(_ slug: String, _ family: String) throws -> [JSON] {
        let f = try lifecycleFacts(slug, family)
        let p = f.p, os = f.os, name = p["name"].s, onOS = os.isEmpty ? "" : " on \(os)"
        let openTitles = Set(f.open.map { $0["title"].s.lowercased() }), openKinds = Set(f.open.map { $0["kind"].s })
        var out: [JSON] = []
        func add(_ score: Int, _ kind: String, _ title: String, _ details: String, _ why: String, start: String = "") {
            guard !openTitles.contains(title.lowercased()), !out.contains(where: { $0["title"].s.lowercased() == title.lowercased() }) else { return }
            var s: JSON = ["kind": J(kind), "title": J(title), "details": J(details), "why": J(why), "score": .int(score), "phase": J(f.phase)]
            if !start.isEmpty { s["start"] = J(start) }
            out.append(s)
        }
        let busy = f.open.first { $0["state"].s == "running" }.map { " Work #\($0["id"].int) is running and may already cover this." } ?? ""
        for s in f.failing {
            add(100, "fix", "Fix \(s["label"].s.lowercased())\(onOS)", "Make the \(s["label"].s) check pass\(onOS). Last result: \(s["note"].s)",
                "\(s["label"].s) is failing." + busy)
        }
        for fl in f.unresolved.prefix(3) {
            let check = firstNonEmpty(fl["check_name"].s, "failure \(fl["id"].int)")
            add(90, "fix", "Fix \(check)".cut(90), "Work #\(fl["work_id"].int) gave up on this. Symptoms: \(fl["symptoms"].s.cut(600))"
                + (fl["next_action"].s.isEmpty ? "" : "\nSuggested next step: \(fl["next_action"].s.cut(300))"),
                "Work #\(fl["work_id"].int) stopped without fixing it")
        }
        let clean = f.failing.isEmpty && f.unresolved.isEmpty
        if !f.built {
            if !f.open.contains(where: { buildKinds.contains($0["kind"].s) }) {
                add(80, "feature", "Build the first version of \(name)", "Implement the core user flow\(onOS). Keep the first version to the requested behavior.",
                    "Build and test the first version directly")
                add(70, "product", "Research and plan \(name) before building", "Research the market, then plan and build the smallest shippable version of \(name)\(onOS).",
                    "Compare the market and review the scope before implementation")
            }
        } else {
            let changes = { (w: [JSON]) in w.prefix(5).map { "#\($0["id"].int) \($0["title"].s.cut(60))" }.joined(separator: "; ") }
            if !f.missing.isEmpty, f.failing.isEmpty, !openKinds.contains("qa") {
                add(f.qaDone && f.sinceQA.isEmpty ? 65 : 72, "qa", "Run the remaining checks\(onOS)", "Run the checks that have no result yet\(onOS): "
                    + f.missing.map { $0["label"].s }.joined(separator: "; ") + ". Then test the build and file what fails.",
                    "\(f.missing.count) of \(f.steps.count) checks never ran", start: "verify")
            }
            if !f.sinceQA.isEmpty, !openKinds.contains("qa") {
                add(clean ? 75 : 60, "qa", "QA pass\(onOS)", "Test the latest build of \(name)\(onOS); file what fails. Changes since the last QA: \(changes(f.sinceQA)).",
                    f.qaDone ? "\(f.sinceQA.count) change\(f.sinceQA.count == 1 ? "" : "s") since the last QA" : "Latest build has no QA after it")
            }
            if f.qaDone, f.sinceQA.isEmpty, clean, !openKinds.contains("release"), !f.released || !f.sinceRelease.isEmpty {
                add(70, "release", f.released ? "Release an update of \(name)\(onOS)" : "Release \(name)\(onOS)",
                    "Package, sign and prepare \(name) for release\(onOS)." + (f.released ? " Changes since the last release: \(changes(f.sinceRelease))." : ""),
                    f.released ? "\(f.sinceRelease.count) QA'd change\(f.sinceRelease.count == 1 ? "" : "s") not released yet" : "QA passed, not released yet")
            }
            for item in deferredScope(p).prefix(f.released ? 3 : 1) {
                add(f.released ? 50 : 35, "feature", item.cut(90), "The product plan left this out of the first version: \(item)", "Deferred in the product plan")
            }
            let quiet = f.lastDone > 0 ? Int((now() - f.lastDone) / 86400) : 0
            if f.released, f.open.isEmpty, quiet >= 30 {
                add(40, "qa", "Health check of \(name)\(onOS)", "Nothing changed for \(quiet) days. Build and test \(name)\(onOS) with the current Xcode and SDK; "
                    + "file what broke or is deprecated.", "No finished work for \(quiet) days", start: "verify")
            }
        }
        let titled = Set(try DB.q("SELECT title FROM work WHERE project=?", slug).map { $0["title"].s.lowercased() })
        for fu in try DB.kvGet(followUpKey(slug)).arr where !titled.contains(fu["title"].s.lowercased()) {
            add(["P0": 88, "P1": 78, "P2": 50][fu["severity"].s] ?? 40, fu["work_kind"].str ?? "fix", fu["title"].s,
                fu["detail"].s + (fu["file"].s.isEmpty ? "" : "\nFile: \(fu["file"].s)"), fu["work_kind"].s == "qa" ? "The review of work #\(fu["work"].int) could not see it" : "QA of work #\(fu["work"].int) found this outside that change")
        }
        let github = try issues(p), old = now() - github.at >= issuesFresh ? " (as of \(when(github.at)))" : ""
        for i in github.open {
            let bug = i["labels"].arr.contains { firstNonEmpty($0["name"].s, $0.s).lowercased().contains("bug") }
            let enhancement = i["labels"].arr.contains { ["enhancement", "feature"].contains(firstNonEmpty($0["name"].s, $0.s).lowercased()) }
            add(bug ? 85 : 55, enhancement && !bug ? "feature" : "fix", i["title"].s.cut(90), "GitHub issue #\(i["number"].int): \(i["body"].s.cut(600))",
                "Open GitHub issue #\(i["number"].int)\(old)")
        }
        out.sort { $0["score"].int > $1["score"].int }           // stable enough: equal scores keep no promised order
        out.append(["kind": "feature", "title": "", "details": "", "why": "Your own idea", "score": 0, "phase": J(f.phase)])
        return out
    }

    static func followUpKey(_ slug: String) -> String { "qa_followups.\(slug)" }

    /// Save QA findings that were outside their change, or minor, as follow-up suggestions for the app: 20 are kept, and of the least serious ones
    /// the oldest goes first; one is no longer offered once any work item has its title.
    static func addFollowUps(_ slug: String, _ work: Int, _ findings: [JSON]) throws {
        try DB.kvChange(followUpKey(slug)) { stored in
            var list = stored.arr
            for f in findings {
                let title = ("Follow-up: " + f["title"].s).cut(90)
                list.removeAll { $0["title"].s.lowercased() == title.lowercased() }
                list.insert(["title": J(title), "severity": f["severity"], "detail": J(f["detail"].s.cut(500)), "file": f["file"], "work": .int(work), "work_kind": J(f["work_kind"].str ?? "fix")], at: 0)
            }
            while list.count > 20, let least = list.map({ $0["severity"].s.isEmpty ? "P9" : $0["severity"].s }).max() {
                list.remove(at: list.lastIndex { $0["severity"].s == least || $0["severity"].s.isEmpty && least == "P9" } ?? list.count - 1)
            }
            stored = .array(list)
        }
    }

    /// A follow-up that has been dealt with in the work itself.
    static func dropFollowUp(_ slug: String, _ title: String) throws {
        try DB.kvChange(followUpKey(slug)) { $0 = .array($0.arr.filter { $0["title"].s != ("Follow-up: " + title).cut(90) }) }
    }

    // ---------------------------------------------------------------- GitHub issues

    /// For so many seconds the issues that were read count as those of now.
    static let issuesFresh = 300.0
    private static func issuesKey(_ slug: String) -> String { "github_issues.\(slug)" }

    /// Reads an app's issues beside the answer that needs them: in a process of its own, because the command that gives the answer ends with it.
    static var issueReader: (String) -> Void = { slug in
        var e = environment()
        e["GAME_STUDIO_HOME"] = Config.gsHome()
        Sh.detach([Config.studioBin(), "suggest", slug, "--refresh"], env: e)
    }

    /// The app's open GitHub issues as they were last read, when that was, and a sentence that says so. `due`: they should be read again. GitHub is
    /// not asked here: its server takes half a second to start and can take 30 to answer.
    static func issues(_ p: JSON) throws -> (open: [JSON], at: Double, note: String, due: Bool) {
        let slug = p["slug"].s, s = try DB.kvGet(issuesKey(slug))
        guard GitHubBridge.offered, !s.isNull || (try? GitHubBridge.repo(p)) != nil else { return ([], 0, "", false) }
        let at = s["at"].dbl, failed = s["failed"].dbl, tried = s["tried"].dbl, t = now()
        let due = t - at >= issuesFresh && t - tried >= 60, reading = due || tried > max(at, failed)
        let trouble = failed > at ? "GitHub could not be read at \(when(failed)) (\(s["why"].s))." : ""
        var note = "GitHub issues of \(s["repo"].s) as of \(when(at))" + (trouble.isEmpty ? "." : ": \(trouble)")
        if at == 0 { note = trouble.isEmpty ? "GitHub issues have not been read yet." : "GitHub issues are missing: \(trouble)" }
        if reading { note += !trouble.isEmpty ? " Trying again now." : at == 0 ? " They are being read now: ask again in a moment." : " They are being read again now." }
        return (s["issues"].arr, at, note, due)
    }

    /// Ask GitHub for the app's open issues (at most 3) and keep them for `suggestions`. Without an answer the last ones stay, with the reason.
    /// Says whether there was one, and what is known now.
    @discardableResult
    public static func readIssues(_ slug: String) throws -> (ok: Bool, what: String) {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        guard GitHubBridge.offered else { return (false, "GitHub is not connected (see Connections on Home)") }
        let key = issuesKey(slug)
        guard let (owner, repo) = try? GitHubBridge.repo(p) else {
            try DB.kvSet(key, .null)                                                                       // it may have been there before
            return (false, "\(slug) has no GitHub remote (origin)")
        }
        try DB.kvChange(key) { $0["tried"] = .double(now()) }
        do {
            let (text, err) = try GitHubBridge.shared.call("list_issues", ["owner": J(owner), "repo": J(repo), "state": "OPEN", "perPage": 3], timeout: 30)
            // Older servers give the list itself.
            guard !err, let j = JSON.parse(text), j.obj.keys.contains("issues") || j == .array(j.arr) else { throw StudioError.transport(text.trimmed.cut(200)) }
            let open = (j.arr.isEmpty ? j["issues"].arr : j.arr).filter { $0["pull_request"].isNull }.prefix(3)
            try DB.kvSet(key, ["repo": J("\(owner)/\(repo)"), "at": .double(now()), "issues": .array(open.map {
                ["number": $0["number"], "title": J($0["title"].s.cut(200)), "body": J($0["body"].s.cut(600)), "labels": $0["labels"]]
            })])
        } catch {
            try DB.kvChange(key) { $0["failed"] = .double(now()); $0["why"] = J(DB.redact("\(error)").trimmed.cut(200)) }
        }
        let known = try issues(p)
        return (now() - known.at < issuesFresh, known.note)
    }

    /// What the "Next task" of an app's window shows. When `due`, the window reads the issues beside it and shows this again.
    public static func nextTask(_ slug: String, _ family: String) throws -> JSON {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        let github = try issues(p)
        return ["life": try lifecycle(slug, family), "options": .array(try suggestions(slug, family)), "github": J(github.note), "due": .bool(github.due)]
    }

    // ---------------------------------------------------------------- the list that was shown

    /// `suggest --queue N` means the N of the list that the owner saw, and issues that were read since then move the numbers.
    static func remember(shown: [JSON], _ slug: String, _ os: String) throws { try DB.kvSet("suggested.\(slug).\(os)", J(shown.map { $0["title"].s })) }

    static func suggestion(_ n: String, of now: [JSON], _ slug: String, _ os: String) throws -> JSON {
        let shown = try DB.kvGet("suggested.\(slug).\(os)").strings, titles = shown.isEmpty ? now.map { $0["title"].s } : shown
        guard let i = Int(n), i >= 1, i <= titles.count else { throw StudioError.value("--queue takes 1...\(titles.count)") }
        guard let s = now.first(where: { $0["title"].s == titles[i - 1] }) else {
            throw StudioError.value("\(i) was “\(titles[i - 1])”, which is not suggested any more: run `studio suggest \(slug)` again")
        }
        return s
    }

    /// Features the newest product plan (docs/plan/work-N.json in the app's folder) left out of the first version.
    static func deferredScope(_ p: JSON) -> [String] {
        let fm = FileManager.default
        for root in [p["workdir"].s, p["repo"].s] where !root.isEmpty {
            let dir = Files.join(root, "docs/plan")
            let plans = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).compactMap { n -> (Int, String)? in
                guard n.hasPrefix("work-"), n.hasSuffix(".json"), let id = Int(n.dropFirst(5).dropLast(5)) else { return nil }
                return (id, n)
            }.sorted { $0.0 > $1.0 }
            for (_, n) in plans {
                if let j = Files.read(Files.join(dir, n)).flatMap(JSON.parse), !j["out_of_scope"].strings.isEmpty {
                    return j["out_of_scope"].strings.map { $0.trimmed }.filter { !$0.isEmpty }
                }
            }
            if !plans.isEmpty { return [] }
        }
        return []
    }

    /// Lifecycle and suggestions for an app: one OS, or every OS it builds for when `family` is empty (each suggestion then says its os).
    /// `github` says how old the GitHub issues among them are; when they are due, a read of them starts beside this.
    public static func advise(_ slug: String, _ family: String = "") throws -> JSON {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        if !family.isEmpty { try Projects.check(os: Projects.family(family), p) }
        let fams = family.isEmpty ? Array(NSOrderedSet(array: p["platforms"].strings.map(Projects.family)).array as? [String] ?? []) : [Projects.family(family)]
        var life: [JSON] = [], all: [JSON] = []
        for fam in fams.isEmpty ? [""] : fams {
            life.append(try lifecycle(slug, fam))
            for var s in try suggestions(slug, fam) where !s["title"].s.isEmpty {
                // Work that is not about one OS (first version, issues, deferred features) is listed once.
                if all.contains(where: { $0["title"].s == s["title"].s }) { continue }
                s["os"] = J(fam); all.append(s)
            }
        }
        all.sort { $0["score"].int > $1["score"].int }
        let github = try issues(p)
        if github.due { issueReader(slug) }
        return ["app": J(slug), "lifecycle": .array(life), "suggestions": .array(all), "github": J(github.note)]
    }
}
