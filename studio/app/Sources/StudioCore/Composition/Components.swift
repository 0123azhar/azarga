// What the studio is built from: every component with its origin (Studio, a SwilChain target, the game-studio plugin or an outside
// tool), the protocol it is used through, what it depends on, the app pages it powers, and its off switch when it can be turned off.
// The app's Components page and origin tags read this (switches also: `studio components`, owner tool set_component); the switches are honoured where each component is used (allowedTools,
// Lessons.forPrompt, Board, Remote's A2A routes, Wiring.embedder, Wiring.sandbox, Adaptive, failover).
import Foundation

public struct Component: Sendable, Identifiable, Equatable {
    public enum Origin: String, CaseIterable, Sendable {
        case plugin, studio, swilchain, external
        public var label: String {
            switch self {
            case .plugin: return "game-studio plugin"
            case .studio: return "Studio"
            case .swilchain: return "SwilChain"
            case .external: return "Outside tool"
            }
        }
        public var location: String {
            switch self {
            case .plugin: return "plugins/game-studio (scripts, templates, skills)"
            case .studio: return "studio/app/Sources/StudioCore (studio policy)"
            case .swilchain: return "github.com/0123azhar/swilchain-public, pinned in Package.resolved"
            case .external: return "installed on this Mac, outside both repos"
            }
        }
    }
    /// How a component is turned off: a boolean setting that is on unless false, or its id in `components.off`.
    public enum Switch: Sendable, Equatable { case setting(String), listed }

    public let id: String, name: String, origin: Origin
    /// SwiftPM target, source file or folder, or binary.
    public let module: String
    /// The concrete type (or tool) in use today.
    public let impl: String
    /// The protocol the studio uses it through; another conformer can replace it. "" = fixed.
    public let swapPoint: String
    public let summary: String
    /// Component ids it depends on.
    public let uses: [String]
    /// App pages it powers: home, app, agent, specialists, restore, chat, remote, knowledge, usage, diagnostics, security, guide, settings.
    public let pages: [String]
    public let toggle: Switch?
    /// What turning it off does (shown next to the switch).
    public let offEffect: String
    /// Turning it off lowers safety; the app asks first.
    public let risky: Bool

    init(_ id: String, _ name: String, _ origin: Origin, _ module: String, impl: String, swap: String = "", _ summary: String,
         uses: [String] = [], pages: [String] = [], toggle: Switch? = nil, off: String = "", risky: Bool = false) {
        self.id = id; self.name = name; self.origin = origin; self.module = module; self.impl = impl; swapPoint = swap
        self.summary = summary; self.uses = uses; self.pages = pages; self.toggle = toggle; offEffect = off; self.risky = risky
    }
    public var swappable: Bool { !swapPoint.isEmpty }
}

public enum Components {
    public static let pages = ["home", "connections", "app", "agent", "specialists", "restore", "chat", "remote", "knowledge", "usage", "diagnostics", "security",
                               "guide", "settings"]

