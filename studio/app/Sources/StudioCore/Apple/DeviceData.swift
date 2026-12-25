// Tests on an iPhone or iPad run inside the app, on the data that the owner has in it: two of them emptied a list of alarms and saved it. So the
// studio copies the data to the Mac before such tests and puts it back after them, and without a copy no tests run there. An app that was not on
// the device is removed again.
//
// Right after the tests the data goes back at once. Later (the device went away, or the studio ended) its owner may have used the app, so then
// it goes back only when nobody has, or when a return that was cut off had emptied the app. Otherwise the copy is set aside, and the owner hears
// where it is. Nothing on the device is written over that is not on the Mac, unless the tests are known to have made it.
//
// The system remembers an app's settings while the file changes underneath. It reads the file again when the app is installed once more, which
// gives its data another folder (tried on an iPad). Kept is what the app has in Documents and Library, without caches. Not covered: app groups,
// the keychain, and what the tests have asked the system for, such as a notification.
@_spi(Internal) import SwilChainCore
import Foundation

enum DeviceData {
    /// Runs `devicectl device …`; replaced in tests.
    nonisolated(unsafe) static var ctl: ([String]) -> (Int32, String) = { Apple.sh(["xcrun", "devicectl", "device"] + $0, timeout: 600) }
    /// How long the system may take to write the last settings of an app that has ended.
    nonisolated(unsafe) static var settle = 2.0
    nonisolated(unsafe) private static var nextTry = 0.0
    private static let passing: Set<String> = ["Caches", "SplashBoard", "Saved Application State"]
    private static let busy = "Other tests are using this app on the device now. Try again when they are over"

    /// Why no tests can run on the device. `buildOnly`: the owner need not do anything, the app can be built and launched there instead.
    struct Refused: Error, CustomStringConvertible { let description: String; var buildOnly = false }

    static func home() -> String { Files.join(Config.gsHome(), "studio", "device-data") }
    /// The copies that are in use or have to go back.
    private static func copies() -> [String] { Files.ls(home()).filter { !$0.hasPrefix("aside-") && $0 != "locks" } }

    /// Whoever makes, uses or puts back the copy of an app on a device holds this: the scheduler, the window and each agent's tools are processes
    /// of their own. The system lets go of it when the process ends, however it ends.
    final class Hold {
        private let fd: Int32
        private init(_ fd: Int32) { self.fd = fd }
        deinit { close(fd) }

        static func take(_ entry: String) -> Hold? {
            let dir = Files.join(home(), "locks")
            try? Files.mkdir(dir)
            let fd = open(Files.join(dir, entry), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return nil }
            let hold = Hold(fd)
            return flock(fd, LOCK_EX | LOCK_NB) == 0 ? hold : nil
        }
    }

    // -------------------------------------------------- what is on the device
    static func json(_ args: [String]) -> JSON? {
        let out = Files.join(NSTemporaryDirectory(), "devicectl-\(randomHex(6)).json")
        defer { try? FileManager.default.removeItem(atPath: out) }
        guard ctl(args + ["--json-output", out]).0 == 0 else { return nil }
        return JSON.parse(Files.read(out) ?? "")?["result"]
    }
    static func container(_ udid: String, _ bundle: String) -> [String] { ["--device", udid, "--domain-type", "appDataContainer", "--domain-identifier", bundle] }

    /// The app as the device lists it. Without `--include-all-apps` one from the App Store or TestFlight is missing there. nil: nobody can tell.
    private static func find(_ udid: String, _ bundle: String) -> (there: Bool, readable: Bool, url: String)? {
        guard let apps = json(["info", "apps", "--device", udid, "--bundle-id", bundle, "--include-all-apps"])?["apps"].arr else { return nil }
        return (!apps.isEmpty, apps.first?["containerAccessible"] != .bool(false), apps.first?["url"].s ?? "")
    }

