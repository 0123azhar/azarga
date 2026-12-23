// The merge and what comes after it. The studio merges without asking in auto mode, so it also watches the base branch, and takes the merge back
// when that turns red with it.
@_spi(Internal) import SwilChainCore
import Foundation

extension Factory {
    /// In the column `asked`: 1 once the studio has told GitHub to merge, 2 when GitHub said yes and did not do it at once.
    static let queued = 2

    /// Merge the pull request. All of the round's looks at GitHub took a while, so what may have changed is looked at again right before it.
    /// `agreed` throws unless the owner's yes still holds.
    static func merge(_ p: JSON, _ repo: String, _ row: JSON, agreed: () throws -> Void) throws {
        let n = row["pr"].int, head = row["head"].s, cwd = p["workdir"].s
        guard let how = try Hub.method(repo) else { return try hold(p, row, "the repository merges only by rebase, which leaves no commit that the studio could watch or take back") }
        try fetch(p)
        let base = try Git.read(cwd, "rev-parse", remote(p))
        guard try allowed(p), try underWay(p, row) == nil, try Git.contains(cwd, head, base),
              try DB.one("SELECT 1 FROM deliveries WHERE id=? AND state='open' AND head=?", row["id"], head) != nil else { return }       // the next round decides anew
        try agreed()
        try update(row, ["asked": 1, "onto": base])                                           // before the call: its answer can get lost
        do {
            try Hub.merge(repo, n, how, head: head, title: publicTitle(row, p), body: row["issue"].optInt.map { "Closes #\($0)" } ?? "Work #\(row["work_id"].int) of Game Studio")
        } catch {
            guard try Hub.view(repo, n).state == "MERGED" else {
                try update(row, ["asked": 0])                                                 // refused; whoever merges it later answers for it
                throw error
            }
        }
        let pr = try Hub.view(repo, n)
        guard pr.state == "MERGED" else { return try update(row, ["asked": queued, "note": "waits for GitHub to merge it"]) }
        try land(p, try DB.one("SELECT * FROM deliveries WHERE id=?", row["id"]) ?? row, pr.mergedAs)
    }

    /// The pull request is merged, by the studio or by somebody else.
    static func land(_ p: JSON, _ row: JSON, _ commit: String) throws {
        let mine = row["asked"].int > 0, base = mine ? row["onto"].s : ""                     // the commit of the base branch that it was checked with
        guard !commit.isEmpty || row["fails"].int > 5 else { throw StudioError.runtime("GitHub has merged it and does not name the commit yet") }
        if mine, try DB.one("SELECT 1 FROM approvals WHERE id=? AND state='approved'", row["approval"]) != nil { try Approvals.consume(row["approval"].s) }
        let late = try end(p, row, mine && mode(p) == .auto && !commit.isEmpty ? "landed" : "merged", "", ["merged": commit])
        try DB.audit("factory.merged", project: p["slug"].s, work: row["work_id"].int, ref: "#\(row["pr"].int)", ["commit": J(commit), "by_studio": .bool(mine)])
        let before = base.isEmpty ? "" : Git.run(p["workdir"].s, "rev-parse", "-q", "--verify", "\(commit)^1"), moved = !before.isEmpty && before != base
        try Notify.send(p["slug"].s, "Merged #\(row["pr"].int)", Notify.body("“\(row["title"].s)” is on \(Sync.base(p)). Pull it to get it into your folder."
            + (late.isEmpty ? "" : " \(late).")
            + (moved ? " \(Sync.base(p)) moved to \(before.prefix(10)) in the same moment, so the two were not checked together." : ""),
            recommended: moved ? "run the checks on \(Sync.base(p))" : ""))
    }

    /// The pull request is over: its request for approval too, and after a merge its branch. Finished work that came too late for it goes on in the
    /// next one; other commits stay on the branch.
    /// Returns what it says about those.
    @discardableResult
    static func end(_ p: JSON, _ row: JSON, _ state: String, _ note: String, _ fields: [String: JSONable?] = [:]) throws -> String {
        try move(row, state, fields.merging(["note": note, "followup": nil]) { $1 })
        try Approvals.withdraw(row["work_id"].int, "the pull request is \(state)")
        guard state != "closed" else { return "" }
        let branch = row["branch"].s, head = row["head"].s
        Hub.drop(p["workdir"].s, branch, at: head)
        try? fetch(p)
        let tip = try tip(p, branch)
        guard try ![head, ""].contains(tip) && adds(p, tip) else { try drop(p, row); return "" }
        if try stray(p, row, tip) == nil {
            try carryOn(p, row, tip)
            return "What was finished after it comes with the next pull request"
        }
        let late = "\(branch) has commits that are not in it"
        try update(row, ["note": late])
        return late
    }