    public static let all: [Component] = [
        // game-studio plugin
        .init("toolkit", "gs toolkit scripts", .plugin, "plugins/game-studio/scripts", impl: "gs, gstate.py, new_project.py",
              "Project state, scaffolding and checks the studio runs through ~/.game-studio/toolkit.", pages: ["home", "app", "diagnostics"]),
        .init("templates", "App templates", .plugin, "plugins/game-studio/templates", impl: "templates/swift, templates/godot",
              "Starting code for each new app.", uses: ["toolkit"], pages: ["home"]),
        .init("skills", "Skills, agents and hooks", .plugin, "plugins/game-studio/{skills,agents,hooks}", impl: "Claude format, Codex copies",
              "The interactive game-studio commands, installed for Claude Code and Codex.", uses: ["toolkit"], pages: ["guide"]),

        // Studio (StudioCore)
        .init("projects", "Apps and work items", .studio, "Projects.swift, DB.swift", impl: "Projects, DB schema",
              "Each app, its work queue, leases and the audit chain.", uses: ["store", "toolkit", "templates", "git"], pages: ["home", "app"]),
        .init("scheduler", "Scheduler", .studio, "Scheduler.swift", impl: "Studio scheduling policy",
              "Runs queued work in parallel within quota.", uses: ["projects", "workflow", "providers"], pages: ["home", "app"]),
        .init("workflow", "Work pipeline", .studio, "Workflow.swift, ProductPipeline.swift", impl: "Workflow nodes",
              "Plan, build, debug, QA and release steps for every work item.", uses: ["graph", "experts", "apple"], pages: ["app"]),
        .init("factory", "Factory", .studio, "Factory.swift, FactoryTickets.swift, FactoryRound.swift, FactoryWatch.swift, FactoryText.swift, MergeDecision.swift, Hub.swift", impl: "Factory",
              "Turns labelled GitHub issues into pull requests and follows them to the merge.", uses: ["projects", "workflow", "git"], pages: ["app"]),
        .init("experts", "Specialists", .studio, "Experts.swift", impl: "Experts",
              "Picks the specialist, model and budget for each step and builds its prompt.",
              uses: ["providers", "roles", "lessons", "board", "agents"], pages: ["specialists", "app"]),
        .init("roles", "Agent roles and tools", .studio, "MCPServer.swift", impl: "MCPServer roles and catalogue",
              "Which tools each specialist role may call.", uses: ["mcp_server", "files", "terminal", "web", "rag"], pages: ["specialists"]),
        .init("providers", "Providers, models and quota", .studio, "Providers.swift, Models.swift, Quota.swift", impl: "StudioBackendHost",
              "Provider setup, sign-in, models, effort and subscription quota.", uses: ["backends", "tracer"], pages: ["connections", "settings", "usage"]),
        .init("plan_usage", "Usage of your plans", .studio, "PlanUsage.swift", impl: "PlanUsage",
              "Asks Claude Code and Codex on this Mac how much of your plans is used. That costs no tokens, and the studio opens no sign-in for it.",
              uses: ["providers"], pages: ["usage"], toggle: .setting("plan_usage"),
              off: "The studio knows only what Claude Code reports during its own runs, and the numbers you enter."),
        .init("updates", "New versions", .studio, "AppUpdate.swift, AppBundle.swift", impl: "AppUpdate",
              "Asks GitHub once a day whether there is a newer version, and installs it when you say so. Only the signed download does: a build from source is updated with git.",
              pages: ["home"], toggle: .setting("updates"), off: "Nothing asks for new versions. You download them yourself."),
        .init("adaptive", "Adaptive routing", .studio, "Adaptive.swift", impl: "Adaptive", "Learns which model tier each kind of step needs.",
              uses: ["tracer", "lessons"], pages: ["usage", "settings"], toggle: .setting("adaptive.enabled"),
              off: "Model tiers stay at their configured defaults."),
        .init("failover", "Provider failover", .studio, "Scheduler.swift", impl: "failover policy",
              "Moves a step to another provider when one is out of quota or fails.", uses: ["providers"], pages: ["settings", "usage"],
              toggle: .setting("failover.enabled"), off: "A step waits for its own provider instead of moving."),
        .init("studio_agent", "Studio agent", .studio, "StudioAgent.swift", impl: "StudioAgent, StudioAgentActor",
              "The assistant you talk to about the studio.", uses: ["conversations", "agents", "owner_tools"], pages: ["agent", "chat"]),
        .init("owner_tools", "Owner tools", .studio, "OwnerMCP.swift", impl: "OwnerMCP catalogue",
              "The owner tools Claude Code, Codex, ChatGPT and the Studio agent call.", uses: ["mcp_server", "bridges"], pages: ["agent", "remote"]),
        .init("bridges", "GitHub, Xcode and VS Code bridges", .studio, "GitHubMCP.swift, XcodeMCP.swift, VSCodeMCP.swift", impl: "MCP bridges",
              "Forwards github_*, xcode_* and vscode_* owner tools to their servers.", uses: ["mcp_client", "git", "xcode", "vscode"], pages: ["connections"]),
        .init("remote", "Remote access", .studio, "Remote.swift", impl: "OAuth pairing and routes",
              "The /mcp, /a2a and /api endpoints for ChatGPT, phones and other agents.", uses: ["http", "owner_tools", "a2a", "cloudflared"],
              pages: ["remote"]),
        .init("chatbot", "Phone chat", .studio, "ChatBot.swift, Notify.swift", impl: "ChatBot", "Talks to the Studio agent over ntfy or iMessage.",
              uses: ["studio_agent"], pages: ["chat"]),
        .init("knowledge", "Knowledge", .studio, "Rag.swift, Prefs.swift", impl: "Rag facade, scopes",
              "Which app docs, code and failures are indexed, plus owner preferences.", uses: ["rag", "web_loader"], pages: ["knowledge"]),
        .init("apple", "Apple builds and release", .studio, "Apple.swift, Simulator.swift, Release.swift", impl: "Apple, Release",
              "Builds, tests, device runs and App Store releases.", uses: ["xcode"], pages: ["app"]),
        .init("restore", "Restore points", .studio, "Restore.swift", impl: "Restore", "Snapshots each app before risky work.",
              uses: ["git"], pages: ["restore"]),
        .init("diagnostics", "Diagnostics", .studio, "Triage.swift, Patterns.swift, WorkTime.swift, Diag.swift, Diagnose.swift, RunDump.swift", impl: "Diag, Patterns, WorkTime, RunDump",
              "Health checks, failures that keep happening, where the time goes, and the debug export.", uses: ["tracer", "store", "toolkit"], pages: ["diagnostics"]),
        .init("security", "Privacy and security", .studio, "Security.swift, Privacy.swift, DesktopDrive.swift", impl: "Security, Privacy",
              "Keychain, protected apps, screenshot retention and desktop control.", uses: ["sandbox", "core"], pages: ["security"]),
        .init("guide", "Guide", .studio, "Guide.swift", impl: "Guide", "The built-in manual and its search.", uses: ["rag"], pages: ["guide"]),

        // SwilChain
        .init("core", "Core types and protocols", .swilchain, "SwilChainCore", impl: "JSON, SwilError, Redactor, OutputModel",
              "Shared types and every protocol the other parts plug into.", pages: ["security"]),
        .init("store", "Database", .swilchain, "SwilChainStore", impl: "SQLiteDatabase", swap: "KeyValueStore",
              "studio.db: one SQLite file for all studio data.", uses: ["core"], pages: ["diagnostics"]),
        .init("checkpointer", "Step checkpoints", .swilchain, "SwilChainStore", impl: "SQLiteCheckpointer", swap: "Checkpointer",
              "Saves each work item's next step so it resumes after a restart.", uses: ["store"], pages: ["app"]),
        .init("tracer", "Traces and costs", .swilchain, "SwilChainTrace", impl: "SQLiteTracer", swap: "Tracer",
              "Spans for every step, tool call and retry; costs come from them.", uses: ["store"], pages: ["usage", "diagnostics"]),
        .init("graph", "Step graph", .swilchain, "SwilChainAgents", impl: "StateGraph",
              "Runs workflow steps in order with routes, checkpoints and approvals.", uses: ["checkpointer", "tracer"], pages: ["app"]),
        .init("agents", "Agents", .swilchain, "SwilChainAgents", impl: "BackendAgent, ToolAgent, Router", swap: "Agent",
              "One agent turn over a backend, with tools and routing.", uses: ["backends", "tracer"], pages: ["agent", "specialists"]),
        .init("backends", "Agent backends", .swilchain, "SwilChainBackends", impl: "ClaudeCode, Codex, Gemini, Retrying", swap: "AgentBackend",
              "Runs one headless CLI agent turn and reads its stream.", uses: ["core", "claude_cli", "codex_cli", "gemini_cli"], pages: ["settings", "usage"]),
        .init("embedder", "Meaning search model", .swilchain, "SwilChainEmbed", impl: "CoreMLEmbedder via EmbedderLoader", swap: "Embedder",
              "Turns text into vectors so search matches meaning, not just words.", uses: ["core", "embed_model"], pages: ["knowledge", "guide"],
              toggle: .setting("rag.semantic"), off: "Search uses keywords only."),
        .init("rag", "Knowledge index", .swilchain, "SwilChainRAG", impl: "SQLiteRetriever", swap: "DocumentIndex",
              "Keyword and meaning search over app docs, code, failures and the Apple corpus.", uses: ["store", "embedder"],
              pages: ["knowledge", "guide"]),
        .init("web_loader", "Approved web sources", .swilchain, "SwilChainRAG", impl: "WebDocumentLoader",
              "Reads approved documentation sites into the shared corpus.", uses: ["http"], pages: ["knowledge"]),
        .init("conversations", "Conversation memory", .swilchain, "SwilChainMemory", impl: "KVConversationMemory", swap: "ConversationMemory",
              "The Studio agent's last 60 turns per channel.", uses: ["store"], pages: ["agent", "chat"]),
        .init("lessons", "Lessons recall", .swilchain, "SwilChainMemory", impl: "RetrieverMemory", swap: "Memory",
              "Adds lessons from past fixes to plan, build, debug and QA prompts.", uses: ["rag"], pages: ["knowledge"], toggle: .listed,
              off: "Prompts get no lessons; lessons are still saved."),
        .init("board", "Agent board", .swilchain, "SwilChainMemory", impl: "Blackboard", swap: "NoteStore",
              "Notes agents leave for later agents about unchanged files.", uses: ["store"], pages: ["knowledge"], toggle: .listed,
              off: "Agents neither leave nor read board notes."),
        .init("sandbox", "Terminal sandbox", .swilchain, "SwilChainTools", impl: "Sandbox (Seatbelt)",
              "Confines agent terminals to the app's folder and blocks the network.", uses: ["core"], pages: ["security"],
              toggle: .setting("terminal.sandbox"), off: "Agent terminals run unconfined, with your user's full access.", risky: true),
        .init("terminal", "Agent terminal", .swilchain, "SwilChainTools", impl: "AgentTerm, Pty, TermScreen",
              "The term_* tools agents build and test with.", uses: ["sandbox"], pages: ["app"]),
        .init("files", "Agent file tools", .swilchain, "SwilChainTools", impl: "AgentFiles", "The file_* tools agents read and edit code with.",
              uses: ["core"], pages: ["specialists"]),
        .init("web", "Agent web tools", .swilchain, "SwilChainTools", impl: "WebTools",
              "web_search and web_fetch for the research specialist.", uses: ["core"], pages: ["specialists"], toggle: .listed,
              off: "No agent gets web_search or web_fetch."),
        .init("mcp_server", "MCP tool server", .swilchain, "SwilChainMCP", impl: "MCPToolServer",
              "Serves studio tools to agents and owner clients over MCP.", uses: ["core", "http"], pages: ["specialists", "remote"]),
        .init("mcp_client", "MCP client", .swilchain, "SwilChainMCP", impl: "MCPClient (stdio)", "Talks to other MCP servers for the bridges.",
              uses: ["core"], pages: ["connections"]),
        .init("http", "HTTP server", .swilchain, "SwilChainHTTP", impl: "HTTPServer, HTTPListener", "The local web server behind remote access.",
              uses: ["core"], pages: ["remote"]),
        .init("a2a", "Agent-to-agent (A2A)", .swilchain, "SwilChainA2A", impl: "A2AServer", swap: "A2ATaskStore",
              "Lets other agents message the Studio agent at /a2a.", uses: ["http", "agents", "store"], pages: ["remote"], toggle: .listed,
              off: "/a2a and the agent card answer 404; the MCP connector keeps working."),

        // Outside tools
        .init("claude_cli", "Claude Code CLI", .external, "claude", impl: "@anthropic-ai/claude-code", "Runs Claude agent turns.",
              pages: ["settings"]),
        .init("codex_cli", "Codex CLI", .external, "codex", impl: "@openai/codex", "Runs Codex agent turns.", pages: ["settings"]),
        .init("gemini_cli", "Gemini CLI", .external, "gemini", impl: "@google/gemini-cli", "Runs Gemini agent turns.", pages: ["settings"]),
        .init("embed_model", "Embedding model", .external, "~/.game-studio/models/embed", impl: "Core ML model", "The meaning search model files.",
              pages: ["knowledge"]),
        .init("xcode", "Xcode", .external, "xcodebuild, simctl, devicectl", impl: "Xcode", "Builds, simulators and devices.", pages: ["app"]),
        .init("git", "git and GitHub", .external, "git, gh", impl: "git", "Version control, restore points and repo hosting.", pages: ["restore", "home"]),
        .init("vscode", "VS Code", .external, "VS Code extension", impl: "game-studio extension", "Editor bridge for vscode_* tools.", pages: ["connections"]),
        .init("cloudflared", "Cloudflare tunnel", .external, "cloudflared", impl: "cloudflared", "Gives remote access a public HTTPS address.",
              pages: ["remote"]),
    ]

