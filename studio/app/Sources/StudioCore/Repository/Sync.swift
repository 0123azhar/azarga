// Keep an adopted app's studio branch (studio/<slug>, in its worktree) up to date with the owner's base branch, safely.
// Holds the repo lease (no agent runs meanwhile), refuses a dirty worktree, and saves the branch tip under
// refs/studio-backup/<slug>/<time> before any change, so `--undo` can put it back.
// - behind only: fast-forward (also done automatically before each work item).
// - diverged: merge the base (keeps the studio's commits); on conflict the merge is aborted and nothing changes.
// - save: commit leftover uncommitted changes onto the studio branch (also done automatically before each work item, unless it left them
//   half-finished itself and goes on with them).
// - discard: move leftover changes into a backup commit and clean the worktree (`--undo` brings them back as a commit).
// - deliver: take the studio's commits into the base (merge the base in first if needed, then fast-forward the base in the
//   owner's checkout; never pushes; the old base tip is kept under refs/studio-backup-base/<slug>/).
// - reset: drop the studio's unmerged commits and restart from the base (owner's explicit choice; backup kept).
@_spi(Internal) import SwilChainCore
import Foundation

public enum Sync {
    public enum Mode: String { case ff, merge, reset, undo, save, discard, deliver }

    /// The studio's branch of the app. The factory gives each work item one of its own; then it is the one that is checked out.
    static func branch(_ p: JSON) -> String {
        let out = Factory.used(p) ? Git.run(p["workdir"].s, "branch", "--show-current") : ""
        return out.hasPrefix(Factory.prefix) ? out : "studio/\(p["slug"].s)"
    }

    /// Adopted apps only: the studio works in a separate worktree on its own branch.
    public static func adopted(_ p: JSON) -> Bool {
        !p["repo"].s.isEmpty && Files.resolve(p["repo"].s) != Files.resolve(p["workdir"].s) && Files.exists(p["workdir"].s)
    }

    /// Switch where the studio works on an app. shared: directly in the owner's folder, on whatever branch is checked out there
    /// (the worktree and studio/<slug> are removed; the old tip stays under refs/studio-backup/). Separate: a private worktree on
    /// studio/<slug>, started from the base branch. Refused while work is running or unfinished, while the worktree has
    /// uncommitted files, or while the studio branch has commits the base lacks (deliver or reset first), so nothing is lost.
    @discardableResult
    public static func setShared(_ slug: String, _ shared: Bool) throws -> (Bool, String, [String]) {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        let repo = Files.resolve(p["repo"].s), w = p["workdir"].s, br = "studio/\(slug)"
        guard !p["repo"].s.isEmpty, Files.exists(Files.join(repo, ".git")) else { throw StudioError.value("\(slug) has no git folder of its own") }
        if (repo == Files.resolve(w)) == shared {
            if try !shared && AppFolder.mend(p) { return (true, "the studio's copy at \(w) was gone; made it again on \(br)", []) }
            return (false, "\(slug) already uses \(shared ? "the shared folder" : "a separate studio copy")", [])
        }
        let holder = "sync:\(ProcessInfo.processInfo.processIdentifier)"
        guard try DB.leaseAcquire("repo:\(slug)", holder) else { throw StudioError.value("work is running on \(slug); switch after it finishes (or pause it)") }
        defer { _ = try? DB.leaseRelease("repo:\(slug)", holder) }
        if let u = try DB.one("SELECT id FROM work WHERE project=? AND state NOT IN ('queued','done','failed','cancelled') LIMIT 1", slug) {
            throw StudioError.value("work #\(u["id"].int) is unfinished; finish or cancel it first")
        }
        var lines: [String] = []
        let to: String
        if shared {
            guard Factory.mode(p) == .off else { throw StudioError.value("the factory of \(slug) needs a copy of its own; turn it off first") }
            try Factory.leave(p)
            if Files.exists(w) {
                let dirty = Git.changed(w), b = base(p), ahead = count(w, "\(b)..\(br)")
                if !dirty.isEmpty { throw StudioError.value("the studio's copy has uncommitted files (Keep or Discard them first): " + dirty.prefix(5).joined(separator: ", ")) }
                if ahead > 0 { throw StudioError.value("\(br) has \(ahead) commits that \(b) lacks; add them to \(b) (or throw them away) first") }
                let ref = "refs/studio-backup/\(slug)/\(stamp())"
                try Git.check(repo, "update-ref", ref, Git.run(w, "rev-parse", "HEAD"))
                try Git.check(repo, "worktree", "remove", w)
                lines.append("removed \(w) and \(br) (old tip: \(ref))")
            }
            _ = Sh.run(["git", "-C", repo, "worktree", "prune"])
            _ = Sh.run(["git", "-C", repo, "branch", "-D", br])
            to = repo
        } else {
            to = Files.join(Config.home(), "worktrees", slug)
            if !Files.exists(to) { try addCopy(p, at: to) }
            let mine = Git.changed(repo).count
            if mine > 0 { lines.append("your \(mine) uncommitted files stay in \(repo); the studio starts from the last commit on \(base(p))") }
        }
        try DB.x("UPDATE projects SET workdir=?, updated=? WHERE slug=?", to, now(), slug)
        try Projects.workspace(slug)
        try DB.audit("project.folder", project: slug, ["shared": .bool(shared), "from": J(w), "to": J(to)])
        return (true, shared ? "the studio now works directly in \(repo), on the branch checked out there"
                             : "the studio now works in its own copy at \(to) on \(br)", lines)
    }

