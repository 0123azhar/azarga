// The factory: an issue with the app's label becomes work, finished work becomes a pull request, and one that holds up gets merged.
// Why it is built like this: docs/adr/0003-factory.md.
//
// This file: the settings per app, the branch of each item, and what the window and the commands show. FactoryTickets takes issues in,
// FactoryRound looks at GitHub and acts, FactoryWatch follows a merge, MergeDecision decides, FactoryText cleans what comes in and goes out,
// Hub is the only way out. One row in `deliveries` follows each item:
//
//   working -> ready -> open -> landed -> merged        landed: merged by the studio, which still watches the base branch
//                ^        |        `----> reverting -> reverted
//                `- fixing     (a correction is an ordinary work item on the same branch)
//   closed: ended without a merge.  yours: the studio leaves the pull request to its owner.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Factory {
    /// off: nothing goes to GitHub. trial: the owner merges each pull request. auto: the studio merges what holds up.
    public enum Mode: String, CaseIterable { case off, trial, auto }

    static let prefix = "factory/"
    /// Whose issues and reviews count (GitHub's author associations). Anybody can write an issue in a public repository.
    static let trusted: Set<String> = ["OWNER", "MEMBER", "COLLABORATOR"]
    /// Files that decide what runs or what agents are told. An agent's change to them needs the owner in every mode.
    static let protected = [".github/**", ".claude/**", ".codex/**", "**/AGENTS.md", "**/CLAUDE.md"]
    static let live = ["working", "ready", "open", "fixing", "yours", "landed", "reverting"]
    /// The item's pull request is done with. If the item runs again, that is a new one.
    static let over = ["closed", "landed", "merged", "reverting", "reverted"]

    // ---------------------------------------------------------------- settings
    public static func mode(_ p: JSON) -> Mode { Mode(rawValue: p["policy"]["factory"]["mode"].s) ?? .off }
    static func label(_ p: JSON) -> String { firstNonEmpty(p["policy"]["factory"]["label"].s, "factory") }
    /// Has this app ever had a factory? Then one of its branches can be checked out.
    static func used(_ p: JSON) -> Bool { !p["policy"]["factory"]["mode"].isNull }
    /// The base branch as GitHub had it when the studio last looked.
    static func remote(_ p: JSON) -> String { "refs/remotes/origin/\(Sync.base(p))" }

    /// Set the mode, the label or the files that need the owner in every mode. Refused, with what to do about it, while something is missing.
    public static func set(_ slug: String, mode: Mode? = nil, label: String? = nil, protected: [String]? = nil, actor: String = "owner") throws {
        guard let p = try DB.project(slug).map(Sync.settled) else { throw StudioError.value("unknown app \(slug)") }
        var change: [String: JSON] = [:]
        if let mode, mode != self.mode(p) {
            if mode != .off, let why = try problems(p, mode).first ?? (self.mode(p) == .off ? unsettled(p) : nil) { throw StudioError.value(why) }
            change["mode"] = J(mode.rawValue)
        }
        if let label = label?.trimmed {
            guard !label.isEmpty, !label.contains(",") else { throw StudioError.value("give one label, without a comma") }
            change["label"] = J(label)
        }
        if let protected { change["protected"] = J(protected) }
        guard !change.isEmpty else { return }
        try DB.tx {
            guard var policy = try DB.project(slug)?["policy"] else { return }
            policy["factory"] = .object(policy["factory"].obj.merging(change) { $1 })
            try DB.x("UPDATE projects SET policy=?, updated=? WHERE slug=?", policy.dump(), now(), slug)
            try DB.audit("factory.settings", actor: actor, project: slug, .object(change))
        }
    }

    /// What keeps the factory from working on this app, each with what to do.
    static func problems(_ p: JSON, _ mode: Mode) -> [String] {
        let slug = p["slug"].s
        if let t = AppFolder.trouble(p) { return ["\(t.why) \(t.fix)"] }
        guard Sync.adopted(p) else { return ["The studio works in your own folder. Give it a copy of its own first: “Switch to separate copy” under Folders & sync, or `studio folder \(slug) --separate`."] }
        guard (try? GitHubBridge.repo(p)) != nil else { return ["The app's repository has no GitHub remote called origin. Put it on GitHub first."] }
        var out: [String] = []
        if !Connections.isActive("github") { out.append("GitHub is switched off on the Connections page.") }
        if !Hub.signedIn { out.append("The GitHub command line is not signed in: run `gh auth login` in Terminal (install it with `brew install gh`).") }
        if !has(p, remote(p)) { out.append("GitHub has no branch \(Sync.base(p)) of this app yet: push it first.") }
        if mode == .auto, Checks.commands(p).isEmpty, Apple.xcproject(p).0.isEmpty, Config.get("workflow.checks").s != "sim" {
            out.append("No checks are set for this app, so nothing would stand between an agent and \(Sync.base(p)). Add them with `studio policy \(slug) --set '{\"checks\": [...]}'`, or use trial.")
        }
        return out
    }

    /// Work from before the factory that a branch from GitHub would lack.
    private static func unsettled(_ p: JSON) throws -> String? {
        let slug = p["slug"].s, own = "studio/\(slug)", base = Sync.base(p)
        if let w = try DB.one("SELECT id FROM work WHERE project=? AND state NOT IN ('queued','done','failed','cancelled') LIMIT 1", slug) {
            return "Work #\(w["id"].int) is not finished. Finish or cancel it first."
        }
        let n = has(p, "refs/heads/\(own)") ? Sync.count(p["workdir"].s, "\(remote(p))..\(own)") : 0
        return n == 0 ? nil : "\(own) has \(n) commit\(n == 1 ? "" : "s") that \(base) on GitHub lacks. Add them to \(base) and push it, or throw them away (Folders & sync)."
    }

    private static func has(_ p: JSON, _ ref: String) -> Bool { Sh.run(["git", "-C", p["workdir"].s, "rev-parse", "-q", "--verify", ref]).ok }

    /// Why the owner has to agree before this change is merged. `findings`: how many of the review nobody has fixed. `unseen`: how many commits no
    /// review has approved. `checked`: whether the app's own checks have passed on its last commit.
    static func reasons(_ mode: Mode, _ p: JSON, _ changed: [String], findings: Int = 0, unseen: Int = 0, checked: Bool = true) -> [String] {
        let globs = (protected + p["policy"]["factory"]["protected"].strings).map(Git.globRx), hits = changed.filter { f in globs.contains { $0.test(f) } }
        return (mode == .auto ? [] : ["this app is in trial"])
            + (findings == 0 ? [] : ["its review left \(findings) finding\(findings == 1 ? "" : "s") open"])
            + (unseen == 0 ? [] : ["no review has approved \(unseen) of its commits"])
            + (checked ? [] : ["the app's checks have not passed on its last commit"])
            + (hits.isEmpty ? [] : ["it changes \(hits.prefix(3).joined(separator: ", "))\(hits.count > 3 ? " and \(hits.count - 3) more" : "")"])
    }

    /// Findings of the review that nobody has settled, in all the work that went into this commit. A product is packaged with them, and an owner
    /// can have the same code reviewed again until somebody says yes.
    static func findings(_ p: JSON, _ row: JSON, _ tip: String) throws -> [String] {
        try works(p, row, tip).flatMap { w in
            let qa = try run(w)["qa"], left = try qa["unresolved"].arr.map(\.int).filter { try DB.one("SELECT 1 FROM failures WHERE id=? AND state='open'", $0) != nil }
            return left.map { "failure \($0)" } + qa["doubts"].arr.map { "#\(w["id"].int) \($0["title"].s)" }
        }
    }

    /// The item, the corrections of its pull request, and what else made the commits up to `tip`: work goes on in another pull request at times.
    static func works(_ p: JSON, _ row: JSON, _ tip: String = "") throws -> [JSON] {
        let id = row["id"].int, made = try tip.isEmpty ? [] : commits(p, tip).compactMap(\.work)
        let own = try DB.q("SELECT id FROM work WHERE id=? OR payload LIKE ? OR payload LIKE ?", row["work_id"], "%\"delivery\":\(id),%", "%\"delivery\":\(id)}%").map { $0["id"].int }
        return try Set(own + made).sorted().compactMap { try DB.work($0) }
    }
    /// How the run of a work item stands.
    static func run(_ w: JSON) throws -> JSON { JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w["id"])?["state"].str) ?? [:] }

    // ---------------------------------------------------------------- one branch per item
    /// What the row says. Its state changes only by `move`.
    static func update(_ row: JSON, _ fields: [String: JSONable?]) throws {
        let f = fields.merging(["updated": now()]) { $1 }, keys = Array(f.keys)
        try DB.x("UPDATE deliveries SET \(keys.map { $0 + "=?" }.joined(separator: ", ")) WHERE id=?", args: keys.map { f[$0]! } + [row["id"].int])
    }

    /// Another process has moved the row on since this one read it.
    struct Moved: Error {}

    /// The next state, from the one in `row`. Two rounds can look at the same row when the Mac has slept through a lease; only one moves it.
    static func move(_ row: JSON, _ state: String, _ fields: [String: JSONable?] = [:]) throws {
        let f = fields.merging(["state": state, "updated": now(), "since": now()]) { $1 }, keys = Array(f.keys)
        guard try DB.x("UPDATE deliveries SET \(keys.map { $0 + "=?" }.joined(separator: ", ")) WHERE id=? AND state=?",
                       args: keys.map { f[$0]! } + [row["id"].int, row["state"].s]).changes == 1 else { throw Moved() }
    }

    /// The row that follows this work item: its own, the newest one, or for a correction that of the pull request.
    static func delivery(of w: JSON) throws -> JSON? {
        if let own = try DB.one("SELECT * FROM deliveries WHERE work_id=? ORDER BY id DESC LIMIT 1", w["id"].int) { return own }
        guard let id = w["payload"]["delivery"].optInt else { return nil }
        return try DB.one("SELECT * FROM deliveries WHERE id=?", id)
    }

    /// Follow a work item. Its branch says what it is about, and no other pull request has the same one. `label`: what brought the issue in; none by
    /// hand. `start`: the commit that its branch begins at, if not the base branch.
    @discardableResult
    static func add(_ p: JSON, _ w: JSON, issue: Int? = nil, label: String = "", start: String = "") throws -> JSON {
        let id = w["id"].int, words = Projects.slugify(w["title"].s).cut(40).trimmingCharacters(in: .init(charactersIn: "-"))
        let name = prefix + [issue.map(String.init) ?? "w\(id)", words].filter { !$0.isEmpty }.joined(separator: "-")
        let free = try ([name, "\(name)-w\(id)"] + (2...99).map { "\(name)-w\(id)-\($0)" }).first {
            try DB.one("SELECT 1 FROM deliveries WHERE project=? AND branch=?", p["slug"], $0) == nil
        }
        let row = try DB.x("INSERT INTO deliveries(project,issue,work_id,title,state,branch,label,start,created,updated,since) VALUES(?,?,?,?,'working',?,?,?,?,?,?)",
                           p["slug"], issue, id, w["title"], free ?? "\(name)-\(randomHex(4))", label, start, now(), now(), now()).lastRowId
        return try DB.one("SELECT * FROM deliveries WHERE id=?", row)!
    }

    /// The commit of one of the studio's branches, or "" when there is none.
    static func tip(_ p: JSON, _ branch: String) throws -> String {
        try Git.read(p["workdir"].s, "for-each-ref", "--format=%(objectname)", "refs/heads/\(branch)")
    }

    /// Whether the base branch would be another one with this commit merged into it.
    static func adds(_ p: JSON, _ commit: String) throws -> Bool {
        let cwd = p["workdir"].s, both = Sh.run(["git", "-C", cwd, "merge-tree", "--write-tree", remote(p), commit])
        return try !both.ok || both.out.trimmed != Git.read(cwd, "rev-parse", "\(remote(p))^{tree}")
    }

    /// Delete the item's branch here once all of it went out with the pull request or is on the base branch. Other commits stay where they are.
    static func drop(_ p: JSON, _ row: JSON) throws {
        let branch = row["branch"].s, tip = try tip(p, branch)
        if Sync.branch(p) != branch, try !tip.isEmpty && (tip == row["head"].s || !adds(p, tip)) { Git.run(p["workdir"].s, "branch", "-q", "-D", branch) }
    }

    /// The commits up to `tip` that the base branch lacks, with the work that made each. Of the `known` ones git may have thrown some away since.
    static func commits(_ p: JSON, _ tip: String, not known: [String] = []) throws -> [(id: String, work: Int?)] {
        let known = known.filter { !$0.isEmpty }
        func log(_ known: [String]) throws -> String {
            try Git.read(p["workdir"].s, ["log", "--format=%H %(trailers:key=Studio-Work,valueonly,separator=%x20)", tip, "--not", remote(p)] + known)
        }
        let out: String
        do { out = try log(known) } catch where !known.isEmpty { out = try log(known.filter { has(p, "\($0)^{commit}") }) }
        return out.lines.filter { !$0.isEmpty }.map { let l = $0.components(separatedBy: " "); return (l[0], l.dropFirst().compactMap { Int($0) }.last) }
    }

    /// Why `tip` must not go out, or nil. A commit may when the work that made it is finished, when the review of finished work has seen it, or
    /// when it only takes the base branch in and finished work came on top. Any other comes from a run that was rejected, cancelled or cut off,
    /// or from somebody's own hand.
    static func stray(_ p: JSON, _ row: JSON, _ tip: String) throws -> String? {
        guard !tip.isEmpty else { return nil }
        let cwd = p["workdir"].s, new = try commits(p, tip, not: [row["head"].s, row["built"].s])
        guard !new.isEmpty else { return nil }
        var seen = Set<String>()
        for w in try works(p, row) where w["state"].s == "done" {
            let s = try run(w), from = s["base"].s, to = s["qa"]["head"].s
            if s["qa"]["passed"].truthy, !from.isEmpty, !to.isEmpty { seen.formUnion(Git.run(cwd, "rev-list", "\(from)..\(to)").lines) }
        }
        let bad = try new.filter { c in
            if seen.contains(c.id) { return false }
            if let id = c.work, try DB.work(id)?["state"].s == "done" { return false }
            return try c.id == tip || merged(cwd, remote(p), c.id) == nil
        }
        guard !bad.isEmpty else { return nil }
        let whose = try Set(bad.map(\.work)).sorted { $0 ?? 0 < $1 ?? 0 }.map { id in
            guard let id else { return "from no work item" }
            let st = try DB.work(id)?["state"].s ?? "gone"
            return "from work #\(id), which is \(AppState.stateWords[st] ?? st)"
        }
        return "its branch \(row["branch"].s) has \(bad.count) commit\(bad.count == 1 ? "" : "s") that no finished work explains (\(whose.joined(separator: "; "))). They stay on this Mac, and nothing goes "
            + "out after them, until you run work #\(row["work_id"].int) again from Build, whose review sees them"
            + (over.contains(row["state"].s) ? "" : ", or take them off the branch in \(cwd)")
    }

    /// Whether `tip` may go out. If not, the owner hears why, once for the same commits, and it goes on by itself when that is settled.
    static func maySend(_ p: JSON, _ row: JSON, _ tip: String) throws -> Bool {
        guard let why = try stray(p, row, tip) else { return true }
        try update(row, ["note": why, "told": tip])
        if row["told"].s != tip {
            try Notify.send(p["slug"].s, "Not sent", Notify.body("“\(row["title"].s)”\(row["pr"].isNull ? "" : " (#\(row["pr"].int))"): \(why).",
                recommended: "look at `git log \(row["branch"].s)`", costOfWaiting: "it stays as it is; other work goes on"), urgency: "blocking")
        }
        return false
    }

    /// The commits up to `tip` that no review has approved, after `seen`, up to which all were. Each one needs the yes of the review of the very work
    /// that made it, and that work has to be finished. Everything else needs the owner's yes in every mode, also what nobody has thought of here.
    static func unseen(_ p: JSON, _ row: JSON, _ tip: String) throws -> [String] {
        let cwd = p["workdir"].s, base = remote(p)
        return try commits(p, tip, not: [row["seen"].s]).filter { c in
            if try merged(cwd, base, c.id) != nil { return false }                            // the base branch and nothing else
            guard let id = c.work, let w = try DB.work(id), w["state"].s == "done" else { return true }
            let qa = try run(w)["qa"]
            if qa["passed"].truthy, Sh.run(["git", "-C", cwd, "merge-base", "--is-ancestor", c.id, qa["head"].s]).ok { return false }
            // Here the studio itself has settled the version numbers that both sides had raised (`takeBase`).
            let parents = try Git.read(cwd, "rev-list", "--parents", "-n", "1", c.id).components(separatedBy: " ").dropFirst()
            return try !(w["payload"]["reviewed"].truthy && parents.count == 2 && Git.contains(cwd, base, parents.last!))
        }.map(\.id)
    }

    /// Whether the app's checks have passed on this commit, each with its last result, or on the one before when only documents came after it.
    static func checked(_ p: JSON, _ commit: String) throws -> Bool {
        let rows = try DB.q("SELECT commit_sha, kind, check_name, target, result FROM evidence WHERE project=? AND commit_sha<>'' AND check_name<>'launch' "
            + "AND kind IN (\(Proof.checkKinds.sorted().map { "'\($0)'" }.joined(separator: ","))) ORDER BY id DESC", p["slug"])
        for c in try [commit] + commits(p, commit).map(\.id) {
            var last = Set<[String]>()
            let ran = rows.filter { c.hasPrefix($0["commit_sha"].s) && last.insert([$0["kind"].s, $0["check_name"].s, $0["target"].s]).inserted }
            if !ran.isEmpty { return ran.allSatisfy { $0["result"].s == "pass" } && Release.sameCode(p["workdir"].s, c, commit) }
        }
        return false
    }

    /// The first parent of a merge that took the base branch in and that git did alone, without anything written by hand. nil for any other commit.
    static func merged(_ cwd: String, _ base: String, _ commit: String) throws -> String? {
        let parents = try Git.read(cwd, "rev-list", "--parents", "-n", "1", commit).components(separatedBy: " ").dropFirst()
        guard parents.count == 2, let mine = parents.first, let theirs = parents.last, try Git.contains(cwd, base, theirs) else { return nil }
        let both = Sh.run(["git", "-C", cwd, "merge-tree", "--write-tree", mine, theirs])
        return try both.ok && both.out.trimmed == Git.read(cwd, "rev-parse", "\(commit)^{tree}") ? mine : nil
    }

    static func fetch(_ p: JSON) throws { try Hub.git(p["workdir"].s, ["fetch", "-q", "origin", "+refs/heads/\(Sync.base(p)):\(remote(p))"]) }

    /// Before a run, with the app's lease: put the studio's copy on the branch of this item, made from the base branch as GitHub has it. An
    /// item keeps its branch when the factory is turned off meanwhile. One whose pull request is over gets a new one: on top of main or, when it
    /// was closed or left something behind, of what is on the old one. Returns false for an app without a factory.
    static func begin(_ p: JSON, work: Int) throws -> Bool {
        guard Sync.adopted(p), let w = try DB.work(work) else { return false }
        let last = try delivery(of: w), done = last.map { over.contains($0["state"].s) } ?? false
        if last == nil || done, mode(p) == .off { try leave(p); return false }
        let p = Sync.settled(p)
        var row = last ?? .null
        if last == nil { row = try add(p, w) } else if let last, done {
            let old = try tip(p, last["branch"].s), goesOn = try !old.isEmpty && last["state"].s != "closed" && adds(p, old) && !commits(p, old, not: [last["head"].s]).isEmpty
            row = try add(p, w, issue: last["issue"].optInt, start: goesOn || last["state"].s == "closed" ? old : "")
            try update(row, ["seen": last["seen"], "title": w["payload"]["delivery"].isNull ? row["title"] : last["title"]])
            if goesOn { Git.run(p["workdir"].s, "branch", "-m", last["branch"].s, row["branch"].s) }                           // else it is made from `start`
        }
        try checkOut(p, row["branch"].s) {
            if let there = [row["head"].s, row["start"].s].first(where: { !$0.isEmpty }) { return there }
            _ = try? fetch(p)                                                                 // offline: from what GitHub had last
            return remote(p)
        }
        if w["payload"]["take_base"].truthy, try DB.one("SELECT 1 FROM wf WHERE work_id=?", work) == nil { try takeBase(p, w, row) }
        return true
    }

    /// Back to the studio's own branch, for an app without a factory.
    static func leave(_ p: JSON) throws {
        guard Sync.branch(p).hasPrefix(prefix) else { return }
        try checkOut(p, "studio/\(p["slug"].s)") { Sync.base(p) }
    }

    /// What another item left half-finished gets a commit on the branch of that one first.
    private static func checkOut(_ p: JSON, _ branch: String, from start: () -> String) throws {
        let cwd = p["workdir"].s, old = Git.run(cwd, "branch", "--show-current")
        guard old != branch else { return }
        if !Git.changed(cwd).isEmpty { try Sync.run(p["slug"].s, .save, haveLease: true) }
        if has(p, "refs/heads/\(branch)") { try Git.check(cwd, "switch", "-q", branch) }
        else { try Git.check(cwd, "switch", "-q", "--no-track", "-c", branch, start()) }
        // git keeps a branch that is checked out, so one that was merged meanwhile goes now.
        if let row = try DB.one("SELECT * FROM deliveries WHERE project=? AND branch=? AND state IN ('landed','merged','reverting','reverted')", p["slug"], old) { try drop(p, row) }
    }

    /// Merge the base branch into the item's. When both changed the same lines, an agent gets the files with both versions in them.
    private static func takeBase(_ p: JSON, _ w: JSON, _ row: JSON) throws {
        let cwd = p["workdir"].s, base = Sync.base(p), me = ["-c", "user.name=game-studio", "-c", "user.email=studio@localhost"]
        try fetch(p)
        let r = Sh.run(["git", "-C", cwd] + me + ["-c", "merge.conflictStyle=merge", "merge", "-q", "--no-edit", remote(p), "-m", "Merge \(base) into \(row["branch"].s)", "-m", "Studio-Work: \(w["id"].int)"])
        if r.ok || Sync.settleVersions(cwd) { return }
        let files = Git.names(cwd, "diff", "--name-only", "--diff-filter=U")
        guard !files.isEmpty else {
            Git.run(cwd, "merge", "--abort")
            throw StudioError.runtime("\(base) could not be merged into \(row["branch"].s): \(r.text.trimmed.cut(200))")
        }
        var pay = w["payload"]
        for key in ["start", "reviewed"] { pay[key] = .null }                                 // now there is something to do and to review
        pay["conflicts"] = J(files)
        pay["instructions"] = J("Pull request #\(row["pr"].int) (“\(row["title"].s)”) and \(base) changed the same lines. The files below hold both versions between the marks "
            + "<<<<<<<, ======= and >>>>>>>: the pull request's first, then \(base)'s. A file that only one side deleted is there without marks. Keep what both sides "
            + "wanted, remove every mark, and change nothing else.\nFiles: " + files.joined(separator: ", "))
        // First what to do, then the commit: after a crash in between, the next run commits what it finds here.
        try DB.workSet(w["id"].int, ["title": "Resolve the conflicts of pull request #\(row["pr"].int) with \(base)", "payload": pay.dump()])
        try Git.check(cwd, "add", "-A")
        let done = Sh.run(["git", "-C", cwd] + me + ["commit", "-q", "--no-edit"])
        guard done.ok else { throw StudioError.runtime("git commit: \(done.err.trimmed.cut(200))") }
    }

    /// The work is done: what is on its branch now can go to GitHub, if all of it is explained.
    static func finished(work: Int) throws {
        guard let w = try DB.work(work), let row = try delivery(of: w), let p = try DB.project(row["project"].s) else { return }
        try settle(Sync.settled(p), row, by: work)
    }

    /// Finished work has ended with something new on the branch. A step that ran again after the pull request was open has something for that one.
    static func settle(_ p: JSON, _ row: JSON, by work: Int? = nil) throws {
        let state = row["state"].s, branch = row["branch"].s, tip = try tip(p, branch), new = ![row["head"].s, ""].contains(tip)
        if over.contains(state) {
            guard new, tip != row["built"].s, mode(p) != .off, try adds(p, tip), try maySend(p, row, tip) else { return }
            if state != "closed" { return try carryOn(p, row, tip) }
            try update(row, ["built": tip, "note": "finished after its pull request was closed: its commits are on \(branch)"])
            try Notify.send(p["slug"].s, "Finished too late", Notify.body("“\(row["title"].s)” was finished after its pull request was closed. Its commits are on the branch \(branch).",
                recommended: "run the item again if you want them in a new pull request"))
            return
        }
        let mine = state == "fixing" && row["followup"].optInt == work
        guard ["working", "ready"].contains(state) || mine || (["open", "yours", "fixing"].contains(state) && new) else { return }
        guard try maySend(p, row, tip) else { return try mine ? move(row, "open", ["followup": nil]) : () }
        // What was approved is noted now: the item can run again and end otherwise.
        let seen = try unseen(p, row, tip).isEmpty ? tip : row["seen"].s
        if state == "fixing", !mine { return try update(row, ["built": tip, "seen": seen]) }  // goes out with the correction
        try move(row, "ready", ["note": "", "built": tip, "seen": seen])
    }

    /// Finished work came too late for its pull request, which is merged. It goes on in the next one, on a branch of its own.
    static func carryOn(_ p: JSON, _ row: JSON, _ tip: String) throws {
        guard let w = try DB.work(row["work_id"].int) else { return }
        let seen = try unseen(p, row, tip).isEmpty ? tip : row["seen"].s
        try DB.tx {
            let next = try add(p, w, issue: row["issue"].optInt)
            try Git.check(p["workdir"].s, "branch", "-m", row["branch"].s, next["branch"].s)
            try move(next, "ready", ["title": row["title"], "built": tip, "seen": seen])
        }
    }

    /// A file with conflict marks that a correction was to remove, whoever has ended the work since.
    static func marked(_ p: JSON, _ row: JSON, _ tip: String) throws -> String? {
        let cwd = p["workdir"].s
        return try Set(works(p, row, tip).flatMap { $0["payload"]["conflicts"].strings }).sorted().first { file in
            guard try !Git.read(cwd, "--literal-pathspecs", "ls-tree", "--name-only", tip, "--", file).isEmpty else { return false }       // resolved by deleting it
            return try Rx("(^|\n)(<<<<<<<|>>>>>>>) ").test(Git.read(cwd, "show", "\(tip):\(file)"))
        }
    }

    // ---------------------------------------------------------------- what the owner sees
    /// What the owner approves for one pull request (`Approvals`).
    static let action = "merge"
    static func asked() throws -> [JSON] { try DB.q("SELECT * FROM approvals WHERE action=? AND state='pending' ORDER BY requested", action) }
    /// Look at GitHub in the next moments instead of when it is due.
    static func lookSoon() throws { try DB.kvSet("factory.next", .double(0)) }
    static func troubleKey(_ slug: String) -> String { "factory.trouble.\(slug)" }
    static func waitingKey(_ slug: String) -> String { "factory.waiting.\(slug)" }

    private static func words(_ row: JSON) throws -> String {
        let item = row["followup"].optInt ?? row["work_id"].int, st = try DB.work(item)?["state"].s ?? ""
        switch row["state"].s {
        case "working": return "work #\(item) is \(AppState.stateWords[st] ?? st)"
        case "fixing": return "correcting it: work #\(item) is \(AppState.stateWords[st] ?? st)"
        case "ready": return "finished, going to GitHub"
        case "open": return "open"
        case "landed": return "merged, watching the base branch"
        case "reverting": return "being taken back"
        case "yours": return "left to you"
        default: return row["state"].s
        }
    }

    /// The same as text, one line each.
    static func lines(_ p: JSON) throws -> [String] {
        let v = try view(p)
        return (v["trouble"].s.isEmpty ? [] : ["TROUBLE: \(v["trouble"].s)"])
            + v["waiting"].arr.map { "#\($0["issue"].int) “\($0["title"].s)” waits: \($0["who"].s). Read and start it: --take \($0["issue"].int)" }
            + v["rows"].arr.map { r in
                [r["issue"].isNull ? "work #\(r["work"].int)" : "#\(r["issue"].int)", "“\(r["title"].s.cut(80))”", r["words"].s + (r["note"].s.isEmpty ? "" : " (\(r["note"].s))"), r["url"].s]
                    .filter { !$0.isEmpty }.joined(separator: "  ")
            }
    }

    static func headline(_ p: JSON) -> String {
        let slug = p["slug"].s, label = label(p)
        switch mode(p) {
        case .off: return "\(slug): the factory is off"
        case .trial: return "\(slug): trial. Issues labelled “\(label)” become pull requests; you merge them"
        case .auto: return "\(slug): auto. Issues labelled “\(label)” become pull requests; the studio merges what holds up"
        }
    }

    /// The app's factory as the window and the commands show it: what is under way first, then the last that ended.
    public static func view(_ p: JSON) throws -> JSON {
        let slug = p["slug"].s, live = Factory.live.map { "'\($0)'" }.joined(separator: ",")
        let rows = try DB.q("SELECT * FROM deliveries WHERE project=? ORDER BY state IN (\(live)) DESC, id DESC LIMIT 12", slug)
        return ["mode": J(mode(p).rawValue), "label": J(label(p)), "base": J(Sync.adopted(p) ? Sync.base(p) : ""), "trouble": J(mode(p) == .off ? "" : try DB.kvGet(troubleKey(slug))["why"].s),
                "waiting": mode(p) == .off ? [] : .array(try DB.kvGet(waitingKey(slug)).arr),
                "rows": .array(try rows.map { ["id": $0["id"], "issue": $0["issue"], "title": $0["title"], "state": $0["state"], "words": J(try words($0)), "note": $0["note"],
                                               "pr": $0["pr"], "url": $0["url"], "branch": $0["branch"], "work": $0["work_id"]] })]
    }
}

