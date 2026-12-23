// What the factory reads from and writes to GitHub, through the owner's signed-in `gh` (`Projects.gh`, the test seam) and git. No other code
// pushes, merges or deletes a branch there by itself.
@_spi(Internal) import SwilChainCore
import Foundation

enum Hub {
    static func gh(_ args: [String]) throws -> String {
        let r = Projects.gh(args, NSTemporaryDirectory())
        guard r.ok else { throw StudioError.runtime("GitHub: \(firstNonEmpty(r.err.trimmed, r.out.trimmed, "gh \(args.prefix(2).joined(separator: " ")) failed").cut(300))") }
        return r.out
    }

    private static func json(_ args: [String]) throws -> JSON {
        guard let j = JSON.parse(try gh(args)) else { throw StudioError.runtime("GitHub: gh \(args.prefix(2).joined(separator: " ")) gave no JSON") }
        return j
    }

    private static func quoted(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))) ?? s }

    static var signedIn: Bool { Projects.gh(["auth", "token"], NSTemporaryDirectory()).ok }

    // ---------------------------------------------------------------- issues
    /// The open issues with this label, oldest first.
    static func issues(_ repo: String, label: String) throws -> [JSON] {
        let pages = try json(["api", "--paginate", "--slurp", "repos/\(repo)/issues?labels=\(quoted(label))&state=open&sort=created&direction=asc&per_page=100"])
        return pages.arr.flatMap(\.arr).filter { $0["pull_request"].isNull }
    }

    static func issue(_ repo: String, _ n: Int) throws -> JSON { try json(["api", "repos/\(repo)/issues/\(n)"]) }

    /// The same, or nil for one that was deleted.
    static func issueIfThere(_ repo: String, _ n: Int) throws -> JSON? {
        do { return try issue(repo, n) } catch where Rx(#"HTTP 4(04|10)\b"#).test("\(error)") { return nil }
    }

    // ---------------------------------------------------------------- pull requests
    /// The pull request of this branch: the one that is there, else a new one. An answer that got lost must not open a second.
    static func pull(_ repo: String, head: String, base: String, title: String, body: String) throws -> (number: Int, url: String) {
        let owner = repo.components(separatedBy: "/")[0]
        var j = try json(["api", "repos/\(repo)/pulls?head=\(quoted(owner)):\(quoted(head))&state=all"]).arr.first ?? .null
        if j.isNull {
            let request = Files.join(NSTemporaryDirectory(), "gs-pull-\(randomHex(8)).json")
            try Files.write(request, (["head": J(head), "base": J(base), "title": J(title), "body": J(body)] as JSON).dump())
            defer { unlink(request) }
            j = try json(["api", "-X", "POST", "repos/\(repo)/pulls", "--input", request])
        }
        guard let n = j["number"].optInt else { throw StudioError.runtime("GitHub did not name the pull request of \(head)") }
        return (n, j["html_url"].s)
    }

    static func view(_ repo: String, _ n: Int) throws -> PullRequest {
        PullRequest(try json(["pr", "view", "\(n)", "-R", repo, "--json", "state,headRefOid,baseRefName,mergeable,isDraft,reviewDecision,mergeCommit,statusCheckRollup,reviews,comments"]))
    }

    /// What the team wrote at single lines of this commit.
    static func comments(_ repo: String, _ n: Int, on commit: String) throws -> [String] {
        try json(["api", "--paginate", "--slurp", "repos/\(repo)/pulls/\(n)/comments?per_page=100"]).arr.flatMap(\.arr)
            .filter { Factory.trusted.contains($0["author_association"].s) && $0["commit_id"].s == commit }
            .map { "\($0["user"]["login"].s) at \($0["path"].s):\($0["line"].optInt ?? $0["original_line"].int): \($0["body"].s)" }
    }

    /// How the repository lets a pull request be merged, as an option of `gh pr merge`. nil: only by rebase, which leaves no single commit to
    /// watch or to take back.
    static func method(_ repo: String) throws -> String? {
        let r = try json(["api", "repos/\(repo)"])
        return r["allow_squash_merge"] != .bool(false) ? "--squash" : r["allow_merge_commit"] != .bool(false) ? "--merge" : nil
    }

    /// Merge exactly this commit. GitHub refuses when the branch holds another one by now.
    static func merge(_ repo: String, _ n: Int, _ method: String, head: String, title: String, body: String) throws {
        _ = try gh(["pr", "merge", "\(n)", "-R", repo, method, "--match-head-commit", head, "--subject", "\(title) (#\(n))", "--body", body])
    }

    /// The end of what the failed steps of a run printed.
    static func failedLog(_ repo: String, run: String) -> String {
        let r = Projects.gh(["run", "view", run, "-R", repo, "--log-failed"], NSTemporaryDirectory())
        return r.ok ? DB.redact(r.out).trimmed.tail(6000) : ""
    }

    /// What a push to the base branch started for this commit: check runs, and the statuses that other services report. GitHub hangs the jobs of
    /// scheduled workflows and of closed issues on the newest commit too; those say nothing about the push.
    static func checks(_ repo: String, _ commit: String) throws -> [PullRequest.Check] {
        let all = try json(["api", "--paginate", "--slurp", "repos/\(repo)/commits/\(commit)/check-runs?per_page=100"]).arr.flatMap { $0["check_runs"].arr }
        let action = { (r: JSON) in r["app"]["slug"].s == "github-actions" }
        let pushed = try !all.contains(where: action) ? [] : json(["api", "repos/\(repo)/actions/runs?head_sha=\(commit)&event=push&per_page=100"])["workflow_runs"].arr
        let workflows = Dictionary(pushed.map { ($0["check_suite_id"].int, $0["name"].s) }) { $1 }
        let runs = all.compactMap { r -> JSON? in
            guard action(r) else { return r }
            guard let name = workflows[r["check_suite"]["id"].int] else { return nil }
            var r = r
            r["workflowName"] = J(name)
            return r
        }
        return PullRequest.Check.current(runs + (try json(["api", "repos/\(repo)/commits/\(commit)/status?per_page=100"])["statuses"].arr))
    }

    // ---------------------------------------------------------------- git
    /// The commit of a branch on GitHub now, or "" when there is none.
    static func tip(_ cwd: String, _ branch: String) throws -> String { try git(cwd, ["ls-remote", "origin", "refs/heads/\(branch)"]).components(separatedBy: "\t")[0].trimmed }

    /// git against github.com with the sign-in of `gh`. It never asks: there is nobody at a terminal.
    @discardableResult
    static func git(_ cwd: String, _ args: [String]) throws -> String {
        let helper = Projects.ghPath.map { ["-c", "credential.https://github.com.helper=", "-c", "credential.https://github.com.helper=!'\($0)' auth git-credential"] } ?? []
        let env = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0"]) { $1 }
        let r = Sh.run(["git", "-C", cwd] + helper + args, env: env, timeout: 300)
        guard r.ok else { throw StudioError.runtime("git \(args[0]): \(DB.redact(r.err.trimmed).cut(300))") }
        return r.out
    }

    /// Delete a branch of the studio's on GitHub, unless it holds anything but this commit. GitHub may have done it already.
    static func drop(_ cwd: String, _ branch: String, at commit: String) {
        _ = try? git(cwd, ["push", "-q", "--force-with-lease=refs/heads/\(branch):\(commit)", "origin", ":refs/heads/\(branch)"])
    }
}
