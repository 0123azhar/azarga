// `studio red`: does the test fail without the change? Puts the changed sources of any git repository back to how they were, runs a command,
// and restores them. Done by hand it was forgotten, or left the change half taken out.
@_spi(Internal) import SwilChainCore
import Foundation

enum Red {
    /// The files whose change is taken out: everything but tests and texts.
    static func isSource(_ path: String) -> Bool {
        let parts = path.lowercased().components(separatedBy: "/"), name = (path as NSString).lastPathComponent
        if parts.dropLast().contains(where: { ["test", "tests", "__tests__", "spec", "docs"].contains($0) || $0.hasSuffix("tests") }) { return false }
        if Rx(#"(^test_|[._-](test|tests|spec)\.|Tests?\.[a-z]+$)"#).test(name) { return false }
        return !["md", "txt", "png", "jpg", "json", "resolved", "lock"].contains((name as NSString).pathExtension)
    }

    static func run(_ command: String, base: String, minutes: Double, from cwd: String = FileManager.default.currentDirectoryPath) throws -> (ok: Bool, head: String, rows: [String]) {
        func git(_ a: String...) throws -> String {
            let r = Sh.run(["git", "-C", cwd, "-c", "core.quotePath=false"] + a, timeout: 60)
            guard r.ok else { throw StudioError.value("git \(a[0]): \(r.text.trimmed.cut(300))") }
            return r.out
        }
        let root = try git("rev-parse", "--show-toplevel").trimmed, kept = Files.join(try git("rev-parse", "--absolute-git-dir").trimmed, "studio-red")
        try restore(kept, root)                                                 // of a run that was killed
        let changed = try git("diff", "--name-only", "--no-renames", "-z", base, "--", ":/").components(separatedBy: "\0").filter { !$0.isEmpty && isSource($0) }
        guard !changed.isEmpty else { throw StudioError.value("no source file differs from \(base); --base main compares with a branch") }
        var before: [String: Data?] = [:]
        for f in changed {
            let r = Sh.run(["git", "-C", root, "show", "\(base):\(f)"], timeout: 60)
            before[f] = r.ok ? Data(r.out.utf8) : .some(nil)                    // nil: the change adds this file
        }
        for f in changed where Files.exists(Files.join(root, f)) {
            let copy = Files.join(kept, "files", f)
            try Files.mkdir((copy as NSString).deletingLastPathComponent)
            try FileManager.default.copyItem(atPath: Files.join(root, f), toPath: copy)
        }
        try Files.write(Files.join(kept, "list.json"), J(changed.map { J($0) }).dump())

        let signals = [SIGINT, SIGTERM, SIGHUP].map { ($0, signal($0, SIG_IGN)) }        // Control-C ends the command, not the way back
        defer { for (s, old) in signals { signal(s, old) } }
        let r: ShResult
        do {
            defer { do { try restore(kept, root) } catch { Workbench.say("the files could not be put back: \(error); they are in \(kept)") } }
            for (f, d) in before {
                let path = Files.join(root, f)
                if let d { try d.write(to: URL(fileURLWithPath: path)) } else { try FileManager.default.removeItem(atPath: path) }
            }
            r = Sh.run(["/bin/bash", "-c", command], cwd: cwd, timeout: minutes * 60)
        }
        let out = r.text.lines, built = !out.contains { Rx(#"error: .*(cannot find|has no member|no such module|cannot convert|extra argument|missing argument)|SyntaxError|ImportError|ModuleNotFoundError"#).test($0) }
        let telling = out.filter { Rx(#"(?i)\berror:|\bfail(ed|ure)?\b|✘|assert"#).test($0) }, rows = (telling.isEmpty ? Array(out.suffix(8)) : telling).prefix(15).map { $0.trimmed.cut(300) }
        let what = "without the change (\(changed.count) file\(changed.count == 1 ? "" : "s") as in \(base), now restored)"
        if r.ok { return (false, "the command also passes \(what): it proves nothing about it", ["taken out: " + changed.prefix(12).joined(separator: ", ")]) }
        return built ? (true, "fails \(what), as it should", Array(rows))
            : (false, "does not build \(what): that a name is missing is no proof; look whether another test fails for the right reason", Array(rows))
    }

    /// Puts the kept files back. What a change added has a copy too, so every changed file ends as it was; one that the change deleted goes.
    private static func restore(_ kept: String, _ root: String) throws {
        guard let list = JSON.parse(Files.read(Files.join(kept, "list.json"))) else { try? FileManager.default.removeItem(atPath: kept); return }
        for f in list.strings {
            let path = Files.join(root, f), copy = Files.join(kept, "files", f)
            guard Files.exists(copy) else { try? FileManager.default.removeItem(atPath: path); continue }
            try Files.mkdir((path as NSString).deletingLastPathComponent)
            try Data(contentsOf: URL(fileURLWithPath: copy)).write(to: URL(fileURLWithPath: path))
            if let mode = try? FileManager.default.attributesOfItem(atPath: copy)[.posixPermissions] { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path) }
        }
        try FileManager.default.removeItem(atPath: kept)
    }
}
