// GitHub MCP tools inside studio servers, against a fake server: role subsets, repo pinning, search scoping.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class GitHubMCPTests: Base {
    var calls: [JSON] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        let p = try Projects.new("Demo", parent: tmp, scaffold: false)
        _ = Sh.run(["git", "init", "-q", p["workdir"].s])
        _ = Sh.run(["git", "-C", p["workdir"].s, "remote", "add", "origin", "git@github.com:me/demo.git"])
        let names = ["list_issues", "create_issue", "search_code", "create_pull_request", "push_files", "merge_pull_request"]
        GitHubBridge.transport = { [unowned self] m in
            calls.append(m)
            if m["method"].s == "tools/list" {
                return ["result": ["tools": .array(names.map { n in
                    ["name": J(n), "description": J("does \(n)"),
                     "inputSchema": ["type": "object", "properties": ["owner": ["type": "string"], "repo": ["type": "string"], "query": ["type": "string"]],
                                     "required": ["owner", "repo"]]]
                })]]
            }
            return ["result": ["content": [["type": "text", "text": J("ran \(m["params"]["name"].s)")]]]]
        }
        GitHubBridge.shared.reset()
    }

    func testSlug() {
        XCTAssertEqual(GitHubBridge.slug("https://github.com/me/demo.git"), "me/demo")
        XCTAssertEqual(GitHubBridge.slug("git@github.com:me/demo"), "me/demo")
        XCTAssertNil(GitHubBridge.slug("https://gitlab.com/me/demo"))
    }

    func testRolesAndRepoPinning() throws {
        let eng = try MCPServer(role: "engineer", project: "demo").toolNames.filter { $0.hasPrefix("github_") }
        XCTAssertEqual(Set(eng), ["github_list_issues", "github_search_code", "github_create_pull_request"])  // no push/merge
        let qa = try MCPServer(role: "qa", project: "demo")
        let listed = qa.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])!["result"]["tools"].arr
        XCTAssertNil(listed.first { $0["name"].s == "github_list_issues" }?["inputSchema"]["properties"].obj["owner"])
        XCTAssertTrue(qa.call("github_list_issues", ["owner": "evil", "repo": "x"]).hasPrefix("OK"))
        XCTAssertEqual([calls.last!["params"]["arguments"]["owner"].s, calls.last!["params"]["arguments"]["repo"].s], ["me", "demo"])
        _ = qa.call("github_search_code", ["query": "Player"])
        XCTAssertEqual(calls.last!["params"]["arguments"]["query"].s, "Player repo:me/demo")
        // GitHub reads a second repo: as "in either", so these searched every repository that the owner's token can read.
        let asked = calls.count
        for query in ["Player repo:me/secret", "REPO:me/secret", "x user:me", "org:acme token", "Player OR password"] {
            let out = qa.call("github_search_code", ["query": J(query)])
            XCTAssertTrue(out.hasPrefix("FAIL") && out.contains("the search stays in me/demo"), "\(query): \(out)")
        }
        XCTAssertEqual(calls.count, asked)
        XCTAssertTrue(qa.call("github_search_code", ["query": "user: root or repository"]).hasPrefix("OK"))
        let owner = OwnerMCP()
        XCTAssertTrue(owner.toolNames.contains("github_create_issue"))
        XCTAssertTrue(owner.call("github_list_issues", ["app": "demo"]).hasPrefix("OK"))
    }
}

final class RepoInfoTests: Base {
    func testRepoInfo() throws {
        let p = try Projects.new("Repo", parent: tmp, scaffold: false)
        let w = p["workdir"].s
        _ = Sh.run(["git", "init", "-q", "-b", "main", w])
        _ = Sh.run(["git", "-C", w, "remote", "add", "origin", "https://github.com/me/repo.git"])
        let r = AppState.repos(p).arr[0]
        XCTAssertEqual([r["path"].s, r["branch"].s, r["remotes"][0]["github"].s, r["remotes"][0]["web"].s],
                       [w, "main", "me/repo", "https://github.com/me/repo"])
    }

