// An app's folder that the studio cannot use: moved, on a disk that is not connected, or not readable for this app.
// The studio stores absolute paths, so no work on the app can run until the folder is back or the studio knows its new place.
// `trouble` says what is wrong, `find` looks for the folder, and `move` takes its new place: the app keeps its history and queue, the
// studio's own copy (a git worktree) is connected again. `resume` queues work again that only waited for the folder. `mend` makes the
// studio's own copy again when only that is gone.
@_spi(Internal) import SwilChainCore
import Foundation

public enum AppFolder {
    /// gone: moved, renamed or deleted. disk: its external disk is not connected. denied: macOS does not let this app read it.
    public enum Trouble: String { case gone, disk, denied }

    /// How the blocker of work that waits for its folder starts; `resume` finds that work by it.
    static let blocker = "folder not available:"

    /// Test hook: places a folder may have moved to, besides the folders that hold the other apps.
    static var places: () -> [String] = {
        let home = NSHomeDirectory()
        let disks = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        return disks.map(\.path) + [home] + ["Documents", "Desktop", "Developer"].map { Files.join(home, $0) }
    }

    /// The folder the studio remembers: the owner's repository.
    private static func path(_ p: JSON) -> String { firstNonEmpty(p["repo"].s, p["workdir"].s) }

    /// Why the studio cannot use the app's folder and what the owner can do about it, or nil when it can.
    public static func trouble(_ p: JSON) -> (kind: Trouble, why: String, fix: String)? {
        let folder = path(p), choose = "Choose where it is now on the app's page, or run `studio folder \(p["slug"].s) --moved PATH`."
        guard !folder.isEmpty else { return nil }
        guard Files.isDir(folder) else {
            let parts = folder.split(separator: "/").map(String.init)
            if parts.count > 1, parts[0] == "Volumes", !Files.isDir("/Volumes/" + parts[1]) {
                return (.disk, "The disk “\(parts[1])” with the folder \(folder) is not connected.", "Connect the disk.")
            }
            return (.gone, "The folder \(folder) does not exist any more.", choose)
        }
        // macOS asks once before an app may read an external disk, Documents or the Desktop. After "Don't Allow" every read fails.
        guard let d = opendir(folder) else {
            let reason = errno
            return reason == EPERM
                ? (.denied, "macOS does not let this app read \(folder).", "Allow it in System Settings > Privacy & Security > Files and Folders, then open Game Studio again.")
                : (.gone, "The folder \(folder) cannot be read: \(String(cString: strerror(reason))).", choose)
        }
        closedir(d)
        return nil
    }

    /// Commits the studio recorded for an app, newest first. They tell its repository from any other, whatever the folder is called.
    /// Many, because a new clone lacks the ones that were never pushed.
    private static func commits(_ slug: String) throws -> [String] {
        try DB.q("SELECT commit_sha FROM evidence WHERE project=? AND commit_sha GLOB '[0-9a-f]*' GROUP BY commit_sha ORDER BY MAX(id) DESC LIMIT 500", slug)
            .map { String($0["commit_sha"].s.prefix { $0 != "+" }) }
    }

    private static func holds(_ repo: String, _ commits: [String]) -> Bool {
        !Sh.run(["git", "-C", repo, "rev-list", "--no-walk", "--ignore-missing"] + commits, timeout: 20).out.trimmed.isEmpty
    }

    /// Folders of the other apps, which this app cannot take.
    private static func others(_ slug: String) throws -> [String] {
        try DB.q("SELECT repo, workdir FROM projects WHERE slug<>? AND state<>'deleted'", slug)
            .flatMap { [$0["repo"].s, $0["workdir"].s] }.filter { !$0.isEmpty }.map(Files.resolve)
    }

    /// Where the app's repository is now, best guess first: the end of its old path (…/git_repos/app, then app) below every place it may
    /// have moved to. Only a repository that holds a commit the studio recorded for the app counts, never the name alone.
    public static func find(_ p: JSON) throws -> [String] {
        let old = path(p).split(separator: "/").map(String.init), known = try commits(p["slug"].s), taken = try others(p["slug"].s)
        guard !old.isEmpty, !known.isEmpty else { return [] }
        let near = taken.filter(Files.isDir).map { ($0 as NSString).deletingLastPathComponent }      // apps often move together
        var seen: Set<String> = [], found: [String] = []
        for first in old.indices {
            for place in places() + near {
                let folder = Files.resolve(Files.join(place, old[first...].joined(separator: "/")))
                guard seen.insert(folder).inserted, Files.isDir(Files.join(folder, ".git")), !taken.contains(folder), holds(folder, known) else { continue }
                found.append(folder)
            }
        }
        return found
    }

    /// The apps whose folder the studio cannot use, one line each for `studio doctor`.
    static func report() throws -> [(slug: String, line: String, active: Bool)] {
        try DB.q("SELECT slug FROM projects WHERE state<>'deleted' ORDER BY slug").compactMap { row in
            guard let p = try DB.project(row["slug"].str), let t = trouble(p) else { return nil }
            let found = t.kind == .gone ? try find(p) : []
            return (p["slug"].s, "\(t.why) \(t.fix)" + (found.isEmpty ? "" : " Found: " + found.joined(separator: ", ")), p["state"].s == "active")
        }
    }

