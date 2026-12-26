// Small git helpers and owner-defined command checks. Only the orchestrator commits; agents never do.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainTools
import Foundation

public enum Git {
    @discardableResult
    public static func run(_ cwd: String, _ args: String...) -> String { run(cwd, args) }
    static func run(_ cwd: String, _ args: [String]) -> String { Sh.run(["git", "-C", cwd] + args).out.trimmed }

    public static func check(_ cwd: String, _ args: String...) throws {
        let r = Sh.run(["git", "-C", cwd] + args)
        if !r.ok { throw StudioError.runtime("git \(args.joined(separator: " ")): \(r.err.trimmed.cut(300))") }
    }

    /// What a git command prints. It throws when the command fails, for a caller that must not take that for "nothing".
    static func read(_ cwd: String, _ args: String...) throws -> String { try read(cwd, args) }
    static func read(_ cwd: String, _ args: [String]) throws -> String {
        let r = Sh.run(["git", "-C", cwd] + args)
        guard r.ok else { throw StudioError.runtime("git \(args[0]): \(firstNonEmpty(r.err.trimmed, "failed").cut(300))") }
        return r.out.trimmed
    }

    /// Whether the history of `commit` holds `other`.
    static func contains(_ cwd: String, _ commit: String, _ other: String) throws -> Bool {
        let r = Sh.run(["git", "-C", cwd, "merge-base", "--is-ancestor", other, commit])
        guard r.code == 0 || r.code == 1 else { throw StudioError.runtime("git merge-base: \(firstNonEmpty(r.err.trimmed, "failed").cut(300))") }
        return r.ok
    }

    public static func head(_ cwd: String) -> String {
        let h = run(cwd, "rev-parse", "--short", "HEAD")
        return h.isEmpty ? "none" : h
    }

    /// The full name of the newest commit, or "" when there is none.
    static func tip(_ cwd: String) -> String { run(cwd, "rev-parse", "-q", "--verify", "HEAD") }

    /// The code as it stands: HEAD, plus a digest of uncommitted changes when there are any (tracked diff; untracked names,
    /// sizes and times), so two runs on the same code compare equal and any edit makes them differ.
    public static func state(_ cwd: String) -> String {
        let h = head(cwd), diff = Sh.run(["git", "-C", cwd, "diff", "HEAD", "--no-ext-diff"]).out
        let untracked = names(cwd, "ls-files", "--others", "--exclude-standard").map { "\($0):\(Files.size(Files.join(cwd, $0))):\(Files.mtime(Files.join(cwd, $0)))" }
        return diff.isEmpty && untracked.isEmpty ? h : h + "+" + sha256Hex(diff + untracked.joined(separator: "\n")).prefix(10)
    }

    /// The paths that a git command lists, as they are: without -z git quotes a name like "Übersicht.md".
    static func names(_ cwd: String, _ command: String, _ args: String...) -> [String] {
        Sh.run(["git", "-C", cwd, command, "-z"] + args).out.components(separatedBy: "\0").filter { !$0.isEmpty }
    }

    /// The files in which two commits or trees differ.
    static func differ(_ cwd: String, _ a: String, _ b: String) -> [String] { a == b ? [] : names(cwd, "diff-tree", "-r", "--name-only", "--no-renames", a, b) }

    public static func branches(_ cwd: String, prefix: String) -> [String] {
        run(cwd, "for-each-ref", "--format=%(refname:short)", "refs/heads/")
            .lines.map { $0.trimmed }.filter { $0.hasPrefix(prefix) }
    }

    /// Paths that differ from HEAD, including untracked files.
    public static func changed(_ cwd: String) -> [String] {
        // -z: names come unquoted; a rename/copy lists its source as the next entry (both count as changed)
        var paths: [String] = [], it = Sh.run(["git", "-C", cwd, "status", "--porcelain", "-z", "-uall"]).out.components(separatedBy: "\0").makeIterator()
        while let e = it.next() {
            guard e.count > 3 else { continue }
            paths.append(String(e.dropFirst(3)))
            if "RC".contains(e.first!), let src = it.next(), !src.isEmpty { paths.append(src) }
        }
        return paths
    }