    /// Make the studio's private worktree of an app at `to`, on its studio branch: the existing one, else a new one from the base branch.
    static func addCopy(_ p: JSON, at to: String) throws {
        let repo = Files.resolve(p["repo"].s), br = branch(p)
        try Files.mkdir((to as NSString).deletingLastPathComponent)
        _ = Sh.run(["git", "-C", repo, "worktree", "prune"])
        if Git.run(repo, "branch", "--list", br).isEmpty { try Git.check(repo, "worktree", "add", "-b", br, to, base(p)) }
        else { try Git.check(repo, "worktree", "add", to, br) }
    }

    /// The branch to follow: policy `base`, else main, else master, else the owner's checked-out branch.
    static func base(_ p: JSON) -> String {
        if let b = p["policy"]["base"].str, !b.isEmpty { return b }
        for b in ["main", "master"] where Sh.run(["git", "-C", p["repo"].s, "rev-parse", "-q", "--verify", "refs/heads/\(b)"]).ok { return b }
        return Git.run(p["repo"].s, "branch", "--show-current")
    }

    /// The app with that branch filled in, for an operation that needs it many times: each look is a git process, and the answer must not change
    /// in the middle.
    static func settled(_ p: JSON) -> JSON {
        var p = p
        p["policy"]["base"] = J(base(p))
        return p
    }

    static func count(_ cwd: String, _ range: String) -> Int { Int(Git.run(cwd, "rev-list", "--count", range)) ?? 0 }

    /// Ahead/behind of the studio branch against the base, for status views.
    public static func status(_ slug: String) throws -> JSON {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        guard adopted(p) else {   // shared folder: just enough for the folder-mode guide
            guard !p["repo"].s.isEmpty else { return ["adopted": false] }
            return ["adopted": false, "base": J(base(p)), "branch": J(branch(p)), "mine": .int(Git.changed(p["repo"].s).count)]
        }
        let w = p["workdir"].s, b = base(p), br = branch(p)
        return ["adopted": true, "base": J(b), "branch": J(br), "ahead": .int(count(w, "\(b)..\(br)")), "behind": .int(count(w, "\(br)..\(b)")),
                "dirty": .bool(!Git.changed(w).isEmpty), "mine": .int(Git.changed(p["repo"].s).count), "build": buildInfo(p), "backups": J(backups(p).prefix(5).map { $0 }),
                "busy": .bool(try DB.one("SELECT 1 AS x FROM work WHERE project=? AND state='running'", slug) != nil),
                "studio_commits": J(log(w, "\(b)..\(br)")), "base_commits": J(log(w, "\(br)..\(b)"))]
    }

