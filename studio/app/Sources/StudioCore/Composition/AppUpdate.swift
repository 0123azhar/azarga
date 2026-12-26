// New versions of the app, from the project's releases on GitHub. Only a copy that is signed with a Developer ID looks for them, and it takes only one with the
// same signature and Apple's ticket: whoever could change the download could still not sign it. A build from source is updated with git.
// The app that is replaced stays in backups/previous-app with a copy of the data that it leaves, as after `build_app.sh --install`.
@_spi(Internal) import SwilChainCore
import CryptoKit
import Foundation

public enum AppUpdate {
    static let releases = "https://github.com/0123azhar/azarga/releases/"
    static let note = releases + "latest/download/update.json"
    /// A disk image of the app is far smaller. What is larger is something else.
    static let most = 600 << 20

    /// Test hooks: a file from the web, who signed this copy, whether an app is a genuine one of that team, whether its command starts, the version of this copy,
    /// the last rename and the version of macOS.
    static var fetch: (_ url: String, _ timeout: Double) throws -> (status: Int, data: Data) = { url, timeout in
        guard NSClassFromString("XCTestCase") == nil else { throw StudioError.transport("no network in tests: \(url)") }
        return try Http.request(url, timeout: timeout)
    }
    static var team: () -> String = { AppBundle.running.map(AppBundle.team) ?? "" }
    static var genuine: (_ app: String, _ team: String) -> Bool = { app, team in
        AppBundle.satisfies(app, "\(AppBundle.developerID) and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(AppBundle.info(AppBundle.running, "CFBundleIdentifier"))\" and notarized")
    }
    static var starts: (_ app: String) -> Bool = { app in
        let home = Files.join(NSTemporaryDirectory(), "azarga-update-\(randomHex(4))")
        defer { try? FileManager.default.removeItem(atPath: home) }
        return Sh.run([Files.join(app, "Contents", "MacOS", "studio"), "help"], env: environment().merging(["GAME_STUDIO_HOME": home]) { $1 }, timeout: 60).ok
    }
    static var version: () -> String = { AppBundle.info(AppBundle.running, "CFBundleShortVersionString") }
    static var put: (_ from: String, _ to: String) throws -> Void = { try FileManager.default.moveItem(atPath: $0, toPath: $1) }
    static var system: () -> String = { let v = ProcessInfo.processInfo.operatingSystemVersion; return "\(v.majorVersion).\(v.minorVersion)" }

    static func newer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    /// Why this copy does not look for new versions; nil when it does.
    public static func off() -> String? {
        if !Components.isOn("updates") { return "Updates are switched off on the Components page." }
        return team().isEmpty ? "This copy was built from source. Update it with git pull and studio/app/build_app.sh --install." : nil
    }

    /// The new version that was found: {version, page, …}; nil when there is none for this Mac.
    public static func offer() -> JSON? {
        let found = (try? DB.kvGet("update")) ?? .null
        guard !found["version"].s.isEmpty, newer(found["version"].s, than: version()), !newer(found["minimum"].s, than: system()) else { return nil }
        return found
    }

    /// Looks for a new version and says what it found. The question is a request for one public file; it carries nothing about this Mac or its owner.
    @discardableResult
    public static func check() throws -> String {
        if let off = off() { throw StudioError.value(off) }
        let r = try fetch(note, 20)
        guard r.status == 200, let found = JSON.parse(String(decoding: r.data.prefix(1 << 16), as: UTF8.self)), !found["version"].s.isEmpty else {
            throw StudioError.transport("GitHub did not say which version is the newest (HTTP \(r.status))")
        }
        guard found["url"].s.hasPrefix(releases + "download/"), Rx("^[0-9a-f]{64}$").test(found["sha256"].s) else { throw StudioError.value("the note about the newest version is not one of this project") }
        var kept: JSON = ["checked": .double(now())]
        for key in ["version", "build", "minimum", "sha256", "url", "page"] { kept[key] = J(found[key].s.cut(400)) }
        try DB.kvSet("update", kept)
        if let new = offer() { return "\(AppBundle.name) \(new["version"].s) is there; this is \(version())" }
        return newer(kept["version"].s, than: version()) ? "\(AppBundle.name) \(kept["version"].s) needs macOS \(kept["minimum"].s)" : "\(AppBundle.name) \(version()) is the newest version"
    }

