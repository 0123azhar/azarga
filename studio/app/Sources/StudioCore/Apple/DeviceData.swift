// Tests on an iPhone or iPad run inside the app, on the data that the owner has in it: two of them emptied a list of alarms and saved it. So the
// studio copies the data to the Mac before such tests and puts it back after them, and without a copy no tests run there. An app that was not on
// the device is removed again.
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
    /// After a run that was cut off the data goes back by itself for so many seconds. Later, the owner may have entered something new.
    static let fresh = 3600.0
    /// One at a time puts data back: the scheduler's round and the run that wants the device next.
    private static let lock = NSRecursiveLock()
    nonisolated(unsafe) private static var nextTry = 0.0
    private static let passing: Set<String> = ["Caches", "SplashBoard", "Saved Application State"]

    /// Why no tests can run on the device.
    struct Refused: Error, CustomStringConvertible { let description: String, tooLarge: Bool }

    static func home() -> String { Files.join(Config.gsHome(), "studio", "device-data") }

    // -------------------------------------------------- what is on the device
    private static func json(_ args: [String]) -> JSON? {
        let out = Files.join(NSTemporaryDirectory(), "devicectl-\(randomHex(6)).json")
        defer { try? FileManager.default.removeItem(atPath: out) }
        guard ctl(args + ["--json-output", out]).0 == 0 else { return nil }
        return JSON.parse(Files.read(out) ?? "")?["result"]
    }
    private static func container(_ udid: String, _ bundle: String) -> [String] { ["--device", udid, "--domain-type", "appDataContainer", "--domain-identifier", bundle] }

    /// The folder (or file) that is copied for a path in the app's container; nil for what the system can make again.
    static func root(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        if parts.first == "Documents" { return "Documents" }
        return parts.first == "Library" && parts.count > 1 && !passing.contains(parts[1]) ? "Library/" + parts[1] : nil
    }
    /// The app's files by path, with their sizes, and its folders.
    private static func content(_ udid: String, _ bundle: String) -> (files: [String: Int], folders: [String])? {
        guard let all = json(["info", "files"] + container(udid, bundle))?["files"].arr.filter({ !$0["resources"]["isSymbolicLink"].truthy && root($0["relativePath"].s) != nil }) else { return nil }
        let files = all.filter { !$0["resources"]["isDirectory"].truthy }.map { ($0["relativePath"].s, $0["metadata"]["size"].int) }
        return (Dictionary(files) { a, _ in a }, all.filter { $0["resources"]["isDirectory"].truthy }.map { $0["relativePath"].s })
    }
    private static func files(_ udid: String, _ bundle: String) -> [String: Int]? { content(udid, bundle)?.files }
    /// Whether all of these files are in `dir`.
    private static func whole(_ files: [String: Int], _ dir: String) -> Bool {
        files.allSatisfy { ((try? FileManager.default.attributesOfItem(atPath: Files.join(dir, $0.key))[.size]) as? Int) == $0.value }
    }
    /// Copy these folders of the app to `dir`. Whether all of their files have arrived.
    private static func fetch(_ udid: String, _ bundle: String, _ files: [String: Int], to dir: String) -> Bool {
        for r in Set(files.keys.compactMap(root)).sorted() {
            let to = Files.join(dir, r)
            try? FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            guard ctl(["copy", "from"] + container(udid, bundle) + ["--source", r, "--destination", to]).0 == 0 else { return false }
        }
        return whole(files, dir)
    }

    // -------------------------------------------------- before the tests
    struct Kept {
        let udid: String, bundle: String, name: String, project: String, folder: String, installed: Bool, files: [String: Int], ts: Double
        var data: String { Files.join(folder, "data") }
        /// The build that is on the device since the tests.
        var app: String { Apple.appPath(project, "ios-device") }

        /// `busy`: this process still needs the copy, and nobody else touches it.
        func store(busy: Bool) throws {
            var j: JSON = ["udid": J(udid), "bundle": J(bundle), "name": J(name), "project": J(project), "installed": .bool(installed), "files": .object(files.mapValues { .int($0) }), "ts": .double(ts)]
            if busy { StoredProcess.remember(ProcessInfo.processInfo.processIdentifier, in: &j) }
            try Files.write(Files.join(folder, "kept.json"), j.dump())
        }
    }

    /// Run tests in the app on a device, and give the owner's data back after them. `tests` tells whether any have run. Throws `Refused`.
    static func spared<T>(_ d: JSON, _ bundle: String, _ project: String, _ workId: Int?, tests: () -> (T, ran: Bool)) throws -> (T, problem: String?) {
        let kept = try keep(d, bundle, project)
        if let workId, !kept.files.isEmpty { Activity.append(workId, "📱 the app's data on \(kept.name) is copied, and goes back after the tests") }
        let (result, ran) = tests(), problem = kept.putBack(ran: ran)
        if let problem {
            if let workId { Activity.append(workId, "⚠️ " + problem) }
            _ = try? Notify.send(project, "Test data is left on \(kept.name)", problem)
        }
        return (result, problem)
    }

    /// Copy the app's data to the Mac. Throws `Refused` when that is not possible.
    static func keep(_ d: JSON, _ bundle: String, _ project: String) throws -> Kept {
        let udid = d["udid"].s, name = d["name"].s, folder = Files.join(home(), "\(udid)-\(bundle)")
        if let left = resume(udid, bundle) { throw Refused(description: left, tooLarge: false) }
        let locked = Refused(description: "Unlock \(name) and keep it on a cable: the studio could not make a safe copy of the app's data there, so it ran no tests on it", tooLarge: false)
        guard let apps = json(["info", "apps", "--device", udid, "--bundle-id", bundle]) else { throw locked }
        let installed = !apps["apps"].arr.isEmpty
        guard let (files, folders) = installed ? content(udid, bundle) : ([:], []) else { throw locked }
        let size = files.values.reduce(0, +), limit = (Config.get("proof.device_data_mb").optDbl ?? 300) * 1_000_000
        if Double(size) > limit {
            throw Refused(description: "The app has \(size / 1_000_000) MB of data on \(name), too much to copy before each test run (proof.device_data_mb is \(Int(limit / 1_000_000))): "
                + "no tests ran on it. Build, install and launch the app there instead", tooLarge: true)
        }
        let kept = Kept(udid: udid, bundle: bundle, name: name, project: project, folder: folder, installed: installed, files: files, ts: now())
        guard fetch(udid, bundle, files, to: kept.data) else {
            try? FileManager.default.removeItem(atPath: folder)
            throw locked
        }
        for f in ["Documents", "Library/Preferences"] + folders { try FileManager.default.createDirectory(atPath: Files.join(kept.data, f), withIntermediateDirectories: true) }
        try kept.store(busy: true)
        return kept
    }

    // -------------------------------------------------- after them
    /// Put back copies that a run which was cut off, or a device that went away, has left: all, or that of one app on one device. One that is
    /// old is set aside, and the owner hears of it. Returns why the app cannot be used on the device now.
    @discardableResult
    static func resume(_ udid: String? = nil, _ bundle: String? = nil) -> String? {
        lock.withLock {
            var left: String?
            for entry in Files.ls(home()) where !entry.hasPrefix("aside-") {
                let folder = Files.join(home(), entry)
                if let udid, let bundle, entry != "\(udid)-\(bundle)" { continue }
                guard let j = JSON.parse(Files.read(Files.join(folder, "kept.json")) ?? "") else {            // the copy was cut off: its tests had not begun
                    if udid != nil { try? FileManager.default.removeItem(atPath: folder) }                   // else another process may be making it now
                    continue
                }
                let kept = Kept(udid: j["udid"].s, bundle: j["bundle"].s, name: j["name"].s, project: j["project"].s, folder: folder, installed: j["installed"].truthy,
                                files: j["files"].obj.mapValues(\.int), ts: j["ts"].dbl)
                if StoredProcess.running(j) != nil { left = "Other tests are using \(kept.bundle) on \(kept.name) now. Try again when they are over"; continue }
                if now() - kept.ts < fresh {
                    try? kept.store(busy: true)
                    left = kept.putBack(ran: true) ?? left
                    continue
                }
                let aside = Files.join(home(), "aside-\(fmtTime(kept.ts, "yyyyMMdd-HHmmss"))-\(entry)")
                guard (try? FileManager.default.moveItem(atPath: folder, toPath: aside)) != nil else { continue }
                _ = try? Notify.send(kept.project, "Test data may be left on \(kept.name)", "A test run on \(kept.name) was cut off, so \(kept.bundle) may show data of the tests there. "
                    + "What it had before is in \(aside). It was not put back by itself, because you may have used the app since.")
            }
            return left
        }
    }

    /// For the scheduler's rounds: finish in the background what was left, now and every ten minutes until it is done.
    static func resumeSoon() {
        guard now() > nextTry, Files.ls(home()).contains(where: { !$0.hasPrefix("aside-") }) else { return }
        nextTry = now() + 600
        Thread.detachNewThread { resume() }
    }
}

