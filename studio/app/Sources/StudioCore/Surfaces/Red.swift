// `studio red`: does the test fail without the change? Puts the changed sources of any git repository back to how they were, runs a command,
// and restores them. Done by hand it was forgotten, or left the change half taken out. The files are somebody's work, so each one is copied
// to .git/studio-red before it is touched, and a run that was killed is put right by the next one, but never over newer work.
@_spi(Internal) import SwilChainCore
import CryptoKit
import Foundation

enum Red {
    /// What a package manager writes by itself. The first ones belong to a manifest that is taken out with them, the others to a package.json,
    /// which stays. The command can change any of them, so all are kept and put back.
    private static let locks: Set = ["Package.resolved", "Cargo.lock", "poetry.lock", "uv.lock", "Gemfile.lock", "Podfile.lock"]
    private static let jsLocks: Set = ["package-lock.json", "yarn.lock", "pnpm-lock.yaml"]

    /// The files whose change is taken out: everything but tests and texts.
    static func isSource(_ path: String) -> Bool {
        let parts = path.lowercased().components(separatedBy: "/"), name = (path as NSString).lastPathComponent
        if locks.contains(name) { return true }
        if jsLocks.contains(name) { return false }
        if parts.dropLast().contains(where: { ["test", "tests", "__tests__", "spec", "docs"].contains($0) || $0.hasSuffix("tests") }) { return false }
        if Rx(#"(^test_|[._-](test|tests|spec)\.|Tests?\.[a-z]+$)"#).test(name) { return false }
        return !["md", "txt", "png", "jpg", "json", "resolved", "lock"].contains((name as NSString).pathExtension)
    }

    /// One repository, and the folder in its .git that holds the copies while the change is out.
    private struct Repo {
        let root: String, kept: String

        init(_ cwd: String) throws {
            func git(_ a: String...) throws -> String {
                let r = Sh.run(["git", "-C", cwd] + a, timeout: 60)
                guard r.ok else { throw StudioError.value("git \(a[0]): \(r.text.trimmed.cut(300))") }
                return r.out.trimmed
            }
            root = try git("rev-parse", "--show-toplevel")
            kept = Files.join(try git("rev-parse", "--absolute-git-dir"), "studio-red")
        }

        func git(_ a: String...) throws -> String {
            let r = Sh.run(["git", "-C", root] + a, timeout: 60)
            guard r.ok else { throw StudioError.value("git \(a[0]): \(r.text.trimmed.cut(300))") }
            return r.out
        }

        /// The changed sources, whether the base has them, and those that stay as they are: links and submodules are no text to put back.
        func changes(since base: String) throws -> (files: [(path: String, inBase: Bool)], left: [String]) {
            var files: [(path: String, inBase: Bool)] = [], left: [String] = []
            let raw = try git("diff", "--raw", "--no-renames", "--no-abbrev", "-z", base).components(separatedBy: "\0")       // ":100644 100755 sha sha M", "path"
            for k in stride(from: 0, to: raw.count - 1, by: 2) where isSource(raw[k + 1]) {
                let modes = raw[k].dropFirst().split(separator: " ").prefix(2)
                if modes.contains("120000") || modes.contains("160000") { left.append(raw[k + 1]) } else { files.append((raw[k + 1], modes.first != "000000")) }
            }
            for f in try git("ls-files", "--others", "--exclude-standard", "-z").components(separatedBy: "\0") where !f.isEmpty && isSource(f) {
                let type = try? FileManager.default.attributesOfItem(atPath: Files.join(root, f))[.type] as? FileAttributeType
                if type == .typeRegular { files.append((f, false)) } else { left.append(f) }
            }
            return (files, left)
        }

        /// Copies every file and every lockfile, notes what will stand in its place, and only then takes the change out.
        func takeOut(_ files: [(path: String, inBase: Bool)], _ base: String) throws {
            var list: [JSON] = [], folders: [String] = []
            for (f, inBase) in files {
                let path = Files.join(root, f), old = Files.join(kept, "old", f)
                if Files.exists(path) { try put(path, Files.join(kept, "new", f)) }
                if inBase {
                    try Files.mkdir((old as NSString).deletingLastPathComponent)
                    let r = Sh.run(["/bin/sh", "-c", #"git -C "$1" cat-file --filters "$2" > "$3""#, "sh", root, "\(base):\(f)", old], timeout: 60)
                    guard r.ok else { throw StudioError.value("git cat-file \(f): \(r.text.trimmed.cut(200))") }
                    if try git("ls-tree", "-z", base, "--", f).hasPrefix("100755") { chmod(old, 0o755) }
                    var d = (path as NSString).deletingLastPathComponent
                    while !Files.exists(d), !folders.contains(d) { folders.append(d); d = (d as NSString).deletingLastPathComponent }
                }
                list.append(["path": J(f), "wrote": inBase ? J(hash(old)) : .null])
            }
            for f in try git("ls-files", "-z").components(separatedBy: "\0") where Red.locks.union(Red.jsLocks).contains((f as NSString).lastPathComponent) {
                let path = Files.join(root, f)
                guard Files.exists(path), !files.contains(where: { $0.path == f }) else { continue }
                try put(path, Files.join(kept, "new", f))
                list.append(["path": J(f), "wrote": J(hash(path)), "lock": true])
            }
            try Files.write(Files.join(kept, "list.json"), (["files": .array(list), "folders": J(folders.map { J($0) })] as JSON).dump())
            for (f, inBase) in files {
                let path = Files.join(root, f)
                if inBase { try put(Files.join(kept, "old", f), path) } else { try FileManager.default.removeItem(atPath: path) }
            }
        }

        /// Puts the kept files back. `later`: the copies are from a run that was killed, so a file that is neither the one it wrote nor the
        /// kept one holds somebody's newer work.
        func restore(later: Bool = false) throws {
            guard let note = JSON.parse(Files.read(Files.join(kept, "list.json"))) else { try? FileManager.default.removeItem(atPath: kept); return }     // it had not begun
            // After a kill nobody knows who changed another lockfile, the command or somebody since: git shows it, and it stays.
            let files = note["files"].arr.filter { !(later && $0["lock"].truthy) }.map { (path: Files.join(root, $0["path"].s), mine: Files.join(kept, "new", $0["path"].s), wrote: $0["wrote"].str) }
            if later {
                let newer = files.filter { ![$0.wrote, hash($0.mine)].contains(hash($0.path)) }.map(\.path)
                guard newer.isEmpty else {
                    // The command line shows the first 300 characters of an error: where the files are comes first.
                    throw StudioError.value("your files are in \(kept)/new: a run was killed while the change was out, and since then somebody worked on "
                        + newer.prefix(5).map { String($0.dropFirst(root.count + 1)) }.joined(separator: ", ") + ". Take what you need, then delete the folder studio-red")
                }
            }
            for f in files where hash(f.mine) != hash(f.path) { if Files.exists(f.mine) { try put(f.mine, f.path) } else if Files.exists(f.path) { try FileManager.default.removeItem(atPath: f.path) } }
            for d in note["folders"].strings { rmdir(d) }                        // the inner ones come first, and a folder with something in it stays
            try FileManager.default.removeItem(atPath: kept)
        }

        /// A copy with today's date, so that a build notices it.
        private func put(_ from: String, _ to: String) throws {
            try Files.mkdir((to as NSString).deletingLastPathComponent)
            try Data(contentsOf: URL(fileURLWithPath: from)).write(to: URL(fileURLWithPath: to))
            if let mode = try FileManager.default.attributesOfItem(atPath: from)[.posixPermissions] { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: to) }
        }

        private func hash(_ path: String) -> String? {
            (try? Data(contentsOf: URL(fileURLWithPath: path))).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
        }
    }

    /// Control-C and a caller that ends this command end what it runs, and then the files go back.
    private static func untilStopped<T>(_ stop: Sh.CancellationToken, _ body: () throws -> T) rethrows -> T {
        let sources = [SIGINT, SIGTERM, SIGHUP].map { s in
            let old = signal(s, SIG_IGN), source = DispatchSource.makeSignalSource(signal: s, queue: .global())
            source.setEventHandler { stop.cancel() }
            source.resume()
            return (s, old, source)
        }
        defer { for (s, old, source) in sources { source.cancel(); signal(s, old) } }
        return try body()
    }

    static func run(_ command: String, base: String, minutes: Double, from cwd: String = FileManager.default.currentDirectoryPath,
                    stop: Sh.CancellationToken = .init()) throws -> (ok: Bool, head: String, rows: [String]) {
        let repo = try Repo(cwd), lock = open(repo.kept + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if lock >= 0 { close(lock) }
            throw StudioError.value("another studio red runs in this repository; wait until it has ended")
        }
        defer { close(lock) }
        try repo.restore(later: true)
        let from = try repo.git("merge-base", base, "HEAD").trimmed              // what a branch's base got since then is not part of the change
        let (files, left) = try repo.changes(since: from)
        guard !files.isEmpty else { throw StudioError.value("no source file differs from \(base)" + (base == "HEAD" ? "; --base main compares with a branch" : "")) }

        let r = try untilStopped(stop) { () throws -> ShResult in
            defer { do { try repo.restore() } catch { Workbench.say("the files could not be put back: \(error); they are in \(repo.kept)/new") } }
            try repo.takeOut(files, from)
            return Sh.run(["/bin/bash", "-c", command], cwd: Files.isDir(cwd) ? cwd : repo.root, timeout: minutes * 60, cancellation: stop)
        }
        let what = "without the change (\(files.count) file\(files.count == 1 ? "" : "s") as in \(base), now restored)", out = r.text.lines
        let rows = left.isEmpty ? [] : ["left as they are, being links, folders or submodules: " + left.prefix(8).joined(separator: ", ")]
        if stop.isCancelled { return (false, "stopped; the files are restored", rows) }
        if r.ok { return (false, "the command also passes \(what): it proves nothing about it", ["taken out: " + files.map(\.path).prefix(12).joined(separator: ", ")] + rows) }
        let end = out.filter { !$0.trimmed.isEmpty }.suffix(5).map { $0.trimmed.cut(300) }
        if r.code == 124 { return (false, "the command took longer than \(minutes.formatted()) min \(what): no proof; --minutes gives it more", rows + end) }
        if r.code == 126 || r.code == 127 { return (false, "the command could not be run \(what): no proof", rows + end) }
        let unbuilt = Rx(#"error: .*(cannot find|has no member|no such module|cannot convert|extra argument|missing argument)|SyntaxError|ImportError|ModuleNotFoundError"#)
        let telling = out.filter { Rx(#"(?i)\berror:|\bfail(ed|ure)?\b|✘|assert"#).test($0) }.prefix(15).map { $0.trimmed.cut(300) }, shown = rows + (telling.isEmpty ? end : telling)
        return out.contains(where: unbuilt.test)
            ? (false, "does not build \(what): that a name is missing is no proof; look whether another test fails for the right reason", shown)
            : (true, "fails \(what), as it should", shown)
    }
}
