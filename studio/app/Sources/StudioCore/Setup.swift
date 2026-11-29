// First-run readiness: the outside tools the studio relies on, whether each is present on this Mac, and the exact way to get it.
// Checks only look for files (plus `xcode-select -p` and `gh auth token`); nothing is installed and no provider is called.
// The Home page shows the list as a checklist; `studio doctor` prints what is missing.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Setup {
    /// Test hooks: locate a tool ("" = absent), and whether `gh` holds a token.
    static var find: (String) -> String = locate
    static var ghSignedIn: () -> Bool = { GitHubBridge.token() != nil }

    private static let lock = NSLock()
    private static var cache: (Date, JSON)?

    /// Forget the cached result (Re-check button).
    public static func invalidate() { lock.lock(); cache = nil; lock.unlock() }

    /// Cached 30 s: the app polls its state every 5 s.
    public static func report() -> JSON {
        lock.lock(); defer { lock.unlock() }
        if let (t, r) = cache, Date().timeIntervalSince(t) < 30 { return r }
        let r = check()
        cache = (Date(), r)
        return r
    }

    static func locate(_ name: String) -> String {
        switch name {
        case "git":           // never run /usr/bin/git itself: on a bare Mac that stub pops the install dialog
            let r = Sh.run(["/usr/bin/xcode-select", "-p"], timeout: 5)
            return r.ok && Files.isDir(r.out.trimmed) ? r.out.trimmed : ""
        case "xcode":
            let r = Sh.run(["/usr/bin/xcode-select", "-p"], timeout: 5).out.trimmed
            if r.contains(".app/") { return String(r[..<r.range(of: ".app/")!.upperBound].dropLast()) }
            return Files.isDir("/Applications/Xcode.app") ? "/Applications/Xcode.app" : ""
        case "code": return VSCodeBridge.codeCLI ?? ""
        default:
            let hit = Config.findBin(name)
            if !hit.isEmpty { return hit }      // an app started from Finder has no Homebrew on PATH, so look there too
            return ["/opt/homebrew/bin", "/usr/local/bin", Files.join(NSHomeDirectory(), ".local", "bin")].map { Files.join($0, name) }.first { Files.executable($0) } ?? ""
        }
    }

    /// items: id, name, need (required | recommended | optional), ok, found, why, fix (Terminal command), link, action (in-app button: providers | vscode).
    static func check() -> JSON {
        func item(_ id: String, _ name: String, _ need: String, _ found: String, why: String, fix: String = "", link: String = "", action: String = "",
                  ok: Bool? = nil, note: String = "") -> JSON {
            ["id": J(id), "name": J(name), "need": J(need), "ok": .bool(ok ?? !found.isEmpty), "found": J(found), "why": J(why), "fix": J(fix),
             "link": J(link), "action": J(action), "note": J(note)]
        }
        let claude = find("claude"), codex = find("codex"), gh = find("gh"), brew = find("brew")
        let agents = [claude.isEmpty ? nil : "Claude Code: \(claude)", codex.isEmpty ? nil : "Codex: \(codex)"].compactMap { $0 }
        let signed = !gh.isEmpty && ghSignedIn()
        let items: [JSON] = [
            item("clt", "Xcode Command Line Tools (git)", "required", find("git"),
                 why: "Every app the studio builds is a git repository.", fix: "xcode-select --install"),
            item("agent", "An agent CLI: Claude Code or Codex", "required", agents.joined(separator: " · "),
                 why: "The studio has no AI of its own: it runs these CLIs on your Claude or ChatGPT subscription. One is enough; with both it switches when a quota runs out.",
                 action: "providers", note: "Install and sign in from Manage providers (needs Node.js). The studio installs only the version it has verified."),
            item("brew", "Homebrew", "recommended", brew,
                 why: "The simplest way to install the tools below.",
                 fix: "/bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\"", link: "https://brew.sh"),
            item("node", "Node.js (npm)", agents.isEmpty ? "recommended" : "optional", find("npm"),
                 why: "The studio installs and updates the agent CLIs through npm.", fix: "brew install node", link: "https://nodejs.org"),
            item("gh", "GitHub CLI, signed in", "recommended", gh.isEmpty ? "" : signed ? gh : "\(gh) (not signed in)", why: "Creating repositories, pushing, reading issues and releases.",
                 fix: gh.isEmpty ? "brew install gh && gh auth login" : "gh auth login", link: "https://cli.github.com", ok: signed),
            item("github-mcp", "GitHub MCP server", "optional", find("github-mcp-server"),
                 why: "Gives agents GitHub tools (the GitHub connection on Home).", fix: "brew install github-mcp-server"),
            item("xcode", "Xcode", "optional", find("xcode"),
                 why: "Needed for iOS, iPadOS and macOS apps, and for the Xcode tools connection (Xcode 26.3 or newer).",
                 link: "macappstore://apps.apple.com/app/xcode/id497799835", note: "Install from the App Store, open it once and accept the licence."),
            item("vscode", "Visual Studio Code", "optional", find("code"),
                 why: "Needed only for the VS Code tools connection; then install the studio's extension.",
                 fix: "brew install --cask visual-studio-code", link: "https://code.visualstudio.com", action: "vscode"),
            item("cloudflared", "cloudflared", "optional", find("cloudflared"),
                 why: "Needed only for Remote access (ChatGPT reaching the studio from outside).", fix: "brew install cloudflared"),
        ]
        let missing = items.filter { !$0["ok"].truthy }
        return ["items": .array(items), "required_missing": .int(missing.filter { $0["need"].s == "required" }.count),
                "recommended_missing": .int(missing.filter { $0["need"].s == "recommended" }.count), "missing": .int(missing.count)]
    }

    /// One line per missing tool, most important first (for `studio doctor`).
    public static func missingLines() -> [String] {
        let rank = ["required": 0, "recommended": 1, "optional": 2]
        return report()["items"].arr.filter { !$0["ok"].truthy }.sorted { (rank[$0["need"].s] ?? 3) < (rank[$1["need"].s] ?? 3) }.map {
            "setup \($0["need"].s) \($0["name"].s): MISSING" + ($0["fix"].s.isEmpty ? ($0["note"].s.isEmpty ? "" : " → \($0["note"].s)") : " → \($0["fix"].s)")
        }
    }
}
