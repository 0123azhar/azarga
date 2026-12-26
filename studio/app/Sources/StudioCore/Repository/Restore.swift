// Restore points: a guard rail for the studio improving itself (and any repo the owner wants to protect).
//
// A restore point = (1) the repo's working tree, uncommitted and untracked files included, saved as a commit under
// tag `restore/<name>` without touching the checkout, index or branch; (2) a copy of the installed app;
// (3) a consistent copy of studio.db (VACUUM INTO) and config.json. Kept in $GAME_STUDIO_HOME/backups/<name>/.
// Restoring first saves the current state as a new point, so every restore can itself be undone; if that save misses something
// the restore would replace, nothing is restored. The database goes back through SQLite's backup API, never as a file copy: this
// process, the app and the phone service hold it open, and their write-ahead log would undo or corrupt a copied file. It does not go
// back while an agent works, and remote sign-ins and the phone pairing stay as they are now.
// For the studio's own repo (one holding studio/app/Package.swift) the scheduler saves an automatic point before
// each work item; the newest `keepAuto` automatic points are kept.
@_spi(Internal) import SwilChainCore
import Foundation
import SQLite3

public enum Restore {
    static let keepAuto = 5
    static func dir() -> String { Files.join(Config.gsHome(), "backups") }

    /// The studio's own source repo (the toolkit), so changes to it are protected before they happen.
    /// An app without a folder is not: the path would then mean the folder that this process runs in.
    public static func isSelf(_ repo: String) -> Bool { !repo.isEmpty && Files.exists(Files.join(repo, "studio", "app", "Package.swift")) }

    static func gitRoot(_ path: String) throws -> String {
        let r = Sh.run(["git", "-C", path, "rev-parse", "--show-toplevel"])
        guard r.ok, !r.out.trimmed.isEmpty else { throw StudioError.value("\(path) is not a git repo") }
        return r.out.trimmed
    }

    /// Save a restore point. Returns its metadata.
    @discardableResult
    public static func save(repo: String, note: String = "", auto: Bool = false, push: Bool = false, withApp: Bool = true) throws -> JSON {
        let root = try gitRoot(repo)
        let name = fmtTime(now(), "yyyyMMdd-HHmmss") + "-" + randomHex(2)
        let message = "restore point \(name)" + (note.isEmpty ? "" : ": \(note)"), tag = "restore/\(name)"
        // Going back also replaces what the owner told git to leave alone, so the point has it. Often it is a password or a server, and
        // tags get pushed. If there is any such edit, the tag is without it, and a ref of its own keeps the commit that has everything.
        let open = try Git.tree(root), all = try Git.tree(root, everything: true)
        let commit = try Git.snapshot(root, message, all)
        try Git.check(root, "tag", tag, open == all ? commit : try Git.snapshot(root, message, open))
        if open != all { try Git.check(root, "update-ref", ownRef(name), commit) }

        let d = Files.join(dir(), name), appCopy = Files.join(d, AppBundle.file), dataCopy = Files.join(d, "studio.db")
        try Files.mkdir(d)
        var saved: [String] = ["code"]
        /// A copy that stopped half way (a full disk) is removed: `saved` lists only what can be restored.
        func keep(_ part: String, _ copy: String, _ complete: Bool) {
            if complete { saved.append(part) } else { try? FileManager.default.removeItem(atPath: copy) }
        }
        if withApp, Files.exists(AppBundle.installed()) { keep("app", appCopy, Sh.run(["ditto", AppBundle.installed(), appCopy]).ok) }
        keep("data", dataCopy, (try? DB.x("VACUUM INTO ?", dataCopy)) != nil)
        if let c = Files.read(Files.join(Config.home(), "config.json")) { try Files.write(Files.join(d, "config.json"), c); saved.append("config") }
        let sent = push ? Sh.run(["git", "-C", root, "push", "-q", "origin", "refs/tags/\(tag)"]) : nil
        var meta: JSON = ["name": J(name), "note": J(note), "repo": J(root), "tag": J(tag), "commit": J(commit),
                          "branch": J(Git.run(root, "branch", "--show-current")), "head": J(Git.run(root, "rev-parse", "-q", "--verify", "--short", "HEAD")),
                          "dirty": .bool(!Git.changed(root).isEmpty), "auto": .bool(auto), "saved": J(saved), "pushed": .bool(sent?.ok ?? false), "at": .double(now())]
        if let sent, !sent.ok { meta["push_error"] = J(sent.err.trimmed.cut(200)) }
        for (flag, paths) in Git.leftAlone(root) where !paths.isEmpty { meta["left_alone"][flag] = J(paths.joined(separator: "\n")) }    // one text: restore_app.sh reads it
        try Files.write(Files.join(d, "meta.json"), meta.dump(indent: 1))
        keepScript(from: Files.join(Config.toolkit(), "..", ".."))
        _ = try? DB.audit("restore.saved", project: nil, ["name": J(name), "repo": J(root), "auto": .bool(auto)])
        if auto { prune(root) }
        return meta
    }