    /// Once a day while the window is open, in the background.
    public static func autoCheck() {
        let due = try? DB.kvChange("update_asked") { asked in
            guard now() - asked["at"].dbl > 86400 else { return false }
            asked["at"] = .double(now())
            return true
        }
        guard due == true else { return }
        let t = Thread { if off() == nil { _ = try? check() } }
        t.name = "studio-update-check"
        t.start()
    }

    /// Puts the new version in the place of this one. Whoever calls it opens the app again.
    public static func install() throws -> String {
        if let off = off() { throw StudioError.value(off) }
        guard let new = offer() else { throw StudioError.value("There is no newer version. `studio update` looks again.") }
        guard !Scheduler.isRunning() else { throw StudioError.value("The studio is working. Update when it has ended, or pause everything first.") }
        let current = AppBundle.installed(), team = team(), folder = Files.join(Config.gsHome(), "updates"), fm = FileManager.default
        guard AppBundle.running == current else { throw StudioError.value("Move \(AppBundle.name) to the Applications folder first.") }
        guard fm.isWritableFile(atPath: (current as NSString).deletingLastPathComponent) else { throw StudioError.value("Your account may not change \((current as NSString).deletingLastPathComponent). Download the new version: \(new["page"].s)") }
        try? fm.removeItem(atPath: folder)
        try Files.mkdir(folder)
        defer { try? fm.removeItem(atPath: folder) }

        let r = try fetch(new["url"].s, 900)
        guard r.status == 200, r.data.count <= most else { throw StudioError.transport("The download failed (HTTP \(r.status)). Nothing was changed.") }
        guard SHA256.hash(data: r.data).map({ String(format: "%02x", $0) }).joined() == new["sha256"].s else { throw StudioError.value("The download is not the file that was announced. Nothing was changed.") }
        let archive = Files.join(folder, "update.zip"), unpacked = Files.join(folder, "new")
        try r.data.write(to: URL(fileURLWithPath: archive))
        guard Sh.run(["/usr/bin/ditto", "-x", "-k", archive, unpacked], timeout: 300).ok, let app = AppBundle.copy(in: unpacked) else { throw StudioError.value("The download holds no app. Nothing was changed.") }
        guard genuine(app, team) else { throw StudioError.value("The new version does not carry the signature of this one. Nothing was changed. Please report it: \(new["page"].s)") }
        // What the signature covers says which version it is; the note could name any.
        let its = AppBundle.info(app, "CFBundleShortVersionString")
        guard newer(its, than: version()) else { throw StudioError.value("The download is version \(its), which is no newer than this one. Nothing was changed.") }
        guard starts(app) else { throw StudioError.runtime("The new version does not start on this Mac. Nothing was changed.") }
        try replace(current, with: app)
        _ = try? DB.audit("app.updated", ["from": J(version()), "to": J(its)])
        return "\(AppBundle.name) \(its) is installed. The version before it is kept with its data: \(Files.join(Restore.dir(), "restore_app.sh")) previous"
    }

    /// First everything that can fail, then two renames. When the second one fails, the old app goes back.
    static func replace(_ current: String, with new: String) throws {
        let fm = FileManager.default, kept = Files.join(Restore.dir(), "previous-app"), coming = kept + ".new"
        let fresh = Files.join((current as NSString).deletingLastPathComponent, ".\(AppBundle.name).new.app")
        for old in [coming, fresh] { try? fm.removeItem(atPath: old) }
        var done = false
        defer { if !done { for half in [coming, fresh] { try? fm.removeItem(atPath: half) } } }
        try Files.mkdir(coming)
        try DB.x("VACUUM INTO ?", Files.join(coming, "studio.db"))
        if let settings = Files.read(Files.join(Config.home(), "config.json")) { try Files.write(Files.join(coming, "config.json"), settings) }
        guard Sh.run(["/usr/bin/ditto", new, fresh], timeout: 300).ok else { throw StudioError.runtime("The new version could not be copied (is the disk full?). Nothing was changed.") }
        Restore.keepScript(from: Files.join(fresh, "Contents", "Resources", "toolkit"))
        try? fm.removeItem(atPath: kept)
        try fm.moveItem(atPath: coming, toPath: kept)
        let before = Files.join(kept, (current as NSString).lastPathComponent)
        try fm.moveItem(atPath: current, toPath: before)
        do { try put(fresh, current) } catch {
            try fm.moveItem(atPath: before, toPath: current)
            throw StudioError.runtime("The new version could not be put in place; the old one is back. \(error.localizedDescription)")
        }
        done = true
    }
}
