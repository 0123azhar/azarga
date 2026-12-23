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
        guard try allowed(p), try !underWay(row), try Git.contains(cwd, head, base),
              try DB.one("SELECT 1 FROM deliveries WHERE id=? AND state='open' AND head=?", row["id"], head) != nil else { return }       // the next round decides anew
        try agreed()
        try update(row, ["asked": 1])                                                         // before the call: its answer can get lost
        try Hub.merge(repo, n, how, head: head, title: publicTitle(row, p), body: row["issue"].optInt.map { "Closes #\($0)" } ?? "Work #\(row["work_id"].int) of Game Studio")
        let pr = try Hub.view(repo, n)
        guard pr.state == "MERGED" else { return try update(row, ["asked": queued, "note": "waits for GitHub to merge it"]) }
        try land(p, try DB.one("SELECT * FROM deliveries WHERE id=?", row["id"]) ?? row, pr.mergedAs, on: base)
    }

    /// The pull request is merged, by the studio or by somebody else. `on`: the commit of the base branch that it was checked with.
    static func land(_ p: JSON, _ row: JSON, _ commit: String, on base: String = "") throws {
        let mine = row["asked"].int > 0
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

    /// The pull request is over: its request for approval too, and after a merge its branch, unless that holds commits that came too late for it.
    /// Returns what it says about those.
    @discardableResult
    static func end(_ p: JSON, _ row: JSON, _ state: String, _ note: String, _ fields: [String: JSONable?] = [:]) throws -> String {
        try move(row, state, fields.merging(["note": note, "followup": nil]) { $1 })
        try Approvals.withdraw(row["work_id"].int, "the pull request is \(state)")
        guard state != "closed" else { return "" }
        let branch = row["branch"].s, head = row["head"].s
        Hub.drop(p["workdir"].s, branch, at: head)
        try? fetch(p)
        guard try [head, ""].contains(tip(p, branch)) else {
            let late = "\(branch) has commits that are not in it"
            try update(row, ["note": late])
            return late
        }
        try drop(p, row)
        return ""
    }

    // ---------------------------------------------------------------- watching the base branch
    /// A check that passed on the commit before and fails on this one is the merge's fault. Nothing else is taken back.
    static func watch(_ p: JSON, _ repo: String, _ row: JSON) throws {
        let commit = row["merged"].s, age = now() - row["since"].dbl, limit = Config.get("factory.watch_s").dbl
        let checks = try age > limit + 3600 ? [] : Hub.checks(repo, commit)                   // it could not be looked at for an hour after its time
        let red = Set(checks.filter { $0.result == .fail }.map(\.name)).sorted()
        if red.isEmpty {
            if age > limit || (checks.isEmpty ? age > 300 : !checks.contains { $0.result == .pending }) { try move(row, "merged", ["note": ""]) }
            return
        }
        let parent = try Hub.checks(repo, Git.read(p["workdir"].s, "rev-parse", "\(commit)^1"))
        let before = { (name: String) in Set(parent.filter { $0.name == name }.map(\.result)) }
        let broken = red.filter { before($0).contains(.pass) && !before($0).contains(.fail) }, n = row["pr"].int, base = Sync.base(p)
        if !broken.isEmpty {
            let why = "\(base) failed \(broken.joined(separator: ", ")) after #\(n) was merged"
            guard mode(p) == .auto else { return try giveUp(p, row, why, "You merge on this app yourself, so the studio has not taken it back") }
            return try undo(p, repo, row, why)
        }
        if age < limit, red.contains(where: { before($0).contains(.pending) }) { return }       // the commit before is still being checked
        let unknown = red.filter { !before($0).contains(.fail) }
        if unknown.isEmpty { return try move(row, "merged", ["note": ""]) }
        try giveUp(p, row, "\(base) fails \(unknown.joined(separator: ", ")) since #\(n) was merged", "That did not run to its end on the commit before, so the studio cannot tell whether #\(n) broke it")
    }

    /// The merge stays, and the owner has to look at the base branch.
    private static func giveUp(_ p: JSON, _ row: JSON, _ why: String, _ but: String, url: String = "") throws {
        try move(row, "merged", ["note": "\(why). \(but)"])
        try Notify.send(p["slug"].s, "\(Sync.base(p)) fails after #\(row["pr"].int)", Notify.body("\(why). \(but).",
            recommended: "look at the failure and mend it, or take the merge back on GitHub: \(firstNonEmpty(url, row["url"].s))", costOfWaiting: "new work starts from \(Sync.base(p)) as it is"), urgency: "blocking")
    }

    // ---------------------------------------------------------------- the way back
    /// Take the merge back with a pull request of its own, made in a worktree that is gone afterwards.
    private static func undo(_ p: JSON, _ repo: String, _ row: JSON, _ why: String) throws {
        let cwd = p["workdir"].s, merged = row["merged"].s, branch = "\(prefix)revert-\(row["pr"].int)", at = Files.join(Config.home(), "worktrees", ".revert-\(p["slug"].s)")
        defer { Git.run(cwd, "worktree", "remove", "--force", at) }
        Git.run(cwd, "worktree", "remove", "--force", at)                                     // left by a crash
        try Git.check(cwd, "worktree", "add", "-q", "--detach", at, remote(p))
        let parents = try Git.read(cwd, "rev-list", "--parents", "-n", "1", merged).components(separatedBy: " ").count - 1
        let r = Sh.run(["git", "-C", at, "-c", "user.name=game-studio", "-c", "user.email=studio@localhost", "revert", "--no-edit"] + (parents > 1 ? ["-m", "1"] : []) + [merged])
        guard r.ok else { return try giveUp(p, row, why, "It cannot be taken back by itself, because something was built on it since") }
        guard try allowed(p) else { return }
        let tip = try Git.read(at, "rev-parse", "HEAD")
        try Hub.git(cwd, ["push", "-q", "--force", "origin", "\(tip):refs/heads/\(branch)"])
        let pull = try Hub.pull(repo, head: branch, base: Sync.base(p), title: "Revert “\(publicTitle(row, p))”", body: "\(why).\n\nWork #\(row["work_id"].int) of Game Studio.\n")
        // From here on this one pull request is followed. A second try would make a second one.
        try move(row, "reverting", ["note": why, "undo": (["pr": .int(pull.number), "url": J(pull.url), "head": J(tip), "branch": J(branch), "why": J(why)] as JSON).dump()])
        if let row = try DB.one("SELECT * FROM deliveries WHERE id=?", row["id"]) { try takeBack(p, repo, row) }
    }

    /// Follow the pull request that takes the merge back. While nothing came after the merge, it gives exactly the state that passed before and
    /// goes in at once. On top of newer commits it is a new combination and waits for its own checks.
    static func takeBack(_ p: JSON, _ repo: String, _ row: JSON) throws {
        let undo = JSON.parse(row["undo"].s) ?? [:], n = undo["pr"].int, head = undo["head"].s, why = undo["why"].s, url = undo["url"].s, cwd = p["workdir"].s
        let pr = try Hub.view(repo, n), exact = try Git.read(cwd, "rev-parse", remote(p)) == row["merged"].s
        let starting = try pr.checks.isEmpty && now() - row["since"].dbl < 300 && !Git.read(cwd, "ls-tree", "--name-only", head, ".github/workflows/").isEmpty
        let step = MergeDecision.next(pr, head: head, base: Sync.base(p), behind: false, reasons: [], answer: .none, settled: !starting)
        switch step {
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
            guard try allowed(p) else { return }
            guard mode(p) == .auto else { return try giveUp(p, row, why, "#\(n), which takes it back, waits for you to merge it", url: url) }
            guard let how = try Hub.method(repo) else { return try giveUp(p, row, why, "#\(n), which takes it back, waits for you: the repository merges only by rebase", url: url) }
            try Hub.merge(repo, n, how, head: head, title: "Revert “\(publicTitle(row, p))”", body: why)
            if try Hub.view(repo, n).state == "MERGED" { try takeBack(p, repo, row) }
        }
    }
}
