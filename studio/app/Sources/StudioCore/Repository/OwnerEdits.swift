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
// and a file that changed afterwards is the owner's. A run that was cut off left no such commit: all that changed since its start counts
// as the agents'. So does what an owner edits while an agent works, because nothing tells the two apart. What the studio undoes is
// therefore kept as well (refs/studio-undone/<slug>/<time>, the newest `keepUndone`).
//
// A cancelled item never goes on: `dropCancelled` undoes what its agents had not finished. The edits of one that may still go on stay in
// the folder. When another item starts there first, they get a commit that says whose they are.
@_spi(Internal) import SwilChainCore
import Foundation

enum OwnerEdits {
    static let keepUndone = 20, keepItems = 20
    /// For a git command that lists the commits of all refs: these, with those of the restore points, belong to nobody's history.
    static let hidden = ["studio-start", "studio-left", "studio-undone", "studio-restore", "tags/restore"].map { "--exclude=refs/\($0)/*" }

    private static func refs(_ p: JSON, _ kind: String) -> String { "refs/studio-\(kind)/\(p["slug"].s)/" }
    /// The item's own ref. The time is part of it because a data restore gives the numbers of newer items out again.
    private static func ref(_ p: JSON, _ kind: String, _ work: Int) throws -> String {
        refs(p, kind) + "\(work)-\(Int((try DB.work(work)?["created"].dbl ?? 0) * 1000))"
    }
    private static func files(_ n: Int) -> String { "\(n) file\(n == 1 ? "" : "s")" }
    private static func short(_ commit: String) -> Substring { commit.prefix(7) }

    /// The app's folder if it is a git checkout. Without a folder git would take the one this process runs in.
    private static func checkout(_ p: JSON) -> String? {
        let cwd = p["workdir"].s
        return !cwd.isEmpty && Files.exists(Files.join(cwd, ".git")) ? cwd : nil
    }

