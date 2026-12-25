// First-run readiness: the outside tools the studio relies on, whether each is present on this Mac, and the exact way to get it.
// Checks only look for files (plus `xcode-select -p`, `gh auth token` and the list of Simulators); nothing is installed and no provider is called.
// The Home page shows the list as a checklist; `studio doctor` prints what is missing.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Setup {
    /// Test hooks: locate a tool ("" = absent), whether `gh` holds a token, and what the Simulator says.
    static var find: (String) -> String = locate
    static var ghSignedIn: () -> Bool = GitHubBridge.signedIn
    static var simulator: () -> JSON = Simulator.readiness

    private static let lock = NSLock()
    private static var cache: (Date, JSON)?, sim: (Date, JSON)?, asking = false

    /// Forget the cached result (Re-check button).
    public static func invalidate() { lock.withLock { cache = nil; sim = nil }; GitHubBridge.forget() }

    /// Cached 30 s: the app polls its state every 5 s. `wait`: also for the Simulator's answer, see `simulatorState`.
    public static func report(wait: Bool = false) -> JSON {
        if !wait, let (t, r) = lock.withLock({ cache }), Date().timeIntervalSince(t) < 30 { return r }
        let r = check(wait: wait)
        lock.withLock { cache = (Date(), r) }
        return r
    }

    /// The iOS Simulator as last seen. `simctl` can take a minute to answer, so the window is never kept waiting: until the answer is there it
    /// gets nil, or the last one. One that works is asked for again after ten minutes, one that does not after a minute.
    private static func simulatorState(wait: Bool) -> JSON? {
        let last = lock.withLock { sim }
        if let (t, s) = last, Date().timeIntervalSince(t) < (s["state"].s == "ready" ? 600 : 60) { return s }
        if wait { return askSimulator() }
        let first = lock.withLock { defer { asking = true }; return !asking }
        if first { DispatchQueue.global(qos: .utility).async { _ = askSimulator() } }
        return last?.1
    }

    private static func askSimulator() -> JSON {
        let s = simulator()
        lock.withLock { sim = (Date(), s); asking = false; cache = nil }
        return s
    }

    static func locate(_ name: String) -> String {
        switch name {
        case "git":           // never run /usr/bin/git itself: on a bare Mac that stub pops the install dialog
            let r = Sh.run(["/usr/bin/xcode-select", "-p"], timeout: 5)
            return r.ok && Files.isDir(r.out.trimmed) ? r.out.trimmed : ""
        case "xcode":
            let r = Sh.run(["/usr/bin/xcode-select", "-p"], timeout: 5).out.trimmed
            return r.contains(".app/") ? String(r[..<r.range(of: ".app/")!.upperBound].dropLast()) : ""
        case "xcode-app": return Files.isDir("/Applications/Xcode.app") ? "/Applications/Xcode.app" : ""      // there, but maybe not selected
        case "code": return VSCodeBridge.codeCLI ?? ""
        default:
            let hit = Config.findBin(name)
            if !hit.isEmpty { return hit }      // an app started from Finder has no Homebrew on PATH, so look there too
            return ["/opt/homebrew/bin", "/usr/local/bin", Files.join(NSHomeDirectory(), ".local", "bin")].map { Files.join($0, name) }.first { Files.executable($0) } ?? ""
        }
    }

    /// items: id, name, need (required | recommended | optional), ok, found, why, fix (Terminal command), link, action (in-app button: providers |
    /// vscode), apps (the active apps that cannot be built or tested without it).
    static func check(wait: Bool = true) -> JSON {
        func item(_ id: String, _ name: String, _ need: String, _ found: String, why: String, fix: String = "", link: String = "", action: String = "",
                  ok: Bool? = nil, note: String = "", apps: [String] = []) -> JSON {
            ["id": J(id), "name": J(name), "need": J(need), "ok": .bool(ok ?? !found.isEmpty), "found": J(found), "why": J(why), "fix": J(fix),
             "link": J(link), "action": J(action), "note": J(note), "apps": J(apps)]
        }
        // Xcode and the Simulator matter to the apps there are, and to the first one: an iPhone app unless its owner says otherwise.
        let active = ((try? DB.q("SELECT slug, platforms FROM projects WHERE state='active' ORDER BY slug")) ?? []).map { ($0["slug"].s, (JSON.parse($0["platforms"].s) ?? []).strings.map(Projects.family)) }
        func using(_ systems: [String]) -> [String] { active.filter { a in systems.contains { a.1.contains($0) } }.map(\.0) }
        func need(_ apps: [String]) -> String { apps.isEmpty && !active.isEmpty ? "optional" : "recommended" }
        let claude = find("claude"), codex = find("codex"), gh = find("gh"), brew = find("brew")
        let agents = [claude.isEmpty ? nil : "Claude Code: \(claude)", codex.isEmpty ? nil : "Codex: \(codex)"].compactMap { $0 }
        let signed = !gh.isEmpty && ghSignedIn()
        let xcode = find("xcode"), unselected = xcode.isEmpty ? find("xcode-app") : "", xcodeApps = using(Projects.apple)
        var items: [JSON] = [
            item("clt", "Xcode Command Line Tools (git)", "required", find("git"),
                 why: "Every app the studio builds is a git repository.", fix: "xcode-select --install"),
            item("agent", "An agent CLI: Claude Code or Codex", "required", agents.joined(separator: " · "),
                 why: "The studio has no AI of its own: it runs these CLIs on your Claude or ChatGPT subscription. One is enough; with both it switches when a quota runs out.",
                 action: "providers", note: "Install and sign in on the Connections page (needs Node.js). The studio installs only the version it has verified."),
            item("brew", "Homebrew", "recommended", brew,
                 why: "The simplest way to install the tools below.",
                 fix: "/bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\"", link: "https://brew.sh"),
            item("node", "Node.js (npm)", agents.isEmpty ? "recommended" : "optional", find("npm"),
                 why: "The studio installs and updates the agent CLIs through npm.", fix: "brew install node", link: "https://nodejs.org"),
            item("gh", "GitHub CLI, signed in", "recommended", gh.isEmpty ? "" : signed ? gh : "\(gh) (not signed in)", why: "Creating repositories, pushing, reading issues and releases.",
                 fix: gh.isEmpty ? "brew install gh && gh auth login" : "gh auth login", link: "https://cli.github.com", ok: signed),
            item("github-mcp", "GitHub MCP server", "optional", find("github-mcp-server"),
                 why: "Gives agents GitHub tools (the GitHub row on the Connections page).", fix: "brew install github-mcp-server"),
            item("xcode", "Xcode", need(xcodeApps), unselected.isEmpty ? xcode : "\(unselected) (not selected)",
                 why: "Needed for iOS, iPadOS and macOS apps, and for the Xcode tools connection (Xcode 26.3 or newer).",
                 fix: unselected.isEmpty ? "" : "sudo xcode-select -s \(unselected)", link: unselected.isEmpty ? "macappstore://apps.apple.com/app/xcode/id497799835" : "",
                 ok: !xcode.isEmpty, note: unselected.isEmpty ? "Install from the App Store, open it once and accept the licence."
                    : "Xcode is installed, but this Mac uses the Command Line Tools instead, which can neither build an app nor start the Simulator.", apps: xcodeApps),
            item("vscode", "Visual Studio Code", "optional", find("code"),
                 why: "Needed only for the VS Code tools connection; then install the studio's extension.",
                 fix: "brew install --cask visual-studio-code", link: "https://code.visualstudio.com", action: "vscode"),
            item("cloudflared", "cloudflared", "optional", find("cloudflared"),
                 why: "Needed only for Remote access (ChatGPT reaching the studio from outside).", fix: "brew install cloudflared"),
        ]
        if let state = xcode.isEmpty ? [:] : simulatorState(wait: wait) {
            let ready = state["state"].s == "ready", off = Config.get("apple.simulator").s == "off", apps = off ? [] : using(["ios", "ipados"])
            let newest = state["devices"][0]["runtime"].s.split(separator: "-").dropFirst().joined(separator: ".")
            let absent = state["reason"].s == "no-ios-runtime"
            items.insert(item("ios-simulator", "iOS Simulator", off ? "optional" : need(apps), !ready ? "" : newest.isEmpty ? "ready" : "iOS \(newest)",
                 why: "Runs and shows iPhone and iPad apps on this Mac. Without it the studio only compiles them: their tests never run on iOS.",
                 fix: absent ? Simulator.download : "", ok: ready,
                 note: xcode.isEmpty ? "Needs Xcode first." : absent ? "Downloads about 9 GB." : state["detail"].s, apps: apps),
                 at: items.firstIndex { $0["id"].s == "vscode" } ?? items.count)
        }
        let missing = items.filter { !$0["ok"].truthy }
        return ["items": .array(items), "required_missing": .int(missing.filter { $0["need"].s == "required" }.count),
                "recommended_missing": .int(missing.filter { $0["need"].s == "recommended" }.count), "missing": .int(missing.count)]
    }

    /// One line per missing tool, most important first (for `studio doctor`).
    public static func missingLines() -> [String] {
        let rank = ["required": 0, "recommended": 1, "optional": 2]
        return report()["items"].arr.filter { !$0["ok"].truthy }.sorted { (rank[$0["need"].s] ?? 3) < (rank[$1["need"].s] ?? 3) }.map {
            "setup \($0["need"].s) \($0["name"].s): MISSING" + remedy($0) + ($0["fix"].s.isEmpty || $0["note"].s.isEmpty ? "" : " (\($0["note"].s))")
        }
    }

    private static func remedy(_ i: JSON) -> String { let how = firstNonEmpty(i["fix"].s, i["note"].s); return how.isEmpty ? "" : " → \(how)" }

    /// Whether the studio can do its work on this Mac: every required tool is there, and what the active apps need to be built and tested.
    /// `note` names the first thing that is not, or what the first iPhone app will need. A Mac that only builds Mac apps lacks nothing.
    static func verdict() -> (ok: Bool, note: String) {
        let missing = report()["items"].arr.filter { !$0["ok"].truthy }
        if let i = missing.first(where: { $0["need"].s == "required" || !$0["apps"].strings.isEmpty }) {
            let apps = i["apps"].strings
            return (false, "\(i["name"].s) is missing" + (apps.isEmpty ? "" : ", needed by \(apps.prefix(3).joined(separator: ", "))\(apps.count > 3 ? " and \(apps.count - 3) more" : "")") + remedy(i))
        }
        let next = missing.first { ["xcode", "ios-simulator"].contains($0["id"].s) && $0["need"].s == "recommended" }
        return (true, next.map { "ready, except for \($0["name"].s)" + remedy($0) } ?? "")
    }
}