    // ---------------------------------------------------------------- watching the base branch
    /// A check that passed on the commit before and fails on this one is the merge's fault. Nothing else is taken back. The watch ends when all
    /// checks have ended, or after `factory.watch_s`.
    static func watch(_ p: JSON, _ repo: String, _ row: JSON) throws {
        typealias Check = PullRequest.Check
        let commit = row["merged"].s, age = now() - row["since"].dbl, limit = Config.get("factory.watch_s").dbl, late = age > limit, cwd = p["workdir"].s, n = row["pr"].int, base = Sync.base(p)
        let checks = try age > limit + 3600 ? [] : Hub.checks(repo, commit)                   // it could not be looked at for an hour after its time
        let red = checks.filter { $0.result == .fail }, busy = !late && checks.contains { $0.result == .pending }
        if red.isEmpty {
            if late || (checks.isEmpty ? age > 300 : !busy) { try move(row, "merged", ["note": ""]) }
            return
        }
        let on = { (list: [Check], c: Check) in Set(list.filter { $0.id == c.id }.map(\.result)) }
        let passed = { (list: [Check], c: Check) in on(list, c).contains(.pass) && !on(list, c).contains(.fail) }
        let names = { (list: [Check]) in Set(list.map(\.name)).sorted().joined(separator: ", ") }
        let parent = try Hub.checks(repo, Git.read(cwd, "rev-parse", "\(commit)^1")), broken = red.filter { passed(parent, $0) }
        if !broken.isEmpty {
            let why = "\(base) failed \(names(broken)) after #\(n) was merged", ids = Set(broken.map(\.id)).sorted()
            if try Git.read(cwd, "rev-parse", remote(p)) != commit {
                if try takenBack(p, repo, row) { return try move(row, "reverted", ["note": "\(why). Somebody has taken it back already"]) }
                switch try mended(p, repo, ids) {
                case true?: return try busy ? () : move(row, "merged", ["note": "\(why), and passes again since"])
                case nil where !late: return
                default: break
                }
            }
            guard mode(p) == .auto else { return try giveUp(p, row, why, "You merge on this app yourself, so the studio has not taken it back") }
            return try undo(p, repo, row, why, ids)
        }
        if busy || (!late && red.contains { on(parent, $0).contains(.pending) }) { return }
        let unknown = red.filter { !on(parent, $0).contains(.fail) }
        if unknown.isEmpty { return try move(row, "merged", ["note": ""]) }
        try giveUp(p, row, "\(base) fails \(names(unknown)) since #\(n) was merged", "That did not run to its end on the commit before, so the studio cannot tell whether #\(n) broke it")
    }

    /// Whether these checks pass again on the newest commit of the base branch, because somebody has mended it since. nil: not known yet. GitHub
    /// lists the checks of a commit one by one, and none in its first moments.
    private static func mended(_ p: JSON, _ repo: String, _ ids: [String]) throws -> Bool? {
        let cwd = p["workdir"].s, tip = try Git.read(cwd, "rev-parse", remote(p)), checks = try Hub.checks(repo, tip)
        let young = try now() - (Double(Git.read(cwd, "log", "-1", "--format=%ct", tip)) ?? 0) < 300
        let results = ids.map { id in Set(checks.filter { $0.id == id }.map(\.result)) }
        if results.allSatisfy({ $0.contains(.pass) && !$0.contains(.fail) }) { return true }
        return results.contains { $0.contains(.pending) || ($0.isEmpty && young) } ? nil : false
    }

