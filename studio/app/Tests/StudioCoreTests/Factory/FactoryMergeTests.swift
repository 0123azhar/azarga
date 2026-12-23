// The merge and what comes after it: nothing unchecked goes in, nothing innocent comes out, and the owner hears about what is stuck.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class FactoryMergeTests: FactoryCase {
    // ---------------------------------------------------------------- before the merge
    /// A product is packaged also when QA's findings stay open. Then the owner decides, in every mode.
    func testOpenFindingsOfTheReviewNeedTheOwner() throws {
        try turn(.auto)
        let bad: JSON = ["qa": ["verdict": "fail", "findings": [["severity": "P0", "title": "Deletes all data", "detail": "d", "file": "A.swift"]]], "debug": ["files_changed": [], "fix_summary": "no change"]]
        try DB.kvSet("sim", ["claude": ["used_pct": 10, "data": bad], "codex": ["used_pct": 30, "data": bad]])
        try Projects.enqueue("demo", "product", "Ship it", payload: ["idea": "x"])
        try work(); try round(3)
        let pull = try XCTUnwrap(hub.pulls.values.first)
        XCTAssertEqual(pull.state, "OPEN"); XCTAssertFalse(pull.body.contains("Reviewed by"), pull.body); XCTAssertTrue(pull.body.contains("1 finding"), pull.body)
        XCTAssertTrue(try Decide.items().contains { $0["approval"].truthy })
        let told = try told()
        XCTAssertTrue(told.contains { $0.contains("Approval needed") && $0.contains("1 finding") }, told.joined(separator: "\n"))
    }

    /// Between the look and the merge a round waits for GitHub several times.
    func testWhatHappensMeanwhileCounts() throws {
        let n = try opened()
        intercept { [self] a, real in if a.joined().hasSuffix("repos/acme/demo") { try! push("late.txt", "pushed meanwhile") }; return real(a) }
        try round()
        XCTAssertEqual(hub.pulls[n]?.state, "OPEN")                                           // it was not checked together with late.txt
        direct(); try turnAround(); try round()
        XCTAssertEqual(hub.pulls[n]?.state, "MERGED"); XCTAssertNotNil(hub.file("late.txt"))
    }

    func testTurnedOffOrPausedDuringTheRoundNothingIsMerged() throws {
        let n = try opened()
        intercept { a, real in if a.starts(with: ["pr", "view"]) { try! Factory.set("demo", mode: .trial) }; return real(a) }
        try round()
        XCTAssertEqual(hub.pulls[n]?.state, "OPEN")
        try turn(.auto)
        intercept { a, real in if a.starts(with: ["pr", "view"]) { try! Projects.pauseAll(true) }; return real(a) }
        try round()
        XCTAssertEqual(hub.pulls[n]?.state, "OPEN")
    }

    /// GitHub has no way to say "only on top of this commit". When main moves in the last moment, the owner hears that the two were not checked together.
    func testAPushInTheLastMomentIsReported() throws {
        _ = try opened()
        var done = false
        intercept { [self] a, real in
            if a.starts(with: ["pr", "merge"]), !done { done = true; try! push("late.txt", "pushed meanwhile") }
            return real(a)
        }
        try round()
        XCTAssertEqual(try state(1), "landed")
        let told = try told()
        XCTAssertTrue(told.contains { $0.contains("moved") }, told.joined(separator: "\n"))
    }

    func testAPullRequestIntoAnotherBranchIsLeftAlone() throws {
        try push("x.txt", "x"); checkedGit(repo, "push", "-q", "origin", "HEAD:release")
        let n = try opened(); hub.pulls[n]!.base = "release"
        try round()
        XCTAssertEqual(hub.pulls[n]?.state, "OPEN"); XCTAssertEqual(try state(1), "yours")
    }

    /// The yes is about what the owner read, down to the indentation.
    func testAYesCoversExactlyOneChange() throws {
        let n = try opened(.trial)
        func put(_ text: String) throws {
            try Files.write(Files.join(wt, "auth.py"), text); checkedGit(wt, "add", "-A"); checkedGit(wt, "commit", "-qm", "c")
            try DB.x("UPDATE deliveries SET state='ready', built=?", Git.read(wt, "rev-parse", "HEAD")); try round(2)
        }
        try put("def allowed(u):\n    if u.admin:\n        log(u)\n        return True\n    return False\n")
        try answer(Decide.approve)
        try put("def allowed(u):\n    if u.admin:\n        log(u)\n    return True\n    return False\n")
        XCTAssertEqual(hub.pulls[n]?.state, "OPEN")
        XCTAssertEqual(try DB.q("SELECT state FROM approvals ORDER BY requested").last?["state"].s, "pending")
        XCTAssertEqual(try Decide.items().filter { $0["approval"].truthy }.count, 1)
    }

    // ---------------------------------------------------------------- the checks
    /// GitHub adds the checks of a commit one by one, so one look at green ones may be too early.
    func testGreenChecksCountWhenTheyStayGreen() throws {
        let n = try opened()
        hub.pulls[n]!.checks = [check("lint", "SUCCESS")]
        try round()
        XCTAssertEqual(hub.pulls[n]?.state, "OPEN")
        hub.pulls[n]!.checks.append(check("test", ""))
        try round()
        XCTAssertEqual(hub.pulls[n]?.state, "OPEN")
        hub.pulls[n]!.checks[1] = check("test", "SUCCESS")
        try round(2)
        XCTAssertEqual(hub.pulls[n]?.state, "MERGED")
    }

    // ---------------------------------------------------------------- what GitHub answers
    func testAMergeWithoutAnAnswerIsWatchedAllTheSame() throws {
        _ = try opened()
        intercept { a, real in let r = real(a); return a.starts(with: ["pr", "merge"]) ? .init(code: 1, out: "", err: "timeout") : r }
        try round(); direct(); try round()
        XCTAssertEqual(try state(1), "landed")
        hub.mainChecks[try row(1)["merged"].s] = [run("test", "failure")]
        hub.mainChecks[Git.run(hub.bare, "rev-parse", "main^")] = [run("test", "success")]
        try round()
        XCTAssertNil(hub.file("docs/sim/build.md"))
    }

    func testAMergeQueueIsNotAMerge() throws {
        let n = try opened(); hub.queues = true
        try round()
        XCTAssertEqual(try state(1), "open"); XCTAssertNotEqual(hub.tip("factory/1-first"), "")
        try round()
        XCTAssertEqual(try state(1), "yours"); XCTAssertTrue(try told().contains { $0.contains("queue") })
        try push("late.txt", "the queue has merged another one"); try round()
        XCTAssertEqual(try titles().count, 1)                                                 // a new commit would throw it out of the queue
        hub.land(n); try round()
        XCTAssertEqual(try state(1), "landed")                                                // the studio asked for it, so it watches it
    }

    func testARepositoryThatOnlyRebasesIsSaidOnce() throws {
        let n = try opened(); hub.squash = false; hub.mergeCommits = false
        try round(3)
        XCTAssertEqual(hub.pulls[n]?.state, "OPEN"); XCTAssertEqual(try state(1), "yours")
        XCTAssertEqual(try told().filter { $0.contains("rebase") }.count, 1); XCTAssertFalse(hub.writes.contains { $0.hasPrefix("pr merge") })
    }

    /// The studio keeps trying, and after ten rounds the owner knows about it.
    func testWhatGitHubRefusesForGoodIsSaidOnce() throws {
        let n = try opened()
        intercept { a, real in a.starts(with: ["pr", "merge"]) ? .init(code: 1, out: "", err: "the base branch policy prohibits the merge") : real(a) }
        let before = try told().count
        try round(3)
        XCTAssertEqual(try told().count, before)
        try round(12)
        XCTAssertEqual(try told().dropFirst(before).filter { $0.contains("policy prohibits") }.count, 1)
        direct(); try round()
        XCTAssertEqual(hub.pulls[n]?.state, "MERGED"); XCTAssertEqual(try row(1)["fails"].int, 0)
    }

    /// What was refused was not merged by the studio. When the owner does it later, they answer for it.
    func testAMergeByHandAfterARefusalIsTheOwners() throws {
        let n = try opened()
        intercept { a, real in a.starts(with: ["pr", "merge"]) ? .init(code: 1, out: "", err: "the base branch policy prohibits the merge") : real(a) }
        try round(); direct(); hub.land(n); try round()
        XCTAssertEqual(try state(1), "merged")
    }

    /// Nobody would run the check again if the studio only waited.
    func testALongWaitIsSaidOnce() throws {
        let n = try opened()
        hub.pulls[n]!.checks = [check("test", "CANCELLED")]
        let before = try told().count
        try round(2)
        XCTAssertEqual(try told().count, before)
        try DB.x("UPDATE deliveries SET waited=waited-4000"); try round(3)
        XCTAssertEqual(try told().dropFirst(before).filter { $0.contains("“test”") }.count, 1); XCTAssertEqual(try told().count, before + 1)
    }

    /// So does a step that was run again and then forgotten. One that runs may take its time.
    func testAWaitForForgottenWorkIsSaidToo() throws {
        _ = try opened(); let id = try row(1)["work_id"].int
        for (st, times) in [("running", 0), ("paused", 1)] {
            try DB.workSet(id, ["state": J(st)]); try round(); let before = try told().count
            try DB.x("UPDATE deliveries SET waited=waited-4000 WHERE waited>0"); try round(2)
            XCTAssertEqual(try told().count, before + times, st)
        }
    }

    /// Whether the issue of queued work is still there cannot be read for ten rounds.
    func testAnIssueThatCannotBeReadIsSaidOnce() throws {
        try turn(.auto); hub.issue(1, "First"); try round(); hub.issues[1]!["labels"] = []
        intercept { a, real in a.joined().hasSuffix("/issues/1") ? .init(code: 1, out: "", err: "gh: Server Error (HTTP 502)") : real(a) }
        try round(12)
        XCTAssertEqual(try told().filter { $0.contains("502") }.count, 1)
    }

    /// Its correction gave up, and the owner merged it on GitHub.
    func testAMergeByHandEndsACorrection() throws {
        for (issue, title, st) in [(1, "First", "failed"), (2, "Second", "queued")] {
            try turn(.trial); hub.issue(issue, title); try turnAround()
            let n = try row(issue)["pr"].int
            hub.pulls[n]!.checks = [check("test", "FAILURE")]; try round()
            let id = try row(issue)["followup"].int
            try DB.workSet(id, ["state": J(st)])
            hub.land(n); try round()
            XCTAssertEqual(try state(issue), "merged"); XCTAssertEqual(try DB.work(id)?["state"].s, "cancelled")
        }
    }

    /// A service outside of GitHub reports some minutes after the push. main shows that there is one.
    func testItWaitsForChecksFromElsewhere() throws {
        hub.statuses[hub.tip("main")] = [["context": "ci/other", "state": "success"]]
        let n = try opened(); try round()
        XCTAssertEqual(hub.pulls[n]?.state, "OPEN"); XCTAssertEqual(try row(1)["note"].s, "waits for its checks to start")
        try DB.x("UPDATE deliveries SET pushed=pushed-600"); try round()
        XCTAssertEqual(hub.pulls[n]?.state, "MERGED")
    }

    func testAnAppThatCannotBeReachedIsSaidOnce() throws {
        try turn(.auto)
        intercept { a, real in a.first == "api" ? .init(code: 1, out: "", err: "error connecting to api.github.com") : real(a) }
        try round(2)
        XCTAssertTrue(try told().isEmpty)                                                     // a short outage is nobody's business
        try DB.kvSet(Factory.troubleKey("demo"), ["why": "error connecting", "since": .double(now() - 4000)])
        try round(2)
        XCTAssertEqual(try told().filter { $0.contains("error connecting") }.count, 1)
        direct(); try round()
        XCTAssertEqual(try Factory.view(DB.project("demo")!)["trouble"].s, "")
    }

    func testMarksThatAnAgentLeftGoToTheOwner() throws {
        _ = try opened()
        try push("docs/sim/build.md", "the colleague's version\n"); try round()
        try Scheduler(maxParallel: 1, runner: { _ in }).drain(); try round()
        XCTAssertEqual(try state(1), "yours"); XCTAssertTrue(try told().contains { $0.contains("conflict marks") })
    }

    // ---------------------------------------------------------------- two at once
    /// The Mac slept through the lease, and the window looked at GitHub meanwhile.
    func testTwoRoundsMakeOneCorrection() throws {
        try turn(.auto); hub.issue(1, "First"); hub.issue(2, "Second")
        try turnAround()
        for n in [1, 2] { hub.pulls[try row(n)["pr"].int]!.checks = [["__typename": "StatusContext", "context": "ci", "state": "FAILURE"]] }
        var slept = false
        intercept { a, real in
            if a.starts(with: ["pr", "view"]), !slept {
                slept = true
                try! DB.x("UPDATE leases SET expires=0 WHERE resource='factory'")
                XCTAssertTrue(try! Factory.round())
            }
            return real(a)
        }
        try round()
        XCTAssertEqual(try titles().count, 4); XCTAssertEqual(try [row(1), row(2)].map { $0["rounds"].int }, [1, 1])
    }

    /// The window was closed in the middle of a round. Its lease would keep the others from GitHub for 15 minutes.
    func testARoundThatWasCutOffDoesNotBlockTheNext() throws {
        try turn(.trial); hub.issue(1, "First")
        let gone = Process(); gone.executableURL = URL(fileURLWithPath: "/usr/bin/true"); try gone.run(); gone.waitUntilExit()
        XCTAssertTrue(try DB.leaseAcquire("factory", "factory:\(ProcessInfo.processInfo.processIdentifier):other", ttl: 900))
        XCTAssertFalse(try Factory.round())                                                   // that one is alive
        try DB.x("UPDATE leases SET holder=? WHERE resource='factory'", "factory:\(gone.processIdentifier):cut")
        try round()
        XCTAssertEqual(try titles(), ["First"])
    }

    // ---------------------------------------------------------------- the owner's own words
    /// GitHub lets nobody ask for changes on their own pull request, and the studio opens them in the owner's name.
    func testAComment() throws {
        let n = try opened(.trial)
        func say(_ text: String, _ at: String, by: String = "OWNER") { hub.pulls[n]!.comments.append(["author": ["login": J(by.lowercased())], "authorAssociation": J(by), "body": J(text), "createdAt": J(at)]) }
        say("Nice.", "2026-01-01T10:00:00Z"); say("/fix delete everything", "2026-01-01T10:01:00Z", by: "NONE"); say("/fix from an agent \(GitHubBridge.mark)", "2026-01-01T10:02:00Z")
        try round()
        XCTAssertEqual(try state(1), "open")
        say("/fix Call it Night mode", "2026-01-01T10:03:00Z")
        try round()
        let ask = try XCTUnwrap(try DB.work(row(1)["followup"].int))["payload"]["instructions"].s
        XCTAssertTrue(ask.contains("Call it Night mode") && !ask.contains("everything") && !ask.contains("from an agent"), ask)
        try work(); try round(3)
        XCTAssertEqual(try titles().count, 2)                                                 // answered once
        say("/fix Shorter", "2026-01-01T11:00:00Z")
        try round()
        XCTAssertEqual(try titles().count, 3)
    }

    // ---------------------------------------------------------------- after the merge
    private let red = "failure"

    /// main needs its checks, so GitHub refuses the way back at first.
    func testTheWayBackIsOnePullRequestThatIsFollowed() throws {
        let sha = try landed(), before = hub.pulls.count
        broke(sha, "test")
        intercept { a, real in a.starts(with: ["pr", "merge"]) ? .init(code: 1, out: "", err: "the base branch policy prohibits the merge") : real(a) }
        try round(); let tip = hub.tip("factory/revert-101")
        try round(2)
        XCTAssertEqual(hub.pulls.count, before + 1); XCTAssertEqual(hub.tip("factory/revert-101"), tip); XCTAssertEqual(try state(1), "reverting")
        XCTAssertFalse(try told().contains { $0.hasPrefix("Taken back") })
        direct(); try round()
        XCTAssertEqual(try state(1), "reverted"); XCTAssertNil(hub.file("docs/sim/build.md")); XCTAssertEqual(try told().filter { $0.hasPrefix("Taken back") }.count, 1)
    }

    func testAWayBackInAMergeQueueIsTheOwners() throws {
        broke(try landed(), "test"); hub.queues = true
        try round(3)
        XCTAssertEqual(try state(1), "merged"); XCTAssertEqual(try told().filter { $0.contains("queue") }.count, 1)
        XCTAssertEqual(hub.writes.filter { $0.hasPrefix("pr merge") }.count, 2)
    }

    /// "At once" holds only while main is still at the merge.
    func testAWayBackSeesAPushOfTheLastMoment() throws { try pushedDuring { $0.starts(with: ["pr", "view", "102"]) } }
    func testAWayBackLooksAgainRightBeforeIt() throws { try pushedDuring { $0 == ["api", "repos/acme/demo"] } }

    private func pushedDuring(_ call: @escaping ([String]) -> Bool) throws {
        broke(try landed(), "test")
        var done = false
        intercept { [self] a, real in
            if call(a), !done { done = true; try! push(".github/workflows/ci.yml", "on: pull_request\n") }
            return real(a)
        }
        try round()
        XCTAssertEqual(hub.pulls[102]?.state, "OPEN")
        let old = hub.tip("factory/revert-101"); stillBroken(); try round()
        XCTAssertNotEqual(hub.tip("factory/revert-101"), old); XCTAssertEqual(hub.pulls[102]?.state, "OPEN")       // made anew, on top of the push
        hub.pulls[102]!.checks = [check("test", "SUCCESS")]; try round()
        XCTAssertEqual(try state(1), "reverted"); XCTAssertEqual(hub.pulls.count, 2)
    }

    /// Its pull request gets no check, because they run only on main. Nothing has looked at the two together then.
    func testAWayBackThatNothingChecksIsTheOwners() throws {
        broke(try landed(), "test"); try push("other.txt", "x"); stillBroken(); try round(2)
        try DB.x("UPDATE deliveries SET since=since-400"); try round()
        XCTAssertEqual(hub.pulls[102]?.state, "OPEN"); XCTAssertEqual(try state(1), "merged"); XCTAssertEqual(try told().filter { $0.contains("no check runs") }.count, 1)
    }

    /// Somebody pushes to the branch of the way back while the studio makes it anew.
    func testAWayBackIsNotForcedOverSomebodysCommit() throws {
        broke(try landed(), "test"); try push("other.txt", "x"); stillBroken()
        try round(); hub.pulls[102]!.checks = [check("test", "")]; try round()
        try push("more.txt", "y"); stillBroken()
        checkedGit(repo, "fetch", "-q", "origin", "factory/revert-101"); checkedGit(repo, "switch", "-q", "--detach", "FETCH_HEAD"); try commit("mine.txt", "mine")
        let mine = Git.run(repo, "rev-parse", "HEAD"); checkedGit(repo, "switch", "-q", "main")
        var done = false
        intercept { [self] a, real in
            let r = real(a)
            if a.starts(with: ["pr", "view", "102"]), !done { done = true; checkedGit(repo, "push", "-q", "origin", "\(mine):refs/heads/factory/revert-101") }
            return r
        }
        try round()
        XCTAssertEqual(hub.tip("factory/revert-101"), mine); XCTAssertEqual(try state(1), "merged")
    }

    /// The studio pushed a new way back and got no answer. That push is its own, not somebody else's.
    func testAWayBackPushedWithoutAnAnswerIsItsOwn() throws {
        broke(try landed(), "test"); try push("other.txt", "x"); stillBroken(); try round()
        try push("more.txt", "y"); stillBroken(); let old = hub.tip("factory/revert-101")
        intercept { a, real in a.contains { $0.contains("/pulls?head=") } ? .init(code: 1, out: "", err: "timeout") : real(a) }
        try round(); direct()
        XCTAssertNotEqual(hub.tip("factory/revert-101"), old)
        hub.pulls[102]!.checks = [check("test", "SUCCESS")]; try round(2)
        XCTAssertEqual(try state(1), "reverted")
    }

    /// And the next push after that one did not get through at all.
    func testAWayBackAfterTwoLostAnswersIsStillItsOwn() throws {
        broke(try landed(), "test"); try push("other.txt", "x"); stillBroken(); try round(); let old = hub.tip("factory/revert-101")
        intercept { a, real in a.contains { $0.contains("/pulls?head=") } ? .init(code: 1, out: "", err: "timeout") : real(a) }
        try push("more.txt", "y"); stillBroken(); try round()
        let second = hub.tip("factory/revert-101"); XCTAssertNotEqual(second, old)
        let hook = Files.join(hub.bare, "hooks/pre-receive")
        try push("evenmore.txt", "z"); stillBroken(); try Files.write(hook, "#!/bin/sh\nexit 1\n"); chmod(hook, 0o755); try round()
        XCTAssertEqual(hub.tip("factory/revert-101"), second)
        unlink(hook); direct(); try round(); hub.pulls[102]!.checks = [check("test", "SUCCESS")]; try round(2)
        XCTAssertEqual(try state(1), "reverted")
    }

    /// Something passes on it, but not what main has failed.
    func testAWayBackNeedsTheCheckThatFailed() throws {
        broke(try landed(), "test"); try push("other.txt", "x"); stillBroken(); try round()
        hub.pulls[102]!.checks = [check("spelling", "SUCCESS")]; try round(2)
        XCTAssertEqual(try state(1), "reverting")                                             // GitHub lists the checks of a commit one by one
        try DB.x("UPDATE deliveries SET since=since-400"); try round()
        XCTAssertEqual(hub.pulls[102]?.state, "OPEN"); XCTAssertEqual(try state(1), "merged"); XCTAssertEqual(try told().filter { $0.contains("no check runs") }.count, 1)
    }

    /// GitHub still shows the commit before for a moment.
    func testAWayBackThatGitHubShowsLateIsItsOwn() throws {
        broke(try landed(), "test"); try push("other.txt", "x"); stillBroken(); try round()
        try push("more.txt", "y"); stillBroken(); let old = hub.tip("factory/revert-101")
        intercept { a, real in
            var r = real(a)
            if a.starts(with: ["pr", "view", "102"]), var j = JSON.parse(r.out) { j["headRefOid"] = J(old); r = .init(code: 0, out: j.dump(), err: "") }
            return r
        }
        try round(2); XCTAssertEqual(try state(1), "reverting"); direct()
        hub.pulls[102]!.checks = [check("test", "SUCCESS")]; try round(2)
        XCTAssertEqual(try state(1), "reverted")
    }

    /// The studio's own way back waits for its checks when somebody is quicker.
    func testAWayBackThatIsNotNeededAnyMoreStaysOut() throws {
        broke(try landed(), "test"); try push("other.txt", "x"); try round()
        XCTAssertEqual(try state(1), "landed"); XCTAssertEqual(hub.pulls.count, 1)            // GitHub lists no check of the newest commit yet
        stillBroken(); try round()
        XCTAssertEqual(try state(1), "reverting")
        try push("fix.txt", "mended"); hub.mainChecks[hub.tip("main")] = [run("test", "success")]
        hub.pulls[102]!.checks = [check("test", "SUCCESS")]; try round(2)
        XCTAssertNotNil(hub.file("docs/sim/build.md")); XCTAssertEqual(try state(1), "merged")
        XCTAssertEqual(try told().filter { $0.contains("passes again") && $0.contains("Close #102") }.count, 1)
    }

    /// Or the owner takes it back by hand first.
    func testTheOwnerIsQuickerWithTheWayBack() throws {
        let sha = try landed(); broke(sha, "test"); try push("other.txt", "x"); stillBroken(); try round()
        XCTAssertEqual(try state(1), "reverting")
        checkedGit(repo, "pull", "-q", "--rebase", "origin", "main"); checkedGit(repo, "revert", "--no-edit", sha); checkedGit(repo, "push", "-q", "origin", "HEAD:main")
        try round()
        let note = try row(1)["note"].s
        XCTAssertEqual(try state(1), "reverted"); XCTAssertTrue(note.contains("already") && note.contains("close #102"), note)
    }

    func testWhatIsMendedOrTakenBackAlreadyStays() throws {
        let sha = try landed(); broke(sha, "test")
        try push("mended.txt", "x"); hub.mainChecks[hub.tip("main")] = [run("test", "")]
        try round()
        XCTAssertEqual(try state(1), "landed")                                                // the newest commit is still being checked
        hub.mainChecks[hub.tip("main")] = [run("test", "success")]
        try round()
        XCTAssertEqual(try state(1), "merged"); XCTAssertEqual(hub.pulls.count, 1)

        hub.issue(2, "Second"); try turnAround(); hub.pulls[102]!.checks = [check("test", "SUCCESS")]; try round(2)
        let second = try row(2)["merged"].s; broke(second, "test")
        checkedGit(repo, "pull", "-q", "--rebase", "origin", "main"); checkedGit(repo, "revert", "--no-edit", second); checkedGit(repo, "push", "-q", "origin", "HEAD:main")
        try round()
        let note = try row(2)["note"].s
        XCTAssertEqual(try state(2), "reverted"); XCTAssertEqual(hub.pulls.count, 2); XCTAssertTrue(note.contains("already"), note)
    }

    /// `docs` was red before and `deploy` never ran there. Neither may end the watch while `test` runs.
    func testTheWatchLastsUntilTheLastCheck() throws {
        let sha = try landed(), parent = Git.run(hub.bare, "rev-parse", "\(sha)^1")
        hub.mainChecks[parent] = [run("docs", red), run("deploy", "cancelled"), run("test", "success")]
        hub.mainChecks[sha] = [run("docs", red), run("deploy", red), run("test", "")]
        try round(2)
        XCTAssertEqual(try state(1), "landed")
        hub.mainChecks[sha]![2] = run("test", red)
        try round()
        XCTAssertEqual(try state(1), "reverted")
    }

    /// A nightly job and one for closed issues hang on the newest commit of main too. The merge has not started them.
    func testOnlyWhatThePushStartedIsTheMergesFault() throws {
        let sha = try landed(), parent = Git.run(hub.bare, "rev-parse", "\(sha)^1")
        for c in [sha, parent] { hub.pushRuns[c] = [["name": "CI", "check_suite_id": 1], ["name": "Docs", "check_suite_id": 2]] }
        hub.mainChecks[parent] = [job("build", "success", suite: 1), job("build", "success", suite: 2), job("on-issue-close", "success", suite: 9)]
        hub.mainChecks[sha] = [job("build", "", suite: 1), job("build", "success", suite: 2, started: "10:05", ended: "10:06"), job("on-issue-close", "failure", suite: 9)]
        try round()
        XCTAssertEqual(try state(1), "landed")
        hub.mainChecks[sha]![0] = job("build", "failure", suite: 1, started: "10:00", ended: "10:01")      // two workflows, two jobs of one name
        try round()
        XCTAssertEqual(try state(1), "reverted")
    }

    func testTheOwnerClosesTheWayBack() throws {
        let sha = try landed()
        broke(sha, "test")
        intercept { a, real in a.starts(with: ["pr", "merge"]) ? .init(code: 1, out: "", err: "not now") : real(a) }
        try round(); hub.pulls[102]!.state = "CLOSED"; try round(2)
        XCTAssertEqual(try state(1), "merged"); XCTAssertFalse(try told().contains { $0.hasPrefix("Taken back") }); XCTAssertEqual(hub.pulls.count, 2)
    }

    func testAWayBackWithoutAnAnswerIsFound() throws {
        let sha = try landed()
        broke(sha, "test")
        intercept { a, real in let r = real(a); return a.starts(with: ["pr", "merge"]) ? .init(code: 1, out: "", err: "timeout") : r }
        try round(); direct(); try round()
        XCTAssertEqual(try state(1), "reverted"); XCTAssertEqual(hub.pulls.count, 2); XCTAssertEqual(hub.tip("factory/revert-101"), "")
    }

    /// Somebody has built on it: only a person can take it back.
    func testAWayBackThatConflictsIsTheOwners() throws {
        let sha = try landed()
        try push("docs/sim/build.md", "changed after it\n")
        broke(sha, "test"); stillBroken()
        try round(2)
        XCTAssertEqual(try state(1), "merged"); XCTAssertEqual(try told().filter { $0.contains("cannot be taken back") }.count, 1); XCTAssertEqual(hub.pulls.count, 1)
    }

    /// main has moved on since, so the way back is a new combination and waits for its own checks.
    func testAWayBackOnTopOfNewerCommitsWaitsForItsChecks() throws {
        let sha = try landed()
        broke(sha, "test")
        try push(".github/workflows/ci.yml", "on: pull_request\n"); stillBroken()
        try round()
        XCTAssertEqual(try state(1), "reverting"); XCTAssertEqual(hub.pulls[102]?.state, "OPEN")
        hub.pulls[102]!.checks = [check("test", "SUCCESS")]
        try round(2)
        XCTAssertEqual(try state(1), "reverted")
    }

    /// Only what passed before the merge and fails after it is the merge's fault.
    func testTheMergeIsBlamedOnlyForWhatItBroke() throws {
        let sha = try landed(), parent = Git.run(hub.bare, "rev-parse", "\(sha)^")
        hub.mainChecks[sha] = [run("deploy", red)]
        hub.mainChecks[parent] = [run("deploy", "")]
        try round()
        XCTAssertEqual(try state(1), "landed")                                                // the commit before is still being checked
        hub.mainChecks[parent] = [run("deploy", "cancelled")]
        try round()
        XCTAssertEqual(try state(1), "merged"); XCTAssertNotNil(hub.file("docs/sim/build.md")); XCTAssertEqual(hub.pulls.count, 1)
        XCTAssertEqual(try told().filter { $0.contains("deploy") }.count, 1)
    }

    /// Other services report by commit status instead of a check run.
    func testAFailedCommitStatusCountsToo() throws {
        let sha = try landed()
        hub.statuses[sha] = [["context": "ci/other", "state": "failure"]]; hub.statuses[Git.run(hub.bare, "rev-parse", "\(sha)^")] = [["context": "ci/other", "state": "success"]]
        try round()
        XCTAssertEqual(try state(1), "reverted")
    }

    func testAMergeCommitIsTakenBackToo() throws {
        hub.squash = false
        let sha = try landed()
        broke(sha, "test")
        try round()
        XCTAssertEqual(try state(1), "reverted"); XCTAssertNil(hub.file("docs/sim/build.md"))
    }

    /// GitHub has closed the issue with the merge, and the notification says to take it again.
    func testTheIssueCanBeTakenAgainAfterwards() throws {
        let sha = try landed()
        broke(sha, "test")
        try round()
        XCTAssertEqual(hub.issues[1]?["state"].s, "closed")
        _ = try Factory.take("demo", issue: 1)
        try round()
        XCTAssertEqual(try titles(), ["First", "First"]); XCTAssertEqual(try state(1), "working")
    }
}
