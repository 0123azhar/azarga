// Sound and picture that never arrive. Pilot app: "Record" ran on an iPhone and saved 22 ms of silence as a finished note, while permission was
// granted and every test passed: the tests handed the app a finished file, and the device run saw only that the app stayed up on an iPad.
@_spi(Internal) import SwilChainCore
@testable import StudioCore
import XCTest

final class CaptureTests: WorkflowBase {
    static let start = "let r = try AVAudioRecorder(url: url, settings: [:])\n"

    func testATakeThatNobodyListensToFailsTheCheck() {
        let blind = CaptureAudit.problems([("App/Store.swift", Self.start + "self.recorder?.delegate = self\n    self.recorder?.record()\nisRecording = true")])
        guard blind.count == 2 else { return XCTFail(blind.joined(separator: "\n")) }
        XCTAssertTrue(blind[0].contains("App/Store.swift:3") && blind[0].contains("record()"), blind[0])
        XCTAssertTrue(blind[1].contains("averagePower") && blind[1].contains("iPhone Mirroring"), blind[1])
        for line in ["recorder.record()", "_ = recorder.record(forDuration: 29)", "audioRecorder!.record() // go"] {
            XCTAssertEqual(CaptureAudit.problems([("A.swift", Self.start + line + "\nr.averagePower(forChannel: 0)")]).count, 1, line)
        }
    }

    func testATakeThatIsCheckedPasses() {
        let level = "\nr.isMeteringEnabled = true\nlet db = r.averagePower(forChannel: 0)"
        for line in ["guard r.record() else { throw Failure.noMicrophone }", "let began = r.record()", "if !recorder.record(forDuration: 29) { tell() }", "return recorder.record()"] {
            XCTAssertEqual(CaptureAudit.problems([("A.swift", Self.start + line + level)]), [], line)
        }
        XCTAssertEqual(CaptureAudit.problems([("A.swift", Self.start + "guard r.record() else { return }"), ("Level.swift", level)]), [], "the level is read in another file")
        XCTAssertEqual(CaptureAudit.problems([("A.swift", "history.record()\n// AVAudioRecorder is not used\nstore.recorder.record()")]), [], "no sound is recorded here")
    }

    func testTheAuditReadsTheAppAndNotItsTests() throws {
        let root = Files.join(tmp, "repo")
        try Files.write(Files.join(root, "Tests", "T.swift"), Self.start + "r.record()\n")
        XCTAssertEqual(CaptureAudit.audit(workdir: root), [])
        try Files.write(Files.join(root, "App", "A.swift"), Self.start + "r.record()\n")
        XCTAssertEqual(CaptureAudit.audit(workdir: root).count, 2)
    }

    func testWhichCriteriaNeedTheMicrophoneOrTheCamera() {
        for c in ["The person can record a voice note and play it back", "Recording a voice note while editing one alarm keeps the other", "A sound recording is at most 30 s long",
                  "Camera preview shows the live feed", "It says so when microphone access is denied"] {
            XCTAssertTrue(Verification.needsCapture(c), c)
            XCTAssertTrue(Verification.inferredMethods(c).contains("real-device"), c)
        }
        for c in ["The history records each wake time", "The list sorts items by name", "The best record is shown first", "The alarm rings at the set time"] {
            XCTAssertFalse(Verification.needsCapture(c), c)
        }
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
        try DB.x("INSERT INTO evidence(project,work_id,commit_sha,kind,check_name,target,device,result,summary) VALUES(?,?,'c','runtime','AC1','iphone','Sample','pass','4.2 s at -18 dB')", slug, wid)
        XCTAssertEqual(try items().map { $0["status"].s }, ["proven", "proven"], "the app measured the take itself")
        try DB.x("DELETE FROM evidence WHERE kind='runtime'")
        _ = try Verification.recordOwner(work, candidate: "c", passed: true, detail: "", checks: [Proof.sentences(criteria[0])], checkId: "AC1")
        XCTAssertEqual(try items().map { $0["status"].s }, ["proven", "proven"], "the owner heard it")
    }

    /// The question said "on a physical iPhone or iPad": it worked on the iPad, and the iPhone was tried in a window of iPhone Mirroring.
    func testTheOwnerTriesItOnEachDeviceAndNotThroughMirroring() {
        func asked(_ check: String, _ types: Set<String>, mac: Bool = false) -> String {
            Proof.ownerAction([["id": "AC1", "check": J(check)]], candidate: "c", mac: mac, deviceRun: .null, types: types)
        }
        let take = "The person can record a voice note", both = asked(take, ["iphone", "ipad"])
        XCTAssertTrue(both.hasPrefix("On a physical iPhone and then on a physical iPad"), both)
        XCTAssertTrue(both.contains("not through iPhone Mirroring"), both)
        XCTAssertTrue(Question.ask(both).contains("iPhone Mirroring") && Question.ask(both).contains("check the points below for commit c"), Question.ask(both))
        XCTAssertTrue(asked(take, ["iphone"]).contains("On a physical iPhone, not through iPhone Mirroring"), asked(take, ["iphone"]))
        XCTAssertTrue(asked(take, ["ipad"]).hasPrefix("On a physical iPad, check 1."), "an iPad has no mirroring")
        XCTAssertTrue(asked(take, ["iphone"], mac: true).hasPrefix("On this Mac, check 1."))
        XCTAssertTrue(asked("The list is sorted", ["iphone", "ipad"]).hasPrefix("On a physical iPhone or iPad, check 1."))
    }

    func testAgentsHearWhatATestWithAFileDoesNotShow() throws {
        let p = try XCTUnwrap(DB.project(slug))
        XCTAssertTrue(Proof.probeHint([:], p, ["The person can record a voice note"]).contains("averagePower"))
        XCTAssertFalse(Proof.probeHint([:], p, ["The nearest shop is chosen by location"]).contains("averagePower"))
    }
}
