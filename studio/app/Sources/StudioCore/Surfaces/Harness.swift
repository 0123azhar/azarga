// The agent apps the studio knows: how each is found on this Mac, where it lists its MCP servers, and how the studio's entry is written there.
// Formats are those of each app's own documentation; the entries for Codex, Gemini CLI and Qwen Code were also read back by the apps themselves.
@_spi(Internal) import SwilChainCore
import Foundation

struct Harness {
    /// How an app writes a server that it starts itself. `typed` also names the kind; `timed` has a limit in milliseconds, since builds run long.
    enum Form { case typed, plain, timed, copilot, opencode, toml }
    let id: String, name: String, maker: String
    /// Where the app keeps the list: the first of these that exists, else the first.
    let files: [String]
    /// The names that lead to the list, with dots between them.
    let key: String
    /// What the app calls itself when it connects, `|` between several.
    let match: String
    var form = Form.plain, apps: [String] = [], commands: [String] = []
    /// What makes the app read a new entry.
    var again = "Start a new session in it"
    var ai = ""

    static let all: [Harness] = [
        Harness(id: "vscode", name: "VS Code", maker: "Microsoft", files: ["~/Library/Application Support/Code/User/mcp.json"], key: "servers", match: "visual studio code|vscode",
                form: .typed, apps: ["Visual Studio Code.app"], again: "Reload its window", ai: "Copilot agent mode, model picked in VS Code"),
        Harness(id: "claude-desktop", name: "Claude desktop", maker: "Anthropic", files: ["~/Library/Application Support/Claude/claude_desktop_config.json"], key: "mcpServers",
                match: "claude-ai|claude desktop", form: .typed, apps: ["Claude.app"], again: "Quit and reopen it", ai: "Claude, your claude.ai plan"),
        Harness(id: "claude-code", name: "Claude Code", maker: "Anthropic", files: ["~/.claude.json"], key: "mcpServers", match: "claude-code|claude code", form: .typed,
                commands: ["claude"], ai: "Claude, model of that session"),
        Harness(id: "codex", name: "Codex", maker: "OpenAI", files: ["~/.codex/config.toml"], key: "toml", match: "codex", form: .toml, apps: ["ChatGPT.app", "Codex.app"],
                commands: ["codex"], ai: "GPT via Codex, your ChatGPT plan"),
        Harness(id: "xcode", name: "Xcode agents", maker: "Apple", files: ["~/Library/Developer/Xcode/CodingAssistant/mcp-servers.json"], key: "mcpServers", match: "xcode",
                form: .typed, apps: ["Xcode.app"], again: "Start a new conversation in it", ai: "Xcode agent: Claude or ChatGPT"),
        Harness(id: "gemini", name: "Gemini CLI", maker: "Google", files: ["~/.gemini/settings.json"], key: "mcpServers", match: "gemini", form: .timed, commands: ["gemini"]),
        Harness(id: "cursor", name: "Cursor", maker: "Anysphere", files: ["~/.cursor/mcp.json"], key: "mcpServers", match: "cursor", apps: ["Cursor.app"], commands: ["cursor-agent"],
                again: "Switch it on under its MCP settings"),
        Harness(id: "copilot", name: "GitHub Copilot CLI", maker: "GitHub", files: ["~/.copilot/mcp-config.json"], key: "mcpServers", match: "copilot", form: .copilot, commands: ["copilot"]),
        Harness(id: "opencode", name: "opencode", maker: "Anomaly", files: ["~/.config/opencode/opencode.json", "~/.config/opencode/opencode.jsonc"], key: "mcp.servers", match: "opencode",
                form: .opencode, commands: ["opencode"]),
        Harness(id: "zed", name: "Zed", maker: "Zed Industries", files: ["~/.config/zed/settings.json"], key: "context_servers", match: "zed", apps: ["Zed.app"], commands: ["zed"],
                again: "Start a new thread in it"),
        Harness(id: "windsurf", name: "Windsurf", maker: "Cognition", files: ["~/.codeium/windsurf/mcp_config.json"], key: "mcpServers", match: "windsurf", apps: ["Windsurf.app"],
                again: "Refresh its MCP servers"),
        Harness(id: "kiro", name: "Kiro", maker: "AWS", files: ["~/.kiro/settings/mcp.json"], key: "mcpServers", match: "kiro", apps: ["Kiro.app"], commands: ["kiro-cli"]),
        Harness(id: "qwen", name: "Qwen Code", maker: "Alibaba", files: ["~/.qwen/settings.json"], key: "mcpServers", match: "qwen", form: .timed, commands: ["qwen"]),
        Harness(id: "lmstudio", name: "LM Studio", maker: "Element Labs", files: ["~/.lmstudio/mcp.json"], key: "mcpServers", match: "lm studio|lmstudio", apps: ["LM Studio.app"],
                again: "Switch it on in its Program tab"),
    ]
    static func named(_ id: String) -> Harness? { all.first { $0.id == id } }