    static let byId: [String: Component] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    public static func get(_ id: String) -> Component? { byId[id] }

    /// Components a page is built from.
    public static func on(page: String) -> [Component] { all.filter { $0.pages.contains(page) } }

    /// Components that use `id` directly.
    public static func users(of id: String) -> [Component] { all.filter { $0.uses.contains(id) } }

    /// Every component `id` depends on, directly or not.
    public static func dependencies(of id: String) -> Set<String> {
        var seen = Set<String>(), todo = byId[id]?.uses ?? []
        while let n = todo.popLast() { if seen.insert(n).inserted { todo += byId[n]?.uses ?? [] } }
        return seen
    }

    /// Every component that depends on `id`, directly or not.
    public static func dependents(of id: String) -> Set<String> {
        Set(all.filter { dependencies(of: $0.id).contains(id) }.map(\.id))
    }

    public static func isOn(_ id: String) -> Bool {
        switch byId[id]?.toggle {
        case .setting(let key)?: return Config.get(key) != .bool(false)
        case .listed?: return !Config.get("components.off").strings.contains(id)
        case nil: return true
        }
    }

    /// The setting that holds this switch, for a component that has one.
    public static func setting(_ id: String) -> String? {
        switch byId[id]?.toggle {
        case .setting(let key)?: return key
        case .listed?: return "components.off"
        case nil: return nil
        }
    }

