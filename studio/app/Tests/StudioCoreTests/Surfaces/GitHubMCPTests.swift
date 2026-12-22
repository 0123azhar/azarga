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
