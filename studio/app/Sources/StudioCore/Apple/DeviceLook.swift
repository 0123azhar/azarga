// `studio device`: what is on the connected iPhones and iPads, read only. Who asks "why does it fail on this phone?" needs four facts: is the
// device ready, does a Mac show its screen, what files has the app there, and what is in them.
@_spi(Internal) import SwilChainCore
import AppKit
import AVFoundation

enum DeviceLook {
    /// The programs on this Mac that show the screen of a device; replaced in tests.
    nonisolated(unsafe) static var viewers: () -> [String] = {
        let known = ["com.apple.dt.DeviceHub": "Device Hub", "com.apple.ScreenContinuity": "iPhone Mirroring", "com.apple.QuickTimePlayerX": "QuickTime Player"]
        return NSWorkspace.shared.runningApplications.compactMap { a in
            known[a.bundleIdentifier ?? ""] ?? (["DeviceHub", "Device Hub"].contains(a.localizedName ?? "") ? "Device Hub" : nil)
        }.sorted()
    }

    static func command(_ a: CLI.Args, _ o: inout CLI.Out) throws {
        let devices = try Apple.devices(), verb = a.pos.first ?? "list"
        guard verb != "list" else {
            return o.set(!devices.isEmpty, devices.isEmpty ? "no iPhone or iPad is paired with this Mac" : "\(devices.count) device\(devices.count == 1 ? "" : "s")", devices.flatMap(state))
        }
        let ready = devices.filter { $0["available"].truthy && $0["paired"].truthy }
        let mine = try a["device"].map { want in
            let hit = ready.filter { d in ["name", "udid", "core_id", "model", "type"].contains { d[$0].s.lowercased().contains(want.lowercased()) } }
            guard !hit.isEmpty else { throw StudioError.value("no ready device \(want); ready: \(firstNonEmpty(ready.map { $0["name"].s }.joined(separator: ", "), "none"))") }
            return hit
        } ?? ready
        guard let first = mine.first else { throw StudioError.value("no device is ready: \(devices.first.map { DeviceRun.pick([$0], types: [$0["type"].s.lowercased()]).refusal["summary"].s } ?? "none is paired")") }
        guard a.pos.count > 1 else { throw StudioError.value("\(verb) needs the app: its name in the studio or its bundle identifier") }
        let named = try Projects.slug(of: a.pos[1])
        switch verb {
        case "files":
            let app = try bundle(named), filter = a.pos.count > 2 ? a.pos[2] : ""
            var rows: [String] = [], ok = false
            for d in mine {
                guard let c = DeviceData.content(d["udid"].s, app) else { rows.append("\(d["name"].s): the app's files cannot be read (not installed there, from the App Store, or the device is locked)"); continue }
                ok = true
                let files = c.files.filter { filter.isEmpty || $0.key.localizedCaseInsensitiveContains(filter) }.sorted { (c.marks[$0.key].map(changed) ?? "", $0.key) > (c.marks[$1.key].map(changed) ?? "", $1.key) }
                rows.append("\(d["name"].s): \(files.count) files, without caches; the newest first")
                rows += files.prefix(mine.count > 1 ? 9 : 18).map { "  \($0.key)  \($0.value) bytes  \(fmtTime(DeviceRun.date(c.marks[$0.key].map(changed) ?? ""), "MM-dd HH:mm:ss"))" }
            }
            o.set(ok, "files of \(app)", rows)
        case "fetch":
            guard a.pos.count > 2, mine.count == 1 else { throw StudioError.value(a.pos.count > 2 ? "--device says which: \(mine.map { $0["name"].s }.joined(separator: ", "))" : "fetch needs the file, as `studio device files` names it") }
            let app = try bundle(named), from = a.pos[2], dir = a["save"] ?? NSTemporaryDirectory()
            let to = Files.join(dir.hasPrefix("/") ? dir : Files.join(FileManager.default.currentDirectoryPath, dir), (from as NSString).lastPathComponent)
            try FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let r = DeviceData.ctl(["copy", "from"] + DeviceData.container(first["udid"].s, app) + ["--source", from, "--destination", to])
            guard r.0 == 0, Files.exists(to) else { return o.set(false, "\(from) did not come: \(r.1.trimmed.tail(300))") }
            o.set(true, to, describe(to))
        case "crashes":
            let since = Date().timeIntervalSince1970 - 14 * 86400
            var ok = true
            let id = try bundle(named), rows = mine.map { d -> String in
                let udid = d["udid"].s, exe = executable(named) ?? DeviceData.program(udid, id)
                guard let exe else { ok = false; return "\(d["name"].s): nobody can tell: \(id) is not installed there, or the device is locked" }
                guard let all = DeviceRun.crashes(udid, exe: exe, since: since) else { ok = false; return "\(d["name"].s): nobody can tell: its crash reports cannot be read. Is it unlocked and connected?" }
                return "\(d["name"].s): " + (all.first.map { DeviceRun.fetch($0, udid, NSTemporaryDirectory()) }.map { "\($0["signature"].s)  \($0["path"].s)" } ?? "none")
            }
            o.set(ok, "crash reports of \(named), the last 14 days", rows)
        default: throw StudioError.value("device takes files, fetch or crashes; alone it says how the devices stand")
        }
    }