    /// Its app on this Mac, for its icon.
    static func app(_ h: Harness, _ home: String) -> String? { h.apps.flatMap { [Files.join("/Applications", $0), Files.join(home, "Applications", $0)] }.first(where: Files.isDir) }
    /// Files in which an organisation says which servers an app may start. Whoever has them cannot always connect the studio. Test hook.
    static var rules: (_ id: String) -> [String] = { id in
        ["claude-code": ["/Library/Application Support/ClaudeCode/managed-mcp.json"], "codex": ["/etc/codex/requirements.toml"],
         "gemini": ["/Library/Application Support/GeminiCli/settings.json"]][id] ?? []
    }

    /// Whether the opencode of this Mac is of the first version, which keeps its servers in another place. Test hook.
    static var oldOpencode: () -> Bool = {
        let bin = Config.findBin("opencode")
        guard NSClassFromString("XCTestCase") == nil, !bin.isEmpty else { return false }
        return Rx(#"\d+(?=\.\d)"#).first(Sh.run([bin, "--version"], timeout: 15).text)?[0] == "1"
    }

    /// Whether the app is on this Mac: its app, its command or its config file. Test hook.
    static var found: (Harness, _ home: String) -> Bool = { h, home in
        app(h, home) != nil || h.commands.contains { !Config.findBin($0).isEmpty } || h.files.contains { Files.exists(Connections.expand($0, home)) }
    }

    /// The registry's record of it.
    var record: JSON {
        ["id": J(id), "kind": "client", "name": J(name), "path": J(files[0]), "key": J(key), "match": J(match), "ai": J(ai.isEmpty ? "model chosen in \(name)" : ai),
         "how": J("\(name) starts the studio server (stdio)")]
    }

    // ------------------------------------------------------------ the entry

    static let entryName = "game-studio", arguments = ["mcp", "--role", "owner"], table = ["mcp_servers", entryName]

    static func keys(_ studio: String) -> [ConfigFile.Key] {
        [.init("command", J(studio).dump()), .init("args", J(arguments).dump()), .init("startup_timeout_sec", "60", keep: true), .init("tool_timeout_sec", "1800", keep: true)]      // Xcode builds and tests run long
    }

    /// The entry over what was there, so that what the owner has added to it (allowed tools, variables) stays. It is on, whatever it was.
    static func entry(_ form: Form, _ studio: String, over old: JSON?) -> JSON {
        var e = old?.obj ?? [:]
        e["disabled"] = nil
        if e["enabled"] != nil { e["enabled"] = true }
        if form == .opencode { e["type"] = "local"; e["command"] = J([studio] + arguments); return .object(e) }
        e["command"] = J(studio); e["args"] = J(arguments)
        switch form {
        case .typed: e["type"] = "stdio"; e["env"] = e["env"] ?? [:]
        case .copilot: e["type"] = "local"; e["env"] = e["env"] ?? [:]; e["tools"] = e["tools"] ?? ["*"]
        case .timed: e["timeout"] = e["timeout"] ?? 1_800_000
        default: break
        }
        return .object(e)
    }
}
