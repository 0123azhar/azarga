// Sound and picture that never arrive. Pilot app: "Record" ran on an iPhone and saved 22 ms of silence as a finished note, while permission was
// granted and every test passed: the tests handed the app a finished file, and the device run saw only that the app stayed up on an iPad.
@_spi(Internal) import SwilChainCore
@testable import StudioCore
import XCTest

final class CaptureTests: WorkflowBase {
    static let start = "var recorder: AVAudioRecorder?\nlet r = try AVAudioRecorder(url: url, settings: [:])\n", level = "\nr.isMeteringEnabled = true\nlet db = r.averagePower(forChannel: 0)"

    func testATakeThatNobodyListensToFailsTheCheck() {
        let blind = CaptureAudit.problems([("App/Store.swift", Self.start + "self.recorder?.delegate = self\n    self.recorder?.record()\nisRecording = true")])
        guard blind.count == 2 else { return XCTFail(blind.joined(separator: "\n")) }
        XCTAssertTrue(blind[0].contains("App/Store.swift:4") && blind[0].contains("record()"), blind[0])
        XCTAssertTrue(blind[1].contains("averagePower") && blind[1].contains("Device Hub"), blind[1])
        for line in ["recorder?.record()", "_ = r.record(forDuration: 29)", "self.recorder!.record() // go", "r.prepareToRecord(); r.record()", "if granted { self.recorder?.record() }",
                     "if let take = recorder {\n    take.record()\n}", "func go() {\n    r.record()\n}", "queue.async { r.record() }", "let x = 1\nr.record()",
                     "ask { granted in\n    r.record()\n    self.isRecording = true\n}", "queue.async { [weak self] in\n    self?.recorder?.record()\n}", "ask { granted in r.record() }",
                     "switch step {\ncase .start:\n    r.record()\ndefault: break\n}", "switch step {\ncase .stop: r.stop()\ndefault: r.record()\n}",
                     "let task = Task { r.record() }", "func go(limit: Int = 3) {\n    r.record()\n}",
                     "let kind = \"audio/*\"\nr.record()\nlet any = \"*/*\"", "/* once /* twice */ */ r.record()"] {
            XCTAssertEqual(CaptureAudit.problems([("A.swift", Self.start + line + Self.level)]).count, 1, line)
        }
        let remark = Self.start + "guard r.record() else { return }\n/* averagePower: later */"
        XCTAssertEqual(CaptureAudit.problems([("A.swift", remark)]).count, 1, "a remark listens to nothing")
        let below = CaptureAudit.problems([("A.swift", "/* AVAudioRecorder\n\n*/\n" + Self.start + "r.record()" + Self.level)])
        let line = ("/* AVAudioRecorder\n\n*/\n" + Self.start).filter { $0 == "\n" }.count + 1
        XCTAssertTrue(below.first?.contains("A.swift:\(line) ") == true, "\(below)")
        let apart = [("Store.swift", Self.start + Self.level), ("Store+Go.swift", "extension Store { func go() {\n recorder?.record()\n } }")]
        XCTAssertTrue(CaptureAudit.problems(apart).first?.contains("Store+Go.swift:2") == true, "declared in one file, started in another")
        let drawn = Self.start + "guard r.record() else { return }\nlet wave = buffer.floatChannelData"
        XCTAssertEqual(CaptureAudit.problems([("A.swift", drawn)]).count, 1, "a waveform of a finished file says nothing about the microphone")
    }

    func testATakeThatIsCheckedPasses() {
        let level = Self.level
        for line in ["guard r.record() else { throw Failure.noMicrophone }", "let began = r.record()", "if !r.record(forDuration: 29) { tell() }", "return r.record()",
                     "func begin() -> Bool {\n    r.record()\n}", "var began: Bool { r.record() }", "let began =\n    r.record()", "guard granted,\n      r.record() else { return }",
                     "let ok = granted &&\n    r.record()", "let ok = await MainActor.run { r.record() }", "let ok = with(r) { take in take.record() }", "func begin(limit: Int = 3) -> Bool { r.record() }", "history.record()", "// r.record()",
                     "/*\nrecorder?.record()\n*/", "/* old: /* older */\nr.record()\n*/", "// see /*\nlet ok = r.record() // */"] {
            XCTAssertEqual(CaptureAudit.problems([("A.swift", Self.start + line + level)]), [], line)
        }
        XCTAssertEqual(CaptureAudit.problems([("A.swift", Self.start + "guard r.record() else { return }"), ("Level.swift", level)]), [], "the level is read in another file")
        let own = [("Voice.swift", Self.start + "func record() { if !r.record() { tell() } }" + level), ("View.swift", "let recorder = VoiceRecorder()\nButton(\"Go\") { recorder.record() }"),
                   ("Other.swift", "private var recorder: VoiceRecorder?\nfunc go() {\n recorder?.record()\n }")]
        XCTAssertEqual(CaptureAudit.problems(own), [], "the app's own recorder has the same name, and nothing to answer")
        XCTAssertEqual(CaptureAudit.problems([("A.swift", "history.record()\n// AVAudioRecorder is not used\nstore.recorder.record()")]), [], "no sound is recorded here")
    }

