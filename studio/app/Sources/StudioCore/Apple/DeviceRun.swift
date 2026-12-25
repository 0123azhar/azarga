// Hardware runs for the proof gate (zero tokens). Build and test the candidate on a connected iPhone/iPad (this Mac for a
// macOS app), launch it with runtime probes on, capture its console for `proof.run_seconds`, read its probe file, scan crash
// reports written since launch, and record every result as evidence bound to the candidate commit.
//
// Runtime evidence: the app's StudioProbe lines (one per acceptance criterion it can observe itself), whether it stayed up,
// and a one-line crash signature (exception, termination reason, Swift error message, top frames of the crashed thread).
@_spi(Internal) import SwilChainCore
import Foundation

public enum DeviceRun {
    /// Test hook: replaces the hardware (project, work id, candidate) -> result.
    static var override: ((JSON, Int, String) throws -> JSON)?

    /// {result: pass|fail|blocked|unavailable, summary, device, blocker, probes, crash, findings, evidence, commit}
    /// `capture`: the work is about the microphone or the camera, which a device does not have while a Mac shows its screen.
    static func run(_ p: JSON, _ w: JSON, candidate: String, capture: Bool = false) throws -> JSON {
        let wid = w["id"].int, sim = Config.get("workflow.checks").s == "sim"
        var r: JSON
        if let o = override { r = try o(p, wid, candidate) }
        else if capture, !Proof.onMac(p, w), let d = shown(sim ? try DB.kvGet("sim_devices").arr : try Apple.devices(), types: types(p, w), sim ? { $0["displays"].arr } : displays) {
            let why = "Stop showing the screen of \(d["name"].s) on a Mac (Device Hub or iPhone Mirroring): until then it has no microphone and no camera."
            r = ["result": "blocked", "blocker": J(why), "summary": J(why), "device": d["name"], "evidence": []]
        }
        else if sim { r = try simulated(p, wid) }
        else if Proof.onMac(p, w) { r = try mac(p, wid) }
        else { r = try ios(p, w, wid) }
        // The tree also holds QA's test commit on top of the candidate: this run is evidence for the candidate's code.
        let ids = r["evidence"].arr.map(\.int).filter { $0 > 0 }
        if !ids.isEmpty, !candidate.isEmpty {
            try DB.x("UPDATE evidence SET commit_sha=? WHERE id IN (\(ids.map(String.init).joined(separator: ",")))", candidate)
        }
        r["commit"] = J(candidate)
        r["findings"] = J(findings(r))
        return r
    }

    /// Findings for the debug loop: what failed on the hardware, with the runtime evidence that shows it.
    static func findings(_ r: JSON) -> [JSON] {
        guard r["result"].s == "fail" else { return [] }
        let dev = firstNonEmpty(r["device"].s, "the device")
        var out: [JSON] = []
        if r["crash"].truthy { out.append(["severity": "P0", "title": J("Crash on \(dev)"), "detail": J(r["crash"]["signature"].s.cut(600)), "file": ""]) }
        else if r["alive"] == .bool(false) { out.append(["severity": "P0", "title": J("App exits right after launch on \(dev)"), "detail": J(r["summary"].s.cut(600)), "file": ""]) }
        for pr in r["probes"].arr where !pr["pass"].truthy {
            out.append(["severity": "P1", "title": J("Runtime probe \(pr["id"].s) failed on \(dev)"), "detail": J(pr["detail"].s.cut(400)), "file": ""])
        }
        for failure in r["test_failures"].strings {
            out.append(["severity": "P1", "title": J("Device test failed: " + String(failure.prefix { $0 != ":" })),
                        "detail": J(failure), "file": ""])
        }
        if out.isEmpty {
            out.append(["severity": "P1", "title": J("Fails on \(dev)"),
                        "detail": J(([r["summary"].s] + r["errors"].strings.prefix(6)).joined(separator: " | ").cut(800)), "file": ""])
        }
        return out
    }