    /// Tell the studio where the app's repository is now. Refused while work runs on the app, and for a folder that is not its repository.
    @discardableResult
    public static func move(_ slug: String, to folder: String) throws -> (String, [String]) {
        guard var p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        let picked = Files.resolve((folder as NSString).expandingTildeInPath), old = path(p), copy = p["workdir"].s
        let top = Git.run(picked, "rev-parse", "--show-toplevel"), root = Files.resolve(top)
        guard !top.isEmpty, Files.isDir(Files.join(root, ".git")) else { throw StudioError.value("\(picked) is not the main folder of a git repository") }
        guard try !others(slug).contains(root) else { throw StudioError.value("\(root) belongs to another app in the studio") }
        let known = try commits(slug), name = (old as NSString).lastPathComponent
        if known.isEmpty, (root as NSString).lastPathComponent != name {
            throw StudioError.value("the studio has recorded no commit of \(slug) yet, so it takes only a folder that is still called \(name)")
        }
        guard known.isEmpty || holds(root, known) else {
            throw StudioError.value("\(root) is another repository: it has none of the commits the studio recorded for \(slug)")
        }
        let holder = "move:\(ProcessInfo.processInfo.processIdentifier):\(randomHex(4))"
        guard try DB.leaseAcquire("repo:\(slug)", holder) else { throw StudioError.value("work is running on \(slug); pause it or wait until it finishes") }
        defer { _ = try? DB.leaseRelease("repo:\(slug)", holder) }

        p["repo"] = J(root)
        if isOwnCopy(p, old) { try connect(p) }
        else { p["workdir"] = J(copy.hasPrefix(old + "/") ? root + copy.dropFirst(old.count) : root) }        // the owner's folder, or a part of it
        try DB.tx {
            try DB.x("UPDATE projects SET repo=?, workdir=?, updated=? WHERE slug=?", root, p["workdir"].s, now(), slug)
            if p["workdir"].s != copy { try forgetSessions(slug) }
            try DB.audit("project.moved", project: slug, ["from": J(old), "to": J(root)])
        }
        // The app has moved. The rest is repeated later when it fails: the workspace file is written whenever it is opened, and the next
        // round queues the work.
        _ = try? Projects.workspace(slug)
        Restore.moved(from: old, to: top)
        let queued = (try? resume()) ?? []
        return ("\(slug) is now at \(root)", queued.isEmpty ? [] : ["back in the queue: " + queued.map { "#\($0)" }.joined(separator: ", ")])
    }

    /// Work that was blocked because its app's folder was not available goes back in the queue once the folder is (the disk is connected
    /// again, the app was given its new place). Every scheduler round and every refresh of the window looks. Returns the ids.
    @discardableResult
    static func resume() throws -> [Int] {
        var queued: [Int] = []
        for w in try DB.q("SELECT id, project FROM work WHERE state='blocked' AND blocker LIKE ?", blocker + "%") {
            guard let p = try DB.project(w["project"].str), trouble(p) == nil else { continue }
            let changed = try DB.tx {
                let n = try DB.x("UPDATE work SET state='queued', blocker='', next_action='', not_before=0, updated=? WHERE id=? AND state='blocked'", now(), w["id"]).changes
                if n > 0 { try DB.audit("work.folder_back", project: w["project"].str, work: w["id"].int) }
                return n
            }
            if changed > 0 { queued.append(w["id"].int) }
        }
        return queued
    }

    /// Whether the studio works on the app in its own copy: a linked worktree (its .git is a file), or, when that is gone too, a path where
    /// the studio makes them. Anything else is the owner's folder, which can be stored once with and once without a symlink in its path.
    private static func isOwnCopy(_ p: JSON, _ old: String) -> Bool {
        let copy = p["workdir"].s, git = Files.join(copy, ".git")
        if copy.isEmpty || Files.resolve(copy) == Files.resolve(old) { return false }
        return Files.exists(copy) ? Files.exists(git) && !Files.isDir(git) : copy.hasSuffix("/worktrees/\(p["slug"].s)")
    }

    /// The studio's own copy of the app is gone (deleted, or older studio data was put back that still names it): make it again from the
    /// studio's branch. Without it no agent can start, and the error names the agent's program. Returns whether it had to.
    static func mend(_ p: JSON) throws -> Bool {
        guard isOwnCopy(p, path(p)), !Files.isDir(p["workdir"].s) else { return false }
        do { try connect(p) } catch {
            throw StudioError.blocked("the studio's own copy of the app at \(p["workdir"].s) is gone and cannot be made again: \(error)")
        }
        try DB.audit("project.copy_made", project: p["slug"].str, ["workdir": p["workdir"]])
        return true
    }

    /// An agent's session belongs to the folder it ran in: Claude finds it only from there, and every agent remembers the old paths.
    /// So unfinished work and the app's development chats start new ones.
    private static func forgetSessions(_ slug: String) throws {
        try DB.x("UPDATE steps SET session_id='' WHERE project=? AND state IN ('running','paused')", slug)
        try DB.x("UPDATE wf SET state=json_remove(state,'$.session') WHERE work_id IN (SELECT id FROM work WHERE project=?)", slug)
        try DB.x("UPDATE projects SET chats='{}' WHERE slug=?", slug)
    }

    /// Connect the studio's own copy to the repository in its new place: they know each other by absolute path. A copy that is gone
    /// as well (a new Mac) is made again from the studio's branch.
    private static func connect(_ p: JSON) throws {
        let root = p["repo"].s, copy = p["workdir"].s
        if Files.isDir(copy) { try Git.check(root, "worktree", "repair", copy) } else { try Sync.addCopy(p, at: copy) }
        let common = Git.run(copy, "rev-parse", "--path-format=absolute", "--git-common-dir")
        guard !common.isEmpty, Files.resolve(common) == Files.join(root, ".git") else {
            throw StudioError.runtime("the studio's copy at \(copy) does not belong to \(root); nothing was changed")
        }
    }
}
