// What was not committed in an app's folder when work started there. In a shared folder those are the owner's edits, so the studio must
// neither undo them together with an agent's changes nor commit them as its own work.
//
// `begin` saves the folder at the start of a run as a commit that no branch has (refs/studio-start/<slug>/<item>). An agent's changes
// are what differs from it, and undoing them goes back to it. The studio's first commit is put on top of it, so the owner's edits get a
// commit of their own. When the branch moves, by that commit or by the owner, the files that moved with it start from there, unless they
// still are as the item found them: the owner may have taken a commit back or committed a part of an edit.
//
// Work also stops half-way: the owner pauses it, no provider has quota, a run fails and is tried again. `end` then saves the folder once
// more (refs/studio-left/<slug>/<item>). When the item goes on, what its agents had changed by then is still theirs to finish or undo,
// and a file that changed afterwards is the owner's.
//
// After the owner has stopped an item, a check or the index can still take minutes to end, and by then they may be back at their files.
// Only the run knows when an agent works. So it keeps how the last one left the folder (`turn`), and once the owner has stopped the item,
// as the audit log tells, that is what its agents had changed: at the `end`, and when it may go on before it took notice (`goOn`).
//
// The owner can also correct what an agent had left, commit it or take it back. Those files are theirs then and never undone, but they are
// still what the item is about. So the agents' versions stay in refs/studio-taken/<slug>/<item>, on top of what the item had found, until the
// studio commits next: what is left of them is checked, committed with the owner's edits and reviewed (`pending`), and when nothing is left
// the step is done again (`gone`). `overtaken` tells what the owner has made of the item's earlier commits.
//
// A run that was cut off left no such commit, and nothing tells what its agents had changed from what the owner has done since. The
// studio goes on with all of it and commits it, but never undoes it: `begin` saves how it found the files then
// (refs/studio-doubt/<slug>/<item>), and an undo goes back to that. What an owner edits while an agent works counts as the agent's. What
// the studio undoes is therefore kept as well (refs/studio-undone/<slug>/<time>, the newest `keepUndone`).
//
// A cancelled item never goes on: `dropCancelled` undoes what its agents had not finished. The edits of one that may still go on stay in
// the folder. When another item starts there first, they get a commit that says whose they are.
@_spi(Internal) import SwilChainCore
import Foundation

enum OwnerEdits {
    static let keepUndone = 20, keepItems = 20
    /// For a git command that lists the commits of all refs: these, with those of the restore points, belong to nobody's history.
    static let hidden = ["studio-start", "studio-left", "studio-doubt", "studio-taken", "studio-undone", "studio-restore", "tags/restore"].map { "--exclude=refs/\($0)/*" }

    private static func refs(_ p: JSON, _ kind: String) -> String { "refs/studio-\(kind)/\(p["slug"].s)/" }
    /// The item's own part of these. The time is in it because a data restore gives the numbers of newer items out again.
    private static func name(_ work: Int) throws -> String { "\(work)-\(Int((try DB.work(work)?["created"].dbl ?? 0) * 1000))" }
    private static func ref(_ p: JSON, _ kind: String, _ work: Int) throws -> String { refs(p, kind) + (try name(work)) }
    private static let kinds = ["start", "left", "doubt", "taken"]

    /// What a ref of the item holds: a commit, and the one that was the tip of the branch then.
    private typealias Saved = (commit: String, head: String)
    /// All of them by kind, read in one look. For one operation under `alone`: the next one looks again.
    private static func saved(_ p: JSON, _ work: Int) throws -> [String: Saved] {
        let name = try name(work), own = kinds.map { refs(p, $0) + name }
        let rows = Git.run(p["workdir"].s, ["for-each-ref", "--format=%(refname) %(objectname) %(parent)"] + own).lines.map { $0.components(separatedBy: " ") }
        return Dictionary(uniqueKeysWithValues: rows.compactMap { row in row.count > 2 ? own.firstIndex(of: row[0]).map { (kinds[$0], (row[1], row[2])) } : nil })
    }