    /// Only for the app that is the studio itself: the code this running app was built from (stamped by build_app.sh) against
    /// the owner's folder now. `current` is true only when both are the same commit with nothing uncommitted.
    static func buildInfo(_ p: JSON) -> JSON {
        guard Files.exists(Files.join(p["repo"].s, "studio", "app", "build_app.sh")),
              let built = Files.read(Files.join(Bundle.main.resourcePath ?? "", "commit"))?.trimmed, !built.isEmpty else { return .null }
        let folder = Git.head(p["repo"].s) + (Git.changed(p["repo"].s).isEmpty ? "" : " + uncommitted changes")
        return ["built": J(built), "folder": J(folder), "current": .bool(built == folder && !built.contains("+"))]
    }

    static func log(_ cwd: String, _ range: String) -> [String] {
        Git.run(cwd, "log", "--format=%h %s · %cr", "-10", range).split(separator: "\n").map(String.init)
    }

    /// Backup ref name: newest sorts last by name. Milliseconds, not seconds: two syncs in one second (merge, then reset) must
    /// still undo in order; a random suffix alone made `--undo` pick either one.
    static func stamp() -> String { fmtTime(now(), "yyyyMMdd-HHmmss-SSS") + "-" + randomHex(2) }

    static func backups(_ p: JSON) -> [String] {
        Git.run(p["workdir"].s, "for-each-ref", "--sort=-refname", "--format=%(refname)", "refs/studio-backup/\(p["slug"].s)/")
            .split(separator: "\n").map(String.init)
    }