    func testTheAuditReadsTheAppAndNotItsTests() throws {
        let root = Files.join(tmp, "repo")
        try Files.write(Files.join(root, "Tests", "T.swift"), Self.start + "r.record()\n")
        XCTAssertEqual(CaptureAudit.audit(workdir: root), [])
        try Files.write(Files.join(root, "App", "A.swift"), Self.start + "r.record()\n")
        XCTAssertEqual(CaptureAudit.audit(workdir: root).count, 2)
        try Files.write(Files.join(root, "Packages", "Sound", "Tests", "SoundTests", "M.swift"), Self.level)
        XCTAssertEqual(CaptureAudit.audit(workdir: root).count, 2, "a test looks, the app does not")
        try Files.write(Files.join(root, "Packages", "Sound", "Sources", "M.swift"), Self.level)
        XCTAssertEqual(CaptureAudit.audit(workdir: root).count, 1, "the level is read in a package of the app")
    }

    /// Opening an app to look into its recording must go on working: only the studio's tests fail on it.
    func testOnlyTestsFailOnIt() throws {
        let root = Files.join(tmp, "app")
        try Files.write(Files.join(root, "A.swift"), Self.start + "r.record()\n")
        XCTAssertEqual(CaptureAudit.audit(workdir: root, action: "test").count, 2)
        XCTAssertEqual(CaptureAudit.audit(workdir: root, action: "build"), [])
    }

    func testWhichCriteriaNeedTheMicrophoneOrTheCamera() {
        for c in ["The person can record a voice note and play it back", "Recording a voice note while editing one alarm keeps the other", "A sound recording is at most 30 s long",
                  "Camera preview shows the live feed", "It says so when microphone access is denied", "The voice recorder saves a take", "The person can record a memo of 29 seconds",
                  "Both cameras can be chosen", "Record up to 30 seconds of audio", "A voice note can be recorded again", "Dictation fills in the title", "Tap Record voice note, then Stop"] {
            XCTAssertTrue(Verification.needsCapture(c), c)
            XCTAssertTrue(Verification.inferredMethods(c).contains("real-device"), c)
        }
        for c in ["The history records each wake time", "The list sorts items by name", "The best record is shown first", "The alarm rings at the set time",
                  "The camera follows the player", "The third-person camera never enters a wall", "Plays a sound when a new record is set", "When a new record is set, a sound plays",
                  "The history records each wake time and the sound it rang with"] {
            XCTAssertFalse(Verification.needsCapture(c), c)
        }
    }

    func testTheCameraOfAGameIsNoHardware() {
        for c in ["The camera zooms out when the boss appears", "Pinching zooms the camera", "The camera is centred on the player"] {
            XCTAssertFalse(Verification.needsCapture(c, game: true), c)
        }
        for c in ["The front camera shows the player's face", "It says so when camera access is denied", "The player can record a voice line"] {
            XCTAssertTrue(Verification.needsCapture(c, game: true), c)
        }
        XCTAssertTrue(Verification.needsCapture("Pinching zooms the camera"), "in an app it is the real one")
    }

    /// A fix that comes back gets the criterion "… on a real device", which stood in for the report itself.
    func testARepeatedFixIsStillAboutTheMicrophone() throws {
        let w: JSON = ["id": 1, "kind": "fix", "title": "I cannot record voice notes on my iPhone", "payload": [:]]
        let rows = Proof.requirements(w, ["Every earlier delivery path is cleaned up on upgrade on a real device."], .null)
        XCTAssertEqual(rows.map { $0["id"].s }, ["AC0", "AC1"])
        XCTAssertTrue(rows[0]["capture"].truthy && rows[0]["needs"].strings.contains("real-device"), rows[0].dump())
        XCTAssertEqual(Proof.requirements(w, ["The person can record a voice note on an iPhone."], .null).map { $0["id"].s }, ["AC1"], "a criterion says it already")
    }