    /// Switched-off components this one depends on (it still runs, without them).
    public static func missing(_ id: String) -> [String] { dependencies(of: id).filter { !isOn($0) }.sorted() }

    public static func set(_ id: String, on: Bool) throws {
        guard let c = byId[id] else { throw StudioError.value("unknown component \(id)") }
        switch c.toggle {
        case .setting(let key)?: try Config.set(key, .bool(on))
        case .listed?:
            var off = Set(Config.get("components.off").strings)
            if on { off.remove(id) } else { off.insert(id) }
            try Config.set("components.off", J(off.sorted()))
        case nil: throw StudioError.value("\(c.name) cannot be turned off: the studio needs it")
        }
        try DB.audit("component.toggle", ref: "component:\(id)", ["component": J(id), "on": .bool(on)])
    }

    /// Components that have an off switch.
    public static var switchable: [Component] { all.filter { $0.toggle != nil } }

    /// One line per switch, for the CLI and owner tool.
    public static func switchRows() -> [String] {
        switchable.map { c in
            "\(c.id): \(isOn(c.id) ? "on" : "off") · \(c.name) (\(c.origin.label))" + (c.risky ? " · risky" : "") + " · off: \(c.offEffect)"
        }
    }

    /// Flip a switch from outside the app. Turning a risky component off needs `confirmed` (the app asks first; the CLI wants
    /// --yes); owner-tool callers (ChatGPT, the Studio agent, other agents) never get `confirmed`, so they cannot lower safety.
    public static func flip(_ id: String, on: Bool, confirmed: Bool) throws -> String {
        guard let c = byId[id] else {
            throw StudioError.value("unknown component \(id); switches: " + switchable.map(\.id).joined(separator: ", "))
        }
        guard c.toggle != nil else { throw StudioError.value("\(c.name) cannot be turned off: the studio needs it") }
        if !on && c.risky && !confirmed {
            throw StudioError.value("turning \(c.name) off lowers safety (\(c.offEffect)); do it on the Mac: the Components page, or studio components \(id) --off --yes")
        }
        if isOn(id) == on { return "\(c.name) is already \(on ? "on" : "off")" }
        try set(id, on: on)
        return "\(c.name) is now \(on ? "on" : "off")" + (on ? "" : ": \(c.offEffect)")
    }

    /// Agent tools withdrawn because their component is off.
    static func offTools() -> Set<String> { isOn("web") ? [] : MCPServer.web }
}