    /// The name of an installed app's program: "Shop" of ".../Shop.app". nil: it is not there, or nobody can tell.
    static func program(_ udid: String, _ bundle: String) -> String? {
        find(udid, bundle).flatMap { a in URL(string: a.url).map { $0.deletingPathExtension().lastPathComponent } }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// End the app, so that nothing changes its files and all it knows is in them. Whether it has ended.
    @discardableResult
    static func stop(_ udid: String, _ bundle: String) -> Bool {
        guard let app = find(udid, bundle) else { return false }
        if app.url.isEmpty { return true }
        for how in [[], ["--kill"], nil] as [[String]?] {
            guard let all = json(["info", "processes", "--device", udid])?["runningProcesses"].arr else { return false }
            let mine = all.filter { $0["executable"].s.hasPrefix(app.url) }
            if mine.isEmpty { Thread.sleep(forTimeInterval: settle); return true }
            for p in mine { if let how { _ = ctl(["process", "terminate", "--device", udid, "--pid", String(p["processIdentifier"].int), "--wait-timeout", "10"] + how) } }
        }
        return false
    }

    /// The folder (or file) that is copied for a path in the app's container; nil for what the system can make again.
    static func root(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        if parts.first == "Documents" { return "Documents" }
        return parts.first == "Library" && parts.count > 1 && !passing.contains(parts[1]) ? "Library/" + parts[1] : nil
    }
    struct Content {
        var files: [String: Int] = [:], folders: [String] = []
        /// Size and time of every file and folder: with the same marks nobody has written anything.
        var marks: [String: String] = [:]
        /// The last change, by the device's clock.
        var last = 0.0
    }
    static func content(_ udid: String, _ bundle: String) -> Content? {
        guard let all = json(["info", "files"] + container(udid, bundle))?["files"].arr else { return nil }
        var c = Content()
        for f in all where !f["resources"]["isSymbolicLink"].truthy {
            let path = f["relativePath"].s, of = f["metadata"], folder = f["resources"]["isDirectory"].truthy
            guard root(path) != nil else { continue }
            if folder { c.folders.append(path) } else { c.files[path] = of["size"].int }
            c.marks[path] = (folder ? "" : "\(of["size"].int) ") + of["lastModDate"].s
            c.last = max(c.last, DeviceRun.date(of["lastModDate"].s) ?? .infinity)
        }
        return c
    }
    /// Whether all of these files are in `dir`.
    private static func whole(_ files: [String: Int], _ dir: String) -> Bool {
        files.allSatisfy { ((try? FileManager.default.attributesOfItem(atPath: Files.join(dir, $0.key))[.size]) as? Int) == $0.value }
    }
    /// Copy these files of the app to `dir`. Whether all of them have arrived.
    private static func fetch(_ udid: String, _ bundle: String, _ files: [String: Int], to dir: String) -> Bool {
        for r in Set(files.keys.compactMap(root)).sorted() {
            let to = Files.join(dir, r)
            try? FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            guard ctl(["copy", "from"] + container(udid, bundle) + ["--source", r, "--destination", to]).0 == 0 else { return false }
        }
        return whole(files, dir)
    }

    // -------------------------------------------------- before the tests
    final class Kept {
        let udid: String, bundle: String, name: String, project: String, folder: String, installed: Bool, content: Content, ts: Double
        /// The build that the tests ran in, and their log: when the studio ended during the tests, its last line tells the time.
        let built: String, log: String
        /// Whether tests ran, when they were over and what they had left. nil where nobody could see it.
        fileprivate(set) var ran: Bool?, ended: Double?, after: [String: String]?
        /// The app has been emptied for the return of its data, or was about to be. Then the data was `back`, and only the app has to be installed again.
        fileprivate(set) var emptied = false, back = false
        var hold: Hold?

        var data: String { Files.join(folder, "data") }
        var app: String { Files.exists(built) ? built : Apple.appPath(project, "ios-device") }

        init(_ d: JSON, _ bundle: String, _ project: String, _ folder: String, installed: Bool, _ content: Content, built: String, log: String, _ hold: Hold) {
            (udid, name, self.bundle, self.project, self.folder, self.installed) = (d["udid"].s, d["name"].s, bundle, project, folder, installed)
            (self.content, ts, self.built, self.log, self.hold) = (content, now(), built, log, hold)
        }
        fileprivate init?(_ folder: String, _ hold: Hold) {
            guard let j = JSON.parse(Files.read(Files.join(folder, "kept.json")) ?? "") else { return nil }
            (udid, bundle, name, project, self.folder, installed) = (j["udid"].s, j["bundle"].s, j["name"].s, j["project"].s, folder, j["installed"].truthy)
            content = Content(files: j["files"].obj.mapValues(\.int), marks: j["before"].obj.mapValues(\.s))
            (ts, built, log, self.hold) = (j["ts"].dbl, j["built"].s, j["log"].s, hold)
            (ran, ended, emptied, back) = (j["ran"].isNull ? nil : j["ran"].truthy, j["ended"].optDbl, j["emptied"].truthy, j["back"].truthy)
            after = j["after"].isNull ? nil : j["after"].obj.mapValues(\.s)
        }
        fileprivate func store() throws {
            let j: JSON = ["udid": J(udid), "bundle": J(bundle), "name": J(name), "project": J(project), "installed": .bool(installed), "ts": .double(ts), "built": J(built), "log": J(log),
                           "files": .object(content.files.mapValues { .int($0) }), "before": .object(content.marks.mapValues { .string($0) }), "ran": ran.map { .bool($0) } ?? .null,
                           "ended": ended.map { .double($0) } ?? .null, "after": after.map { .object($0.mapValues { .string($0) }) } ?? .null, "emptied": .bool(emptied), "back": .bool(back)]
            try Files.write(Files.join(folder, "kept.json"), j.dump())
        }
        fileprivate func drop() { try? FileManager.default.removeItem(atPath: folder) }
        fileprivate var stays: String {
            ran == false ? DeviceData.unlock(name)
                : "The app's data on \(name) could not be put back after the tests. Unlock \(name) and keep it on a cable: the studio tries again. Until then the copy is in \(folder)"
        }
    }
    private static func unlock(_ name: String) -> String {
        "Unlock \(name) and keep it on a cable: the studio could not make a safe copy of the app's data there, so it ran no tests on it"
    }

    /// Run tests in the app `built` on a device, and give the owner's data back after them. `tests` tells whether any have run. Throws `Refused`.
    static func spared<T>(_ d: JSON, _ bundle: String, _ project: String, _ workId: Int?, built: String = "", log: String = "", tests: () -> (T, ran: Bool)) throws -> (T, problem: String?) {
        let kept = try keep(d, bundle, project, built: built, log: log)
        if let workId, !kept.content.files.isEmpty { Activity.append(workId, "📱 the app's data on \(kept.name) is copied, and goes back after the tests") }
        let (result, ran) = tests(), problem = kept.putBack(ran: ran)
        if let problem {
            if let workId { Activity.append(workId, "⚠️ " + problem) }
            _ = try? Notify.send(project, "Test data is left on \(kept.name)", problem)
        }
        return (result, problem)
    }

    /// Copy the app's data to the Mac. Throws `Refused` when that is not possible.
    static func keep(_ d: JSON, _ bundle: String, _ project: String, built: String = "", log: String = "") throws -> Kept {
        let udid = d["udid"].s, name = d["name"].s, entry = "\(udid)-\(bundle)", folder = Files.join(home(), entry)
        guard let hold = Hold.take(entry) else { throw Refused(description: busy) }
        if let left = goBack(entry, hold) { throw Refused(description: left) }
        let locked = Refused(description: unlock(name))
        guard let app = find(udid, bundle) else { throw locked }
        guard app.readable else {
            throw Refused(description: "The app on \(name) is from the App Store or TestFlight. The studio cannot copy its data, so it ran no tests on it. Connect another device, "
                + "or delete the app there yourself if you do not need its data")
        }
        for _ in 0..<3 {
            guard !app.there || stop(udid, bundle), let content = app.there ? content(udid, bundle) : Content() else { throw locked }
            let size = content.files.values.reduce(0, +), limit = (Config.get("proof.device_data_mb").optDbl ?? 300) * 1_000_000
            if Double(size) > limit {
                throw Refused(description: "The app has \(size / 1_000_000) MB of data on \(name), too much to copy before each test run (proof.device_data_mb is \(Int(limit / 1_000_000))): "
                    + "no tests ran on it. Build, install and launch the app there instead", buildOnly: true)
            }
            let kept = Kept(d, bundle, project, folder, installed: app.there, content, built: built, log: log, hold)
            do {
                let whole = fetch(udid, bundle, content.files, to: kept.data)
                if app.there, self.content(udid, bundle)?.marks != content.marks { kept.drop(); continue }         // it has changed under the copy
                guard whole else { throw locked }
                for f in ["Documents", "Library/Preferences"] + content.folders { try Files.mkdir(Files.join(kept.data, f)) }
                try kept.store()
            } catch { kept.drop(); throw error }
            return kept
        }
        throw Refused(description: "The app on \(name) changed its data each time while the studio copied it, so no tests ran on it. Close the app there and try again")
    }

    // -------------------------------------------------- after them
    /// Put back copies that a run which was cut off, or a device that went away, has left: all, or that of one app on one device. Returns why the
    /// app cannot be used on the device now.
    @discardableResult
    static func resume(_ udid: String? = nil, _ bundle: String? = nil) -> String? {
        var left: String?
        let one = udid.flatMap { u in bundle.map { ["\(u)-\($0)"] } }
        for entry in one ?? copies() {
            guard let hold = Hold.take(entry) else { left = busy; continue }
            left = goBack(entry, hold) ?? left
        }
        return left
    }

    /// For the scheduler's rounds: finish in the background what was left, now and every ten minutes until it is done.
    static func resumeSoon() {
        guard now() > nextTry, !copies().isEmpty else { return }
        nextTry = now() + 600
        Thread.detachNewThread { resume() }
    }

    private static func goBack(_ entry: String, _ hold: Hold) -> String? {
        let folder = Files.join(home(), entry)
        guard Files.exists(folder) else { return nil }
        guard let k = Kept(folder, hold) else {
            if !Files.exists(Files.join(folder, "kept.json")) {          // the copy was cut off: its tests had not begun
                try? FileManager.default.removeItem(atPath: folder)
                return nil
            }
            let to = aside(entry)                                        // it can be all that is left of the data
            guard (try? FileManager.default.moveItem(atPath: folder, toPath: to)) != nil else { return "The studio cannot read \(folder), a copy of the app's data. Move that folder away" }
            _ = try? Notify.send(nil, "Test data may be left on a device", "The studio cannot read what it had noted about a copy of an app's data, so it has put nothing back. The copy is in \(to)")
            return nil
        }
        // xcodebuild outlives a studio that was killed, and starts the app again for its next test.
        let products = Files.join(Config.artifacts(k.project), "DerivedData-ios-device")
        if Sh.run(["ps", "-axww", "-o", "command="]).out.lines.contains(where: { $0.contains("test-without-building") && $0.contains(products) }) { return busy }
        guard let app = find(k.udid, k.bundle) else { return k.stays }
        guard app.there, app.readable else { return setAside(k) }        // its owner has removed it, or has it from the App Store by now
        if k.back {                                                      // from then on it is its owner's
            guard content(k.udid, k.bundle) != nil else { return k.stays }
            guard same(k) else { return setAside(k) }
            guard install(k) else { return k.stays }
            k.drop()
            return nil
        }
        var now = Content()
        for ended in [false, true] {                                     // whoever uses the app now is not interrupted
            guard !ended || stop(k.udid, k.bundle), let there = content(k.udid, k.bundle) else { return k.stays }
            now = there
            if emptied(k, there) { continue }
            if k.installed, there.marks == k.content.marks { k.drop(); return nil }
            if k.ran == false || used(k, there) { return setAside(k) }
        }
        return now.marks == k.after || saved(k, now) ? k.finish() : k.stays
    }

    /// Whether a return has emptied the app before it was cut off. If it was cut off sooner, all that the tests had left is still there, or, when
    /// the owner has deleted something since, a part of it that only the tests had made.
    private static func emptied(_ k: Kept, _ there: Content) -> Bool {
        guard k.emptied, let after = k.after else { return k.emptied }
        return !after.keys.allSatisfy { there.marks[$0] != nil } && !after.contains { there.marks[$0.key] == $0.value && k.content.marks[$0.key] != $0.value }
    }

    /// Whether anything was written in the app after its tests: by what they had left, or by the time of the last change. The system may write
    /// for a moment after the end of the tests, and tests of a studio that was killed go on until they have something to say.
    private static func used(_ k: Kept, _ there: Content) -> Bool {
        if let after = k.after { return there.marks != after }
        let line = (try? FileManager.default.attributesOfItem(atPath: k.log)[.modificationDate] as? Date)?.timeIntervalSince1970
        return there.last > (k.ended.map { $0 + 5 } ?? line.map { $0 + 60 } ?? 0)
    }

    private static func aside(_ entry: String) -> String { Files.join(home(), "aside-\(fmtTime(now(), "yyyyMMdd-HHmmss"))-\(randomHex(3))-\(entry)") }
    private static func aside(_ k: Kept) -> String { aside("\(k.udid)-\(k.bundle)") }

    /// The app keeps what it has now, and the copy stays on the Mac.
    private static func setAside(_ k: Kept) -> String? {
        if !k.installed { k.drop(); return nil }                         // there was no data, and the app is its owner's now
        let to = aside(k)
        guard (try? FileManager.default.moveItem(atPath: k.folder, toPath: to)) != nil else { return k.stays }
        _ = try? Notify.send(k.project, "Test data may be left on \(k.name)", "The data of \(k.bundle) on \(k.name) was not put back after tests, because the app has been used or removed since. "
            + "It may show data of the tests. What it had before them is in \(to)")
        return nil
    }

    /// Nobody can say who made what the app has now, so it is kept on the Mac before the copy goes back. Once: the next try finds the same.
    private static func saved(_ k: Kept, _ there: Content) -> Bool {
        let to = aside(k), data = Files.join(to, "data")
        guard fetch(k.udid, k.bundle, there.files, to: data) else { try? FileManager.default.removeItem(atPath: to); return false }
        k.after = there.marks
        try? k.store()
        if there.files.keys.allSatisfy({ FileManager.default.contentsEqual(atPath: Files.join(data, $0), andPath: Files.join(k.data, $0)) }) {
            try? FileManager.default.removeItem(atPath: to)              // nothing but what goes back anyway
        } else {
            _ = try? Notify.send(k.project, "The app's data on \(k.name) goes back", "Tests of \(k.bundle) on \(k.name) were cut off. "
                + (k.installed ? "It gets back what it had before them." : "It was not there before them and is removed again.") + " What it had until now is in \(to)")
        }
        return true
    }
    private static func files(_ k: Kept) -> [String: Int]? { content(k.udid, k.bundle)?.files }
}

extension DeviceData.Kept {
    /// Make the device what it was. `ran`: whether any test has. Without one nothing is written there. Returns what went wrong.
    func putBack(ran: Bool) -> String? {
        defer { hold = nil }
        DeviceData.stop(udid, bundle)
        let there = DeviceData.content(udid, bundle)
        (self.ran, ended, after) = (ran, now(), there?.marks)
        try? store()
        if installed, there?.marks == content.marks { drop(); return nil }
        if !ran { return there == nil && installed ? nil : DeviceData.setAside(self) }           // a device that is locked is asked again later
        return finish()
    }