    /// The studio ran the pilot app for 20 seconds, nobody tapped "Record", and that was the proof.
    func testAnAppThatStayedUpHasNotShownThatItRecords() throws {
        try Config.set("learn.needs.enabled", false)
        defer { try? Config.set("learn.needs.enabled", true) }
        let wid = try Projects.enqueue(slug, "feature", "Notes"), work = try XCTUnwrap(DB.work(wid))
        let criteria = ["The person can record a voice note of 29 seconds", "The nearest shop is chosen by location"]
        let report: JSON = ["acceptance_checks": .array(criteria.map { ["criterion": J($0), "passed": true, "method": "simulator", "evidence": "a test"] })]
        for (kind, check) in [("simulator", "test"), ("real-device", "runtime")] {
            try DB.x("INSERT INTO evidence(project,work_id,commit_sha,kind,check_name,target,device,result) VALUES(?,?,'c',?,?,?,'Sample','pass')", slug, wid, kind, check, kind)
        }
        func items() throws -> [JSON] { try Proof.ledger(work, criteria: criteria, report: report, candidate: "c")["items"].arr }
        XCTAssertEqual(try items().map { $0["missing"].strings }, [["real-device"], []])
        XCTAssertEqual(try items()[0]["devices"].strings, ["ipad", "iphone"])
        func measured(_ target: String, _ result: String = "pass") throws {
            try DB.x("INSERT INTO evidence(project,work_id,commit_sha,kind,check_name,target,device,result,summary) VALUES(?,?,'c','runtime','AC1',?,'Sample',?,'4.2 s at -18 dB')", slug, wid, target, result)
        }
        try measured("ipad (iPad (A16))")
        XCTAssertEqual(try items()[0]["status"].s, "missing", "it recorded on the iPad, and saved silence on the iPhone")
        XCTAssertEqual(try items()[0]["devices"].strings, ["iphone"])
        let question = Proof.ownerAction(Proof.quickChecks(["items": .array(try items())]), candidate: "c", mac: false, deviceRun: .null)
        XCTAssertTrue(question.hasPrefix("On a physical iPhone, while no Mac shows its screen"), question)
        try measured("iphone (iPhone 17)", "fail")
        XCTAssertEqual(try items()[0]["status"].s, "failed")
        try measured("ipad (iPad (A16))")
        XCTAssertEqual(try items()[0]["status"].s, "failed", "a later pass on the other device does not hide it")
        try measured("iphone (iPhone 17)")
        XCTAssertEqual(try items().map { $0["status"].s }, ["proven", "proven"], "the app measured the take itself, on both")
        try DB.x("DELETE FROM evidence WHERE kind='runtime'")
        _ = try Verification.recordOwner(work, candidate: "c", passed: true, detail: "", checks: [Proof.sentences(criteria[0])], checkId: "AC1")
        XCTAssertEqual(try items().map { $0["status"].s }, ["proven", "proven"], "the owner heard it")
    }

    /// The question said "on a physical iPhone or iPad": it worked on the iPad, and Device Hub had the screen and the microphone of the iPhone.
    func testTheOwnerTriesItOnEachDeviceWhileNoMacShowsIt() throws {
        func asked(_ check: String, _ types: [String], mac: Bool = false) -> String {
            Proof.ownerAction([["id": "AC1", "check": J(check), "devices": J(types)]], candidate: "c", mac: mac, deviceRun: .null)
        }
        let take = "The person can record a voice note", both = asked(take, ["iphone", "ipad"])
        XCTAssertTrue(both.hasPrefix("On a physical iPhone and then on a physical iPad"), both)
        XCTAssertTrue(both.contains("while no Mac shows its screen (Device Hub, iPhone Mirroring)"), both)
        XCTAssertTrue(Question.ask(both).contains("Device Hub") && Question.ask(both).contains("check the points below for commit c"), Question.ask(both))
        XCTAssertTrue(asked(take, ["iphone"]).contains("On a physical iPhone, while no Mac shows its screen"), asked(take, ["iphone"]))
        XCTAssertTrue(asked(take, ["ipad"]).hasPrefix("On a physical iPad, while no Mac shows its screen"), "Device Hub shows an iPad, too")
        XCTAssertTrue(asked(take, ["iphone"], mac: true).hasPrefix("On this Mac, check 1."))
        XCTAssertTrue(asked("The list is sorted", []).hasPrefix("On a physical iPhone or iPad, check 1."))
        // The question shortens a long report, and the microphone came after the cut.
        let long = "The alarm list. " + String(repeating: "Open the app and wait a moment. ", count: 20) + "Then the microphone gives nothing."
        let wid = try Projects.enqueue(slug, "fix", "Notes", payload: ["instructions": J(long)]), work = try XCTUnwrap(DB.work(wid))
        try DB.x("INSERT INTO evidence(project,work_id,commit_sha,kind,check_name,target,device,result) VALUES(?,?,'c','real-device','runtime','ipad','Sample','pass')", slug, wid)
        let it = try XCTUnwrap(Proof.ledger(work, criteria: [], report: [:], candidate: "c")["items"].arr.first)
        XCTAssertFalse(it["criterion"].s.contains("microphone"))
        XCTAssertEqual(it["devices"].strings, ["ipad", "iphone"], it.dump())
    }

