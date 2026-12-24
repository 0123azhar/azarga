// Which lessons reach the other apps: a fact about Apple's platform as soon as real hardware or the owner has proven the fix, any other
// lesson after it helped twice, and never what names a part of the app it came from.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class LessonSharingTests: Base {
    let fact = "An alarm that has to ring in silent mode needs AlarmKit; a local notification stays silent."
    var repo = "", work = 0

    override func setUpWithError() throws {
        try super.setUpWithError()
        repo = try gitRepo()
        try Files.write(Files.join(repo, "App/Ringer.swift"),
                        "import AlarmKit\nstruct ToneLibrary {\n    static let storeKey = \"lastTone\"\n    func playNext() {}\n}\nextension UNNotificationSound {}\n")
        checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", "code")
        work = try project("tide-table", workdir: repo)
        try DB.x("UPDATE projects SET name='Tide Table', bundle_id='com.me.tidetable'")
    }

    /// The gate has proven the work: its newest round reported `fact`, and `evidence` is what the studio recorded at the candidate.
    private func prove(_ fact: String, _ evidence: (kind: String, check: String, result: String)? = ("real-device", "test", "pass"), pending: Bool = true) throws {
        let head = Git.head(repo)
        try DB.x("INSERT INTO steps(work_id,project,node,state,result) VALUES(?,?,?,?,?)", work, "tide-table", "debug", "done",
                 (["root_cause": "c", "fix_summary": "f", "platform_fact": J(fact)] as JSON).dump())
        if let e = evidence {
            try DB.x("INSERT INTO evidence(ts,project,work_id,kind,check_name,target,device,result,commit_sha) VALUES(?,?,?,?,?,?,?,?,?)",
                     now(), "tide-table", work, e.kind, e.check, "iPhone", "Robin's iPhone", e.result, head)
        }
        var s: JSON = ["work_id": .int(work), "debug_round": 1, "proof_failure": "device", "candidate_sha": J(head)]
        if pending { Lessons.pending(&s, [["summary": "silent"]], ["root_cause": "wrong API", "fix_summary": "other API"], changed: true) }
        Lessons.confirm(&s, "tide-table", "proof", proof: "ran 4 tests on Robin's iPhone")
    }

    private func shared() throws -> [String] { try Lessons.list().filter { $0["project"].s == "all apps" }.map { $0["text"].s } }

    func testAPlatformFactProvenOnADeviceReachesEveryAppAtOnce() throws {
        try prove(fact)
        XCTAssertEqual(try shared(), ["Platform fact: \(fact)"])
        XCTAssertTrue(Lessons.forPrompt("other", "alarm rings in silent mode").contains("needs AlarmKit"))
        XCTAssertTrue(Activity.tail(work).contains("now shared with every app"))
        XCTAssertNotNil(try DB.one("SELECT seq FROM audit WHERE event='lesson.shared' AND work_id=?", work))
        let row = try XCTUnwrap(DB.one("SELECT expires FROM rag_docs WHERE scope='shared'"))
        XCTAssertEqual(row["expires"].dbl, now() + 180 * 86400, accuracy: 60)
        XCTAssertTrue(try Lessons.list("tide-table").contains { $0["text"].s.contains("Proven by: ran 4 tests on Robin's iPhone") })   // stays with the app
    }

    func testTheOwnersObservationAndARunningProbeCountToo() throws {
        try prove(fact, ("owner-observed", "AC1", "pass"), pending: false)          // a fix that was right the first time has no lesson of its own
        XCTAssertEqual(try shared().count, 1)
        try prove("iOS plays a notification sound longer than 30 seconds as the default sound.", ("runtime", "AC1", "pass"))
        XCTAssertEqual(try shared(), ["Platform fact: iOS plays a notification sound longer than 30 seconds as the default sound."])   // one per work item
    }

    func testAFactWithoutRealProofStaysWithTheApp() throws {
        for e in [nil, ("simulator", "test", "pass"), ("mac", "test", "pass"), ("real-device", "test", "fail"), ("real-device", "build", "pass")]
            as [(kind: String, check: String, result: String)?] {
            try DB.x("DELETE FROM evidence")
            try prove(fact, e)
            XCTAssertEqual(try shared(), [], "\(String(describing: e))")
        }
        // proven at another commit than the candidate
        try DB.x("INSERT INTO evidence(ts,project,work_id,kind,check_name,result,commit_sha) VALUES(?,?,?,'real-device','test','pass','0000000')", now(), "tide-table", work)
        try DB.x("DELETE FROM evidence WHERE commit_sha<>'0000000'")
        try prove(fact, nil)
        XCTAssertEqual(try shared(), [])
        // the newest round no longer says it: what an earlier one believed was not what fixed the app
        try prove("")
        XCTAssertEqual(try shared(), [])
    }

    func testWhatNamesThisAppIsNeverShared() throws {
        for text in ["AlarmKit drops an alarm that ToneLibrary schedules twice in one second.",                   // a type of the app
                     "AlarmKit calls playNext only after the alarm was stopped by a person.",                      // a function of the app
                     "UserDefaults loses lastTone when an iPhone restarts before it is unlocked.",                 // a value in its code
                     "AlarmKit needs the file Ringer.swift in the app target to schedule an alarm.",
                     "AlarmKit reads the file tone-7.caf only from the main bundle of the app.",
                     "Tide Table must ask for AlarmKit permission before it schedules an alarm.",
                     "The App Store refuses com.me.tidetable without an AlarmKit usage description.",
                     "AlarmKit alarms ring on Robin's iPhone also when silent mode is switched on.",
                     "AlarmKit shows “Low tide at six” as the title of the alarm on the lock screen.",
                     "iOS stores the sound at /var/mobile/Containers/Data/Application and changes it.",
                     "Ask robin@example.com about the AlarmKit entitlement before the alarm is scheduled.",
                     "Work item #12 showed that AlarmKit alarms outlive the version that made them.",
                     "The button was the wrong colour until the view was redrawn after a change.",                   // nothing about the platform
                     "AlarmKit.", String(repeating: "AlarmKit alarms ring in silent mode. ", count: 20)] {
            try prove(text)
            XCTAssertEqual(try shared(), [], text)
        }
        // names that Apple's own API has are fine, also where the app extends them
        try prove("`UNNotificationSound` plays aiff, wav and caf files from Library/Sounds, and Info.plist needs NSAlarmKitUsageDescription for AlarmManager.shared.alarms.")
        XCTAssertEqual(try shared().count, 1)
    }

    func testALessonThatHelpedTwiceIsSharedOnlyWithoutPartsOfTheApp() throws {
        func helpedTwice(_ text: String) throws {
            _ = try Rag.ingestText("project:tide-table", "lesson:\(sha256Hex(text).prefix(6))", text, "lesson", title: "lesson")
            let id = try XCTUnwrap(DB.one("SELECT MAX(id) id FROM rag_docs WHERE scope='project:tide-table'"))["id"].int
            for _ in 0..<2 { try DB.kvSet(Lessons.usedKey, [String(work): [.int(id)]]); Lessons.outcome(work, passed: true) }
        }
        try helpedTwice("Symptom (verify): no sound\nCause: ToneLibrary starts too late\nFix: call playNext first")
        XCTAssertEqual(try shared(), [])
        XCTAssertTrue(Activity.tail(work).contains("stays with this app"))
        try helpedTwice("Symptom (device): alarm is silent\nCause: a notification follows silent mode\nFix: schedule it with AlarmKit\nProven by: ran 4 tests on Robin's iPhone")
        XCTAssertEqual(try shared(), ["Symptom (device): alarm is silent\nCause: a notification follows silent mode\nFix: schedule it with AlarmKit"])
    }

    func testAgentsAreAskedForTheFactAndMayLeaveItOut() throws {
        for m in [Schemas.debugResult, Schemas.fixResult] {
            let f = try XCTUnwrap(m.fields.first { $0.name == "platform_fact" })
            XCTAssertEqual(f.fallback, "")
        }
    }
}
