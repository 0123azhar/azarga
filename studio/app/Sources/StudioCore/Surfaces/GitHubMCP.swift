// GitHub's official MCP server (`github-mcp-server stdio`, `brew install github-mcp-server`) inside the studio's MCP servers, as `github_<tool>`.
// Token: GITHUB_PERSONAL_ACCESS_TOKEN if set, else `gh auth token` (never stored by the studio). Toolsets: repos, issues, pull_requests, actions.
// Each role gets a curated subset (GitHubBridge.roleTools): reading code, commits, issues, PRs and CI runs for everyone; opening PRs and
// commenting for engineers; filing issues for QA and the owner. Never exposed: pushing files, merging, branch/repo admin, secrets.
// GitHub shows the owner as the author of what an agent writes, because the token is theirs. So agents only create issues, without labels, and
// everything they write carries `mark`: the factory does not take it for an order of the owner.
// The studio pins every call to the app's own repo (from `git remote get-url origin`): `owner`/`repo` are injected and search queries get
// `repo:OWNER/REPO` appended. The owner server picks the app per call with `app`.
@_spi(Internal) import SwilChainCore
import Foundation

public enum GitHubBridge {
    /// At the end of what an agent writes on GitHub. GitHub does not show it.
    static let mark = "<!-- studio:agent -->"

    public static let roleTools: [String: [String]] = {
        // Both older and newer tool names of github-mcp-server; only those the installed server lists are offered.
        let read = ["get_file_contents", "list_commits", "get_commit", "list_branches", "search_code",
                    "list_issues", "get_issue", "issue_read", "search_issues", "get_issue_comments",
                    "list_pull_requests", "get_pull_request", "pull_request_read", "search_pull_requests", "get_pull_request_files",
                    "get_pull_request_status", "list_workflow_runs", "get_workflow_run", "list_workflow_jobs", "get_job_logs",
                    "actions_list", "actions_get", "search_commits", "list_releases", "get_latest_release", "list_tags"]
        let issue = ["create_issue", "issue_write", "add_issue_comment"]
        return ["research": read, "planning": read, "engineer": read + ["create_pull_request", "add_issue_comment"],
                "qa": read + issue, "release": read, "owner": read + issue]
    }()

    public static let shared = StdioMCP("GitHub", client: "game-studio") {
        guard let exe = binary else { throw StudioError.value("github-mcp-server is not installed (brew install github-mcp-server)") }
        guard let t = token() else { throw StudioError.value("no GitHub token: run `gh auth login` or set GITHUB_PERSONAL_ACCESS_TOKEN") }
        return (exe, ["stdio", "--toolsets", "repos,issues,pull_requests,actions"], ["GITHUB_PERSONAL_ACCESS_TOKEN": t])
    }
    public static var transport: (@Sendable (JSON) throws -> JSON)? {
        get { shared.transport }
        set { shared.transport = newValue }
    }

    static var binary: String? { Sh.which("github-mcp-server") ?? ["/opt/homebrew/bin/github-mcp-server", "/usr/local/bin/github-mcp-server"].first { Files.executable($0) } }

    static func token() -> String? {
        if let t = env("GITHUB_PERSONAL_ACCESS_TOKEN"), !t.isEmpty { return t }
        guard let gh = Projects.ghPath else { return nil }
        let r = Sh.run([gh, "auth", "token"], timeout: 10)
        let t = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.code == 0 && !t.isEmpty ? t : nil
    }

    private static var signIn: (at: Date, yes: Bool)?
    private static let signInLock = NSLock()

    /// Whether there is a token, kept for 60 s: asking `gh` takes a tenth of a second, and Home needs it for its checklist and for the
    /// connections, which it polls. Who asks meanwhile waits for the same answer.
    static func signedIn() -> Bool {
        signInLock.withLock {
            if let s = signIn, Date().timeIntervalSince(s.at) < 60 { return s.yes }
            let yes = token() != nil
            signIn = (Date(), yes)
            return yes
        }
    }

    /// The owner may have signed in: ask `gh` again.
    static func forget() { signInLock.withLock { signIn = nil } }

    public static var isLive: Bool { transport != nil }

    /// Whether the studio may use a GitHub server on this Mac. It starts none and asks for no token.
    static var offered: Bool { Connections.isActive("github") && (isLive || binary != nil) }

    /// "none" also when the owner deactivated GitHub on Home.
    public static func status() -> String {
        if !Connections.isActive("github") { return "none" }
        return probe()
    }