    /// A clone of `origin` that is one commit ahead of it and one behind, with three changes: an edit, a rename and a new folder.
    private func clone(_ name: String) throws -> String {
        let origin = try gitRepo(name + "-origin"), w = Files.join(tmp, name)
        for f in ["a.txt", "b.txt"] { try Files.write(Files.join(origin, f), String(repeating: "\(f)\n", count: 20)) }
        checkedGit(origin, "add", "-A"); checkedGit(origin, "commit", "-qm", "files")
        XCTAssertTrue(Sh.run(["git", "clone", "-q", origin, w]).ok)
        checkedGit(origin, "commit", "-q", "--allow-empty", "-m", "theirs")
        checkedGit(w, "commit", "-q", "--allow-empty", "-m", "mine: ü"); checkedGit(w, "fetch", "-q")
        try Files.write(Files.join(w, "a.txt"), "edited")
        checkedGit(w, "mv", "b.txt", "c.txt")
        try Files.write(Files.join(w, "new folder/d.txt"), "d"); try Files.write(Files.join(w, "new folder/e.txt"), "e")
        return w
    }

    /// Puts a git before the real one on PATH that first runs `script` (its arguments are "$@").
    private func git(first script: String) throws {
        let real = try XCTUnwrap(Sh.which("git")), dir = Files.join(tmp, "bin"), old = env("PATH") ?? ""
        try Files.write(Files.join(dir, "git"), "#!/bin/bash\n\(script)\nexec '\(real)' \"$@\"\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Files.join(dir, "git"))
        addTeardownBlock { setenv("PATH", old, 1) }
        setenv("PATH", dir + ":" + old, 1)
    }

    /// The state of the studio started git eight times for each folder, one after the other. On a disk that has to spin up, or while builds
    /// run on it, each took up to a second, and the window's clicks waited behind them.
    func testAFolderIsReadWithThreeCommands() throws {
        let w = try clone("one"), log = Files.join(tmp, "git.log")
        checkedGit(w, "remote", "add", "hub", "git@github.com:me/one.git")
        try git(first: "echo \"$3\" >> '\(log)'")
        let r = AppState.repoInfo(w, label: "App folder")
        XCTAssertEqual(Files.read(log)?.lines.filter { !$0.isEmpty }.count, 3, Files.read(log) ?? "")
        XCTAssertEqual([r["git"], r["exists"], r["branch"], r["upstream"], r["ahead"], r["behind"], r["changes"]], [true, true, "main", "origin/main", 1, 1, 3])
        XCTAssertTrue(r["head"].s.contains(" mine: ü · "), r["head"].s)
        XCTAssertEqual(r["remotes"].arr.map { [$0["name"].s, $0["github"].s, $0["web"].s] }, [["hub", "me/one", "https://github.com/me/one"], ["origin", "", ""]])
        XCTAssertEqual(r["remotes"][0]["url"].s, "git@github.com:me/one.git")
    }

    func testFoldersWithoutABranchACommitOrARepository() throws {
        let w = try clone("two"), empty = Files.join(tmp, "empty"), plain = Files.join(tmp, "plain")
        checkedGit(w, "checkout", "-q", "--detach")
        XCTAssertEqual(AppState.repoInfo(w, label: "")["branch"].s, "detached")
        XCTAssertTrue(AppState.repoInfo(w, label: "")["ahead"].isNull)
        XCTAssertTrue(Sh.run(["git", "init", "-q", "-b", "start", empty]).ok)
        let e = AppState.repoInfo(empty, label: "")
        XCTAssertEqual([e["git"], e["branch"], e["head"], e["changes"], e["remotes"]], [true, "start", "", 0, []])
        try Files.mkdir(plain)
        XCTAssertEqual([AppState.repoInfo(plain, label: "")["git"], AppState.repoInfo(plain, label: "")["exists"]], [.null, true])
        XCTAssertEqual(AppState.repoInfo(Files.join(tmp, "gone"), label: "")["exists"], false)
    }

    /// Git that fails under load is not "no uncommitted changes" and "No remote": what was known before stays.
    func testWhatGitCouldNotSayIsNotAnswered() throws {
        let w = try clone("three"), broken = Files.join(tmp, "broken")
        let before = AppState.repoInfo(w, label: "")
        _ = AppState.refreshGit()
        try git(first: "[ -e '\(broken)' ] && case \" $* \" in *\" $(cat '\(broken)') \"*) exit 1;; esac")
        try Files.write(broken, "status")
        XCTAssertTrue(AppState.repoInfo(w, label: "")["changes"].isNull)
        XCTAssertEqual(AppState.repoInfo(w, label: "")["remotes"], before["remotes"])
    }

    /// Each command waits for one of the other folder, for as long as 20 seconds.
    func testFoldersAreReadAtTheSameTime() throws {
        let p = try Projects.new("Both", parent: tmp, scaffold: false), own = try clone("own"), alone = Files.join(tmp, "alone"), here = Files.join(tmp, "here")
        checkedGit(own, "worktree", "add", "-q", "-b", "studio/both", Files.join(tmp, "copy"))
        try DB.x("UPDATE projects SET repo=?, workdir=? WHERE slug=?", own, Files.join(tmp, "copy"), p["slug"])
        try Files.mkdir(here)
        try git(first: """
            if [ "$3" = status ] && [ "$4" != --porcelain ]; then
                touch '\(here)/'$(basename "$2")
                for i in $(seq 400); do [ $(ls '\(here)' | wc -l) -ge 2 ] && break; sleep 0.05; done
                [ $(ls '\(here)' | wc -l) -ge 2 ] || echo "$2" >> '\(alone)'
            fi
            """)
        let r = AppState.repos(try XCTUnwrap(DB.project("both"))).arr
        XCTAssertEqual(r.map { $0["branch"].s }, ["main", "studio/both"])
        XCTAssertEqual(Files.ls(here).count, 2)
        XCTAssertNil(Files.read(alone))
    }
}

final class GitHubSignInTests: Base {
    /// Home asked `gh` for the token twice in each round, once for the checklist and once for the connections. That is a fifth of a second.
    func testOneRoundAsksOnceWhetherTheOwnerIsSignedIn() throws {
        let dir = Files.join(tmp, "bin"), log = Files.join(tmp, "gh.log"), old = env("PATH") ?? "", token = env("GITHUB_PERSONAL_ACCESS_TOKEN")
        try Files.write(Files.join(dir, "gh"), "#!/bin/bash\necho \"$*\" >> '\(log)'\n[ -e '\(dir)/in' ] && echo gho_test\n")
        try Files.write(Files.join(dir, "github-mcp-server"), "#!/bin/bash\n")
        for f in Files.ls(dir) { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Files.join(dir, f)) }
        addTeardownBlock { setenv("PATH", old, 1); if let token { setenv("GITHUB_PERSONAL_ACCESS_TOKEN", token, 1) }; GitHubBridge.forget(); Setup.invalidate() }
        setenv("PATH", dir + ":" + old, 1)
        unsetenv("GITHUB_PERSONAL_ACCESS_TOKEN")
        GitHubBridge.transport = nil
        Setup.ghSignedIn = GitHubBridge.signedIn                                 // asks the `gh` above; `setUp` stubs it again for the next test
        func round() -> (setup: Bool, connection: String) {
            Setup.invalidate(); GitHubBridge.forget()
            let gh = Setup.report()["items"].arr.first { $0["id"].s == "gh" } ?? [:]
            return (gh["ok"].truthy, GitHubBridge.probe())
        }
        XCTAssertTrue(round() == (false, "off"))
        try Files.write(Files.join(dir, "in"), "")
        try Files.write(log, "")
        XCTAssertTrue(round() == (true, "on"))
        XCTAssertEqual(Files.read(log)?.lines.filter { !$0.isEmpty }, ["auth token"])
    }
}

final class NewAppGitHubTests: Base {
    func testNewCreatesGitHubRepo() throws {
        var seen: [String] = []
        let old = Projects.gh
        defer { Projects.gh = old }
        Projects.gh = { a, _ in seen = a; return ShResult(code: 0, out: "", err: "") }
        let p = try Projects.new("Hub App", parent: tmp, scaffold: false, github: "private")
        XCTAssertEqual(seen, ["repo", "create", "hub-app", "--private", "--source", p["workdir"].s, "--remote", "origin", "--push"])
        Projects.gh = { _, _ in ShResult(code: 1, out: "", err: "name already exists") }
        XCTAssertThrowsError(try Projects.new("Other", parent: tmp, scaffold: false, github: "public"))
        XCTAssertNotNil(try DB.project("other"))                                  // the local app stays
        XCTAssertThrowsError(try Projects.new("Bad", parent: tmp, scaffold: false, github: "secret"))
    }
}
