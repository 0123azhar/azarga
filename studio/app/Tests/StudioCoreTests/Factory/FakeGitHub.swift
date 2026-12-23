// GitHub for the factory's tests: `gh` answers from memory, and git pushes to a bare repository that stands in for github.com.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class FakeGitHub {
    struct Pull { var head: String, base: String, title: String, body: String, state = "OPEN", mergeCommit = "", checks: [JSON] = [], reviews: [JSON] = [], comments: [JSON] = [] }

    let bare: String
    /// `comments`: at single lines. `mainChecks` and `statuses`: per commit.
    var issues: [Int: JSON] = [:], pulls: [Int: Pull] = [:], comments: [Int: [JSON]] = [:], mainChecks: [String: [JSON]] = [:], statuses: [String: [JSON]] = [:]
    /// The workflow runs that a push started, per commit.
    var pushRuns: [String: [JSON]] = [:]
    var log = "", squash = true, mergeCommits = true, signedIn = true
    /// A merge only puts the pull request into GitHub's queue.
    var queues = false
    /// Every command that writes, for tests of what the studio does not do.
    private(set) var writes: [String] = []
    /// Fails the next command that contains this text, as if the network went away.
    var failOnce: String?

    init(bare: String) { self.bare = bare }

    func issue(_ n: Int, _ title: String, body: String = "", labels: [String] = ["factory"], by: String = "OWNER") {
        issues[n] = ["number": .int(n), "title": J(title), "body": J(body), "state": "open", "html_url": J("https://github.com/acme/demo/issues/\(n)"),
                     "author_association": J(by), "user": ["login": J(by.lowercased())], "labels": .array(labels.map { ["name": J($0)] })]
    }

    func tip(_ branch: String) -> String { Git.run(bare, "rev-parse", "-q", "--verify", "refs/heads/\(branch)") }
    func file(_ path: String, on ref: String = "main") -> String? {
        let r = Sh.run(["git", "-C", bare, "show", "\(ref):\(path)"])
        return r.ok ? r.out : nil
    }

    func run(_ a: [String], _ cwd: String) -> ShResult {
        let line = a.joined(separator: " ")
        if let f = failOnce, line.contains(f) { failOnce = nil; return .init(code: 1, out: "", err: "error connecting to api.github.com") }
        func ok(_ j: JSON) -> ShResult { .init(code: 0, out: j.dump(), err: "") }
        func number(_ s: String) -> Int { Int(s.split(separator: "/").last.map(String.init) ?? "") ?? -1 }
        if a == ["auth", "token"] { return signedIn ? .init(code: 0, out: "t", err: "") : .init(code: 1, out: "", err: "not logged in") }
        if a.starts(with: ["pr", "view"]) { return view(Int(a[2])!) }
        if a.starts(with: ["pr", "merge"]) { writes.append(line); return merge(a) }
        if a.starts(with: ["run", "view"]) { return .init(code: 0, out: log, err: "") }
        guard a.first == "api", let path = a.first(where: { $0.hasPrefix("repos/acme/demo") }).map({ String($0.dropFirst("repos/acme/demo".count)) }) else {
            return .init(code: 1, out: "", err: "unexpected gh \(line)")
        }
        if a.contains("POST") {
            writes.append(line)
            let j = JSON.parse(Files.read(a[a.firstIndex(of: "--input")! + 1]))!, n = (pulls.keys.max() ?? 100) + 1
            pulls[n] = Pull(head: j["head"].s, base: j["base"].s, title: j["title"].s, body: j["body"].s)
            return ok(["number": .int(n), "html_url": J("https://github.com/acme/demo/pull/\(n)")])
        }
        if path.hasPrefix("/issues?") {
            let label = path.components(separatedBy: "labels=")[1].components(separatedBy: "&")[0].removingPercentEncoding!
            let hits = issues.sorted { $0.key < $1.key }.map(\.value).filter { i in i["state"].s == "open" && i["labels"].arr.contains { $0["name"].s == label } }
            return ok(.array([.array(hits)]))
        }
        if path.hasPrefix("/issues/") { return issues[number(path)].map(ok) ?? .init(code: 1, out: "", err: "gh: Not Found (HTTP 404)") }
        if path.hasPrefix("/actions/runs?head_sha=") { return ok(["workflow_runs": .array(pushRuns[path.components(separatedBy: "head_sha=")[1].components(separatedBy: "&")[0]] ?? [])]) }
        if path.hasPrefix("/pulls?head=") {
            let head = path.components(separatedBy: "head=acme:")[1].components(separatedBy: "&")[0].removingPercentEncoding!
            return ok(.array(pulls.filter { $0.value.head == head }.map { ["number": .int($0.key), "html_url": J("https://github.com/acme/demo/pull/\($0.key)")] }))
        }
        if path.hasPrefix("/pulls/") { return ok([.array(comments[number(path.components(separatedBy: "/comments")[0])] ?? [])]) }
        if path.hasPrefix("/commits/") {
            let commit = path.components(separatedBy: "/")[2]
            return path.contains("/status") ? ok(["statuses": .array(statuses[commit] ?? [])]) : ok([["check_runs": .array(mainChecks[commit] ?? [])]])
        }
        return ok(["allow_squash_merge": .bool(squash), "allow_merge_commit": .bool(mergeCommits)])
    }

    private func view(_ n: Int) -> ShResult {
        guard let p = pulls[n] else { return .init(code: 1, out: "", err: "no pull request \(n)") }
        let clash = p.state == "OPEN" && !Sh.run(["git", "-C", bare, "merge-tree", "--write-tree", p.base, p.head]).ok
        let j: JSON = ["state": J(p.state), "headRefOid": J(tip(p.head)), "baseRefName": J(p.base), "comments": .array(p.comments), "mergeable": J(clash ? "CONFLICTING" : "MERGEABLE"), "isDraft": false,
                       "mergeCommit": p.mergeCommit.isEmpty ? .null : ["oid": J(p.mergeCommit)], "statusCheckRollup": .array(p.checks), "reviews": .array(p.reviews)]
        return .init(code: 0, out: j.dump(), err: "")
    }

    private func merge(_ a: [String]) -> ShResult {
        let n = Int(a[2])!, p = pulls[n]!, head = tip(p.head)
        guard a[a.firstIndex(of: "--match-head-commit")! + 1] == head else { return .init(code: 1, out: "", err: "head branch was modified") }
        guard a.contains("--squash") ? squash : a.contains("--merge") && mergeCommits else { return .init(code: 1, out: "", err: "merge method not allowed") }
        if queues { return .init(code: 0, out: "", err: "Pull request will be added to the merge queue for main when ready") }
        land(n, subject: a[a.firstIndex(of: "--subject")! + 1])
        return .init(code: 0, out: "", err: "")
    }

    /// Merge it as GitHub does; tests also call this for a person's click on the website.
    func land(_ n: Int, subject: String = "merged by hand") {
        let p = pulls[n]!, tree = Git.run(bare, "merge-tree", "--write-tree", p.base, p.head).lines[0]
        let commit = Sh.run(["git", "-C", bare] + ["commit-tree", tree, "-p", tip(p.base)] + (squash ? [] : ["-p", tip(p.head)]) + ["-m", subject]).out.trimmed
        Git.run(bare, "update-ref", "refs/heads/\(p.base)", commit)
        pulls[n]!.state = "MERGED"; pulls[n]!.mergeCommit = commit
        for i in issues.keys where p.body.contains("Closes #\(i)\n") { issues[i]!["state"] = "closed" }
    }
}