    /// Whether a model ("iPhone16,1") can run Apple's on-device language model (FoundationModels): A17 Pro, M1 or later. nil for a name nobody knows.
    static func languageModel(_ product: String) -> Bool? {
        guard let m = Rx("^(iPhone|iPad)(\\d{1,4}),(\\d{1,4})$").first(product), let major = Int(m[2]), let minor = Int(m[3]) else { return nil }
        if m[1] == "iPhone" || major >= 16 { return major >= 16 }
        switch major {
        case 13: return (4...11).contains(minor) || (16...17).contains(minor)     // iPad Pro and Air with M1
        case 14: return minor >= 3                                                // 14,1 and 14,2 are the iPad mini with A15
        case 15: return minor <= 6                                                // 15,7 and 15,8 are the iPad with A16
        default: return false
        }
    }

    /// One device: whether work can run on it, what its hardware cannot do, and whether something takes its microphone and camera.
    private static func state(_ d: JSON) -> [String] {
        let pick = DeviceRun.pick([d], types: [d["type"].s.lowercased()]), sim = !((try? DB.kvGet("sim_devices")) ?? .null).isNull
        var out = ["\(d["name"].s): \(d["model"].s), OS \(d["os"].s), \(d["transport"].s), \(pick.device == nil ? "not ready: \(pick.refusal["summary"].s)" : "ready")"]
        if languageModel(d["product"].s) == false { out.append("  cannot run Apple's on-device language model (FoundationModels): an app needs another way there") }
        if DeviceRun.shown([d], types: [d["type"].s.lowercased()], sim ? { $0["displays"].arr } : DeviceRun.displays) != nil {
            let who = viewers()
            out.append("  its screen is shown on a Mac\(who.isEmpty ? "" : " (open on this one: \(who.joined(separator: ", ")))"): apps on it record silence and black pictures, without an error. End that view first")
        }
        return out
    }

    private static func changed(_ mark: String) -> String { mark.split(separator: " ").last.map(String.init) ?? "" }
    private static func bundle(_ app: String) throws -> String {
        if let p = try DB.project(app) {
            guard !p["bundle_id"].s.isEmpty else { throw StudioError.value("\(app) has no bundle identifier yet") }
            return p["bundle_id"].s
        }
        guard app.contains(".") else { throw StudioError.value("no app \(app) in the studio; a bundle identifier works, too") }
        return app
    }
    /// Crash reports are named after the program, which the last build of an app of the studio knows.
    private static func executable(_ app: String) -> String? {
        for platform in ["ios-device", "ios-sim"] {
            let name = DeviceRun.plistValue(Files.join(Apple.appPath(app, platform), "Info.plist"), "CFBundleExecutable")
            if !name.isEmpty { return name }
        }
        return nil
    }

    // MARK: What is in a file

    /// A few lines on what a fetched file holds: how long and how loud a sound is, the keys of a settings file, the size of a picture, the start of a text.
    static func describe(_ path: String) -> [String] {
        if Files.isDir(path) { return Files.ls(path).sorted().flatMap { n in ["\(n):"] + describe(Files.join(path, n)).map { "  " + $0 } } }
        let data = FileManager.default.contents(atPath: path) ?? Data(), type = (path as NSString).pathExtension.lowercased()
        if ["m4a", "caf", "wav", "aiff", "aif", "mp3", "aac"].contains(type) { return [sound(path)] }
        if type == "plist", let all = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            return all.sorted { $0.key < $1.key }.map { k, v in
                let safe = DB.redact(json(v), key: k)                        // by the names, too: a password looks like any other word
                return "\(k) = " + (safe.str ?? safe.dump()).split(whereSeparator: \.isWhitespace).joined(separator: " ").cut(400)
            }
        }
        if let rep = NSBitmapImageRep(data: data) { return ["picture, \(rep.pixelsWide)x\(rep.pixelsHigh)"] }
        if data.count < 1_000_000, let all = String(data: data, encoding: .utf8).flatMap({ JSON.parse($0) }), !all.obj.isEmpty || !all.arr.isEmpty {
            return ["\(data.count) bytes of JSON", DB.redact(all).dump().cut(2000)]
        }
        // The cut can fall into a character of several bytes.
        guard let text = (0...3).lazy.compactMap({ String(data: data.prefix(4000).dropLast(data.count > 4000 ? $0 : 0), encoding: .utf8) }).first, !text.contains("\0") else { return ["\(data.count) bytes, no text"] }
        return ["\(data.count) bytes"] + DB.redact(text).lines.prefix(12).map { $0.cut(300) }
    }

    private static func json(_ v: Any) -> JSON {
        switch v {
        case let d as Data: return String(data: d, encoding: .utf8).map { JSON.parse($0) ?? .string($0) } ?? .string("\(d.count) bytes")
        case let d as [String: Any]: return .object(d.mapValues(json))
        case let a as [Any]: return .array(a.map(json))
        case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : CFNumberIsFloatType(n) ? .double(n.doubleValue) : .int(n.intValue)
        default: return .string("\(v)")
        }
    }

    /// "7.0 s, loudest -12 dB": a take that nobody hears has a length, too.
    static func sound(_ path: String) -> String {
        guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: path)), let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 1 << 16) else { return "no sound that can be opened: the file is empty or was not finished" }
        var top: Float = 0
        while (try? f.read(into: b)) != nil, b.frameLength > 0, let all = b.floatChannelData {
            for c in 0..<Int(f.processingFormat.channelCount) { for i in 0..<Int(b.frameLength) { top = max(top, abs(all[c][i])) } }
        }
        let long = String(format: "%.2f s", Double(f.length) / f.processingFormat.sampleRate), db = 20 * log10(Double(max(top, 1e-8)))
        return "sound, \(long), " + (db < -50 ? "silent (loudest \(Int(db)) dB)" : "loudest \(Int(db)) dB")
    }
}