    /// Whether somebody has taken the merge back by hand: with `git revert`, or with the button on GitHub.
    private static func takenBack(_ p: JSON, _ repo: String, _ row: JSON) throws -> Bool {
        try !Git.read(p["workdir"].s, "log", "-E", "--format=%h", "--grep=This reverts commit \(row["merged"].s)", "--grep=Reverts \(repo)#\(row["pr"].int)([^0-9]|$)",
                      "\(row["merged"].s)..\(remote(p))").isEmpty
    }

    /// The merge stays, and the owner has to look at the base branch.
    private static func giveUp(_ p: JSON, _ row: JSON, _ why: String, _ but: String, url: String = "") throws {
        try move(row, "merged", ["note": "\(why). \(but)"])
        try Notify.send(p["slug"].s, "\(Sync.base(p)) fails after #\(row["pr"].int)", Notify.body("\(why). \(but).",
            recommended: "look at the failure and mend it, or take the merge back on GitHub: \(firstNonEmpty(url, row["url"].s))", costOfWaiting: "new work starts from \(Sync.base(p)) as it is"), urgency: "blocking")
    }

    // ---------------------------------------------------------------- the way back
    /// Take the merge back with a pull request of its own, made in a worktree that is gone afterwards. When there is one already, it is made anew
    /// on top of the base branch as it is now.
    private static func undo(_ p: JSON, _ repo: String, _ row: JSON, _ why: String, _ checks: [String]) throws {
        let cwd = p["workdir"].s, merged = row["merged"].s, n = row["pr"].int
        let branch = "\(prefix)revert-\(n)", at = Files.join(Config.home(), "worktrees", ".revert-\(p["slug"].s)")
        defer { Git.run(cwd, "worktree", "remove", "--force", at) }
        Git.run(cwd, "worktree", "remove", "--force", at)                                     // left by a crash
        try Git.check(cwd, "worktree", "add", "-q", "--detach", at, remote(p))
        let parents = try Git.read(cwd, "rev-list", "--parents", "-n", "1", merged).components(separatedBy: " ").count - 1
        let r = Sh.run(["git", "-C", at, "-c", "user.name=game-studio", "-c", "user.email=studio@localhost", "revert", "--no-edit"] + (parents > 1 ? ["-m", "1"] : []) + [merged])
        guard r.ok else { return try giveUp(p, row, why, "It cannot be taken back by itself: git finds something else in its place now") }
        guard try allowed(p) else { return }
        // Only over what the studio itself has pushed there. The new commit is noted first, because the answer to the push can get lost.
        let tip = try Git.read(at, "rev-parse", "HEAD"), there = try Hub.tip(cwd, branch)
        var undo = JSON.parse(row["undo"].s) ?? [:]
        guard ["", undo["head"].s, undo["next"].s].contains(there) else { return try giveUp(p, row, why, "Somebody else has pushed to \(branch), which would take it back", url: undo["url"].s) }
        if !there.isEmpty { undo["head"] = J(there) }
        undo["next"] = J(tip)
        try update(row, ["undo": undo.dump()])
        try Hub.git(cwd, ["push", "-q", "--force-with-lease=refs/heads/\(branch):\(there)", "origin", "\(tip):refs/heads/\(branch)"])
        let pull = try Hub.pull(repo, head: branch, base: Sync.base(p), title: "Revert “\(publicTitle(row, p))”", body: "\(why).\n\nWork #\(row["work_id"].int) of Game Studio.\n")
        // From here on this one pull request is followed. A second try would make a second one.
        try move(row, "reverting", ["note": why, "undo": (["pr": .int(pull.number), "url": J(pull.url), "head": J(tip), "was": J(there), "branch": J(branch), "why": J(why), "checks": J(checks)] as JSON).dump()])
        if let row = try DB.one("SELECT * FROM deliveries WHERE id=?", row["id"]) { try takeBack(p, repo, row) }
    }