extension DeviceData.Kept {
    /// Make the device what it was. `ran`: whether any test has. Returns what went wrong.
    func putBack(ran: Bool) -> String? {
        Thread.sleep(forTimeInterval: DeviceData.settle)
        for _ in 0..<2 where (!ran && DeviceData.same(self)) || (installed ? DeviceData.restore(self) : DeviceData.remove(self)) {
            try? FileManager.default.removeItem(atPath: folder)
            return nil
        }
        try? store(busy: false)
        return "The app's data on \(name) could not be put back after the tests. Unlock \(name) and keep it on a cable: the studio tries again. Until then the copy is in \(folder)"
    }
}

extension DeviceData {
    /// Whether the app is not there, as before, or has exactly the files that were kept.
    fileprivate static func same(_ k: Kept) -> Bool {
        if !k.installed { return json(["info", "apps", "--device", k.udid, "--bundle-id", k.bundle])?["apps"].arr.isEmpty ?? false }
        guard let there = files(k.udid, k.bundle), there == k.files else { return false }
        let dir = Files.join(NSTemporaryDirectory(), "device-\(randomHex(6))")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        return fetch(k.udid, k.bundle, there, to: dir)
            && k.files.keys.allSatisfy { FileManager.default.contentsEqual(atPath: Files.join(dir, $0), andPath: Files.join(k.data, $0)) }
    }
    fileprivate static func remove(_ k: Kept) -> Bool { same(k) || ctl(["uninstall", "app", "--device", k.udid, k.bundle]).0 == 0 }
    private static func install(_ k: Kept) -> Bool { !k.app.isEmpty && ctl(["install", "app", "--device", k.udid, k.app]).0 == 0 }

    /// Everything at once: `--remove-existing-content` empties all of the app's folders, whatever the destination is, so a folder at a time
    /// would leave only the last one (seen on an iPad). What was not kept, the caches, is gone with it, and the app makes it again.
    fileprivate static func restore(_ k: Kept) -> Bool {
        guard whole(k.files, k.data), files(k.udid, k.bundle) != nil || install(k) else { return false }
        return ctl(["copy", "to"] + container(k.udid, k.bundle) + ["--source", k.data, "--destination", "/", "--remove-existing-content", "true"]).0 == 0 && install(k) && same(k)
    }
}