    public static func globRx(_ pattern: String) -> Rx { Glob.rx(pattern) }

    public static func outOfScope(_ paths: [String], _ globs: [String]) -> [String] {
        let rxs = globs.map(globRx)
        return paths.filter { p in !rxs.contains { $0.test(p) } }
    }

    /// Put the given paths back to how `commit` has them. A path it does not have is deleted.
    public static func revert(_ cwd: String, _ paths: [String], to commit: String = "HEAD") {
        for p in paths {
            // --literal-pathspecs: a name like "A*.md" matches only itself; unstage first so a staged new file counts as untracked
            let g = ["git", "-C", cwd, "--literal-pathspecs"]
            Sh.run(g + ["reset", "-q", "--", p])
            if Sh.run(g + ["cat-file", "-e", "\(commit):\(p)"]).ok { Sh.run(g + ["restore", "--source=\(commit)", "--worktree", "--", p]) }
            else if Sh.run(g + ["ls-files", "--error-unmatch", "--", p]).ok { unlink(Files.join(cwd, p)) }      // tracked, but already deleted in `commit`
            else { Sh.run(g + ["clean", "-fq", "--", p]) }
        }
    }

    /// The files as they are now, uncommitted and untracked ones included, as a git tree. What the owner told git to leave alone
    /// (`update-index --assume-unchanged`) is left out, as it is from a commit, unless `everything` is set.
    static func tree(_ cwd: String, everything: Bool = false) throws -> String {
        try index(cwd) { index, git in
            let own = run(cwd, "rev-parse", "--path-format=absolute", "--git-path", "index")
            // The copy keeps the time of the original: git compares it with a file's to tell whether the file may have changed since.
            if Files.exists(own) { try FileManager.default.copyItem(atPath: own, toPath: index) }
            if everything { for (flag, paths) in leftAlone(cwd) { try git(["update-index", "--no-" + flag, "-z", "--stdin"], paths.joined(separator: "\0")) } }
            try git(["add", "-A"], nil)
        }
    }

    /// The files that `commit` has and that are still there, but that git has been told to ignore since. `add` passes those by, so in a tree
    /// of the files as they are now they look deleted.
    static func hidden(_ cwd: String, _ commit: String, now tree: String) -> [String] {
        let gone = names(cwd, "diff-tree", "-r", "--name-only", "--no-renames", "--diff-filter=D", commit, tree).filter { Files.exists(Files.join(cwd, $0)) }
        if gone.isEmpty { return [] }
        let ignored = names(cwd, "ls-files", "--others", "--ignored", "--exclude-standard", "--directory")               // "build/": all that is in it
        return gone.filter { file in ignored.contains { $0.hasSuffix("/") ? file.hasPrefix($0) : file == $0 } }
    }

    /// The files as they are now for work that started from `commit`: what that has and git ignores by now is still part of them.
    static func tree(_ cwd: String, since commit: String?) throws -> String {
        let now = try tree(cwd), hidden = commit.map { hidden(cwd, $0, now: now) } ?? []
        if hidden.isEmpty { return now }
        return try index(cwd) { _, git in
            try git(["read-tree", now], nil)
            let there = hidden.filter { Files.exists(Files.join(cwd, $0)) }                       // one may have gone away since
            try git(["--literal-pathspecs", "add", "--force", "--pathspec-from-file=-", "--pathspec-file-nul"], there.joined(separator: "\0"))
        }
    }

