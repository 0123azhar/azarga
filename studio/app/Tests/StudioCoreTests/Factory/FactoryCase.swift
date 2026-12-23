// What the factory's tests share: an app with its own copy, a GitHub in memory, and the scheduler's turns.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

class FactoryCase: WorkflowBase {
    var hub: FakeGitHub!
    var repo = ""                                                                             // the owner's checkout
    var wt: String { p["workdir"].s }

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false                                                          // each step builds on the one before
        let starter = Decide.starter, gh = Projects.gh
        Decide.starter = {}
        addTeardownBlock { Decide.starter = starter; Projects.gh = gh }
        let bare = Files.join(tmp, "github.git")
        try Files.write(Files.join(tmp, "gitconfig"), "[init]\n    defaultBranch = main\n[url \"\(bare)\"]\n    insteadOf = https://github.com/acme/demo.git\n")
        repo = try gitRepo()
        try commit("app.txt", "one\ntwo\nthree\n")
        checkedGit(tmp, "clone", "-q", "--bare", repo, bare)
        checkedGit(repo, "remote", "add", "origin", "https://github.com/acme/demo.git")
        checkedGit(repo, "fetch", "-q", "origin")
        hub = FakeGitHub(bare: bare)
        Projects.gh = { [hub] in hub!.run($0, $1) }
        p = try Projects.adopt(repo, "Demo")
    }

    func commit(_ path: String, _ text: String) throws {
        try Files.write(Files.join(repo, path), text)
        checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", "owner: \(path)")
    }
    /// The owner's commit reaches GitHub.
    func push(_ path: String, _ text: String) throws {
        checkedGit(repo, "pull", "-q", "--rebase", "origin", "main"); try commit(path, text); checkedGit(repo, "push", "-q", "origin", "HEAD:main")
    }
    func turn(_ mode: Factory.Mode) throws { try Factory.set("demo", mode: mode) }
    func round(_ n: Int = 1) throws { for _ in 0..<n { XCTAssertTrue(try Factory.round()) } }
    func work() throws { try Scheduler(maxParallel: 1).drain() }
    /// Look at GitHub, work, and look again, as the scheduler does.
    func turnAround(_ n: Int = 1) throws { for _ in 0..<n { try round(); try work(); try round() } }
    func row(_ issue: Int? = nil) throws -> JSON {
        try XCTUnwrap(try DB.q("SELECT * FROM deliveries ORDER BY id DESC").first { issue == nil || $0["issue"].optInt == issue })
    }
    func state(_ issue: Int? = nil) throws -> String { try row(issue)["state"].s }
    func answer(_ choice: String) throws {
        let item = try XCTUnwrap(try Decide.items().first { $0["approval"].truthy })
        XCTAssertTrue(Decide.offers(item, choice))
        XCTAssertTrue(Decide.recorded(try Decide.apply(item, choice)))
    }
    func titles() throws -> [String] { try DB.q("SELECT title FROM work WHERE project='demo' ORDER BY id").map { $0["title"].s } }
    /// What the owner was told, as "subject: text".
    func told() throws -> [String] { try DB.q("SELECT subject, body FROM notifications ORDER BY id").map { "\($0["subject"].s): \($0["body"].s)" } }
    /// Stands between the studio and GitHub: `real` passes a command on.
    func intercept(_ f: @escaping (_ args: [String], _ real: ([String]) -> ShResult) -> ShResult) {
        Projects.gh = { [hub] a, cwd in f(a) { hub!.run($0, cwd) } }
    }
    func direct() { Projects.gh = { [hub] in hub!.run($0, $1) } }
    /// Issue 1 has an open pull request, and its number is returned.
    func opened(_ mode: Factory.Mode = .auto) throws -> Int {
        try turn(mode); hub.issue(1, "First")
        try turnAround()
        XCTAssertEqual(try state(1), "open")
        return try row(1)["pr"].int
    }
    /// The pull request of issue 1 is merged. Returns the merge commit.
    func landed() throws -> String {
        _ = try opened(); try round()
        XCTAssertEqual(try state(1), "landed")
        return try row(1)["merged"].s
    }
    func run(_ name: String, _ conclusion: String) -> JSON { ["name": J(name), "status": J(conclusion.isEmpty ? "in_progress" : "completed"), "conclusion": J(conclusion)] }
    /// A check run of GitHub Actions. `suite`: the workflow run that it belongs to.
    func job(_ name: String, _ conclusion: String, suite: Int, started: String = "", ended: String = "") -> JSON {
        .object(run(name, conclusion).obj.merging(["app": ["slug": "github-actions"], "check_suite": ["id": .int(suite)], "started_at": J(started), "completed_at": J(ended)]) { $1 })
    }
    /// main failed these checks after the merge `sha`, and passed them before it.
    func broke(_ sha: String, _ names: String...) {
        hub.mainChecks[sha] = names.map { run($0, "failure") }
        hub.mainChecks[Git.run(hub.bare, "rev-parse", "\(sha)^1")] = names.map { run($0, "success") }
    }
    /// main fails `test` with its newest commit too.
    func stillBroken() { hub.mainChecks[hub.tip("main")] = [run("test", "failure")] }
    /// The owner runs a work item again, and `step` is what it does. Its commits are those of the item, its checks pass, and its review approves them.
    func rerun(_ id: Int, checked: Bool = true, reviewed: Bool = true, _ step: @escaping () throws -> Void) throws {
        try DB.workSet(id, ["state": "queued"])
        try Scheduler(maxParallel: 1, runner: { [self] in
            running = $0; defer { running = nil }
            try step()
            if checked { _ = try Workflow.runChecks($0, p) }
            if reviewed { try approve($0) }
        }).drain()
    }
    /// Its review says yes to what is on the branch now.
    func approve(_ id: Int) throws {
        var st = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", id)?["state"].str) ?? ["work_id": .int(id), "project": "demo"]
        st["qa"] = ["passed": true, "head": J(Git.run(wt, "rev-parse", "HEAD"))]
        try Workflow.save(id, "", st)
    }
    private var running: Int?
    func add(_ file: String) throws {
        try Files.write(Files.join(wt, file), file); _ = try Git.commit(wt, "feat: \(file)", trailers: running.map { [("Studio-Work", "\($0)")] } ?? [])
    }
    /// A check in the list of a pull request.
    func check(_ name: String, _ conclusion: String, started: String = "", ended: String = "") -> JSON {
        ["__typename": "CheckRun", "name": J(name), "workflowName": "CI", "status": J(conclusion.isEmpty ? "IN_PROGRESS" : "COMPLETED"), "conclusion": J(conclusion),
         "startedAt": J(started), "completedAt": J(ended), "detailsUrl": "https://github.com/acme/demo/actions/runs/9/job/1"]
    }
}