    /// Bring the studio branch up to date. Returns (changed, one-line result, detail lines).
    @discardableResult
    public static func run(_ slug: String, _ mode: Mode = .merge, haveLease: Bool = false) throws -> (Bool, String, [String]) {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        guard adopted(p) else { return (false, "\(slug) is the studio's own repo; nothing to sync", []) }
        let holder = "sync:\(ProcessInfo.processInfo.processIdentifier)"
        if !haveLease {
            guard try DB.leaseAcquire("repo:\(slug)", holder) else { throw StudioError.value("work is running on \(slug); sync after it finishes (or pause it)") }
        }
        defer { if !haveLease { _ = try? DB.leaseRelease("repo:\(slug)", holder) } }

        if mode != .save, mode != .discard {                      // those two are about the files in the worktree, on whatever branch
            guard Factory.mode(p) == .off else { throw StudioError.value("the factory of \(slug) is on: its work reaches \(base(p)) through pull requests") }
            try Factory.leave(p)
        }
        let w = p["workdir"].s, b = base(p), br = branch(p)
        guard Git.run(w, "branch", "--show-current") == br else { throw StudioError.value("\(w) is not on \(br)") }
        let dirty = Git.changed(w)
        let tip = Git.run(w, "rev-parse", "HEAD")
        if mode == .save || mode == .discard {
            guard !dirty.isEmpty else { return (false, "\(br) has no uncommitted changes", []) }
            let ref = "refs/studio-backup/\(slug)/\(stamp())"
            try Git.check(w, "update-ref", ref, tip)
            let files = dirty.prefix(10).map { "file: " + $0 }
            let msg = mode == .save ? "chore(studio): keep uncommitted changes found in the studio worktree" : "studio: changes discarded by owner"
            guard let sha = try Git.commit(w, msg, trailers: [("Studio-Leftover", "\(dirty.count) files")]) else { return (false, "nothing to commit", []) }
            try DB.audit("project.sync", project: slug, ref: ref, ["mode": J(mode.rawValue), "from": J(tip), "to": J(sha), "files": J(dirty.count)])
            if mode == .save { return (true, "committed \(dirty.count) leftover files to \(br) as \(sha)", ["backup: \(ref)  (undo: studio sync \(slug) --undo)"] + files) }
            try Git.check(w, "update-ref", ref, Git.run(w, "rev-parse", "HEAD"))   // the backup holds the discarded changes
            try Git.check(w, "reset", "-q", "--hard", tip)
            return (true, "discarded \(dirty.count) uncommitted files; Undo last sync brings them back as a commit", ["backup: \(ref)"] + files)
        }
        if !dirty.isEmpty { throw StudioError.value("the studio's worktree has uncommitted changes: " + dirty.prefix(5).joined(separator: ", ")) }

        func backup() throws -> String {
            let ref = "refs/studio-backup/\(slug)/\(stamp())"
            try Git.check(w, "update-ref", ref, tip)
            return ref
        }
        func done(_ what: String, _ ref: String?, _ extra: [String] = []) throws -> (Bool, String, [String]) {
            try DB.audit("project.sync", project: slug, ref: ref ?? "", ["mode": J(mode.rawValue), "base": J(b), "from": J(tip),
                                                                         "to": J(Git.run(w, "rev-parse", "HEAD")), "result": J(what)])
            return (true, what, (ref.map { ["backup: \($0)  (undo: studio sync \(slug) --undo)"] } ?? []) + extra)
        }

        if mode == .undo {
            guard let ref = backups(p).first else { throw StudioError.value("no backup for \(slug)") }
            let cur = try backup()
            try Git.check(w, "reset", "-q", "--hard", ref)
            try Git.check(w, "update-ref", "-d", ref)
            return try done("\(br) restored from \(ref)", cur)
        }

        let ahead = count(w, "\(b)..\(br)"), behind = count(w, "\(br)..\(b)")
        if mode == .deliver {
            guard ahead > 0 else { return (false, "\(b) already has everything from \(br)", []) }
            if behind > 0 {
                let r = try run(slug, .merge, haveLease: true)
                if !r.0 { return r }
            }
            let repo = p["repo"].s, new = Git.run(w, "rev-parse", br), old = Git.run(repo, "rev-parse", "refs/heads/\(b)")
            guard Sh.run(["git", "-C", repo, "merge-base", "--is-ancestor", old, new]).ok else { throw StudioError.value("\(b) moved meanwhile; try again") }
            let ref = "refs/studio-backup-base/\(slug)/\(stamp())"
            try Git.check(repo, "update-ref", ref, old)
            if Git.run(repo, "branch", "--show-current") == b {
                let r = Sh.run(["git", "-C", repo, "merge", "-q", "--ff-only", new])
                if !r.ok { try? Git.check(repo, "update-ref", "-d", ref)
                    return (false, "could not update \(b) in your checkout (uncommitted changes in the way?); nothing changed", [r.text.trimmed.cut(300)]) }
            } else {
                try Git.check(repo, "update-ref", "refs/heads/\(b)", new, old)
            }
            try DB.audit("project.sync", project: slug, ref: ref, ["mode": "deliver", "base": J(b), "from": J(old), "to": J(new)])
            return (true, "\(b) now has the studio's \(ahead) commits (not pushed); push \(b) when ready", ["previous \(b): \(ref)"])
        }
        if behind == 0 && mode != .reset { return (false, "\(br) is up to date with \(b)" + (ahead > 0 ? " (\(ahead) studio commits not in \(b))" : ""), []) }
        if ahead == 0 {
            try Git.check(w, "merge", "-q", "--ff-only", b)
            return try done("\(br) fast-forwarded \(behind) commits to \(b)", nil)
        }
        switch mode {
        case .ff:
            return (false, "\(br) has \(ahead) commits not in \(b); not fast-forwarding (studio sync \(slug) to merge, --reset to drop them)", [])
        case .reset:
            let ref = try backup()
            let dropped = Git.run(w, "log", "--oneline", "\(b)..\(br)").split(separator: "\n").prefix(10).map { "dropped " + $0 }
            try Git.check(w, "reset", "-q", "--hard", b)
            return try done("\(br) reset to \(b); \(ahead) studio commits kept only in the backup", ref, dropped)
        default:
            let ref = try backup()
            let r = Sh.run(["git", "-C", w, "-c", "user.name=game-studio", "-c", "user.email=studio@localhost", "-c", "merge.conflictStyle=merge", "merge", "--no-edit", "-q", b,
                            "-m", "Merge \(b) into \(br) (studio sync)"])
            if !r.ok {
                if settleVersions(w) { return try done("merged \(behind) commits from \(b) into \(br), kept \(ahead) studio commits (both sides changed a version line: kept the higher)", ref) }
                let conflicts = Git.names(w, "diff", "--name-only", "--diff-filter=U").prefix(10).map { "conflict: " + $0 }
                _ = Sh.run(["git", "-C", w, "merge", "--abort"])
                _ = Sh.run(["git", "-C", w, "reset", "-q", "--hard", tip])
                try Git.check(w, "update-ref", "-d", ref)
                try DB.audit("project.sync", project: slug, ["mode": "merge", "base": J(b), "result": "conflict"])
                return (false, "merging \(b) into \(br) conflicts; nothing changed (resolve by hand, or studio sync \(slug) --reset)",
                        conflicts.isEmpty ? [r.text.trimmed.cut(300)] : conflicts)
            }
            return try done("merged \(behind) commits from \(b) into \(br), kept \(ahead) studio commits", ref)
        }
    }

