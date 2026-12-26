// Thin adapters over xcodebuild, devicectl and simctl. Every result is stored as evidence with its kind:
// real-device, mac, simulator, build-only, dry-run or simulated, so they are never confused in a manifest.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Apple {
    /// SwiftPM flags for the studio's own builds and tests: take SwilChain exactly as Package.resolved pins it and never rewrite
    /// the pin. A fresh worktree or build path then builds offline once the SwiftPM cache holds that release. With SWILCHAIN_PATH
    /// (a local framework checkout, studio/app/Package.swift) the pin does not apply, so the flag is left out.
    static var pinnedResolution: [String] { (env("SWILCHAIN_PATH") ?? "").isEmpty ? ["--disable-automatic-resolution"] : [] }

    /// Build the SwiftPM studio UI into an ephemeral app bundle for self-QA.
    /// This deliberately does not use the installed app or the project's Xcode pipeline.
    static func studioQAApp() throws -> (String, String) {
        var root = FileManager.default.currentDirectoryPath
        while root != "/" {
            let package = Files.join(root, "studio", "app", "Package.swift")
            if FileManager.default.fileExists(atPath: package) { break }
            root = (root as NSString).deletingLastPathComponent
        }
        let packageRoot = Files.join(root, "studio", "app")
        guard FileManager.default.fileExists(atPath: Files.join(packageRoot, "Package.swift")) else {
            throw StudioError.value("could not locate the studio Swift package")
        }
        let out = Files.join(NSTemporaryDirectory(), "game-studio-qa-\(UUID().uuidString)")
        try Files.mkdir(out)
        let built = sh(["swift", "build", "-c", "debug", "--product", "StudioApp", "--build-path", out] + pinnedResolution, timeout: 2400, cwd: packageRoot)
        guard built.0 == 0 else { throw StudioError.value("SwiftPM QA build failed: \(built.1.trimmed.tail(600))") }
        let bin = Files.join(out, "debug", "StudioApp")
        let app = Files.join(out, "Game Studio QA.app")
        let macos = Files.join(app, "Contents", "MacOS")
        try Files.mkdir(macos)
        try FileManager.default.copyItem(atPath: bin, toPath: Files.join(macos, "StudioApp"))
        try Files.write(Files.join(app, "Contents", "Info.plist"), "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleName</key><string>Game Studio QA</string><key>CFBundleDisplayName</key><string>Game Studio QA</string><key>CFBundleIdentifier</key><string>local.game-studio.qa.\(UUID().uuidString)</string><key>CFBundleExecutable</key><string>StudioApp</string><key>CFBundlePackageType</key><string>APPL</string><key>LSMinimumSystemVersion</key><string>14.0</string></dict></plist>")
        return (app, out)
    }
    // (pattern, what the owner has to do). Checked in order.
    static let blockers: [(Rx, String)] = [
        (Rx("unlock .{0,60} to continue|device (is|was) locked|is locked|passcode|could not be,? unlocked|errorcodedescription = locked"), "Unlock the device and keep it awake, then resume."),
        (Rx("developer mode"), "Enable Developer Mode on the device (Settings > Privacy & Security > Developer Mode)."),
        (Rx("not been explicitly trusted|untrusted developer|verify the developer app"),
         "On the device: Settings > General > VPN & Device Management > trust the developer profile."),
        (Rx("trust this computer|not paired|pairing"), "Reconnect the device with a cable and tap Trust on it."),
        (Rx("maximum number of app(s| ids)|maximum app id limit"),
         "The free personal team hit its App ID limit (10 per 7 days). Wait, or enroll in the Apple Developer Program."),
        (Rx("no account for team|no accounts|sign in with your apple id|unable to log in"), "Sign in again in Xcode > Settings > Accounts."),
        (Rx("isn.t registered in your developer account|must be registered in order to be included in a provisioning profile"),
         "Register this device with your team: keep it connected and unlocked, open Xcode > Window > Devices and Simulators once (Xcode adds it), then resume."),
        (Rx("no profiles for|no signing certificate|requires a development team|provisioning profile(?!:)|code ?sign(ing)? (error|is required)"),
         "Signing is not ready for this bundle id. Open the project once in Xcode with your team selected, or set apple.team_id."),
        (Rx("unable to find a (destination|device)|device .{0,40}(unavailable|disconnected|not connected|not found)|timed out waiting for .*device"
            + "|no devices? (found|available)|could not locate device|connection (was )?(invalidated|interrupted|lost)"),
         "The device is not reachable. Reconnect it (cable or same Wi-Fi), unlock it, then resume."),
    ]
    static let errorRx = Rx("error:|\\*\\* .* FAILED \\*\\*|Testing failed|failed -|XCTAssert|Expectation failed|Fatal error|Assertion failure|xcodebuild: error")
    /// What looks like an error and is none: a line that the running app logs, unless it says why the app ended, and the code that the compiler
    /// quotes below each error, with the same message once more.
    static let quotedRx = Rx("^\\d{4}-\\d\\d-\\d\\d [\\d:.+-]+ .+\\[\\d+:\\d+\\] (?!.*(Fatal error|Assertion failure))|^\\d*\\s*\\|")

    static func sh(_ args: [String], timeout: Double = 1800, cwd: String? = nil) -> (Int32, String) {
        let r = Sh.run(args, cwd: cwd, timeout: timeout)
        return (r.code, r.text)
    }

    static func jsonTail(_ text: String, from open: Character) -> JSON? {
        guard let i = text.firstIndex(of: open) else { return nil }
        return JSON.parse(String(text[i...]).trimmed)
    }

    /// Xcode, SDK and host OS versions (cached for an hour).
    public static func toolchain() throws -> JSON {
        let c = try DB.kvGet("toolchain")
        if c.truthy, now() - c["ts"].dbl < 3600 { return c }
        let v = sh(["xcodebuild", "-version"], timeout: 60).1, s = sh(["xcodebuild", "-showsdks", "-json"], timeout: 60).1
        var sdks: JSON = [:]
        if let a = s.firstIndex(of: "["), let b = s.lastIndex(of: "]"), a < b, let list = JSON.parse(String(s[a...b])) {
            for e in list.arr { sdks[e["platform"].s] = .string(e["sdkVersion"].s) }
        }
        let m = Rx("Xcode ([\\d.]+)\\s+Build version (\\w+)").first(v)
        let out: JSON = ["ts": .double(now()), "xcode": J(m?[1] ?? ""), "xcode_build": J(m?[2] ?? ""), "sdks": sdks,
                         "macos": J(sh(["sw_vers", "-productVersion"], timeout: 10).1.trimmed)]
        try DB.kvSet("toolchain", out)
        return out
    }

    /// Development team: config override, else the OU of the Apple Development certificate in the keychain.
    public static func teamId() -> String {
        let t = Config.get("apple.team_id").s
        if !t.isEmpty { return t }
        let (code, pem) = sh(["security", "find-certificate", "-c", "Apple Development", "-p"], timeout: 20)
        if code == 0, pem.contains("BEGIN CERTIFICATE") {
            let subject = Sh.run(["openssl", "x509", "-noout", "-subject"], input: pem).out
            if let m = Rx("OU\\s*=\\s*([A-Z0-9]{10})").first(subject) { return m[1] }
        }
        return ""
    }

    /// Connected and known physical devices with trust, Developer Mode and availability.
    public static func devices() throws -> [JSON] {
        let sim = try DB.kvGet("sim_devices")
        if !sim.isNull { return sim.arr }                       // controlled simulation for fault injection
        let tmp = Files.join(NSTemporaryDirectory(), "studio-devices-\(randomHex(6)).json")
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let text = sh(["xcrun", "devicectl", "list", "devices", "--json-output", tmp], timeout: 60).1
        guard let data = JSON.parse(Files.read(tmp)) else { return [] }
        var states: [String: String] = [:]
        let rx = Rx("([0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f-]{36})\\s+(?:\\(UDID\\)\\s+)?(available(?: \\(paired\\))?|unavailable|connected|disconnected)")
        for line in text.lines {                                // the table has the live state the JSON lacks
            if let m = rx.first(line) { states[m[1].uppercased()] = m[2] }
        }
        var out: [JSON] = []
        for d in data["result"]["devices"].arr {
            let hp = d["hardwareProperties"], dp = d["deviceProperties"], cp = d["connectionProperties"]
            if (hp["reality"].str ?? "physical") != "physical" { continue }
            let udid = firstNonEmpty(hp["udid"].s, d["identifier"].s)
            let state = states[udid.uppercased()] ?? states[d["identifier"].s.uppercased()] ?? "unknown"
            out.append(["name": J(dp["name"].s), "udid": J(udid), "core_id": J(d["identifier"].s), "type": J(hp["deviceType"].s),
                        "model": J(hp["marketingName"].s), "product": J(hp["productType"].s), "os": J(dp["osVersionNumber"].s), "platform": J(hp["platform"].s),
                        "paired": .bool(cp["pairingState"].s == "paired"), "dev_mode": .bool(dp["developerModeStatus"].s == "enabled"),
                        "transport": J(cp["transportType"].s), "state": J(state),
                        "available": .bool(state.hasPrefix("available") || state.hasPrefix("connected"))])
        }
        return out
    }

    public static func simulators() -> [JSON] {
        Simulator.readiness()["devices"].arr
    }

    /// A structured Simulator readiness state. `unavailable` means no runtime/device is installed; `blocked` means the host
    /// service needs attention. Callers must not turn either into an agent repair task.
    public static func simulatorReadiness() -> JSON { Simulator.readiness() }

    static func preferredSimulator(_ devices: [JSON], _ named: String = "") -> JSON? {
        let key = named.trimmed.lowercased(), usual = devices.filter { !TrialSimulator.isOne($0["name"].s) }      // a trial's is only for whom it is named
        let iphone = usual.filter { $0["name"].s.lowercased().hasPrefix("iphone") }
        let choices = iphone.isEmpty ? usual : iphone
        if key.isEmpty { return choices.first }
        return devices.first { $0["name"].s.lowercased() == key || $0["udid"].s.lowercased() == key }
            ?? usual.first { $0["name"].s.lowercased().contains(key) }
    }

    /// Pick (by name/UDID, else config `apple.simulator`, else an iPhone) and boot an available iOS Simulator.
    /// Returns the device marked `booted`, or nil and the readiness/boot state that stops it (never an agent repair task).
    static func readySimulator(_ named: String = "") -> (device: JSON?, status: JSON) {
        let r = simulatorReadiness()
        guard r["state"].s == "ready" else { return (nil, r) }
        let pref = Config.get("apple.simulator").s, want = named.trimmed.isEmpty && !["", "auto", "off"].contains(pref) ? pref : named
        guard var d = preferredSimulator(r["devices"].arr, want) else {
            return (nil, ["state": "unavailable", "reason": "no-device", "devices": [],
                          "detail": J(want.isEmpty ? "no suitable iOS Simulator is installed" : "no iOS Simulator named \(want)")])
        }
        let b = Simulator.boot(d["udid"].s)
        guard b["state"].s == "ready" else { return (nil, b) }
        d["booted"] = true
        return (d, b)
    }

    /// One summary of what the Apple pipeline can do right now.
    public static func readiness() throws -> JSON {
        let tc = try toolchain(), ids = sh(["security", "find-identity", "-v", "-p", "codesigning"], timeout: 20).1
        let kinds = Set(Rx("\"(Apple Development|Apple Distribution|Developer ID Application|3rd Party Mac Developer Application)").all(ids).map { $0[1] }).sorted()
        let asc = ASC.credentials()
        let simulator = simulatorReadiness()
        return ["xcode": tc["xcode"], "sdks": tc["sdks"], "macos": tc["macos"], "team_id": J(teamId()), "signing_identities": J(kinds),
                "devices": .array(try devices()), "simulators": .int(simulator["devices"].arr.count), "simulator": simulator,
                "asc_credentials": .bool(asc != nil), "asc_key_id": J(asc?.keyId ?? ""),
                // With the API key Xcode creates the distribution certificate and profiles itself (cloud-managed signing).
                "can_upload": .bool(asc != nil && !teamId().isEmpty)]
    }

    /// The app's device light, covering every connected iPhone/iPad (green when any one can take a signed run): can it take a signed test run? xcodebuild without `-destination` picks a
    /// paired device, and that run then fails on signing/provisioning unless all of this holds. state: ready | blocked | none.
    public static func deviceSignal() -> JSON {
        deviceSignal((try? devices()) ?? [], team: teamId(), devIdentity: hasDevIdentity())
    }

    static func hasDevIdentity() -> Bool {
        sh(["security", "find-identity", "-v", "-p", "codesigning"], timeout: 20).1.contains("\"Apple Development")
    }

    static func deviceSignal(_ devices: [JSON], team: String, devIdentity: Bool) -> JSON {
        guard !devices.isEmpty else {
            return ["state": "none", "title": "No device", "detail": "No iPhone or iPad connected. Tests run on this Mac or the Simulator."]
        }
        let account = [(!team.isEmpty, "no development team: sign in under Xcode > Settings > Accounts, or set apple.team_id"),
                       (devIdentity, "no Apple Development certificate in the keychain: Xcode > Settings > Accounts > Manage Certificates")]
        let rows: [JSON] = devices.map { d in
            let name = firstNonEmpty(d["name"].s, d["model"].s, "Device")
            let missing = ([(d["paired"].truthy, "not paired: connect by cable and tap Trust"),
                            (d["available"].truthy, "not reachable (\(firstNonEmpty(d["state"].s, "unknown"))): unlock it, use a cable or the same Wi-Fi"),
                            (d["dev_mode"].truthy, "Developer Mode is off: Settings > Privacy & Security > Developer Mode")] + account)
                .filter { !$0.0 }.map { $0.1 }
            return ["name": J(name), "state": J(missing.isEmpty ? "ready" : "blocked"),
                    "detail": J(missing.isEmpty ? "\(name) is ready for signed device runs (team \(team))."
                                                : "\(name) would fail signing: " + missing.joined(separator: "; ") + ".")]
        }
        let ranked = rows.filter { $0["state"].s == "ready" } + rows.filter { $0["state"].s != "ready" }   // ready first, else list order
        let anyBlocked = ranked.last?["state"].s == "blocked"
        let title = ranked.map { $0["name"].s }.joined(separator: ", ")
        let detail = ranked.map { $0["detail"].s }.joined(separator: "\n")
            + (anyBlocked ? "\nUntil fixed, always pass -destination (platform=macOS or an iOS Simulator)." : "")
        return ["state": J(ranked[0]["state"].s), "title": J(title), "detail": J(detail), "devices": .array(ranked)]
    }

    static func xcproject(_ p: JSON) -> (String, String) {
        let pol = p["policy"]["apple"], root = p["workdir"].s
        let proj = firstNonEmpty(pol["project"].s, Files.ls(root).first { $0.hasSuffix(".xcodeproj") } ?? "")
        var scheme = pol["scheme"].s
        if scheme.isEmpty, !proj.isEmpty {
            let shared = Files.ls(Files.join(root, proj, "xcshareddata", "xcschemes")).filter { $0.hasSuffix(".xcscheme") }
            scheme = (((shared.first ?? proj) as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        return (proj, scheme)
    }

    /// What xcodebuild is told to build: the workspace of an app that needs one, else its project.
    static func container(_ p: JSON, _ project: String) -> [String] {
        let space = p["policy"]["apple"]["workspace"].s
        return space.isEmpty ? ["-project", project] : ["-workspace", space]
    }

    @discardableResult
    public static func record(_ project: String, _ workId: Int?, _ kind: String, _ check: String, _ target: String, _ result: String,
                              _ summary: String, logPath: String = "", sdk: String = "", os: String = "", device: String = "",
                              detail: JSON = [:]) throws -> Int {
        let p = try DB.project(project)
        let eid = try DB.x("INSERT INTO evidence(ts,project,work_id,kind,check_name,target,sdk,os,device,result,summary,log_path,commit_sha,detail) "
            + "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)", now(), project, workId, kind, check, target, sdk, os, device, result, summary.cut(1500),
            logPath, p.map { Git.head($0["workdir"].s) } ?? "", detail.dump()).lastRowId
        try DB.audit("evidence.recorded", project: project, work: workId, ref: "evidence:\(eid)",
                     ["kind": J(kind), "check": J(check), "target": J(target), "result": J(result)])
        return eid
    }

    static func errorsOf(_ log: String, cap: Int = 20) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for line in log.lines {
            let s = line.trimmed
            if errorRx.test(s), !quotedRx.test(s), !seen.contains(s) {
                seen.insert(s)
                out.append(s.cut(300))
                if out.count >= cap { break }
            }
        }
        return out
    }

    /// What only the owner can clear, by the log of a build, an installation or a launch; "" for anything else.
    static func blockerOf(_ log: String, tests: JSON? = nil) -> String {
        // A completed XCTest assertion is actionable even when another line mentions provisioning.
        if let tests, tests["failed"].int > 0, tests["failures"].strings.contains(where: {
            Rx("\\bXCT(?:Assert[A-Za-z]*|Unwrap|Fail) failed\\b").test($0)
        }) { return "" }
        // Tests that ran were built, signed and installed. What can have stopped the others comes after the last one that ended.
        var text = log
        if let tests, tests["passed"].int + tests["failed"].int > 0 {
            let lines = log.lines
            if let last = lines.lastIndex(where: { XcodeWatch.pass.test($0) || XcodeWatch.fail.test($0) }) { text = lines[(last + 1)...].joined(separator: "\n") }
        }
        let low = text.lowercased()
        return blockers.first { $0.0.test(low) }?.1 ?? ""
    }

    static func testSummary(_ bundle: String, _ log: String) -> JSON? {
        let out = sh(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", bundle], timeout: 120).1
        if let s = jsonTail(out, from: "{") {
            let dev = s["devicesAndConfigurations"][0]["device"]
            return ["passed": .int(s["passedTests"].int), "failed": .int(s["failedTests"].int), "skipped": .int(s["skippedTests"].int),
                    "failures": J(s["testFailures"].arr.prefix(10).map { "\($0["testName"].s): \($0["failureText"].s)".cut(300) }),
                    "device": J(dev["deviceName"].s), "os": J(dev["osVersion"].s)]
        }
        if let m = Rx("Executed (\\d+) tests?, with (\\d+) failures?").first(log), let n = Int(m[1]), let f = Int(m[2]) {
            return ["passed": .int(n - f), "failed": .int(f), "skipped": 0, "failures": [], "device": "", "os": ""]
        }
        if let m = Rx("Test run with (\\d+) tests? .*?(passed|failed)").first(log), let n = Int(m[1]) {
            return ["passed": .int(m[2] == "passed" ? n : 0), "failed": .int(m[2] == "passed" ? 0 : 1), "skipped": 0, "failures": [], "device": "", "os": ""]
        }
        return nil
    }

    /// Signs a Mac build with the owner's development certificate. macOS stores the owner's "Allow" for a signing identity, and an ad hoc
    /// signature is a new one with every build, so the same question came back at each test run. Empty: the project signs as it says itself.
    static func macSigning(own: [String], team: String, devIdentity: Bool) -> [String] {
        guard !team.isEmpty, devIdentity, !own.contains(where: { $0.hasPrefix("CODE_SIGN") || $0.hasPrefix("DEVELOPMENT_TEAM") }) else { return [] }
        return ["CODE_SIGN_STYLE=Automatic", "CODE_SIGN_IDENTITY=Apple Development", "DEVELOPMENT_TEAM=\(team)"]
    }

    static func signingFailed(_ log: String) -> Bool {
        Rx("command codesign failed|errsecinternalcomponent|no signing certificate|no profiles for|conflicting provisioning settings|requires a (provisioning profile|development team)", ci: true).test(log)
    }

    /// Build or test one platform. platform: macos | ios-device | ios-build | ios-sim. Returns result, summary, errors, blocker.
    public static func xcode(_ project: String, _ workId: Int?, _ platform: String, _ action: String = "test", device: JSON? = nil, agent: Bool = false, only: String = "") throws -> JSON {
        guard let p = try DB.project(project) else { throw StudioError.value("unknown project \(project)") }
        if project == "game-producer" {
            guard platform == "macos" else { return ["result": "fail", "summary": "studio self-QA supports macos only", "errors": []] }
            var root = p["workdir"].s
            if !FileManager.default.fileExists(atPath: Files.join(root, "studio", "app", "Package.swift")) {
                root = FileManager.default.currentDirectoryPath
            }
            let packageRoot = Files.join(root, "studio", "app")
            let args = (action == "test" ? ["swift", "test"] : ["swift", "build", "--product", "StudioApp"]) + pinnedResolution
            let logPath = Files.join(Config.artifacts(project, workId), "\(action)-swiftpm-\(fmtTime(now(), "HHmmss")).log")
            let (r, hung) = XcodeWatch.run(args, cwd: packageRoot, workId: workId, label: "swift \(action)", log: logPath)
            let ok = r.ok, summary = hung ?? (ok ? "SwiftPM package succeeded" : "SwiftPM package failed")
            let eid = try record(project, workId, "mac", action, "SwiftPM StudioApp", ok ? "pass" : "fail", hung ?? (ok ? summary : r.text.trimmed.tail(1000)),
                                 logPath: logPath)
            return ["result": J(ok ? "pass" : "fail"), "summary": J(summary), "errors": J(errorsOf(r.text)), "evidence_id": .int(eid), "log": J(logPath)]
        }
        let (proj, scheme) = xcproject(p)
        if proj.isEmpty {
            return ["result": "fail", "summary": J("no .xcodeproj at the top of the repository. Name it, or the commands that check the app: studio policy \(project) --set "
                + "'{\"apple\": {\"project\": \"FOLDER/NAME.xcodeproj\"}}' or '{\"checks\": [{\"name\": \"tests\", \"cmd\": [\"swift\", \"test\"]}]}'"), "errors": [], "blocker": ""]
        }
        if platform == "macos", !Workflow.runsOnMac(p) {           // Xcode would take the Mac for an iPhone, and ask for a signing certificate
            return ["result": "fail", "summary": J("\(p["name"].s) has no Mac version: use ios-sim, the iOS Simulator"), "errors": [], "blocker": ""]
        }
        var d = device ?? .null
        if platform == "ios-sim", !d["booted"].truthy {            // callers that already booted one skip a second simctl round
            let (sel, st) = readySimulator(Simulator.wanted(p, d["udid"].s))
            guard let sel else {                                   // `simulator` marks a host/runtime state, not a code failure
                return ["result": "blocked", "summary": st["detail"], "errors": [], "blocker": st["detail"], "simulator": st]
            }
            d = sel
        }
        let tc = try toolchain(), art = Config.artifacts(project, workId)
        let dd = Files.join(Config.artifacts(project), "DerivedData-\(platform)"), stamp = fmtTime(now(), "HHmmss")
        var logPath = Files.join(art, "\(action)-\(platform)-\(stamp).log")
        let bundle = Files.join(art, "\(action)-\(platform)-\(stamp).xcresult")
        let pol = p["policy"]["apple"]
        var args = ["xcodebuild", action] + container(p, proj) + ["-scheme", scheme, "-derivedDataPath", dd]
        var kind = "", target = "", os = "", sdk = "", devName = "", signing: [String] = [], hold: SimulatorDriver.Hold?
        defer { hold?.release() }
        switch platform {
        case "macos":
            let own = pol["mac_settings"].strings
            signing = macSigning(own: own, team: teamId(), devIdentity: hasDevIdentity())
            args += ["-destination", "platform=macOS"] + own
            (kind, target, os, sdk, devName) = ("mac", "macOS", tc["macos"].s, tc["sdks"]["macosx"].s, "this Mac")
        case "ios-build":
            args += ["-destination", "generic/platform=iOS", "CODE_SIGNING_ALLOWED=NO"]
            (kind, target, sdk) = ("build-only", "iOS (compile only, unsigned)", tc["sdks"]["iphoneos"].s)
        case "ios-device":
            let team = teamId()
            // a connected device not yet on the team is registered by xcodebuild itself (else: "isn't registered in your developer account")
            args += ["-destination", "id=\(d["udid"].s)", "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
                     "CODE_SIGN_STYLE=Automatic", "CODE_SIGN_IDENTITY=Apple Development"]
                + (team.isEmpty ? [] : ["DEVELOPMENT_TEAM=\(team)"])
            (kind, target, os, sdk, devName) = ("real-device", "\(d["type"].s) (\(d["model"].s))", d["os"].s, tc["sdks"]["iphoneos"].s, d["name"].s)
        case "ios-sim":
            if action == "test" { hold = try SimulatorDisplay.prepare(d["udid"].s) } else { try SimulatorDisplay.restore(d["udid"].s) }
            args += ["-destination", "platform=iOS Simulator,id=\(d["udid"].s)"]
            (kind, target, os, sdk, devName) = ("simulator", "Simulator \(d["name"].s)", d["runtime"].s, tc["sdks"]["iphonesimulator"].s, d["name"].s)
        default: throw StudioError.value("unknown platform \(platform)")
        }
        let some = action == "test" ? TestRuns.only(only, p["workdir"].s, proj, scheme) : [], build = args
        if action == "test" { args += ["-resultBundlePath", bundle] + TestRuns.quick + some }
        let version = workId == nil || !some.isEmpty ? nil : try? Git.tree(p["workdir"].s)
        let t0 = now()
        let label = "Xcode \(action) \(platform)"
        func start(_ args: [String]) -> (run: ShResult, hung: String?) { XcodeWatch.run(args + signing, cwd: p["workdir"].s, workId: workId, label: label, log: logPath) }
        // What an agent runs on a device while it works is no proof of the finished build: `Proof.ledger` reads the studio's own runs.
        let check = agent && kind == "real-device" && action == "test" ? "agent-test" : action
        var run: ShResult, hung: String?, left: String?
        if kind == "real-device", action == "test" {
            // Its owner can use the app while it is built, so the device is not touched before that is done. The build also says which app it is.
            let tests = logPath
            logPath = Files.join(art, "build-\(platform)-\(stamp).log")
            (run, hung) = start(["xcodebuild", "build-for-testing"] + build.dropFirst(2))
            if hung == nil, run.ok {
                logPath = tests
                do {
                    let apps = TestRuns.apps(dd), app = apps.first ?? appPath(project, platform)
                    if apps.count > 1 {
                        throw DeviceData.Refused(description: "The tests run in \(apps.count) apps, and the studio can keep the data of one: no tests ran on \(devName)", buildOnly: true)
                    }
                    ((run, hung), left) = try DeviceData.spared(d, bundleId(app, p), project, workId, built: app, log: tests) {
                        let r = start(["xcodebuild", "test-without-building"] + args.dropFirst(2))
                        return (r, ran: r.hung != nil || Rx("Testing started|Test Suite '|Test Case '|◇ Test").test(r.run.text))
                    }
                } catch let no as DeviceData.Refused {
                    let blocker = no.buildOnly ? "" : "\(no)"
                    let eid = try record(project, workId, kind, check, target, "blocked", "\(no)", sdk: sdk, os: os, device: devName, detail: ["blocker": J(blocker)])
                    return ["result": "blocked", "summary": J("\(no)"), "errors": [], "blocker": J(blocker), "build_only": .bool(no.buildOnly), "evidence_id": .int(eid), "kind": J(kind), "target": J(target)]
                }
            }
        } else { (run, hung) = start(args) }
        if !signing.isEmpty, hung == nil, run.code != 0, signingFailed(run.text) {      // a locked keychain, or a capability that needs a profile
            try? FileManager.default.removeItem(atPath: bundle)
            (run, hung) = XcodeWatch.run(args, cwd: p["workdir"].s, workId: workId, label: label + " (the project's own signing)", log: logPath)
        }
        let (code, log) = (run.code, run.text)
        var errs = errorsOf(log)
        let tests = action == "test" ? testSummary(bundle, log) : nil
        var ok = code == 0 && (action != "test" || (tests != nil && tests!["failed"].int == 0 && tests!["passed"].int > 0))
        // A clean build can still ship a broken Info.plist (dropped INFOPLIST_KEY_, missing privacy key), or save silence as a recording: fail it
        // so the debug loop fixes it.
        let built = ok && hung == nil, plist = built ? InfoPlistAudit.audit(workdir: p["workdir"].s, app: appPath(project, platform), platform: platform) : []
        let unheard = built ? CaptureAudit.audit(workdir: p["workdir"].s, action: action) : []
        if !plist.isEmpty || !unheard.isEmpty { ok = false; errs = plist + unheard + errs }
        let blk = ok ? "" : firstNonEmpty(blockerOf(log, tests: tests), kind == "real-device" ? stalled(hung, errs, on: devName, udid: device?["udid"].str) : "")
        var summary: String
        if let hung {                                      // killed (stalled or timed out): say so, and show where it stopped
            summary = hung
        } else if let t = tests {
            os = firstNonEmpty(t["os"].s, os)
            let fl = t["failures"].strings
            summary = "\(t["passed"].int) passed, \(t["failed"].int) failed, \(t["skipped"].int) skipped" + (fl.isEmpty ? "" : "; " + fl.prefix(5).joined(separator: "; "))
        } else {
            summary = ok ? "build succeeded" : (action == "test" && code == 0 ? "no tests ran" : "build failed")
        }
        if !plist.isEmpty { summary = "built, but the app's Info.plist is wrong (\(plist.count) problem\(plist.count == 1 ? "" : "s"))" }
        else if !unheard.isEmpty { summary = "the tests pass, but the app does not notice when its recording is silent (\(unheard.count) problem\(unheard.count == 1 ? "" : "s"))" }
        if !ok, !errs.isEmpty { summary += " | " + errs.prefix(6).joined(separator: " | ") }
        if let left { summary += " | " + left }
        let result = ok ? "pass" : (blk.isEmpty ? "fail" : "blocked")
        if !some.isEmpty, hung == nil, blk.isEmpty, let t = tests, t["passed"].int + t["failed"].int + t["skipped"].int == 0 { summary = "no test is called \(only)" + (errs.isEmpty ? "" : " | " + summary) }
        let same = version != nil && version == (try? Git.tree(p["workdir"].s)) ? version : nil       // edited meanwhile: nobody knows what was tested
        let eid = try record(project, workId, some.isEmpty ? kind : TestRuns.some, check, target, result, summary, logPath: logPath, sdk: sdk, os: os, device: devName,
                             detail: ["duration_s": .int(Int((now() - t0).rounded())), "xcode": tc["xcode"], "code": J(same), "tests": tests ?? .null, "blocker": J(blk),
                                     "info_plist": J(plist)])
        return ["result": J(result), "summary": J(summary), "errors": J(errs), "blocker": J(blk), "evidence_id": .int(eid), "kind": J(kind),
                "target": J(target), "tests": tests ?? .null, "log": J(logPath), "derived_data": J(dd)]
    }

    /// Why a killed run on a device is no failure of the code: the device cannot be reached any more. "" while it answers (then the app or a
    /// test hangs, which is a defect), after a failure, and when nobody can tell.
    static func stalled(_ hung: String?, _ errors: [String], on name: String, udid: String?, devices: () throws -> [JSON] = { try Apple.devices() }) -> String {
        guard hung != nil, errors.isEmpty, let udid, let now = try? devices(), !now.isEmpty, now.first(where: { $0["udid"].s == udid })?["available"].truthy != true else { return "" }
        return "\(firstNonEmpty(name, "The device")) stopped answering. Unlock it and keep it on a cable."
    }

    static func appPath(_ project: String, _ platform: String) -> String {
        let dir = Files.join(Config.artifacts(project), "DerivedData-\(platform)", "Build", "Products", platform == "ios-device" || platform == "ios-build" ? "Debug-iphoneos" : platform == "ios-sim" ? "Debug-iphonesimulator" : "Debug")
        return Files.ls(dir).first { $0.hasSuffix(".app") && !$0.hasSuffix("-Runner.app") }.map { Files.join(dir, $0) } ?? ""
    }

    /// The bundle id to launch a built app by: the build's own, since the studio may know none (an adopted app) or an earlier one.
    static func bundleId(_ app: String, _ p: JSON) -> String {
        firstNonEmpty(DeviceRun.plistValue(Files.join(app, "Info.plist"), "CFBundleIdentifier"), p["bundle_id"].s)
    }

    /// Install the last device build, launch it and confirm the process is still alive. Evidence kind real-device.
    public static func installLaunch(_ project: String, _ workId: Int?, _ device: JSON, seconds: Double = 8) throws -> JSON {
        guard let p = try DB.project(project) else { throw StudioError.value("unknown project \(project)") }
        let app = appPath(project, "ios-device"), tc = try toolchain(), art = Config.artifacts(project, workId)
        if app.isEmpty { return ["result": "fail", "summary": "no device build to install", "blocker": ""] }
        let udid = device["udid"].s, name = (app as NSString).lastPathComponent, bundle = bundleId(app, p)
        if let left = DeviceData.resume(udid, bundle) { return ["result": "blocked", "summary": J(left), "blocker": J(left)] }
        var (code, log) = sh(["xcrun", "devicectl", "device", "install", "app", "--device", udid, app], timeout: 600)
        if code == 0 {
            let r = sh(["xcrun", "devicectl", "device", "process", "launch", "--device", udid, "--terminate-existing", bundle], timeout: 120)
            code = r.0
            log += r.1
        }
        var alive = false
        if code == 0 {
            Thread.sleep(forTimeInterval: seconds)
            let procs = sh(["xcrun", "devicectl", "device", "info", "processes", "--device", udid], timeout: 120).1
            alive = procs.contains((name as NSString).deletingPathExtension) || procs.contains(name)
            log += "\nprocess alive after \(Int(seconds))s: \(alive)\n"
        }
        let logPath = Files.join(art, "install-launch-\(device["type"].s)-\(fmtTime(now(), "HHmmss")).log")
        try Files.write(logPath, log)
        let ok = code == 0 && alive, blk = ok ? "" : blockerOf(log)
        let errs = errorsOf(log).prefix(4)
        let summary = ok ? "installed and launched \(bundle); still running after \(Int(seconds))s"
            : (code == 0 ? "launched but the process exited within \(Int(seconds))s (crash on launch?)"
                : "install or launch failed | " + (errs.isEmpty ? log.trimmed.tail(300) : errs.joined(separator: " | ")))
        let result = ok ? "pass" : (blk.isEmpty ? "fail" : "blocked")
        let eid = try record(project, workId, "real-device", "install+launch", "\(device["type"].s) (\(device["model"].s))", result, summary,
                             logPath: logPath, sdk: tc["sdks"]["iphoneos"].s, os: device["os"].s, device: device["name"].s, detail: ["blocker": J(blk)])
        return ["result": J(result), "summary": J(summary), "blocker": J(blk), "evidence_id": .int(eid), "log": J(logPath)]
    }

    /// Build the current scheme and run it on every connected iPhone and iPad (Xcode's Run, per device). One line per device.
    public static func runOnDevices(_ project: String) throws -> JSON {
        let devs = try devices().filter { ["iphone", "ipad"].contains($0["type"].s.lowercased()) && $0["available"].truthy }
        if devs.isEmpty { return ["ok": false, "message": "No reachable iPhone or iPad connected."] }
        var lines: [String] = [], ok = true
        for d in devs {
            let b = try xcode(project, nil, "ios-device", "build", device: d)
            let r = b["result"].s == "pass" ? try installLaunch(project, nil, d) : b
            ok = ok && r["result"].s == "pass"
            lines.append("\(d["name"].s): \(r["result"].s == "pass" ? "running" : r["summary"].s.cut(200))")
        }
        return ["ok": .bool(ok), "message": J(lines.joined(separator: " · "))]
    }

    /// The bundle's declared executable, not e.g. Xcode's *.debug.dylib; "" without a build.
    static func macExecutable(_ app: String) -> String {
        guard !app.isEmpty else { return "" }
        let macos = Files.join(app, "Contents", "MacOS")
        if let d = FileManager.default.contents(atPath: Files.join(app, "Contents", "Info.plist")),
           let pl = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any], let e = pl["CFBundleExecutable"] as? String {
            return Files.join(macos, e)
        }
        return Files.ls(macos).map { Files.join(macos, $0) }.first { Files.executable($0) && !$0.hasSuffix(".dylib") } ?? ""
    }
}

/// Live view of one xcodebuild (or SwiftPM) run, so the owner sees Xcode working instead of a 40-minute silence. The log file
/// fills as it runs; the work item's activity (the app's work window) gets the start, compile errors and failing tests as they
/// happen, a progress line at most every 30 s, and the end. A run that prints nothing for `xcode_stall_s` seconds (config,
/// default 600, 0 = off) is killed and reported as hung with its last output, instead of holding the work item until the timeout.
final class XcodeWatch {
    static let pass = Rx("^Test Case '.*' passed|^[✔✓] Test .* passed")
    static let fail = Rx("^Test Case '.*' failed|^[✘✗] Test .* (failed|recorded an issue)")
    let workId: Int?, label: String, t0 = now()
    let file: FileHandle?
    var phase = "starting", compiled = 0, passed = 0, failed = 0, errors = 0, beat = now()

    init(_ workId: Int?, _ label: String, log: String) {
        self.workId = workId
        self.label = label
        try? Files.mkdir((log as NSString).deletingLastPathComponent)
        FileManager.default.createFile(atPath: log, contents: nil)
        file = FileHandle(forWritingAtPath: log)
        say("▶︎ \(label) started")
    }

    func say(_ s: String) { if let w = workId { Activity.append(w, "🛠 " + s) } }

    func line(_ l: String) {
        try? file?.write(contentsOf: Data((DB.redact(l) + "\n").utf8))       // a full disk must not end the build
        let s = l.trimmed
        if s.hasPrefix("CompileSwift") || s.hasPrefix("SwiftCompile") || s.hasPrefix("CompileC ") || s.contains("] Compiling ") {
            compiled += 1; phase = "compiling"
        } else if s.hasPrefix("Ld ") || s.contains("] Linking ") { phase = "linking" }
        else if s.hasPrefix("CodeSign ") { phase = "signing" }
        else if s.hasPrefix("Test Suite ") || s.hasPrefix("◇ Test") { phase = "testing" }
        if Self.pass.test(s) { passed += 1; phase = "testing" }
        else if Self.fail.test(s) { failed += 1; phase = "testing"; if failed <= 5 { say("✗ " + s.cut(200)) } }
        else if s.contains("error:"), errors < 5 { errors += 1; say("⚠︎ " + s.cut(200)) }
        if now() - beat >= 30 { beat = now(); say("\(label): \(progress)") }
    }

    var progress: String {
        let n = [(compiled, "compiled"), (passed, "passed"), (failed, "failed")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return ([phase] + n).joined(separator: ", ") + ", \(Int((now() - t0) / 60)) min"
    }

    /// Close the log; report how it ended. Returns the hung summary for a killed run, else nil.
    func finish(_ r: ShResult, stalled: Bool, idle: Double, timeout: Double) -> String? {
        try? file?.close()
        guard r.code == 124 else { say("\(label) \(r.ok ? "finished" : "failed (exit \(r.code))"): \(progress)"); return nil }
        let tail = r.text.lines.filter { !$0.trimmed.isEmpty }.suffix(3).map { $0.trimmed.cut(160) }
        let why = stalled ? "no output for \(Int(idle)) s" : "did not finish in \(Int(timeout)) s"
        let hung = "hung: \(label) \(why) and was killed (\(progress)); last output: " + (tail.isEmpty ? "none" : tail.joined(separator: " / "))
        say("⚠︎ " + hung)
        return hung
    }

    /// Run `args` under a watch. Returns the result and, when it was killed, the hung summary.
    static func run(_ args: [String], cwd: String, workId: Int?, label: String, log: String, timeout: Double = 2400) -> (ShResult, String?) {
        let idle = Config.get("xcode_stall_s").optDbl ?? 600
        let w = XcodeWatch(workId, label, log: log)
        let (r, stalled) = Sh.stream(args, cwd: cwd, timeout: timeout, idle: idle) { w.line($0) }
        return (r, w.finish(r, stalled: stalled, idle: idle, timeout: timeout))
    }
}
