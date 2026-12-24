// Suggestions from the app's open GitHub issues: the answer uses what was read last and says when that was, and a read goes on beside it.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class GitHubIssueSuggestionTests: Base {
    private var asked = Locked(0), answer = Locked<JSON?>(nil), started: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        let reader = AppState.issueReader
        addTeardownBlock { AppState.issueReader = reader }
        AppState.issueReader = { [unowned self] in started.append($0) }
        _ = try Projects.new("Demo", platforms: ["ios", "macos"], parent: tmp, scaffold: false)
        checkedGit(Files.join(tmp, "demo"), "init", "-q")
        checkedGit(Files.join(tmp, "demo"), "remote", "add", "origin", "git@github.com:me/demo.git")
        GitHubBridge.transport = { [asked, answer] m in
            asked.withValue { $0 += 1 }
            guard let a = answer.v else { throw StudioError.transport("no route to host") }
            return ["result": ["content": [["type": "text", "text": J(a.dump())]]]]
        }
        GitHubBridge.shared.reset()
        answer.v = ["issues": [["number": 7, "title": "Crash on launch", "body": "It stops at once.", "labels": [["name": "bug"]]],
                               ["number": 9, "title": "Bigger text", "labels": ["enhancement"]], ["number": 11, "title": "A pull request", "pull_request": ["url": "u"]]]]
    }

    private func titles() throws -> [String] { try AppState.advise("demo")["suggestions"].arr.filter { $0["why"].s.contains("GitHub issue") }.map { $0["title"].s } }
    private func note() throws -> String { try AppState.advise("demo")["github"].s }
    /// As if everything stored about the issues was that much older.
    private func age(_ seconds: Double) throws {
        try DB.kvChange("github_issues.demo") { s in for k in ["at", "tried", "failed"] where !s[k].isNull { s[k] = .double(s[k].dbl - seconds) } }
    }

    /// Whether it holds for the minute of `t` or for this one: on a busy Mac a minute ends between the read and the look at it.
    private func about(_ t: Double, ago: Double = 0, _ holds: (String) throws -> Bool) rethrows -> Bool { try [t, now()].contains { try holds(AppState.when($0 - ago)) } }

    /// `studio suggest`, the tool and the "Next task" of the window waited for the GitHub server, up to 30 seconds when GitHub was slow.
    func testAnAnswerNeverWaitsForGitHub() throws {
        let r = try AppState.advise("demo")
        XCTAssertEqual(asked.v, 0)
        XCTAssertEqual(r["suggestions"][0]["title"].s, "Build the first version of Demo")
        XCTAssertTrue(r["github"].s.contains("have not been read yet") && r["github"].s.contains("being read now"), r["github"].s)
        XCTAssertEqual(started, ["demo"], "one read for the app, not one for each OS")
        XCTAssertTrue(CLI.main(["suggest", "demo"]).out.contains("have not been read yet"))
        XCTAssertTrue(OwnerMCP().call("suggest_work", ["app": "demo"]).contains("have not been read yet"))
        XCTAssertEqual(asked.v, 0)
    }

    func testIssuesReadBeforeAreSuggestedWithTheirAge() throws {
        let t = now()
        try AppState.readIssues("demo")
        XCTAssertEqual(asked.v, 1)
        XCTAssertEqual(try titles(), ["Crash on launch", "Bigger text"], "a bug before a wish, and no pull request")
        XCTAssertEqual(try AppState.advise("demo")["suggestions"].arr.first { $0["title"].s == "Bigger text" }?["kind"].s, "feature")
        XCTAssertTrue(try about(t) { try note().hasPrefix("GitHub issues of me/demo as of \($0)") })
        XCTAssertEqual(started, [], "read a moment ago")
        try age(26 * 3600)
        let r = try AppState.advise("demo")
        XCTAssertTrue(about(t, ago: 26 * 3600) { r["github"].s == "GitHub issues of me/demo as of \($0). They are being read again now." }, r["github"].s)
        let why = r["suggestions"].arr.first { $0["title"].s == "Crash on launch" }?["why"].s
        XCTAssertTrue(about(t, ago: 26 * 3600) { why == "Open GitHub issue #7 (as of \($0))" }, why ?? "")
        XCTAssertEqual(started, ["demo"])
        // A closed issue goes with the next read, and an app without open ones has none.
        answer.v = ["issues": []]
        let again = now()
        try AppState.readIssues("demo")
        XCTAssertEqual(try titles(), [])
        XCTAssertTrue(try about(again) { try note().contains("as of \($0)") })
    }

    /// Without an answer from GitHub, no issue was suggested, as if none was open.
    func testSaysWhenGitHubWasNotReachable() throws {
        let issues = answer.v, t = now()
        answer.v = nil
        try AppState.readIssues("demo")
        XCTAssertTrue(try about(t) { try note() == "GitHub issues are missing: GitHub could not be read at \($0) (no route to host)." })
        XCTAssertEqual(started, [], "it was tried a moment ago")
        try age(120)
        XCTAssertTrue(try note().hasSuffix("Trying again now."))
        XCTAssertEqual(started, ["demo"])
        answer.v = issues
        try AppState.readIssues("demo")
        try age(26 * 3600)
        answer.v = "not what the server says"
        try AppState.readIssues("demo")
        XCTAssertEqual(try titles().count, 2, "the last known ones stay")
        let text = try note()
        XCTAssertTrue(about(t, ago: 26 * 3600) { text.hasPrefix("GitHub issues of me/demo as of \($0): GitHub could not be read at ") } && about(t) { text.contains("could not be read at \($0) (") }, text)
    }

    /// An app that is not on GitHub, and one whose owner switched GitHub off on Home, has nothing to say about issues.
    func testNothingIsSaidWithoutGitHub() throws {
        try AppState.readIssues("demo")
        XCTAssertTrue(Connections.setActive("github", false).hasPrefix("OK"))
        XCTAssertEqual(try note(), "")
        XCTAssertEqual(try titles(), [])
        XCTAssertTrue(Connections.setActive("github", true).hasPrefix("OK"))
        checkedGit(Files.join(tmp, "demo"), "remote", "remove", "origin")
        try AppState.readIssues("demo")
        XCTAssertEqual(try note(), "")
        XCTAssertEqual(try titles(), [])
        XCTAssertEqual(started, [])
        XCTAssertEqual(asked.v, 1)
    }

    /// `--queue N` means the list that the owner saw. Issues that arrive after it was shown move the numbers.
    func testQueueTakesTheNumberFromTheListThatWasShown() throws {
        let shown = CLI.main(["suggest", "demo"]).out.lines.first { $0.hasPrefix("1. ") } ?? ""
        XCTAssertTrue(shown.contains("Build the first version of Demo"), shown)
        try AppState.readIssues("demo")
        XCTAssertEqual(try AppState.advise("demo")["suggestions"][0]["title"].s, "Crash on launch")
        try Projects.pauseAll(true)
        XCTAssertTrue(CLI.main(["suggest", "demo", "--queue", "1"]).out.hasPrefix("OK: Queued work #1"))
        XCTAssertEqual(try DB.work(1)?["title"].s, "Build the first version of Demo")
        XCTAssertTrue(CLI.main(["suggest", "demo", "--queue", "9"]).out.hasPrefix("FAIL: --queue takes 1..."))
        XCTAssertTrue(CLI.main(["suggest", "demo"]).out.contains("1. [fix"))
        XCTAssertTrue(CLI.main(["suggest", "demo", "--queue", "1"]).out.hasPrefix("OK: Queued work #2"))
        XCTAssertEqual(try DB.work(2)?["title"].s, "Crash on launch")
        try DB.kvChange("github_issues.demo") { $0["issues"] = [] }                                        // the issue was closed
        let gone = CLI.main(["suggest", "demo", "--queue", "1"]).out
        XCTAssertTrue(gone.hasPrefix("FAIL: 1 was “Crash on launch”, which is not suggested any more"), gone)
    }

    /// The read that goes on beside an answer is this command in a process of its own. It shows no list, so it does not change what N means.
    func testRefreshReadsTheIssuesForTheNextList() throws {
        _ = CLI.main(["suggest", "demo"])
        let shown = try DB.kvGet("suggested.demo.")
        XCTAssertEqual(CLI.main(["suggest", "demo", "--refresh"]).out.trimmed, "OK: GitHub issues of me/demo as of \(AppState.when(now())).")
        XCTAssertEqual(asked.v, 1)
        XCTAssertEqual(try DB.kvGet("suggested.demo."), shown)
        XCTAssertTrue(CLI.main(["suggest", "demo"]).out.contains("Crash on launch"))
        answer.v = nil
        try age(400)
        XCTAssertTrue(CLI.main(["suggest", "demo", "--refresh"]).out.hasPrefix("FAIL: GitHub issues of me/demo as of "))
        XCTAssertEqual(CLI.main(["suggest", "nope", "--refresh"]).out.trimmed, "FAIL: unknown app nope")
    }

    /// The window shows what is known, and reads the issues beside it.
    func testTheWindowIsToldWhetherToReadThem() throws {
        var r = try AppState.nextTask("demo", "ios")
        XCTAssertTrue(r["due"].truthy)
        XCTAssertEqual([asked.v, started.count], [0, 0], "the window reads them itself")
        try AppState.readIssues("demo")
        r = try AppState.nextTask("demo", "ios")
        XCTAssertFalse(r["due"].truthy)
        XCTAssertEqual(r["options"][0]["title"].s, "Crash on launch")
        XCTAssertTrue(r["life"]["summary"].s.hasPrefix("Idea") && r["github"].s.contains("as of"), r.dump())
    }
}