    /// restore_app.sh needs no working app, so it stands beside the points. `tree`: the repository, or the parts of it that an app carries.
    static func keepScript(from tree: String) {
        let script = Files.join(tree, "studio", "app", "restore_app.sh"), place = Files.join(dir(), "restore_app.sh")
        guard let text = Files.read(script), text != Files.read(place), (try? Files.write(place, text)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place)
    }

    public static func list() -> [JSON] {
        Files.ls(dir()).compactMap { n in Files.read(Files.join(dir(), n, "meta.json")).flatMap { JSON.parse($0) } }
            .sorted { $0["at"].dbl == $1["at"].dbl ? $0["name"].s > $1["name"].s : $0["at"].dbl > $1["at"].dbl }
    }

    /// The points of a repository that moved name its new place, so they can still be restored (restore_app.sh reads the same file).
    /// They are the points whose commit has its ref in it; one that names another folder that is still there belongs to that one.
    static func moved(from old: String, to new: String) {
        for var m in list() where !Files.isDir(m["repo"].s) || Files.resolve(m["repo"].s) == Files.resolve(old) {
            guard !Git.run(new, "for-each-ref", "--points-at", m["commit"].s, "refs/tags/restore", "refs/studio-restore").isEmpty else { continue }
            m["repo"] = J(new)
            _ = try? Files.write(Files.join(dir(), m["name"].s, "meta.json"), m.dump(indent: 1))
        }
    }

    private static func ownRef(_ name: String) -> String { "refs/studio-restore/\(name)" }

    static func prune(_ repo: String) {
        for m in list().filter({ $0["auto"].truthy && $0["repo"].s == repo }).dropFirst(keepAuto) {
            _ = Git.run(repo, "tag", "-d", m["tag"].s)
            _ = Git.run(repo, "update-ref", "-d", ownRef(m["name"].s))
            try? FileManager.default.removeItem(atPath: Files.join(dir(), m["name"].s))
        }
    }