    private static func forget(_ p: JSON, _ work: Int, _ some: String...) throws {
        let name = try name(work)
        delete(p["workdir"].s, (some.isEmpty ? kinds : some).map { refs(p, $0) + name })
    }
    private static func delete(_ cwd: String, _ refs: [String]) {
        if !refs.isEmpty { Sh.run(["git", "-C", cwd, "update-ref", "--stdin"], input: refs.map { "delete \($0)\n" }.joined()) }
    }
    private static func files(_ n: Int) -> String { "\(n) file\(n == 1 ? "" : "s")" }
    private static func named(_ paths: [String]) -> String { paths.prefix(5).joined(separator: ", ") + (paths.count > 5 ? " and \(paths.count - 5) more" : "") }
    private static func short(_ commit: String) -> Substring { commit.prefix(7) }

    /// The app's folder if it is a git checkout. Without a folder git would take the one this process runs in.
    private static func checkout(_ p: JSON) -> String? {
        let cwd = p["workdir"].s
        return !cwd.isEmpty && Files.exists(Files.join(cwd, ".git")) ? cwd : nil
    }

    /// What waits for its owner in this folder, if anything. A commit would end it with the files as they are, conflict marks included.
    private static func unfinished(_ cwd: String) -> String? {
        let own = Git.run(cwd, "rev-parse", "--absolute-git-dir")
        for (file, what) in [("rebase-merge", "rebase"), ("rebase-apply", "rebase"), ("MERGE_HEAD", "merge"), ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert")]
        where !own.isEmpty && Files.exists(Files.join(own, file)) { return "a \(what)" }
        return Git.run(cwd, "ls-files", "--unmerged").isEmpty ? nil : "a merge"                 // `git stash pop` leaves conflicts without a file
    }

    // -------------------------------------------------- one run
    /// What this process knows about the run of an item, from `begin` to `end`.
    private struct Run {
        var agents = 0                                                                            // at work now
        var left: String?                                                                         // the folder as the last one left it, as a git tree
        let seen: Int                                                                             // the end of the audit log when the run last looked for a stop
    }
    private static var runs: [String: Run] = [:]                                                  // only under `alone`
    /// Agents of one item can work side by side (research). One's undo must not take files away while git reads the folder for another.
    private static let alone = NSLock()

    private static func key(_ p: JSON, _ work: Int) throws -> String { p["workdir"].s + ":" + (try ref(p, "start", work)) }
    private static func lastEntry() throws -> Int { try DB.one("SELECT MAX(seq) n FROM audit")?["n"].int ?? 0 }

    /// Whether the owner has stopped this item, its app or everything since that entry of the audit log. By now it may go on again.
    private static func stopped(_ p: JSON, _ work: Int, since seen: Int) throws -> Bool {
        try DB.one("SELECT 1 FROM audit WHERE seq>? AND (event IN ('studio.pause_all','studio.resume_all') OR (project=? AND event IN "
            + "('project.paused','project.active')) OR (work_id=? AND event IN ('work.pause','work.cancel','work.resume'))) LIMIT 1", seen, p["slug"], work) != nil
    }

    /// The commit that holds what the item starts from, and the tip of the branch, which it follows.
    private static func start(_ p: JSON, _ work: Int) throws -> Saved? { try start(p, work, saved(p, work)["start"]) }
    private static func start(_ p: JSON, _ work: Int, _ saved: Saved?, head: String? = nil) throws -> Saved? {
        guard let cwd = checkout(p), let saved else { return nil }
        let head = head ?? Git.tip(cwd)
        if saved.head == head { return saved }
        let moved = Set(Git.differ(cwd, saved.head, head)).intersection(Git.differ(cwd, saved.commit, try Git.tree(cwd, since: saved.commit)))
        return (try save(p, work, Git.tree(cwd, saved.commit, moved, from: head), on: head), head)
    }

    private static func save(_ p: JSON, _ work: Int, _ tree: String, on head: String) throws -> String {
        let start = try found(p, work, tree, on: head)
        try Git.check(p["workdir"].s, "update-ref", ref(p, "start", work), start)
        return start
    }

    /// These files, as the commit of what the item found on top of `head`.
    private static func found(_ p: JSON, _ work: Int, _ tree: String, on head: String) throws -> String {
        let cwd = p["workdir"].s, found = Git.differ(cwd, head, tree), whose = try leftBy(p, except: work, found, tree)
        return try Git.snapshot(cwd, "chore: uncommitted changes found before studio work #\(work) (\(files(found.count))\(whose))", tree, on: head)
    }

    /// The files that an undo goes back to, as a commit or a tree: the start or, for what was in doubt when this run began, as they were then.
    private static func safe(_ p: JSON, _ start: Saved, _ doubt: Saved?) throws -> String {
        guard let doubt else { return start.commit }
        let cwd = p["workdir"].s, moved = Git.differ(cwd, doubt.head, start.head)
        return try Git.tree(cwd, start.commit, Set(Git.differ(cwd, start.commit, doubt.commit)).subtracting(moved), from: doubt.commit)
    }

    private static func doubt(_ p: JSON, _ work: Int, _ tree: String, on head: String) throws {
        let cwd = p["workdir"].s
        try Git.check(cwd, "update-ref", ref(p, "doubt", work), Git.snapshot(cwd, "studio work #\(work): after a run that was cut off", tree, on: head))
    }

    /// The app's items that have stopped half-way: the files that an undo of each goes back to and, unless its run was cut off, those it left
    /// (as git trees).
    private static func halfway(_ p: JSON, _ cwd: String) throws -> [(work: Int, start: String, left: String?)] {
        let rows = Git.run(cwd, "for-each-ref", "--format=%(refname) %(tree)", refs(p, "start"), refs(p, "left"), refs(p, "doubt")).lines.map { $0.components(separatedBy: " ") }
        let trees = Dictionary(rows.filter { $0.count == 2 }.map { ($0[0], $0[1]) }) { $1 }
        return try Set(trees.keys.compactMap { Int(($0 as NSString).lastPathComponent.prefix { $0 != "-" }) }).sorted().compactMap { work in
            guard let start = trees[try ref(p, "start", work)] else { return nil }
            return (work, trees[try ref(p, "doubt", work)] ?? start, trees[try ref(p, "left", work)])
        }
    }

    /// Which of the files found are what the agents of other items left unfinished: "; 2 left by unfinished work #7", or "".
    private static func leftBy(_ p: JSON, except work: Int, _ found: [String], _ tree: String) throws -> String {
        let cwd = p["workdir"].s
        return try found.isEmpty ? "" : halfway(p, cwd).map { other in
            guard other.work != work, let left = other.left, left != other.start else { return "" }
            let theirs = Set(Git.differ(cwd, other.start, left)).subtracting(Git.differ(cwd, left, tree)).intersection(found).count
            return theirs == 0 ? "" : "; \(theirs) left by unfinished work #\(other.work)"
        }.joined()
    }

    /// Undo what the agents of the app's cancelled items had changed and not finished: the next item would build on it. The caller holds the
    /// app's lease. A folder that cannot be saved now, such as one with a merge in it, is left as it is until the next time.
    static func dropCancelled(_ p: JSON) throws {
        guard let cwd = checkout(p) else { return }
        for (work, _, left) in try halfway(p, cwd) where try DB.work(work)?["state"].s == "cancelled" {
            let item = try saved(p, work), before = try start(p, work, item["start"]).map { try safe(p, $0, item["doubt"]) }
            let now = try alone.withLock { try settle(p, cwd, work, saved(p, work), left) }       // what has changed since its last run is the owner's
            try undo(p, changed(p, work: work), work: work, asOf: now)
            try forget(p, work)
            guard let left, let before else { continue }
            // Items that started after it found its edits in the folder. When they undo theirs, those must not come back.
            for other in try halfway(p, cwd) {
                guard let found = try start(p, other.work) else { continue }
                let its = Set(Git.differ(cwd, before, left)).subtracting(Git.differ(cwd, left, found.commit)).intersection(Git.differ(cwd, found.head, found.commit))
                if !its.isEmpty { _ = try save(p, other.work, Git.tree(cwd, found.commit, its, from: before), on: found.head) }
            }
        }
    }

    /// Whether the item stopped half-way in an earlier run.
    static func goesOn(_ p: JSON, work: Int) throws -> Bool { try checkout(p).map { !Git.run($0, "for-each-ref", try ref(p, "start", work)).isEmpty } ?? false }

    /// Remember what this run starts from. Work does not start on edits that cannot be saved, because it could not spare them.
    static func begin(_ p: JSON, work: Int) throws {
        guard let cwd = checkout(p) else { return }
        try alone.withLock {
            let seen = try lastEntry(), item = try saved(p, work)
            runs[try key(p, work)] = Run(left: try settle(p, cwd, work, item, item["left"]?.commit), seen: seen)
        }
    }

    /// The owner stopped the item and let it go on before its run took notice: what has changed since its last agent ended is theirs.
    /// Returns whether anything has.
    static func goOn(_ p: JSON, work: Int) throws -> Bool {
        guard let cwd = checkout(p) else { return false }
        return try alone.withLock {
            let key = try key(p, work), seen = try lastEntry()
            guard let run = runs[key], run.agents == 0, try stopped(p, work, since: run.seen) else { return false }
            let now = try settle(p, cwd, work, saved(p, work), run.left)
            runs[key] = Run(left: now, seen: seen)
            return run.left.map { !Git.differ(cwd, $0, now).isEmpty } ?? true
        }
    }

    /// One turn of an agent of this item, or a file that the studio adds itself. What the folder holds when none is under way is what they leave.
    static func turn<T>(_ p: JSON, work: Int, _ agent: () throws -> T) throws -> T {
        guard let cwd = checkout(p) else { return try agent() }
        let key = try key(p, work)
        alone.withLock { runs[key]?.agents += 1 }
        defer {
            alone.withLock {
                runs[key]?.agents -= 1
                if runs[key]?.agents == 0 { runs[key]?.left = try? Git.tree(cwd, since: saved(p, work)["start"]?.commit) }
            }
        }
        return try agent()
    }

    /// Tell the item's own unfinished edits from the owner's and save both. `item` is what is `saved` of it, and `left` the folder as its agents
    /// left it, a commit or a tree, or nil after a run that was cut off. Returns the folder as it is now, as a tree.
    private static func settle(_ p: JSON, _ cwd: String, _ work: Int, _ item: [String: Saved], _ left: String?) throws -> String {
        if let what = unfinished(cwd) { throw StudioError.blocked("\(what) is not finished in \(cwd), so no work starts there: finish or abort it first") }
        let head = Git.tip(cwd)
        if head.isEmpty { throw StudioError.blocked("the branch in \(cwd) has no commit yet, so no work starts there: commit your files first") }
        let now: String, found: [String], news: Bool, unclear: [String]
        do {
            let first = item["start"], earlier = try start(p, work, first, head: head)            // the second follows the branch
            now = try Git.tree(cwd, since: earlier?.commit)
            var tree = now, back = now, taken: Set<String> = []                                   // what was found, and what an undo goes back to
            if let first, let earlier {
                let agents = Set(Git.differ(cwd, earlier.commit, left ?? now))
                let theirs = agents.subtracting(left.map { Git.differ(cwd, $0, now) } ?? [])      // unless somebody has changed it since
                tree = try Git.tree(cwd, now, theirs, from: earlier.commit)
                if let left {
                    back = try Git.tree(cwd, now, theirs, from: safe(p, earlier, item["doubt"]))
                    taken = Set(Git.differ(cwd, first.commit, left)).subtracting(theirs)          // corrected, committed or taken back by the owner
                }
            }
            found = Git.differ(cwd, head, tree)
            let fresh = earlier.map { Set(Git.differ(cwd, $0.commit, tree)) } ?? Set(found)
            news = !fresh.isDisjoint(with: found)
            unclear = left == nil ? Git.differ(cwd, tree, back) : []
            _ = try save(p, work, tree, on: head)
            if !taken.isEmpty, let first, let left {
                let old = item["taken"], made = try Git.tree(cwd, old?.commit ?? first.commit, taken, from: left)
                try Git.check(cwd, "update-ref", ref(p, "taken", work), Git.snapshot(cwd, "studio work #\(work): what its agents had changed", made, on: old?.head ?? first.commit))
            }
            if back == tree { try forget(p, work, "left", "doubt") } else { try doubt(p, work, back, on: head); try forget(p, work, "left") }
        } catch { throw StudioError.blocked("the uncommitted files in \(cwd) cannot be saved, so no work starts there: \(error)") }
        if news {
            Activity.append(work, "→ found \(files(found.count)) not committed: they stay as they are and get a commit of their own before the studio's next one")
        }
        if !unclear.isEmpty {
            Activity.append(work, "⚠︎ the last run was cut off, and nothing tells its changes to \(named(unclear)) from yours: they stay, even if this work is given up")
        }
        return now
    }

    /// The run is over. An item that stopped half-way goes on later, so save what it leaves: the folder as it is now or, when its owner has
    /// stopped it, as its last agent left it. So does one that gave up with changes in the folder, because its owner may ask for another try.
    /// One whose workflow has ended otherwise needs nothing more from here.
    static func end(_ p: JSON, work: Int) {
        let run = alone.withLock { (try? key(p, work)).flatMap { runs.removeValue(forKey: $0) } }
        guard let cwd = checkout(p), let start = (try? saved(p, work))?["start"], let left = try? ref(p, "left", work) else { return }
        let wf = try? DB.one("SELECT next, state FROM wf WHERE work_id=?", work), ended = wf?["next"].s.isEmpty ?? false
        if ended, JSON.parse(wf?["state"].str)?["blocked"].truthy != true || run?.left.map({ Git.differ(cwd, start.commit, $0).isEmpty }) ?? true {
            try? forget(p, work)
            return
        }
        let now = try? Git.tree(cwd, since: start.commit)                                         // before the look for a stop: nothing in it can follow one
        let stop = (try? ended || Experts.halted(work).why != nil || stopped(p, work, since: run?.seen ?? 0)) ?? true
        if let tree = stop ? run?.left ?? now : now, let kept = try? Git.snapshot(cwd, "studio work #\(work): what its last run left", tree) {
            Git.run(cwd, "update-ref", left, kept)
            prune(cwd, kinds.map { refs(p, $0) }, keepItems)                                      // some items never go on
        } else {                                                                                  // in doubt it is the owner's: that is never undone
            try? forget(p, work, "start", "doubt")
            Activity.append(work, "⚠︎ what this run left in \(cwd) cannot be saved, so from now on it counts as yours")
        }
    }

    /// The studio has committed. What an agent does from here on is a change to that, also when it takes the committed one back.
    static func committed(_ p: JSON, work: Int) {
        guard checkout(p) != nil else { return }
        _ = try? start(p, work)
        try? forget(p, work, "doubt", "taken")
    }

    /// Delete all but the newest refs of each kind.
    private static func prune(_ cwd: String, _ kinds: [String], _ keep: Int) {
        let all = Git.run(cwd, ["for-each-ref", "--sort=-version:refname", "--sort=-creatordate", "--format=%(refname)"] + kinds).lines
        delete(cwd, kinds.flatMap { kind in all.filter { $0.hasPrefix(kind) }.dropFirst(keep) })
    }

    // -------------------------------------------------- an agent's changes
    /// The commit that a step's changes follow, where their review starts: the tip of the branch or, when the owner has taken over what an
    /// agent of the item had left, the tip before that.
    static func base(_ p: JSON, work: Int) throws -> String {
        guard let cwd = checkout(p) else { return "" }
        return Git.run(cwd, "rev-parse", try saved(p, work)["taken"].map { $0.head + "^" } ?? "HEAD")
    }

    /// What is left of the changes that the owner has taken over from the item's agents: the files that are neither as the item had found
    /// them nor as they were committed then. nil when the owner has taken over nothing.
    private static func kept(_ p: JSON, _ work: Int) throws -> [String]? {
        guard let cwd = checkout(p) else { return nil }
        return try alone.withLock {
            let item = try saved(p, work)
            guard let taken = item["taken"], let start = try start(p, work, item["start"]) else { return nil }
            return kept(cwd, taken, start)
        }
    }
    private static func kept(_ cwd: String, _ taken: Saved, _ start: Saved) -> [String] {
        Set(Git.differ(cwd, taken.head, taken.commit)).intersection(Git.differ(cwd, taken.head, start.commit))
            .intersection(Git.differ(cwd, taken.head + "^", start.commit)).sorted()
    }

    /// The files of the item's agents that the owner has corrected or committed since the studio's last commit for it.
    static func corrected(_ p: JSON, work: Int) throws -> [String] { try kept(p, work) ?? [] }

    /// Those files that say something else now than when the item's agents had left them, and those of which nobody knows, because a run was cut off.
    static func altered(_ p: JSON, work: Int) throws -> (corrected: [String], unclear: [String]) {
        guard let cwd = checkout(p) else { return ([], []) }
        return try alone.withLock {
            let item = try saved(p, work)
            guard let start = try start(p, work, item["start"]) else { return ([], []) }
            let theirs = item["taken"].map { kept(cwd, $0, start).filter(Git.differ(cwd, $0.commit, start.commit).contains) } ?? []
            return (theirs, try item["doubt"].map { Git.differ(cwd, start.commit, try safe(p, start, $0)) } ?? [])
        }
    }

    /// Whether the owner has corrected or taken back this file since the item's agents or the studio had written it.
    static func tookOver(_ p: JSON, work: Int, _ path: String) throws -> Bool {
        guard let cwd = checkout(p) else { return false }
        return try alone.withLock {
            let item = try saved(p, work)
            guard let taken = item["taken"], let start = try start(p, work, item["start"]) else { return false }
            return Git.differ(cwd, taken.head, taken.commit).contains(path) && Git.differ(cwd, taken.commit, start.commit).contains(path)
        }
    }

    /// Whether there is something of this item to check and commit: what its agents have changed, and what the owner has corrected or committed of it.
    static func pending(_ p: JSON, work: Int) throws -> Bool { try !corrected(p, work: work).isEmpty || !changed(p, work: work).isEmpty }

    /// Whether the owner has taken back all that the item's agents had changed since its last commit.
    static func gone(_ p: JSON, work: Int) throws -> Bool { try kept(p, work)?.isEmpty == true && changed(p, work: work).isEmpty }

    /// The agents of this item start over: what the owner has taken back is no part of it any more.
    static func startOver(_ p: JSON, work: Int) throws { if checkout(p) != nil { try forget(p, work, "taken") } }

    /// What the owner has made of the item's commits, `base` to `tip`: whether files of theirs have changed since, and whether nothing is left.
    /// Its files are those in its own commits and those that the owner had `corrected`, not what else was committed in between. What other items
    /// have committed since does not count: this one was judged by its own commit.
    static func overtaken(_ p: JSON, work: Int, base: String, tip: String, corrected: [String]) throws -> (changed: Bool, gone: Bool) {
        guard let cwd = checkout(p), !base.isEmpty, !tip.isEmpty, let found = try alone.withLock({ try start(p, work) }) else { return (false, false) }
        var since = Set(Git.differ(cwd, tip, found.commit))
        if Sh.run(["git", "-C", cwd, "merge-base", "--is-ancestor", tip, found.head]).ok {        // or else somebody has taken it back
            since.formIntersection(Git.names(cwd, "log", "--format=", "--name-only", "--no-renames", "--invert-grep", "--grep=^Studio-Work: ", "\(tip)..\(found.head)"))
        }
        let own = Git.names(cwd, "log", "--format=", "--name-only", "--no-renames", "--grep=^Studio-Work: \(work)$", "\(base)..\(tip)")
        let its = Set(Git.differ(cwd, base, tip)).intersection(own + corrected), changed = !its.isDisjoint(with: since.union(Git.differ(cwd, found.head, found.commit)))
        return (changed, changed && its.isDisjoint(with: Git.differ(cwd, base, found.commit)))
    }

    /// The files that the item's agents have changed and that are not committed: by now or, `asLeft`, when the last of them had ended.
    static func changed(_ p: JSON, work: Int, asLeft: Bool = false) throws -> [String] {
        guard let cwd = checkout(p) else { return [] }
        return try alone.withLock {
            guard let start = try start(p, work) else { return Git.changed(cwd) }                 // a run without the scheduler, such as a benchmark's
            let run = asLeft ? runs[try key(p, work)] : nil, left = run?.agents == 0 ? run?.left : nil
            return Git.differ(cwd, start.commit, try left ?? Git.tree(cwd, since: start.commit))
        }
    }

    /// Put these files back to how the item found them, except what may be the owner's (after a run that was cut off). What they hold now is
    /// saved first: if that fails, nothing is undone. Once the owner has stopped the item, a file goes back only if it still is as the last agent
    /// left it, or as it was in the tree `asOf`. Returns the files that went back.
    @discardableResult
    static func undo(_ p: JSON, _ paths: [String], work: Int, asOf: String? = nil) throws -> [String] {
        guard let cwd = checkout(p), !paths.isEmpty else { return [] }
        alone.lock(); defer { alone.unlock() }
        let kept: String, back: String, changed: [String]
        do {
            let item = try saved(p, work), start = try start(p, work, item["start"])
            let now = try Git.tree(cwd, since: start?.commit), run = runs[try key(p, work)]
            let known = try asOf ?? (run?.agents == 0 && stopped(p, work, since: run?.seen ?? 0) ? run?.left : nil)
            let asked = Set(paths).subtracting(known.map { Git.differ(cwd, $0, now) } ?? [])
            back = try start.map { try safe(p, $0, item["doubt"]) } ?? "HEAD"
            changed = Git.differ(cwd, back, now).filter(asked.contains)
            if changed.isEmpty { return [] }
            kept = try Git.snapshot(cwd, "studio work #\(work): before \(files(changed.count)) went back to how the work found them", now, on: start?.head)
            try Git.check(cwd, "update-ref", refs(p, "undone") + Sync.stamp(), kept)
        } catch { throw StudioError.blocked("unfinished changes to \(files(paths.count)) stay in \(cwd): they cannot be saved, so they were not undone: \(error)") }
        prune(cwd, [refs(p, "undone")], keepUndone)
        Git.revert(cwd, changed, to: back)
        if let key = try? key(p, work), let left = runs[key]?.left { runs[key]?.left = try? Git.tree(cwd, left, Set(changed), from: back) }
        Activity.append(work, "↩︎ undid the changes to \(named(changed)) (still in commit \(short(kept)))")
        return changed
    }

    // -------------------------------------------------- the studio's commits
    /// Give what the work found a commit of its own, now that the studio is about to make one. The files stay as they are.
    /// Returns the new commit and the one it follows (or nil when there is nothing to commit).
    static func commit(_ p: JSON, work: Int) throws -> (commit: String, head: String)? {
        guard let cwd = checkout(p) else { return nil }
        let item = try saved(p, work)
        guard let start = try start(p, work, item["start"]) else { return nil }
        let hidden = Set(Git.hidden(cwd, start.commit, now: try Git.tree(cwd)))                    // git ignores these by now, so nobody wants them committed
        let commit = hidden.isEmpty ? start.commit : try found(p, work, Git.tree(cwd, start.commit, hidden, from: start.head), on: start.head)
        guard !Git.differ(cwd, start.head, commit).isEmpty else { return nil }
        let back = try item["doubt"].map { try safe(p, start, $0) }
        try Git.check(cwd, "reset", "-q", "--mixed", commit)
        if let back { try doubt(p, work, back, on: commit) }                                                  // follows the branch: it is not committed yet
        try DB.audit("git.found_changes", project: p["slug"].str, work: work, ref: String(short(commit)))
        Activity.append(work, "→ what was not committed before is now commit \(short(commit)); the studio's changes follow in their own")
        return (commit, start.head)
    }
}