    /// Follow the pull request that takes the merge back. While nothing came after the merge, it gives exactly the state that passed before and
    /// goes in at once, whatever its own checks say. On top of newer commits it is a new combination and waits for them, and it is not needed any
    /// more when somebody has mended the base branch.
    static func takeBack(_ p: JSON, _ repo: String, _ row: JSON) throws {
        var undo = JSON.parse(row["undo"].s) ?? [:]
        let n = undo["pr"].int, why = undo["why"].s, url = undo["url"].s, cwd = p["workdir"].s, pr = try Hub.view(repo, n)
        if !pr.head.isEmpty, pr.head == undo["next"].s { undo["head"] = undo["next"] }         // pushed without an answer
        let head = undo["head"].s
        if pr.state == "OPEN", pr.head != head, !pr.head.isEmpty, pr.head == undo["was"].s { throw StudioError.runtime("GitHub does not show the new commit of #\(n) yet") }
        let still = { try fetch(p); return try Git.read(cwd, "rev-parse", remote(p)) == row["merged"].s }, exact = try still()
        if !exact, pr.state == "OPEN", pr.head == head, !undo["asked"].truthy, mode(p) == .auto {
            if try takenBack(p, repo, row) { return try move(row, "reverted", ["note": "\(why). Somebody has taken it back already, so close #\(n)"]) }
            switch try mended(p, repo, undo["checks"].strings) {
            case true?: return try giveUp(p, row, why, "It passes again since, so the studio has not taken #\(row["pr"].int) back. Close #\(n), which would have done that", url: url)
            case nil: throw StudioError.runtime("#\(n), which takes it back, waits for the checks of \(Sync.base(p))")
            default: break
            }
            if try !Git.contains(cwd, head, remote(p)) { return try self.undo(p, repo, row, why, undo["checks"].strings) }
        }
        // What failed on main has to pass here. GitHub lists the checks of a new commit one by one, so that one may still be missing.
        let decisive = undo["checks"].strings.map { id in pr.checks.filter { id.hasSuffix("/\($0.name)") } }
        let settled = decisive.allSatisfy { !$0.isEmpty } || now() - row["since"].dbl > 300
        switch MergeDecision.next(pr, head: head, base: Sync.base(p), behind: false, reasons: [], answer: .none, settled: exact || settled) {
        case .merged:
            try move(row, "reverted", ["note": "\(why). Taken back with #\(n)"])
            Hub.drop(cwd, undo["branch"].s, at: head)
            try? fetch(p)
            try DB.audit("factory.reverted", project: p["slug"].s, work: row["work_id"].int, ref: "#\(row["pr"].int)", ["by": .int(n), "why": J(why)])
            try Notify.send(p["slug"].s, "Taken back: #\(row["pr"].int)", Notify.body("\(why). The studio took it back with \(url).",
                recommended: "look at the failure" + (row["issue"].optInt.map { ", then take the issue again: `studio factory \(p["slug"].s) --take \($0)`" } ?? "")), urgency: "blocking")
        case .closed: try move(row, "merged", ["note": "\(why). You closed #\(n), which would have taken it back"])
        case .leave(let reason): try giveUp(p, row, why, "#\(n), which takes it back, is yours: \(reason)", url: url)
        case .fix(.review): try giveUp(p, row, why, "#\(n), which takes it back, is yours: somebody objects to it", url: url)
        case .fix where !exact: try giveUp(p, row, why, "#\(n), which takes it back, is yours: it conflicts or fails a check", url: url)
        case .wait(let what) where !exact: throw StudioError.runtime("#\(n), which takes it back, waits for \(what)")       // the owner hears about a long wait, as about a refusal
        default:
            if undo["asked"].truthy { return try giveUp(p, row, why, "GitHub has put #\(n), which takes it back, into its merge queue, which the studio does not follow", url: url) }
            guard mode(p) == .auto else { return try giveUp(p, row, why, "#\(n), which takes it back, waits for you to merge it", url: url) }
            guard exact || decisive.allSatisfy({ $0.contains { $0.result == .pass } }) else { return try giveUp(p, row, why, "#\(n), which takes it back, is yours: \(Sync.base(p)) has moved on, and no check runs on the two together that tells whether this mends it", url: url) }
            guard let how = try Hub.method(repo) else { return try giveUp(p, row, why, "#\(n), which takes it back, waits for you: the repository merges only by rebase", url: url) }
            guard try allowed(p), try !exact || still() else { return }
            try Hub.merge(repo, n, how, head: head, title: "Revert “\(publicTitle(row, p))”", body: why)
            if try Hub.view(repo, n).state == "MERGED" { return try takeBack(p, repo, row) }
            undo["asked"] = true
            try update(row, ["undo": undo.dump()])
        }
    }
}