    /// What waits for its owner in this folder, if anything. A commit would end it with the files as they are, conflict marks included.
    private static func unfinished(_ cwd: String) -> String? {
        for (file, what) in [("rebase-merge", "rebase"), ("rebase-apply", "rebase"), ("MERGE_HEAD", "merge"), ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert")]
        where Files.exists(Git.run(cwd, "rev-parse", "--path-format=absolute", "--git-path", file)) { return "a \(what)" }
        return Git.run(cwd, "ls-files", "--unmerged").isEmpty ? nil : "a merge"                 // `git stash pop` leaves conflicts without a file
    }

    // -------------------------------------------------- one run
    /// The commit that holds what the item starts from, and the tip of the branch, which it follows.
    private static func start(_ p: JSON, _ work: Int) throws -> (commit: String, head: String)? {
        guard let cwd = checkout(p) else { return nil }
        let saved = Git.run(cwd, "for-each-ref", "--format=%(objectname) %(parent)", try ref(p, "start", work)).components(separatedBy: " ")
        guard saved.count > 1 else { return nil }
        let head = Git.run(cwd, "rev-parse", "-q", "--verify", "HEAD")
        if saved[1] == head { return (saved[0], head) }
        let moved = Set(Git.differ(cwd, saved[1], head)).intersection(Git.differ(cwd, saved[0], try Git.tree(cwd)))
        return (try save(p, work, Git.tree(cwd, saved[0], moved, from: head)), head)
    }

    private static func save(_ p: JSON, _ work: Int, _ tree: String) throws -> String {
        let cwd = p["workdir"].s, found = Git.differ(cwd, "HEAD", tree), whose = try leftBy(p, except: work, found, tree)
        let start = try Git.snapshot(cwd, "chore: uncommitted changes found before studio work #\(work) (\(files(found.count))\(whose))", tree)
        try Git.check(cwd, "update-ref", ref(p, "start", work), start)
        return start
    }

    /// The app's items that have stopped half-way: the files that each started from and, unless its run was cut off, those it left (as git trees).
    private static func halfway(_ p: JSON, _ cwd: String) throws -> [(work: Int, start: String, left: String?)] {
        let rows = Git.run(cwd, "for-each-ref", "--format=%(refname) %(tree)", refs(p, "start"), refs(p, "left")).lines.map { $0.components(separatedBy: " ") }
        let trees = Dictionary(rows.filter { $0.count == 2 }.map { ($0[0], $0[1]) }) { $1 }
        return try Set(trees.keys.compactMap { Int(($0 as NSString).lastPathComponent.prefix { $0 != "-" }) }).sorted().compactMap { work in
            guard let start = trees[try ref(p, "start", work)] else { return nil }
            return (work, start, trees[try ref(p, "left", work)])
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
        for (work, _, _) in try halfway(p, cwd) where try DB.work(work)?["state"].s == "cancelled" {
            try begin(p, work: work)                                                              // what has changed since its last run is the owner's
            try undo(p, changed(p, work: work), work: work)
            for kind in ["start", "left"] { Git.run(cwd, "update-ref", "-d", try ref(p, kind, work)) }
        }
    }

    /// Whether the item stopped half-way in an earlier run.
    static func goesOn(_ p: JSON, work: Int) throws -> Bool { try checkout(p).map { !Git.run($0, "for-each-ref", try ref(p, "start", work)).isEmpty } ?? false }

    /// Remember what this run starts from. Work does not start on edits that cannot be saved, because it could not spare them.
    static func begin(_ p: JSON, work: Int) throws {
        guard let cwd = checkout(p) else { return }
        if let what = unfinished(cwd) { throw StudioError.blocked("\(what) is not finished in \(cwd), so no work starts there: finish or abort it first") }
        if Git.head(cwd) == "none" { throw StudioError.blocked("the branch in \(cwd) has no commit yet, so no work starts there: commit your files first") }
        let found: [String], news: Bool
        do {
            let now = try Git.tree(cwd), earlier = try start(p, work)
            var tree = now
            if let earlier {
                let saved = Git.run(cwd, "rev-parse", "-q", "--verify", try ref(p, "left", work)), left = saved.isEmpty ? now : saved
                // the agents' unfinished edits: what they had changed, unless somebody has changed it since
                tree = try Git.tree(cwd, now, Set(Git.differ(cwd, earlier.commit, left)).subtracting(Git.differ(cwd, left, now)), from: earlier.commit)
            }
            found = Git.differ(cwd, "HEAD", tree)
            news = earlier.map { !Set(Git.differ(cwd, $0.commit, tree)).isDisjoint(with: found) } ?? !found.isEmpty
            _ = try save(p, work, tree)
            Git.run(cwd, "update-ref", "-d", try ref(p, "left", work))
        } catch { throw StudioError.blocked("the uncommitted files in \(cwd) cannot be saved, so no work starts there: \(error)") }
        if news {
            Activity.append(work, "→ found \(files(found.count)) not committed: they stay as they are and get a commit of their own before the studio's next one")
        }
    }

    /// The run is over. An item that stopped half-way goes on later, so save what it leaves. One whose workflow has ended needs nothing
    /// more from here: what is not committed by then is the owner's to judge.
    static func end(_ p: JSON, work: Int) {
        guard let cwd = checkout(p), let start = try? ref(p, "start", work), let left = try? ref(p, "left", work),
              !Git.run(cwd, "for-each-ref", start).isEmpty else { return }
        if let next = ((try? DB.one("SELECT next FROM wf WHERE work_id=?", work)) ?? nil)?["next"].s, next.isEmpty {
            for ref in [start, left] { Git.run(cwd, "update-ref", "-d", ref) }
        } else if !Git.run(cwd, "for-each-ref", left).isEmpty {
            return                                                                                // this run could not begin, so it left nothing
        } else if let tree = try? Git.tree(cwd), let now = try? Git.snapshot(cwd, "studio work #\(work): what its last run left", tree) {
            Git.run(cwd, "update-ref", left, now)
            for kind in ["start", "left"] { prune(cwd, refs(p, kind), keepItems) }                // some items never go on
        } else {                                                                                  // in doubt it is the owner's: that is never undone
            Git.run(cwd, "update-ref", "-d", start)
            Activity.append(work, "⚠︎ what this run left in \(cwd) cannot be saved, so from now on it counts as yours")
        }
    }

    /// The studio has committed. What an agent does from here on is a change to that, also when it takes the committed one back.
    static func committed(_ p: JSON, work: Int) { _ = try? start(p, work) }

    /// Delete all but the newest of these refs.
    private static func prune(_ cwd: String, _ refs: String, _ keep: Int) {
        for old in Git.run(cwd, "for-each-ref", "--sort=-version:refname", "--sort=-creatordate", "--format=%(refname)", refs).lines.dropFirst(keep) { Git.run(cwd, "update-ref", "-d", old) }
    }

    // -------------------------------------------------- an agent's changes
    /// The files that the item's agents have changed and that are not committed.
    static func changed(_ p: JSON, work: Int) throws -> [String] {
        guard let cwd = checkout(p) else { return [] }
        guard let start = try start(p, work) else { return Git.changed(cwd) }                     // a run without the scheduler, such as a benchmark's
        return Git.differ(cwd, start.commit, try Git.tree(cwd))
    }

    /// Put these files back to how the item found them. What they hold now is saved first: if that fails, nothing is undone.
    static func undo(_ p: JSON, _ paths: [String], work: Int) throws {
        guard let cwd = checkout(p), !paths.isEmpty else { return }
        let kept: String, start: String
        do {
            start = try self.start(p, work)?.commit ?? "HEAD"
            kept = try Git.snapshot(cwd, "studio work #\(work): before \(files(paths.count)) went back to how the work found them", try Git.tree(cwd))
            try Git.check(cwd, "update-ref", refs(p, "undone") + Sync.stamp(), kept)
        } catch { throw StudioError.blocked("unfinished changes to \(files(paths.count)) stay in \(cwd): they cannot be saved, so they were not undone: \(error)") }
        prune(cwd, refs(p, "undone"), keepUndone)
        Git.revert(cwd, paths, to: start)
        let names = paths.prefix(5).joined(separator: ", ") + (paths.count > 5 ? " and \(paths.count - 5) more" : "")
        Activity.append(work, "↩︎ undid the changes to \(names) (still in commit \(short(kept)))")
    }

    // -------------------------------------------------- the studio's commits
    /// Give what the work found a commit of its own, now that the studio is about to make one. The files stay as they are.
    /// Returns the new commit and the one it follows, or nil when there is nothing to commit.
    static func commit(_ p: JSON, work: Int) throws -> (commit: String, head: String)? {
        guard let cwd = checkout(p), let start = try start(p, work), !Git.differ(cwd, start.head, start.commit).isEmpty else { return nil }
        try Git.check(cwd, "reset", "-q", "--mixed", start.commit)
        try DB.audit("git.found_changes", project: p["slug"].str, work: work, ref: String(short(start.commit)))
        Activity.append(work, "→ what was not committed before is now commit \(short(start.commit)); the studio's changes follow in their own")
        return start
    }
}