    /// The tree of `tree`, a commit or a tree, with these paths as `other` has them. A path that `other` does not have goes.
    static func tree(_ cwd: String, _ tree: String, _ paths: Set<String>, from other: String) throws -> String {
        let paths = paths.intersection(differ(cwd, tree, other))
        if paths.isEmpty { return run(cwd, "rev-parse", tree + "^{tree}") }
        let entries = names(cwd, "ls-tree", "-r", "--full-tree", other).filter { entry in          // "<mode> <type> <object>\t<path>"
            entry.range(of: "\t").map { paths.contains(String(entry[$0.upperBound...])) } ?? false
        }
        return try index(cwd) { _, git in
            try git(["read-tree", tree], nil)
            // not `restore --staged`, which refuses a path that is a file in one of the two and a folder in the other
            try git(["update-index", "--force-remove", "-z", "--stdin"], paths.joined(separator: "\0"))
            try git(["update-index", "-z", "--index-info"], entries.joined(separator: "\0"))
        }
    }

    /// The files that the owner told git to leave alone, per flag. One that is not there stays out of it, because its owner removed it or
    /// it is outside a sparse checkout: without the flag git would take it for deleted.
    static func leftAlone(_ cwd: String) -> [(flag: String, paths: [String])] {
        // "h path": assume-unchanged, "S path": skip-worktree, "s path": both
        let marked = names(cwd, "ls-files", "-v").filter { $0.first!.isLowercase || $0.first! == "S" }.map { (mark: $0.first!, path: String($0.dropFirst(2))) }
            .filter { Files.exists(Files.join(cwd, $0.path)) }
        return [("assume-unchanged", marked.filter { $0.mark.isLowercase }.map(\.path)), ("skip-worktree", marked.filter { "Ss".contains($0.mark) }.map(\.path))]
    }

    /// Run `body` with git minding everything, also what the owner told it to leave alone. Git refuses to reset such a file when it was
    /// edited, or takes the edit away without a word.
    static func mindingEverything(_ cwd: String, _ body: () throws -> Void) throws {
        let alone = leftAlone(cwd)
        for (flag, paths) in alone { mark(cwd, "--no-" + flag, paths) }
        defer { leaveAlone(cwd, alone) }
        try body()
    }

    /// Tell git to leave these files alone, as far as it tracks them.
    static func leaveAlone(_ cwd: String, _ alone: [(flag: String, paths: [String])]) {
        let tracked = Set(names(cwd, "ls-files"))
        for (flag, paths) in alone { mark(cwd, "--" + flag, paths.filter(tracked.contains)) }
    }

    private static func mark(_ cwd: String, _ option: String, _ paths: [String]) {
        if !paths.isEmpty { Sh.run(["git", "-C", cwd, "update-index", option, "-z", "--stdin"], input: paths.joined(separator: "\0")) }
    }

    /// The tree that `fill` makes in an index of its own. The checkout and the owner's index stay untouched. A file that goes away while git
    /// reads the folder, because an agent or an editor replaces it, fails the whole command, so this looks up to three times.
    private static func index(_ cwd: String, _ fill: (_ index: String, _ git: (_ args: [String], _ input: String?) throws -> Void) throws -> Void) throws -> String {
        let index = Files.join(NSTemporaryDirectory(), "gs-index-\(randomHex(8))")
        let env = ProcessInfo.processInfo.environment.merging(["GIT_INDEX_FILE": index]) { $1 }
        var out = ""
        func git(_ args: [String], _ input: String?) throws {
            let r = Sh.run(["git", "-C", cwd] + args, env: env, input: input)
            guard r.ok else { throw StudioError.runtime("git \(args[0]): \(r.err.trimmed.cut(200))") }
            out = r.out.trimmed
        }
        var tries = 0
        while true {
            defer { for f in [index, index + ".lock"] { unlink(f) } }
            do {
                try fill(index, git)
                try git(["write-tree"], nil)
                return out
            } catch {
                tries += 1
                if tries == 3 { throw error }
                usleep(100_000)
            }
        }
    }