    /// Record one hardware run as evidence: the run, each probe, and a crash. Returns its verdict.
    static func record(_ p: JSON, _ wid: Int, device: String, target: String, alive: Bool, seconds: Double, console: String,
                       probes: [JSON], crash: JSON?, log: String, os: String = "", sdk: String = "", prior: [Int] = []) throws -> JSON {
        let probes = Proof.own(probes, wid), slug = p["slug"].s, failed = probes.filter { !$0["pass"].truthy }
        let up = alive && crash == nil
        let summary = up ? "ran \(Int(seconds))s on \(device) without a crash; \(probes.count) probe(s), \(failed.count) failed"
            : crash != nil ? "crashed on \(device): \(crash!["signature"].s.cut(240))"
            : "exited within \(Int(seconds))s on \(device) | \(console.trimmed.tail(240))"
        var ids = prior
        ids.append(try Apple.record(slug, wid, "real-device", "runtime", target, up ? "pass" : "fail", summary, logPath: log, sdk: sdk, os: os,
                                    device: device, detail: ["alive": .bool(alive), "seconds": .int(Int(seconds)), "probes": .array(probes)]))
        for pr in probes {
            ids.append(try Apple.record(slug, wid, "runtime", pr["id"].s, target, pr["pass"].truthy ? "pass" : "fail",
                                        "\(pr["id"].s) \(pr["pass"].truthy ? "passed" : "failed") on \(device): \(pr["detail"].s)", logPath: log, os: os, device: device))
        }
        if let c = crash {
            ids.append(try Apple.record(slug, wid, "real-device", "crash", target, "fail", c["signature"].s, logPath: c["path"].s, os: os, device: device, detail: c))
        }
        return ["result": J(up && failed.isEmpty ? "pass" : "fail"), "summary": J(summary), "device": J(device), "probes": .array(probes),
                "crash": crash ?? .null, "alive": .bool(alive), "evidence": J(ids), "log": J(log)]
    }

    /// `workflow.checks = sim`: kv `sim_device_run` holds the next runs ({result, probes, crash, summary, blocker, alive});
    /// none queued = no device connected.
    static func simulated(_ p: JSON, _ wid: Int) throws -> JSON {
        var seq = try DB.kvGet("sim_device_run").arr
        guard !seq.isEmpty else { return ["result": "unavailable", "summary": "no device connected (simulated)", "evidence": []] }
        let s = seq.removeFirst()
        try DB.kvSet("sim_device_run", .array(seq))
        if ["unavailable", "blocked"].contains(s["result"].s) { var r = s; r["evidence"] = []; r["device"] = "Sim iPhone"; return r }
        let crash: JSON? = s["crash"].s.isEmpty ? nil : ["signature": s["crash"], "path": ""]
        return try record(p, wid, device: "Sim iPhone", target: "iPhone (simulated)", alive: s["alive"] != .bool(false), seconds: 1, console: "",
                          probes: s["probes"].arr, crash: crash, log: "")
    }

    // ------------------------------------------------------------------ iPhone / iPad

    /// The devices that an app, or one work item of it, is for.
    static func types(_ p: JSON, _ w: JSON) -> Set<String> {
        let plats = Set(p["platforms"].strings), want = w["payload"]["platform"].s
        if let one = ["ipados": "ipad", "ios": "iphone"][want] { return [one] }
        let types = Set((plats.contains("ios") ? ["iphone"] : []) + (plats.contains("ipados") ? ["ipad"] : []))
        return types.isEmpty ? ["iphone", "ipad"] : types
    }

    /// The first of these devices that is ready; without one, what the owner has to do.
    static func pick(_ all: [JSON], types: Set<String>) -> (device: JSON?, refusal: JSON) {
        let devs = all.filter { types.contains($0["type"].s.lowercased()) }, names = ["ipad": "iPad", "iphone": "iPhone"]
        guard let first = devs.first else {
            return (nil, ["result": "unavailable", "summary": J("no \(types.sorted().reversed().map { names[$0] ?? $0 }.joined(separator: " or ")) connected"), "evidence": []])
        }
        if let d = devs.first(where: { $0["paired"].truthy && $0["available"].truthy && $0["dev_mode"].truthy }) { return (d, .null) }
        let why = !first["paired"].truthy ? "Reconnect \(first["name"].s) with a cable and tap Trust on it."
            : !first["dev_mode"].truthy ? "Turn on Developer Mode on \(first["name"].s) (Settings > Privacy & Security > Developer Mode)."
            : "Unlock \(first["name"].s) and keep it on the same Wi-Fi or a cable (it is \(first["state"].s))."
        return (nil, ["result": "blocked", "blocker": J(why), "summary": J(why), "device": first["name"], "evidence": []])
    }