    /// Install/token state, ignoring the Home switch: "on" (server + token), "off" (server, no token), "none" (not installed).
    public static func probe() -> String { isLive ? "on" : binary == nil ? "none" : signedIn() ? "on" : "off" }

    /// OWNER/REPO from a GitHub remote URL (https or ssh), else nil.
    static func slug(_ url: String) -> String? {
        guard let r = url.range(of: #"github\.com[:/]+([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(\.git)?/?$"#, options: .regularExpression) else { return nil }
        let parts = url[r].split(separator: "/", omittingEmptySubsequences: true).suffix(2).map(String.init)
        guard parts.count == 2 else { return nil }
        let owner = parts[0].components(separatedBy: ":").last!, repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        return "\(owner)/\(repo)"
    }

    static func repo(_ p: JSON) throws -> (String, String) {
        let dir = Files.exists(Files.join(p["workdir"].s, ".git")) ? p["workdir"].s : p["repo"].s
        // As git resolves it (`gh:me/app` and other short forms), else as it is written: `insteadOf` may lead to a mirror.
        for ask in [["remote", "get-url", "origin"], ["config", "remote.origin.url"]] {       // not `lazy…first`, which runs each command twice
            guard let s = slug(Sh.run(["git", "-C", dir] + ask, timeout: 10).out.trimmed) else { continue }
            let a = s.split(separator: "/").map(String.init)
            return (a[0], a[1])
        }
        throw StudioError.value("\(p["slug"].s) has no GitHub remote (origin)")
    }

    /// Studio tools wrapping the GitHub tools this role may use, for `project` (nil = owner: picks an app per call).
    static func tools(role: String, project: JSON?) -> [MCPServer.Tool] {
        guard let allowed = roleTools[role], status() == "on", let listed = try? shared.tools() else { return [] }
        // With the factory on, the studio opens the pull requests and follows them. One more would be nobody's.
        let taken: Set<String> = project.map { Factory.mode($0) != .off } == true ? ["create_pull_request"] : []
        return listed.filter { allowed.contains($0["name"].s) && !taken.contains($0["name"].s) }.map { t in
            let name = t["name"].s
            var schema = t["inputSchema"]
            var props = schema["properties"].obj
            props.removeValue(forKey: "owner")
            props.removeValue(forKey: "repo")
            if project == nil { props["app"] = ["type": "string", "description": "studio app slug"] } else { props.removeValue(forKey: "labels") }
            schema["properties"] = .object(props)
            var req = schema["required"].strings.filter { $0 != "owner" && $0 != "repo" }
            if project == nil { req.append("app") }
            schema["required"] = J(req)
            return MCPServer.Tool(name: "github_\(name)", desc: "GitHub: " + (t["description"].str ?? name).cut(600), params: [], schema: schema) { args in
                try run(name, args, project: project)
            }
        }
    }

    static func run(_ name: String, _ given: JSON, project: JSON?) throws -> String {
        var p = project
        if p == nil {
            guard let slug = given["app"].str, let found = try DB.project(slug) else { throw StudioError.value("give a known app") }
            p = found
        }
        let (owner, repo) = try self.repo(p!)
        var args = JSON.object(given.obj.filter { !["app", "owner", "repo"].contains($0.key) })
        if project != nil, ["create_issue", "issue_write", "add_issue_comment", "create_pull_request"].contains(name) {       // an agent writes
            guard name != "issue_write" || args["method"].s == "create" else { throw StudioError.value("agents only create issues (method create); add a comment to one that exists") }
            args = .object(args.obj.filter { $0.key != "labels" })
            args["body"] = J("\(args["body"].s)\n\n\(mark)".trimmed)
        }
        if name.hasPrefix("search_") {
            // GitHub reads two repo: qualifiers as "in either", and an OR frees the other half of the query from the one added here.
            guard !Rx(#"\b(?i:repo|org|user|owner|enterprise):\S|\bOR\b"#).test(args["query"].s) else {
                throw StudioError.value("the search stays in \(owner)/\(repo): leave out repo:, org:, user: and OR (search twice instead)")
            }
            args["query"] = J("\(args["query"].s) repo:\(owner)/\(repo)".trimmingCharacters(in: .whitespaces))
        } else {
            args["owner"] = J(owner)
            args["repo"] = J(repo)
        }
        let (text, err) = try shared.call(name, args, timeout: 180)
        return MCPServer.fmt(!err, "github \(name)\(err ? ": " + text.cut(200) : "")", err ? nil : J(text))
    }
}
