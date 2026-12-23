// What a review has to say before the studio merges by itself. In every case here something got on the branch that its own review did not approve.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class FactoryReviewTests: FactoryCase {
    override func setUpWithError() throws { try super.setUpWithError(); hub.squash = false }             // so that main holds the commits themselves

    // What QA says is up to each test.
    let no: JSON = ["qa": ["verdict": "fail", "findings": [["severity": "P0", "title": "Deletes all data", "detail": "d", "file": "A.swift"]]], "debug": ["files_changed": [], "fix_summary": "no change"]]
    func qa(rejects: Bool) throws {
        try DB.kvSet("sim", rejects ? ["claude": ["used_pct": 10, "data": no], "codex": ["used_pct": 30, "data": no]] : ["claude": ["used_pct": 10], "codex": ["used_pct": 30]])
    }
    func onMain(_ commit: String) -> Bool { Sh.run(["git", "-C", hub.bare, "merge-base", "--is-ancestor", commit, "main"]).ok }
    /// The owner runs Build of this item again, QA finds a P0, and the owner cancels it. Returns the rejected commit.
    func rejected(_ id: Int) throws -> String {
        try qa(rejects: true); _ = AppState.runStep(id, "build"); try work()
        XCTAssertEqual(try DB.work(id)!["state"].s, "blocked")
        _ = try Projects.setWorkState(id, "cancel", actor: "owner"); try qa(rejects: false)
        return tip()
    }

    func tip() -> String { Git.run(repo, "rev-parse", "-q", "--verify", "refs/heads/factory/1-first") }

    /// A check on top of the new main had begun and waited for a locked device while the item ran again. It has no review of its own.
    func testACorrectionThatWaitedDoesNotTakeRejectedWorkAlong() throws {
        hub.squash = false; _ = try opened()
        let item = try row(1)["work_id"].int
        try push("base1.txt", "x"); try round(); let check = try row(1)["followup"].int
        try DB.kvSet("sim_checks", ["blocked"]); try work()
        let bad = try rejected(item)
        _ = try Projects.setWorkState(check, "resume"); try work(); try round(3)
        XCTAssertFalse(onMain(bad)); XCTAssertEqual(try state(1), "open"); XCTAssertNil(try row(1)["followup"].optInt)
        // The item again from Build: this time its review has seen everything on the branch.
        _ = AppState.runStep(item, "build"); try work(); try round(); try turnAround(2)
        XCTAssertTrue(onMain(bad))
    }

    /// "Build and test" of an earlier correction, or of the item itself, runs the checks on what is there and asks no review.
    func testAStepWithoutAReviewExplainsNoOtherWork() throws {
        hub.squash = false; let n = try opened(), item = try row(1)["work_id"].int
        try push("base1.txt", "x"); try round(); let first = try row(1)["followup"].int; try work()
        hub.pulls[n]!.checks = [check("test", "")]; try round()
        let bad = try rejected(item)
        _ = AppState.runStep(first, "verify"); try work(); hub.pulls[n]!.checks = []; try round(3)
        XCTAssertFalse(onMain(bad))
    }

    func testTheItemDoesNotExplainARejectedCorrection() throws {
        hub.squash = false; let n = try opened(), item = try row(1)["work_id"].int
        hub.pulls[n]!.checks = [check("test", "FAILURE")]; try round(); let fix = try row(1)["followup"].int
        try qa(rejects: true); try work(); _ = try Projects.setWorkState(fix, "cancel", actor: "owner"); let bad = Git.run(repo, "rev-parse", "factory/1-first"); try round()
        try qa(rejects: false); _ = AppState.runStep(item, "verify"); try work()
        hub.pulls[n]!.checks = []; try round(4)
        XCTAssertFalse(onMain(bad))
        // With the item's review, as the studio says, it goes out. What was cancelled still needs a yes.
        _ = AppState.runStep(item, "build"); try work(); try round(3)
        XCTAssertFalse(onMain(bad)); XCTAssertTrue(try told().last!.contains("no review has approved"))
        try answer(Decide.approve); try round()
        XCTAssertTrue(onMain(bad))
    }

    /// QA adds tests of its own after the checks have run. They have to pass as well, and belong to what was checked.
    func testTheTestsOfTheReviewAreCheckedToo() throws {
        hub.issue(1, "First"); try turn(.auto); try round()
        try DB.kvSet("sim_checks", ["pass", "fail"])
        let slow: JSON = ["claude": ["used_pct": 10, "delay_s": 0.6], "codex": ["used_pct": 30, "delay_s": 0.6]]; try DB.kvSet("sim", slow)
        let path = Files.join(wt, "Tests/New.swift")
        let writer = Thread {
            for _ in 0..<600 {
                if (try? DB.one("SELECT 1 FROM steps WHERE node='qa' AND state='running'")) ?? nil != nil { try? Files.write(path, "a test"); return }
                usleep(50_000)
            }
        }
        writer.start(); try work(); try qa(rejects: false); try round(3)
        let nodes = try DB.q("SELECT node FROM steps ORDER BY id").map { $0["node"].s }
        XCTAssertTrue(nodes.contains("debug"), "\(nodes)"); XCTAssertEqual(try state(1), "landed"); XCTAssertEqual(hub.file("Tests/New.swift"), "a test")
        XCTAssertTrue(try Factory.checked(p, try row(1)["head"].s))
    }

    /// Approved, but no checks have run on it: the owner decides, also without any on GitHub.
    func testWhatNothingHasCheckedNeedsAYes() throws {
        let n = try opened(), item = try row(1)["work_id"].int; hub.pulls[n]!.checks = [check("t", "")]
        try rerun(item, checked: false) { [self] in try add("c2.txt") }; hub.pulls[n]!.checks = []; try round(3)
        XCTAssertNil(hub.file("c2.txt")); XCTAssertTrue(try told().last!.contains("checks have not passed"))
        try answer(Decide.approve); try round()
        XCTAssertEqual(hub.file("c2.txt"), "c2.txt")
    }

    /// The last result of each check counts, whoever ran it.
    func testAFailureAfterwardsCounts() throws {
        _ = try opened(); let head = try row(1)["head"].s, p = try DB.project("demo")!
        XCTAssertTrue(try Factory.checked(p, head))
        for (result, ok) in [("fail", false), ("pass", true)] {
            try DB.x("INSERT INTO evidence(ts,project,kind,check_name,target,result,commit_sha) VALUES(?,'demo','simulated','xcode.test','sim',?,?)", now(), result, String(head.prefix(10)))
            XCTAssertEqual(try Factory.checked(p, head), ok, result)
        }
    }

    /// Two reviews disagree about the same commit. The second one hears what the first has found, and the owner has the last word.
    func testASecondOpinionIsNoApproval() throws {
        for (i, again) in ["retry", "qa"].enumerated() {
            hub.issue(i + 1, ["First", "Second"][i]); try turn(.auto); try turnAround()
            let n = try row(i + 1)["pr"].int, item = try row(i + 1)["work_id"].int, branch = try row(i + 1)["branch"].s; hub.pulls[n]!.checks = [check("t", "")]
            try qa(rejects: true); _ = AppState.runStep(item, "build"); try work(); try qa(rejects: false)
            let bad = Git.run(repo, "rev-parse", branch)
            if again == "retry" { _ = try Projects.setWorkState(item, "resume", actor: "owner") } else { _ = AppState.runStep(item, "qa") }
            try work(); XCTAssertEqual(try DB.work(item)!["state"].s, "done")
            hub.pulls[n]!.checks = []; try round(3)
            XCTAssertFalse(onMain(bad), again); XCTAssertTrue(try told().last!.contains("left 1 finding open"), again)
            // An answer to it in the code, and a review that knows of it: that is settled.
            hub.pulls[n]!.checks = [check("t", "")]; try round(); _ = AppState.runStep(item, "build"); try work(); hub.pulls[n]!.checks = []; try round(3)
            XCTAssertTrue(onMain(bad), again)
        }
    }

    /// `/fix` was answered, a commit by hand holds the answer back, and the owner merges on GitHub. The next pull request has the answer.
    func testAHeldBackAnswerComesWithTheNextOne() throws {
        let n = try opened(), item = try row(1)["work_id"].int; hub.pulls[n]!.checks = [check("t", "")]
        hub.pulls[n]!.comments.append(["author": ["login": "me"], "authorAssociation": "OWNER", "createdAt": "2026-12-23T10:03:00Z", "body": "/fix Call it Night mode"])
        try round()
        try rerun(try row(1)["followup"].int) { [self] in try add("night.txt"); try commitByHand("left.txt") }
        try round(); hub.land(n); try round(2)
        _ = AppState.runStep(item, "build"); try work(); try round()
        XCTAssertEqual(hub.pulls.count, 2); XCTAssertEqual(hub.file("night.txt", on: try row(1)["branch"].s), "night.txt")
    }

    /// The checks of an item leave a file behind, and the next item starts. That is not about the pull request of the first.
    func testAFileLeftBehindDoesNotHoldTheMerge() throws {
        let n = try opened(); hub.pulls[n]!.checks = [check("t", "")]; try round()
        try Files.write(Files.join(wt, "Package.resolved"), "generated"); hub.issue(2, "Second"); try round(); try work(); try round()
        XCTAssertNotEqual(tip(), try row(1)["head"].s)
        hub.pulls[n]!.checks = []; try round(2)
        XCTAssertEqual(hub.pulls[n]?.state, "MERGED"); XCTAssertNil(hub.file("Package.resolved")); XCTAssertTrue(try told().contains { $0.contains("has commits that are not in it") })
    }

    /// git throws old commits away after a while.
    func testAnItemWhoseOldCommitsAreGoneRunsAgain() throws {
        hub.squash = true; _ = try opened(); let item = try row(1)["work_id"].int; try round(2)
        try DB.x("UPDATE deliveries SET state='merged', seen=?", String(repeating: "1", count: 40))
        _ = AppState.runStep(item, "build"); try work(); try round()
        XCTAssertEqual(hub.pulls.count, 2)
    }

    /// The owner lets an item go on after its review said no. That is their word on the item, not yet on the merge.
    func testWorkThatWentOnAgainstItsReviewNeedsAYes() throws {
        let n = try opened(), item = try row(1)["work_id"].int
        hub.pulls[n]!.checks = [check("test", "")]; try qa(rejects: true); _ = AppState.runStep(item, "build"); try work(); try qa(rejects: false)
        XCTAssertEqual(try DB.work(item)!["state"].s, "blocked")
        _ = AppState.runStep(item, "acceptance_gate"); try work()
        XCTAssertEqual(try DB.work(item)!["state"].s, "done")
        hub.pulls[n]!.checks = []; try round(4)
        XCTAssertEqual(hub.pulls[n]?.state, "OPEN"); XCTAssertEqual(try Decide.items().filter { $0["approval"].truthy }.count, 1)
    }

    /// The studio was closed after main came into the branch and before the check began.
    func testACheckGoesOnAfterItsMergeOfMain() throws {
        let n = try opened(); try push("base1.txt", "x"); try round()
        _ = try Factory.begin(DB.project("demo")!, work: try row(1)["followup"].int)
        try work(); try round(2)
        XCTAssertEqual(hub.pulls[n]?.state, "MERGED")
    }

    /// The owner cancelled that check instead. main is in the branch now, and nothing has checked the two together.
    func testWhatNobodyHasCheckedOnTopOfMainIsNotSent() throws {
        let n = try opened(), item = try row(1)["work_id"].int, head = hub.tip("factory/1-first")
        try push("base1.txt", "x"); try round(); let check = try row(1)["followup"].int
        _ = try Factory.begin(DB.project("demo")!, work: check); _ = try Projects.setWorkState(check, "cancel"); try round()
        _ = AppState.runStep(item, "acceptance_gate"); try work()
        XCTAssertEqual(try DB.work(item)!["state"].s, "done")
        try round(3)
        XCTAssertEqual(hub.tip("factory/1-first"), head); XCTAssertEqual(hub.pulls[n]?.state, "OPEN")
    }

    /// The checks of its new commit wait for a device, and the owner cancels it. Then a later step runs, which asks no review.
    func testACommitWithoutAReviewNeedsAYes() throws {
        for (i, key) in ["package", "acceptance_gate"].enumerated() {
            hub.issue(i + 1, ["First", "Second"][i]); try turn(.auto); try turnAround()
            let n = try row(i + 1)["pr"].int, item = try row(i + 1)["work_id"].int, branch = try row(i + 1)["branch"].s; hub.pulls[n]!.checks = [check("t", "")]
            try DB.kvSet("sim_checks", ["blocked"]); _ = AppState.runStep(item, "build"); try work()
            _ = try Projects.setWorkState(item, "cancel", actor: "owner"); try DB.kvSet("sim_checks", [])
            let new = Git.run(repo, "rev-parse", branch)
            _ = AppState.runStep(item, key); try work(); hub.pulls[n]!.checks = [check("t", "SUCCESS")]; try round(3)
            XCTAssertFalse(onMain(new), key); XCTAssertTrue(try told().last!.contains("no review has approved"), key)
            try answer(Decide.approve); try round()
            XCTAssertTrue(onMain(new), key)
        }
    }

    /// The review of a correction is about the correction. A yes to it is none to what another review has rejected below it.
    func testTheReviewOfACorrectionDoesNotOverruleAnother() throws {
        let n = try opened(), item = try row(1)["work_id"].int
        hub.pulls[n]!.checks = [check("test", "FAILURE")]; try round(); let fix = try row(1)["followup"].int; try work(); hub.pulls[n]!.checks = [check("test", "")]; try round()
        let bad = try rejected(item)
        _ = AppState.runStep(fix, "qa"); try work(); hub.pulls[n]!.checks = []; try round(3)
        XCTAssertFalse(onMain(bad)); XCTAssertEqual(try state(1), "open")
    }

    /// Findings that a product was packaged with belong to it, also when it goes on in the next pull request.
    func testFindingsGoAlongIntoTheNextPullRequest() throws {
        try turn(.auto); try qa(rejects: true)
        try Projects.enqueue("demo", "product", "Ship it", payload: ["idea": "x"]); try work(); try round(2)
        let n = try row()["pr"].int, item = try row()["work_id"].int
        try answer(Decide.approve); try qa(rejects: false); try push("base1.txt", "x"); try round(); try work(); try round()
        hub.pulls[n]!.checks = [check("t", "")]; try round()
        try qa(rejects: true); _ = AppState.runStep(item, "build"); try work(); hub.land(n); try round()
        try qa(rejects: false); for _ in 0..<4 { try round(); try work() }
        try round()
        XCTAssertEqual(hub.pulls.count, 2); XCTAssertEqual(hub.pulls[n + 1]?.state, "OPEN"); XCTAssertTrue(hub.pulls[n + 1]!.body.contains("left 1 finding open"), hub.pulls[n + 1]!.body)
    }

    /// Marks that a correction left are found whoever ends the work.
    func testMarksStayOutWhoeverEndsTheWork() throws {
        let n = try opened(), item = try row(1)["work_id"].int
        hub.pulls[n]!.checks = [check("t", "")]; try rerun(item) { [self] in try add("c.txt") }; try round()
        try push("c.txt", "other"); hub.pulls[n]!.checks = []; try round(); try work(); try round()
        XCTAssertEqual(try state(1), "yours")
        _ = AppState.runStep(item, "build"); try work(); try round(4)
        XCTAssertEqual(try state(1), "yours"); XCTAssertEqual(hub.file("c.txt"), "other")
        // The owner merges what was delivered before. The rest goes on, and its marks still stay here.
        checkedGit(hub.bare, "update-ref", "refs/heads/main", hub.tip("factory/1-first")); hub.pulls[n]!.state = "MERGED"; hub.pulls[n]!.mergeCommit = hub.tip("main")
        try round(3)
        XCTAssertEqual(hub.pulls.count, 1); XCTAssertEqual(try state(1), "yours"); XCTAssertTrue(try row(1)["note"].s.contains("conflict marks"))
    }

    /// Its review said yes, the device did not, and the owner cancelled it. A later review of the item brings it out, and the merge waits for a yes.
    func testAnApprovedStepThatWasCancelledNeedsAYes() throws {
        let n = try opened(), item = try row(1)["work_id"].int
        hub.pulls[n]!.checks = [check("test", "FAILURE")]; try round(); let fix = try row(1)["followup"].int
        try rerun(fix) { [self] in try add("unwanted.txt"); try approve(fix); throw StudioError.blocked("verification needed: it does not work on the phone") }
        _ = try Projects.setWorkState(fix, "cancel", actor: "owner"); try round()
        _ = AppState.runStep(item, "build"); try work(); hub.pulls[n]!.checks = []; try round(3)
        XCTAssertNil(hub.file("unwanted.txt")); XCTAssertTrue(try told().last!.contains("no review has approved"))
    }

    /// `/fix` was answered, and a commit by hand holds the answer back. The version without it must not be merged meanwhile.
    func testAHeldBackAnswerHoldsTheMerge() throws {
        let n = try opened(); hub.pulls[n]!.checks = [check("t", "")]
        hub.pulls[n]!.comments.append(["author": ["login": "me"], "authorAssociation": "OWNER", "createdAt": "2026-12-23T10:03:00Z", "body": "/fix Call it Night mode"])
        try round()
        try rerun(try row(1)["followup"].int) { [self] in try add("night.txt"); try commitByHand("left.txt") }
        hub.pulls[n]!.checks = []; try round(3)
        XCTAssertEqual(hub.pulls[n]?.state, "OPEN"); XCTAssertEqual(try told().filter { $0.hasPrefix("Not sent") }.count, 1)
    }
    private func commitByHand(_ file: String) throws { try Files.write(Files.join(wt, file), "x"); checkedGit(wt, "add", "-A"); checkedGit(wt, "commit", "-qm", "by hand") }

    /// main moves on and checks run meanwhile. That is no news about the commits.
    func testNotSentIsSaidOnce() throws {
        let n = try opened(), item = try row(1)["work_id"].int; hub.pulls[n]!.checks = [check("t", "")]
        _ = try rejected(item)
        for i in 0..<3 { hub.pulls[n]!.checks = []; try push("b\(i).txt", "x"); try round(2); hub.pulls[n]!.checks = [check("t", "")]; try round() }
        XCTAssertEqual(try told().filter { $0.hasPrefix("Not sent") }.count, 1)
    }

    /// A short fix goes without a review elsewhere. Here nobody else would look at it.
    func testASmallFixIsReviewedInAuto() throws {
        try Config.set("small_fix.enabled", true)
        for (i, mode) in [Factory.Mode.trial, .auto].enumerated() {
            try turn(mode); hub.issue(i + 1, ["Typo in the title", "Wrong colour of a link"][i], labels: ["factory", "bug"]); try turnAround()
            let nodes = try DB.q("SELECT node FROM steps WHERE work_id=? ORDER BY id", try row(i + 1)["work_id"]).map { $0["node"].s }
            XCTAssertTrue(nodes.contains("quick_fix"), "\(nodes)"); XCTAssertEqual(nodes.contains("qa"), mode == .auto, "\(mode): \(nodes)")
        }
    }

    /// Both sides raised the version. The studio settles that itself, and nobody has to be asked.
    func testSettledVersionNumbersNeedNoYes() throws {
        try push("app.json", "{\n  \"version\": \"1.0.0\"\n}\n")
        let n = try opened(), item = try row(1)["work_id"].int
        hub.pulls[n]!.checks = [check("t", "")]
        try rerun(item) { [self] in try Files.write(Files.join(wt, "app.json"), "{\n  \"version\": \"1.0.1\"\n}\n"); try add("more.txt") }; try round()
        try push("app.json", "{\n  \"version\": \"1.0.2\"\n}\n"); hub.pulls[n]!.checks = []
        try turnAround(2)
        XCTAssertEqual(hub.pulls[n]?.state, "MERGED"); XCTAssertTrue(hub.file("app.json")!.contains("1.0.2"))
    }
}