    /// The first ready device of these kinds whose screen is shown elsewhere. Device Hub's "View Screen" and iPhone Mirroring take its microphone
    /// and camera, no error is raised, and recordings are silent (Apple: "Interacting with your app in Device Hub").
    static func shown(_ all: [JSON], types: Set<String>, _ displays: (JSON) -> [JSON]) -> JSON? {
        all.first { d in
            types.contains(d["type"].s.lowercased()) && d["paired"].truthy && d["available"].truthy
                && displays(d).contains { !$0["type"]["wireless"].isNull || $0["name"].s == "Wireless" }
        }
    }

    /// The displays that a device reports; none when this Xcode cannot ask.
    static func displays(_ d: JSON) -> [JSON] {
        let tmp = Files.join(NSTemporaryDirectory(), "studio-displays-\(randomHex(6)).json")
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        _ = Apple.sh(["xcrun", "devicectl", "device", "info", "displays", "--device", d["udid"].s, "--json-output", tmp], timeout: 30)
        return (JSON.parse(Files.read(tmp)) ?? [:])["result"]["displays"].arr
    }

    static func ios(_ p: JSON, _ w: JSON, _ wid: Int) throws -> JSON {
        let slug = p["slug"].s, pick = pick(try Apple.devices(), types: types(p, w))
        guard let d = pick.device else { return pick.refusal }
        var action = Config.get("proof.device_tests") == .bool(false) ? "build" : "test"
        Activity.append(wid, "📱 \(action == "test" ? "testing" : "building") on \(d["name"].s) (\(d["model"].s))")
        var b = try Apple.xcode(slug, wid, "ios-device", action, device: d)
        var ids = [b["evidence_id"].int]
        if b["build_only"].truthy { Activity.append(wid, "📱 " + b["summary"].s) }
        if action == "test", b["build_only"].truthy || b["summary"].s == "no tests ran" {          // or a project without device-capable tests: build only
            action = "build"
            b = try Apple.xcode(slug, wid, "ios-device", action, device: d)
            ids.append(b["evidence_id"].int)
        }
        if b["result"].s == "blocked" {
            return ["result": "blocked", "blocker": b["blocker"], "summary": b["summary"], "device": d["name"], "evidence": J(ids)]
        }
        if b["result"].s != "pass" {
            return ["result": "fail", "summary": J("\(action) on \(d["name"].s): \(b["summary"].s.cut(400))"), "device": d["name"], "errors": b["errors"], "test_failures": b["tests"]["failures"],
                    "evidence": J(ids)]
        }
        return try launch(p, wid, d, prior: ids)
    }