    /// A merge that conflicts only on version lines (both sides bumped the same `"version": "x.y.z"`) is finished by keeping the
    /// higher version. Returns false and changes nothing when any conflict is something else.
    static func settleVersions(_ w: String) -> Bool {
        let files = Git.names(w, "diff", "--name-only", "--diff-filter=U")
        let rx = try! NSRegularExpression(pattern: "<<<<<<< [^\\n]*\\n([^\\n]*version[^\\n]*)\\n=======\\n([^\\n]*version[^\\n]*)\\n>>>>>>> [^\\n]*")
        func ver(_ l: String) -> [Int] { l.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) } }
        var fixed: [(String, String)] = []
        for f in files {
            guard var text = Files.read(Files.join(w, f)) else { return false }
            let found = rx.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for m in found.reversed() {
                let ns = text as NSString, a = ns.substring(with: m.range(at: 1)), b = ns.substring(with: m.range(at: 2))
                text = ns.replacingCharacters(in: m.range, with: ver(a).lexicographicallyPrecedes(ver(b)) ? b : a)
            }
            if found.isEmpty || text.contains("<<<<<<< ") || text.contains(">>>>>>> ") { return false }
            fixed.append((f, text))
        }
        guard !fixed.isEmpty else { return false }
        for (f, text) in fixed {
            guard (try? Files.write(Files.join(w, f), text)) != nil, Sh.run(["git", "-C", w, "add", "--", f]).ok else { return false }
        }
        return Sh.run(["git", "-C", w, "-c", "user.name=game-studio", "-c", "user.email=studio@localhost", "commit", "-q", "--no-edit"]).ok
    }

    /// One click for the owner (app: Combine & relaunch; CLI: `studio sync <app> --combine`): commit what is uncommitted in the
    /// owner's checkout onto the base, bring the base into the studio branch, then bring the studio's commits into the base.
    /// A step that cannot finish stops there; earlier steps stay done and are listed in the detail lines.
    public static func combine(_ slug: String) throws -> (Bool, String, [String]) {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        guard adopted(p) else { return (false, "\(slug) is the studio's own repo; nothing to combine", []) }
        guard Factory.mode(p) == .off else { throw StudioError.value("the factory of \(slug) is on: its work reaches \(base(p)) through pull requests") }
        let repo = p["repo"].s, b = base(p), br = "studio/\(slug)", w = p["workdir"].s
        var notes: [String] = []
        let mine = Git.changed(repo)
        if !mine.isEmpty {
            guard Git.run(repo, "branch", "--show-current") == b else { throw StudioError.value("your checkout is not on \(b); commit your changes there first") }
            if let sha = try Git.commit(repo, "chore: owner changes before combining with \(br) (\(mine.count) files)") {
                notes.append("committed \(mine.count) of your files to \(b) as \(sha)")
            }
        }
        for (mode, range) in [(Mode.save, ""), (.merge, "\(br)..\(b)"), (.deliver, "\(b)..\(br)")] {
            if mode == .save ? Git.changed(w).isEmpty : count(w, range) == 0 { continue }
            let r = try run(slug, mode)
            if !r.0 { return (false, r.1, notes + r.2) }
            notes.append(r.1)
        }
        return (!notes.isEmpty, notes.isEmpty ? "\(b) and \(br) already hold the same work" : "\(b) and \(br) now hold the same work (not pushed)", notes)
    }
}