    /// The owner closed iPhone Mirroring, as the studio had said, and the recording stayed silent: Device Hub showed the iPhone. The iPhone itself
    /// lists such a view as a second display.
    func testAScreenShownOnAMacIsFoundBeforeTheDeviceIsUsed() throws {
        let own: JSON = ["name": "LCD", "primary": true, "type": ["integrated": [:]]], view: JSON = ["name": "Wireless", "primary": false, "type": ["wireless": [:]]]
        func ready(_ name: String, _ type: String, _ displays: [JSON], available: Bool = true) -> JSON {
            ["name": J(name), "type": J(type), "udid": J(name), "paired": true, "available": .bool(available), "dev_mode": true, "displays": .array(displays)]
        }
        let phone = ready("Sample phone", "iPhone", [own, view]), pad = ready("Sample pad", "iPad", [own])
        XCTAssertEqual(DeviceRun.shown([pad, phone], types: ["iphone", "ipad"]) { $0["displays"].arr }?["name"].s, "Sample phone", "each kind has to show it, so the first device alone says too little")
        XCTAssertNil(DeviceRun.shown([pad, phone], types: ["ipad"]) { $0["displays"].arr }, "the work is not for the iPhone")
        XCTAssertNil(DeviceRun.shown([pad, ready("Old", "iPhone", [own, view], available: false)], types: ["iphone", "ipad"]) { $0["displays"].arr })
        XCTAssertNil(DeviceRun.shown([phone], types: ["iphone"]) { _ in [] }, "an older Xcode does not say")

        try Config.set("proof.audit", "off")
        try DB.kvSet("sim_devices", .array([phone]))
        try DB.kvSet("sim_device_run", [["result": "pass"], ["result": "pass"]])
        func run(_ title: String, _ criterion: String) throws -> (w: Int, next: String) {
            let w = try Projects.enqueue(slug, "feature", title, payload: ["acceptance": [J(criterion)], "platform": "ios"])
            _ = try? Workflow.run(w)
            return (w, try XCTUnwrap(DB.work(w))["next_action"].s)
        }
        let voice = try run("Voice notes", "The person can record a voice note on a real iPhone.")
        XCTAssertTrue(voice.next.contains("Stop showing the screen of Sample phone on a Mac"), voice.next)
        XCTAssertEqual(try DB.q("SELECT id FROM evidence WHERE work_id=? AND kind='real-device'", voice.w).count, 0, "a silent take would have looked like a fault of the app")
        let found = try run("Headphones", "Bluetooth headphones are found on a real device.")
        XCTAssertFalse(found.next.contains("Stop showing"), "nothing else suffers from it: " + found.next)
        XCTAssertEqual(try DB.q("SELECT id FROM evidence WHERE work_id=? AND kind='real-device'", found.w).count, 1)
    }

    func testAgentsHearWhatATestWithAFileDoesNotShow() throws {
        let p = try XCTUnwrap(DB.project(slug))
        XCTAssertTrue(Proof.probeHint([:], p, ["The person can record a voice note"]).contains("averagePower"))
        XCTAssertFalse(Proof.probeHint([:], p, ["The nearest shop is chosen by location"]).contains("averagePower"))
        let w: JSON = ["id": 1, "kind": "fix", "title": "I cannot record voice notes on my iPhone", "payload": [:]]
        XCTAssertTrue(Proof.probeHint(w, p, ["Establish the root cause with reproduction or concrete evidence before claiming the fix."]).contains("averagePower"), "only the report says it")
    }
}