    /// `tree` as a commit on top of HEAD, or of `parent`, that no branch has yet.
    static func snapshot(_ cwd: String, _ message: String, _ tree: String, on parent: String? = nil) throws -> String {
        let head = parent ?? tip(cwd)
        let r = Sh.run(["git", "-C", cwd, "commit-tree", tree] + (head.isEmpty ? [] : ["-p", head]) + ["-m", message])
        guard r.ok else { throw StudioError.runtime("git commit-tree: \(r.err.trimmed.cut(200))") }
        return r.out.trimmed
    }

    /// Commit everything in the work tree. Returns the new short sha, or nil when there was nothing to commit. Reading a large folder takes a
    /// while: `look` runs after that, when nothing more can get into the commit, and stops it by throwing.
    public static func commit(_ cwd: String, _ message: String, trailers: [(String, String)] = [], look: () throws -> Void = {}) throws -> String? {
        if changed(cwd).isEmpty { return nil }
        try check(cwd, "add", "-A")
        do { try look() } catch { run(cwd, "reset", "-q"); throw error }
        let msg = message + (trailers.isEmpty ? "" : "\n\n" + trailers.map { "\($0.0): \($0.1)" }.joined(separator: "\n"))
        try check(cwd, "commit", "-q", "-m", msg)
        return head(cwd)
    }
}

/// Project policy `checks` is a list of {"name", "cmd": [argv], "cwd": repo-relative dir, "timeout": seconds}. Only the owner
/// sets it (`studio policy`); agents can run a check by name but never choose the command.
public enum Checks {
    public static func commands(_ p: JSON) -> [JSON] { p["policy"]["checks"].arr }

    /// Run the project's checks (or the one called `name`) in its workdir. Records evidence; returns workflow-style results.
    /// `before` runs before each and ends it by throwing.
    public static func run(_ p: JSON, _ workId: Int?, name: String? = nil, before: () throws -> Void = {}) throws -> [JSON] {
        var results: [JSON] = []
        for c in commands(p) {
            if let n = name, c["name"].s != n { continue }
            try before()
            let cmd = c["cmd"].strings, limit = c["timeout"].optDbl ?? 900, say = { (s: String) in if let workId { Activity.append(workId, s) } }
            say("🛠 \(c["name"].s): \(DB.redact(cmd.joined(separator: " ")).cut(120))")
            let r = Sh.run(cmd, cwd: Files.join(p["workdir"].s, c["cwd"].s), timeout: limit)
            // a timeout keeps the output: its last lines show where the run hung
            let ok = r.ok, hung = r.code == 124, text = DB.redact(Diag.ansi.sub(r.text, ""))
            let log = Files.join(Config.artifacts(p["slug"].s, workId), "check-\(c["name"].s)-\(Int(now())).log")
            try Files.write(log, text)
            let res = ok ? "pass" : "fail", open = hung ? TestOutput(text)?.open ?? [] : []
            var (summary, errors) = told(text, ok: ok)
            if hung {
                let last = (text.lines.last { !$0.trimmed.isEmpty } ?? "no output").cut(200)
                summary = "hung: no exit after \(Int(limit)) s, killed; \(open.isEmpty ? "last output: \(last)" : "still running: \(open.prefix(5).joined(separator: ", "))")".cut(260)
            }
            say("\(ok ? "✓" : "✗") \(c["name"].s): \(summary.cut(300))")
            try DB.x("INSERT INTO evidence(ts,project,work_id,kind,check_name,target,result,summary,log_path,commit_sha) VALUES(?,?,?,?,?,?,?,?,?,?)",
                     now(), p["slug"], workId, "command", c["name"], cmd.joined(separator: " ").cut(200), res, summary.cut(1500), log, Git.head(p["workdir"].s))
            results.append(["target": c["name"], "result": J(res), "summary": J(summary), "errors": J(errors)])
        }
        return results
    }
}