// What the window's buttons do. Each returns {ok, message}.
extension AppState {
    private static func answer(_ what: () throws -> String) -> JSON {
        do { return ["ok": true, "message": J(try what())] } catch { return ["ok": false, "message": J("\(error)")] }
    }

    public static func setFactory(_ slug: String, _ mode: Factory.Mode) -> JSON {
        answer {
            try Factory.set(slug, mode: mode)
            guard let p = try DB.project(slug) else { return "" }
            if mode != .off { try Factory.lookSoon(); Factory.autoRound() }
            return Factory.headline(p) + "."
        }
    }

    /// The text that agents would get, for the owner to read before `takeIssue` with its code.
    public static func readIssue(_ slug: String, _ issue: Int) -> JSON {
        do { return .object(try Factory.read(slug, issue: issue).obj.merging(["ok": true]) { $1 }) } catch { return ["ok": false, "message": J("\(error)")] }
    }

    public static func takeIssue(_ slug: String, _ issue: Int, _ code: String) -> JSON {
        answer { "Issue #\(issue) is work #\(try Factory.take(slug, issue: issue, read: code)) now." + (try Decide.maybeStart()) }
    }

    /// The look itself takes a few seconds on a thread of its own; the page shows what it found.
    public static func checkFactory() -> JSON {
        answer { try Factory.lookSoon(); Factory.autoRound(); return "Looking at GitHub now." }
    }
}