    fileprivate func finish() -> String? {
        for _ in 0..<2 where installed ? DeviceData.restore(self) : DeviceData.remove(self) { drop(); return nil }
        return stays
    }
}

extension DeviceData {
    /// Whether the app has exactly the files that were kept.
    private static func same(_ k: Kept) -> Bool {
        guard let there = files(k), there == k.content.files else { return false }
        let dir = Files.join(NSTemporaryDirectory(), "device-\(randomHex(6))")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        return fetch(k.udid, k.bundle, there, to: dir)
            && there.keys.allSatisfy { FileManager.default.contentsEqual(atPath: Files.join(dir, $0), andPath: Files.join(k.data, $0)) }
    }
    fileprivate static func remove(_ k: Kept) -> Bool {
        guard let app = find(k.udid, k.bundle) else { return false }
        return !app.there || !app.readable || ctl(["uninstall", "app", "--device", k.udid, k.bundle]).0 == 0
    }
    private static func install(_ k: Kept) -> Bool { !k.app.isEmpty && ctl(["install", "app", "--device", k.udid, k.app]).0 == 0 }

    /// Everything at once: `--remove-existing-content` empties all of the app's folders, whatever the destination is, so a folder at a time
    /// would leave only the last one (seen on an iPad). What was not kept, the caches, is gone with it, and the app makes it again.
    fileprivate static func restore(_ k: Kept) -> Bool {
        guard whole(k.content.files, k.data), !k.app.isEmpty, files(k) != nil || install(k), let there = content(k.udid, k.bundle) else { return false }     // a locked device still installs
        k.after = k.after ?? there.marks
        k.emptied = true
        guard (try? k.store()) != nil else { return false }              // a return that is cut off now must be known for one
        if ctl(["copy", "to"] + container(k.udid, k.bundle) + ["--source", k.data, "--destination", "/", "--remove-existing-content", "true"]).0 == 0 {
            k.back = true
            try? k.store()
            return install(k) && same(k)
        }
        if let after = k.after, content(k.udid, k.bundle)?.marks == after {                     // it had not begun
            k.emptied = false
            try? k.store()
        }
        return false
    }
}