    static func plistValue(_ path: String, _ key: String) -> String {
        guard let d = FileManager.default.contents(atPath: path),
              let pl = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return "" }
        return pl[key] as? String ?? ""
    }

    static func launch(_ p: JSON, _ wid: Int, _ d: JSON, prior: [Int]) throws -> JSON {
        let slug = p["slug"].s, app = Apple.appPath(slug, "ios-device"), udid = d["udid"].s, name = d["name"].s
        guard !app.isEmpty else { return ["result": "fail", "summary": "no device build to install", "device": J(name), "evidence": J(prior)] }
        let bundle = Apple.bundleId(app, p)
        if let left = DeviceData.resume(udid, bundle) { return ["result": "blocked", "blocker": J(left), "summary": J(left), "device": J(name), "evidence": J(prior)] }
        let exe = firstNonEmpty(plistValue(Files.join(app, "Info.plist"), "CFBundleExecutable"), ((app as NSString).lastPathComponent as NSString).deletingPathExtension)
        let art = Config.artifacts(slug, wid), stamp = fmtTime(now(), "HHmmss"), log = Files.join(art, "device-run-\(stamp).log")
        let tc = try Apple.toolchain(), target = "\(d["type"].s) (\(d["model"].s))"
        var text = ""
        let inst = Apple.sh(["xcrun", "devicectl", "device", "install", "app", "--device", udid, app], timeout: 600)
        text += inst.1
        if inst.0 != 0 {
            try Files.write(log, text)
            let blk = Apple.blockerOf(inst.1)
            return ["result": J(blk.isEmpty ? "fail" : "blocked"), "blocker": J(blk), "device": J(name), "evidence": J(prior),
                    "summary": J("install failed on \(name) | " + firstNonEmpty(Apple.errorsOf(inst.1).prefix(3).joined(separator: " | "), inst.1.trimmed.tail(300)))]
        }
        let run = randomHex(6), secs = max(5, Config.get("proof.run_seconds").optDbl ?? 20), t0 = now()
        Activity.append(wid, "📱 running on \(name) for \(Int(secs))s with runtime probes on")
        let env = ProcessInfo.processInfo.environment.merging(["DEVICECTL_CHILD_STUDIO_PROBE": "1", "DEVICECTL_CHILD_STUDIO_PROBE_RUN": run]) { $1 }
        var r = Sh.run(["xcrun", "devicectl", "device", "process", "launch", "--device", udid, "--terminate-existing", "--console", bundle],
                       env: env, timeout: secs)
        text += r.text
        var alive = r.code == 124                    // still attached when the window closed: it stayed up; ending by itself = it exited
        if r.code != 124, r.text.lowercased().contains("unknown option") {              // older devicectl: plain launch, then look
            r = Sh.run(["xcrun", "devicectl", "device", "process", "launch", "--device", udid, "--terminate-existing", bundle], env: env, timeout: 120)
            text += r.text
            if r.ok {
                Thread.sleep(forTimeInterval: secs)
                let procs = Apple.sh(["xcrun", "devicectl", "device", "info", "processes", "--device", udid], timeout: 120).1
                alive = procs.contains("/\(exe).app/") || procs.contains(exe)
            }
        }
        if !alive, r.code != 0, r.code != 124 {
            let blk = Apple.blockerOf(r.text)
            if !blk.isEmpty {
                try Files.write(log, text)
                return ["result": "blocked", "blocker": J(blk), "summary": J("launch blocked on \(name): \(blk)"), "device": J(name), "evidence": J(prior)]
            }
        }
        // second channel: the probe file in the app's container (console output can be missing when the app logs elsewhere)
        let pf = Files.join(art, "probe-\(stamp).jsonl")
        _ = Apple.sh(["xcrun", "devicectl", "device", "copy", "from", "--device", udid, "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                      "--source", "Library/Caches/studio-probe.jsonl", "--destination", pf], timeout: 120)
        let probes = Proof.parseProbes(text + "\n" + (Files.read(pf) ?? ""), run: run)
        let crash = crashOnDevice(udid, exe: exe, since: t0, art: art)
        try Files.write(log, text)
        return try record(p, wid, device: name, target: target, alive: alive && crash == nil, seconds: secs, console: r.text, probes: probes,
                          crash: crash, log: log, os: d["os"].s, sdk: tc["sdks"]["iphoneos"].s, prior: prior)
    }

    static func date(_ iso: String) -> Double? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: iso) { return d.timeIntervalSince1970 }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)?.timeIntervalSince1970
    }

    /// The newest crash report of `exe` written on the device since `since` (30 s clock slack), copied and summarised.
    static func crashOnDevice(_ udid: String, exe: String, since: Double, art: String) -> JSON? {
        let list = Files.join(art, "crashlogs-\(randomHex(4)).json")
        defer { try? FileManager.default.removeItem(atPath: list) }
        _ = Apple.sh(["xcrun", "devicectl", "device", "info", "files", "--device", udid, "--domain-type", "systemCrashLogs", "--json-output", list], timeout: 120)
        let mine = (JSON.parse(Files.read(list) ?? "") ?? [:])["result"]["files"].arr.compactMap { f -> (Double, JSON)? in
            guard f["name"].s.hasPrefix(exe + "-"), f["name"].s.hasSuffix(".ips"), let t = date(f["metadata"]["lastModDate"].s), t >= since - 30 else { return nil }
            return (t, f)
        }
        guard let f = mine.max(by: { $0.0 < $1.0 })?.1 else { return nil }
        let dest = Files.join(art, f["name"].s)
        _ = Apple.sh(["xcrun", "devicectl", "device", "copy", "from", "--device", udid, "--domain-type", "systemCrashLogs",
                      "--source", f["relativePath"].s, "--destination", dest], timeout: 120)
        return signature(Files.read(dest) ?? "", path: dest) ?? ["signature": J("crash report \(f["name"].s)"), "path": J(dest)]
    }

    /// One line from an .ips crash report (JSON header line + JSON body): exception, termination, the Swift/runtime message and
    /// the crashed thread's top symbolicated frames. Deterministic triage: the debug agent gets this line, not the raw report.
    static func signature(_ text: String, path: String) -> JSON? {
        let parts = text.split(separator: "\n", maxSplits: 1).map(String.init)
        guard parts.count == 2, let head = JSON.parse(parts[0]), let body = JSON.parse(parts[1]) else { return nil }
        let ex = body["exception"], images = body["usedImages"].arr
        let frames = body["threads"][body["faultingThread"].int]["frames"].arr.compactMap { fr -> String? in
            let i = fr["imageIndex"].int, sym = fr["symbol"].s
            guard !sym.isEmpty else { return nil }
            return (images.indices.contains(i) && !images[i]["name"].s.isEmpty ? images[i]["name"].s + "`" : "") + sym
        }.prefix(5)
        let message = body["asi"].obj.values.flatMap(\.strings).first ?? body["termination"]["indicator"].s
        let sig = [ex["type"].s, ex["signal"].s, message.cut(200)].filter { !$0.isEmpty }.joined(separator: " ")
            + (frames.isEmpty ? "" : " at " + frames.joined(separator: " < "))
        return ["signature": J(sig.cut(500)), "path": J(path), "app": head["app_name"], "version": head["app_version"], "bug_type": head["bug_type"]]
    }

    // ------------------------------------------------------------------ this Mac

    static func mac(_ p: JSON, _ wid: Int) throws -> JSON {
        let slug = p["slug"].s
        var ids: [Int] = []
        // Always: when the tests were taken over from an agent (`TestRuns`), what lies there can be from a state that it only tried.
        let b = try Apple.xcode(slug, wid, "macos", "build")
        ids.append(b["evidence_id"].int)
        if b["result"].s != "pass" { return ["result": J(b["result"].s == "blocked" ? "blocked" : "fail"), "blocker": b["blocker"], "device": "this Mac",
                                             "summary": J("macOS build: \(b["summary"].s.cut(400))"), "errors": b["errors"], "evidence": J(ids)] }
        let exe = Apple.macExecutable(Apple.appPath(slug, "macos"))
        guard !exe.isEmpty else { return ["result": "fail", "summary": "no macOS build to launch", "device": "this Mac", "evidence": J(ids)] }
        let art = Config.artifacts(slug, wid), log = Files.join(art, "mac-run-\(fmtTime(now(), "HHmmss")).log")
        let run = randomHex(6), secs = max(5, Config.get("proof.run_seconds").optDbl ?? 20), t0 = now()
        try Files.mkdir(art)
        FileManager.default.createFile(atPath: log, contents: nil)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: exe)
        proc.environment = ProcessInfo.processInfo.environment.merging(["STUDIO_PROBE": "1", "STUDIO_PROBE_RUN": run]) { $1 }
        if let fh = FileHandle(forWritingAtPath: log) { proc.standardOutput = fh; proc.standardError = fh }
        guard (try? proc.run()) != nil else { return ["result": "fail", "summary": "could not launch the macOS build", "device": "this Mac", "evidence": J(ids)] }
        Activity.append(wid, "🖥 running on this Mac for \(Int(secs))s with runtime probes on")
        Thread.sleep(forTimeInterval: secs)
        let alive = proc.isRunning
        proc.stop()
        let console = Files.read(log) ?? "", name = (exe as NSString).lastPathComponent
        let reports = Files.join(NSHomeDirectory(), "Library", "Logs", "DiagnosticReports")
        let crash = Files.ls(reports).filter { $0.hasPrefix(name + "-") && $0.hasSuffix(".ips") }.map { Files.join(reports, $0) }
            .filter { ((try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) >= t0 - 2 }
            .sorted().last.flatMap { signature(Files.read($0) ?? "", path: $0) }
        let tc = try Apple.toolchain()
        return try record(p, wid, device: "this Mac", target: "macOS (this Mac)", alive: alive && crash == nil, seconds: secs, console: console,
                          probes: Proof.parseProbes(console, run: run), crash: crash, log: log, os: tc["macos"].s, sdk: tc["sdks"]["macosx"].s, prior: ids)
    }
}