    /// The copy that a data restore prepares beside studio.db, with the files SQLite keeps next to it: a journal left by a restore
    /// that was cut off would be applied to the next copy.
    private static func removePrepared() {
        for suffix in ["", "-journal", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: Config.dbPath() + ".restoring" + suffix) }
    }

    /// Copy the saved database at `src`. Opening the copy adds the tables and columns that a point from an older version lacks.
    static func prepareDatabase(_ src: String) throws -> Conn {
        removePrepared()
        try FileManager.default.copyItem(atPath: src, toPath: Config.dbPath() + ".restoring")
        return try Conn(path: Config.dbPath() + ".restoring")
    }

    /// Replace the contents of studio.db with the prepared copy, as one transaction: a connection that is open reads the restored rows
    /// from its next statement on, and a failure leaves the database as it was. Two things stay as they are now. Who may control the
    /// studio: a remote app signed out since the point was saved, or a phone unpaired since, does not get its access back. And the
    /// leases: those in the point belong to work that ran then, those of now keep others out until this restore is done (`holdWork`).
    static func replaceDatabase(with prepared: Conn) throws {
        let live = Config.dbPath(), access = "('\(Remote.key)','\(ChatBot.kvKey)')"
        var from: OpaquePointer?, to: OpaquePointer?
        defer { sqlite3_close(from); sqlite3_close(to) }
        guard sqlite3_open_v2(prepared.path, &from, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw StudioError.runtime("cannot open the saved studio.db") }
        guard sqlite3_open_v2(live, &to, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else { throw StudioError.runtime("cannot open studio.db") }
        sqlite3_busy_timeout(to, 30000)
        guard let backup = sqlite3_backup_init(to, "main", from, "main") else { throw StudioError.runtime("restoring studio.db: \(String(cString: sqlite3_errmsg(to)))") }
        // The first page takes the write lock on studio.db and holds it until the end. Only then is the access read, so whoever is
        // signed out before the lock is seen here, and whoever is signed out after it is signed out of the restored database.
        var step = sqlite3_backup_step(backup, 1), kept = true
        if step == SQLITE_OK {
            kept = prepared.exec("""
                ATTACH '\(live.replacingOccurrences(of: "'", with: "''"))' AS live;
                DELETE FROM main.kv WHERE key IN \(access);
                INSERT INTO main.kv SELECT key, value FROM live.kv WHERE key IN \(access);
                DELETE FROM main.leases;
                INSERT INTO main.leases(resource,holder,acquired,expires) SELECT resource,holder,acquired,expires FROM live.leases;
                DETACH live
                """)
            if kept { step = sqlite3_backup_step(backup, -1) }              // starts over by itself, because the copy changed
        }
        sqlite3_backup_finish(backup)                                       // a backup that is not done is rolled back
        guard kept else { throw StudioError.runtime("restoring studio.db: \(prepared.errorMessage)") }
        guard step == SQLITE_DONE else { throw StudioError.runtime("restoring studio.db: \(String(cString: sqlite3_errstr(step)))") }
    }

    /// Keep other restores of the data and all work out while `body` replaces the database. Two restores would prepare their copies in
    /// the same file, and an agent would finish into a database that may not know its work. So this takes a lease of its own and, as a
    /// sync does, the repo lease of every app. They go when `body` returns or throws.
    static func holdWork<T>(_ body: () throws -> T) throws -> T {
        let holder = "restore:\(ProcessInfo.processInfo.processIdentifier):\(randomHex(4))"      // two in one process are two holders
        var held: [String] = []
        defer { for lease in held { _ = try? DB.leaseRelease(lease, holder) } }
        func hold(_ lease: String, else refusal: String) throws {
            guard try DB.leaseAcquire(lease, holder) else { throw StudioError.value(refusal) }
            held.append(lease)
        }
        try hold("restore", else: "another restore of the data is running; try again when it is done")
        for p in try DB.q("SELECT slug FROM projects") {
            try hold("repo:\(p["slug"].s)", else: "work is running on \(p["slug"].s); restore the data after it finishes (or pause it)")
        }
        return try body()
    }

    /// Put a restore point back: code (checkout returns to that state; edits that were uncommitted come back uncommitted),
    /// the installed app, and with `data` the studio database and config (restart the app after). Saves the current state first.
    /// With `data` it is refused while work or another such restore runs, and nothing is restored.
    public static func restore(_ name: String, code: Bool = true, app: Bool = true, data: Bool = false) throws -> (JSON, [String]) {
        guard let m = list().first(where: { $0["name"].s == name || $0["tag"].s == name }) else { throw StudioError.value("no restore point \(name) (studio restore list)") }
        return data ? try holdWork { try putBack(m, code: code, app: app, data: true) } : try putBack(m, code: code, app: app, data: false)
    }

    private static func putBack(_ m: JSON, code: Bool, app: Bool, data: Bool) throws -> (JSON, [String]) {
        let d = Files.join(dir(), m["name"].s), repo = m["repo"].s, has = m["saved"].strings
        let savedDB = Files.join(d, "studio.db"), installed = AppBundle.installed(), copy = AppBundle.copy(in: d) ?? "", app = app && has.contains("app") && !copy.isEmpty
        if data, !has.contains("data") || !Files.exists(savedDB) { throw StudioError.value("restore point \(m["name"].s) has no studio data; nothing was restored") }
        let before = try save(repo: repo, note: "before restoring \(m["name"].s)", withApp: app)
        for part in (app && Files.exists(installed) ? ["app"] : []) + (data ? ["data"] : []) where !before["saved"].strings.contains(part) {
            throw StudioError.runtime("the current \(part) could not be saved first (is the disk full?); nothing was restored")
        }
        var prepared: Conn?
        defer { prepared = nil; if data { removePrepared() } }              // closed before its files go
        if data { prepared = try prepareDatabase(savedDB) }                 // before code or app change: it needs room for one more copy
        var done: [String] = ["current state saved as \(before["name"].s) (restore it to undo)"]
        if code {
            let branch = m["branch"].s
            try Git.mindingEverything(repo) {                                                      // -f and --hard: `before` has it all
                if !branch.isEmpty, Git.run(repo, "branch", "--show-current") != branch { try Git.check(repo, "checkout", "-q", "-f", branch) }
                try Git.check(repo, "reset", "-q", "--hard", m["commit"].s)
                if !m["head"].s.isEmpty { try Git.check(repo, "reset", "-q", "--mixed", "HEAD~1") }  // snapshot's own commit → uncommitted edits again
            }
            Git.leaveAlone(repo, m["left_alone"].obj.map { ($0.key, $0.value.s.components(separatedBy: "\n")) })        // also what is not tracked now
            done.append("code: \(repo) at \(m["head"].s.isEmpty ? m["commit"].s : m["head"].s)\(m["dirty"].truthy ? " + uncommitted edits" : "")")
        }
        if app {
            _ = Sh.run(["rm", "-rf", installed])
            try Files.mkdir(Files.join(NSHomeDirectory(), "Applications"))
            guard Sh.run(["ditto", copy, installed]).ok else { throw StudioError.runtime("could not copy the app back") }
            done.append("app: \(installed) restored (quit and reopen it)")
        }
        if let prepared {
            try replaceDatabase(with: prepared)
            let config = Files.read(Files.join(d, "config.json"))
            if let config { try Files.write(Files.join(Config.home(), "config.json"), config) }
            Security.hardenHome()
            done.append("data: studio.db\(config == nil ? "" : " and config.json") restored")
        }
        _ = try? DB.audit("restore.applied", project: nil, ["name": J(m["name"].s), "code": .bool(code), "app": .bool(app), "data": .bool(data)])
        return (m, done)
    }
}
