// What was not committed in an app's folder when a run started. In a shared folder those are the owner's edits, so the studio must
// neither undo them together with an agent's changes nor commit them as its own work.
//
// `keep` saves the folder at the start of a run as a commit that no branch has (refs/studio-start/<slug>). Until the studio's first
// commit, an agent's changes are what differs from it, and undoing them goes back to it. That first commit is put on top of it, so the
// owner's edits get a commit of their own. An owner who edits while an agent works cannot be told from the agent. What the studio
// undoes is therefore kept as well (refs/studio-undone/<slug>/<time>, the newest `keepUndone`).
@_spi(Internal) import SwilChainCore
import Foundation

enum OwnerEdits {
    static let keepUndone = 20

    private static func ref(_ p: JSON) -> String { "refs/studio-start/\(p["slug"].s)" }
    private static func files(_ n: Int) -> String { "\(n) file\(n == 1 ? "" : "s")" }
    private static func short(_ commit: String) -> Substring { commit.prefix(7) }

    /// What waits for its owner in this folder, if anything. A commit would end it with the files as they are, conflict marks included.
    private static func unfinished(_ cwd: String) -> String? {
        for (file, what) in [("rebase-merge", "rebase"), ("rebase-apply", "rebase"), ("MERGE_HEAD", "merge"), ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert")]
        where Files.exists(Git.run(cwd, "rev-parse", "--path-format=absolute", "--git-path", file)) { return "a \(what)" }
        return Git.run(cwd, "ls-files", "--unmerged").isEmpty ? nil : "a merge"                 // `git stash pop` leaves conflicts without a file
    }

    /// Remember the folder as this run finds it. Work does not start on edits that cannot be saved, because it could not spare them.
    static func keep(_ p: JSON, work: Int) throws {
        let cwd = p["workdir"].s
        guard !cwd.isEmpty, Files.exists(Files.join(cwd, ".git")) else { return }
        if let what = unfinished(cwd) { throw StudioError.blocked("\(what) is not finished in \(cwd), so no work starts there: finish or abort it first") }
        Git.run(cwd, "update-ref", "-d", ref(p))
        let found = Git.changed(cwd).count
        guard found > 0 else { return }
        do {
            try Git.check(cwd, "update-ref", ref(p), try Git.snapshot(cwd, "chore: uncommitted changes found before studio work #\(work) (\(files(found)))"))
        } catch { throw StudioError.blocked("the uncommitted files in \(cwd) cannot be saved, so no work starts there: \(error)") }
        Activity.append(work, "→ found \(files(found)) not committed: they stay as they are and get a commit of their own before the studio's first one")
    }

    /// The commit that holds the folder as the run found it, and the one below it. Nil once the branch has moved on.
    private static func start(_ p: JSON) -> (commit: String, head: String)? {
        let cwd = p["workdir"].s, saved = Git.run(cwd, "for-each-ref", "--format=%(objectname) %(parent)", ref(p)).components(separatedBy: " ")
        let head = Git.run(cwd, "rev-parse", "-q", "--verify", "HEAD")
        return saved[0].isEmpty || head != (saved.count > 1 ? saved[1] : "") ? nil : (saved[0], head)
    }

    /// The files that changed since the run started or since its last commit.
    static func changed(_ p: JSON) throws -> [String] {
        let cwd = p["workdir"].s
        guard !cwd.isEmpty else { return [] }                               // git would take the folder this process runs in
        guard let start = start(p) else { return Git.changed(cwd) }
        return Git.names(cwd, "diff-tree", "-r", "--name-only", "--no-renames", start.commit, try Git.tree(cwd))
    }

    /// Whether the agent that `route` belongs to changed anything. A step whose result is reused changed it in an earlier run, which
    /// was cut off before its commit: then it is among the files that this run found.
    static func changed(_ p: JSON, by route: JSON) throws -> Bool {
        try !changed(p).isEmpty || route["reused"].truthy && !Git.changed(p["workdir"].s).isEmpty
    }

    /// Put these files back to how the run found them. What they held until now stays in a commit.
    static func undo(_ p: JSON, _ paths: [String], work: Int) {
        guard !paths.isEmpty else { return }
        let cwd = p["workdir"].s, all = "refs/studio-undone/\(p["slug"].s)/"
        let names = paths.prefix(5).joined(separator: ", ") + (paths.count > 5 ? " and \(paths.count - 5) more" : "")
        let kept = try? Git.snapshot(cwd, "studio work #\(work): before \(files(paths.count)) went back to how the run found them")
        if let kept {
            Git.run(cwd, "update-ref", all + Sync.stamp(), kept)
            for old in Git.run(cwd, "for-each-ref", "--sort=-refname", "--format=%(refname)", all).lines.dropFirst(keepUndone) { Git.run(cwd, "update-ref", "-d", old) }
        }
        Git.revert(cwd, paths, to: start(p)?.commit ?? "HEAD")
        Activity.append(work, "↩︎ undid the changes to \(names)" + (kept.map { " (still in commit \(short($0)))" } ?? ""))
    }

    /// Give what the run found a commit of its own, now that the studio is about to make its first. The files stay as they are.
    /// Returns the new commit and the one it follows, or nil when there is nothing to commit.
    static func commit(_ p: JSON, work: Int) throws -> (commit: String, head: String)? {
        guard let start = start(p) else { return nil }
        let cwd = p["workdir"].s
        try Git.check(cwd, "reset", "-q", "--mixed", start.commit)
        Git.run(cwd, "update-ref", "-d", ref(p))
        try DB.audit("git.found_changes", project: p["slug"].str, work: work, ref: String(short(start.commit)))
        Activity.append(work, "→ what was not committed before is now commit \(short(start.commit)); the studio's changes follow in their own")
        return start
    }
}
