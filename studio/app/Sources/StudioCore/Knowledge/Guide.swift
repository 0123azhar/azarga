// The guide: every capability of the studio, where it lives in the app, and the commands and owner tools that drive it.
//
// It cannot drift from the code: the catalogue below only groups names, while usage and descriptions are read from the live
// CLI and owner-tool registries. A test fails when a command or owner tool is not in the catalogue, so adding one forces a
// guide entry. The guide and the manuals are indexed in the `studio` search scope; `sync` compares a fingerprint of the
// generated text (and the embedding model) with the indexed one and re-indexes on any difference. It runs before every guide
// lookup, when the app starts and on `studio rag`, so the index is current whenever it is read.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Guide {
    public static let scope = "studio"
    /// Screens of the Mac app a capability can open.
    public static let pages = ["home": "Home", "connections": "Connections", "app": "an app's page", "agent": "Studio agent", "specialists": "Specialists", "restore": "Restore points",
                               "chat": "Phone chat", "remote": "Remote access", "usage": "Usage", "security": "Privacy & Security", "knowledge": "Knowledge", "diagnostics": "Diagnostics", "guide": "Guide",
                               "components": "Components"]
    /// Owner tools of other servers, by prefix: the server, its switch on the Connections page and the tools that the studio lets through. The guide names
    /// them as a group. Which of them a server has only the server can say, and to ask it takes as long as to start it.
    static let bridges: [String: (name: String, connection: String, tools: [String])] = [
        "github_": ("GitHub", "github", GitHubBridge.roleTools["owner"] ?? []), "vscode_": ("VS Code", "vscode-tools", VSCodeBridge.roleTools["owner"] ?? []),
        "xcode_": ("Xcode", "xcode-tools", XcodeBridge.roleTools["owner"] ?? [])]

    struct Capability {
        let id: String, area: String, title: String, page: String, what: String
        var commands: [String] = [], tools: [String] = [], bridges: [String] = []
    }

    static let catalogue: [Capability] = [
        .init(id: "demo", area: "Apps and work", title: "See it work, without an account", page: "guide",
              what: "In a minute, one feature goes through the whole studio: plan, build, a test that fails, the repair, a review that finds what no test had, your own look, and the proof of each goal. "
                  + "The agents follow a script, so it costs nothing; the commits, the compiler, the tests and the proof are real. It has a studio of its own and touches none of your work.",
              commands: ["demo"]),
        .init(id: "apps", area: "Apps and work", title: "Create or adopt an app", page: "home",
              what: "Start a new app, game or tool, or bring in an existing repo, and choose the OSes it builds for and its project policy. An existing app keeps its folders: "
                  + "its project says where the code is, what it is for and how it is tested.",
              commands: ["new", "adopt", "bundle", "platforms", "policy"], tools: ["create_app", "set_platform", "set_app_state"]),
        .init(id: "work", area: "Apps and work", title: "Queue and steer work", page: "app",
              what: "Describe work in plain words; the studio plans, builds, tests and reports it. Pause, resume, cancel or run a step yourself.",
              commands: ["enqueue", "suggest", "status", "state", "pause", "resume", "cancel", "run", "serve", "trace"],
              tools: ["studio_overview", "queue_work", "suggest_work", "list_work", "update_work", "run_work_step", "start_studio", "pause_all"]),
        .init(id: "decisions", area: "Apps and work", title: "Decisions and approvals", page: "home",
              what: "What the studio is waiting on you for, why, and one button or one-time code per choice; an app's page asks its own questions too. Works / Still fails / Fails ACn "
                  + "appear whenever a criterion lacks owner or device evidence, whatever blocked the item; answers that complete the proof finish it.",
              commands: ["decide", "waiting", "approve", "approvals", "ui"], tools: ["decide"]),
        .init(id: "proof", area: "Apps and work", title: "Proof of completion", page: "app",
              what: "Work finishes only with evidence the studio recorded for the exact commit, per acceptance criterion (AC1…): automated checks plus "
                  + "independent QA; real-hardware runs on a connected iPhone/iPad or this Mac (device tests, launch with runtime probes, crash scan); "
                  + "an independent evidence audit where agent-written proof decides; and one list of quick checks for what only you can observe, answered together. "
                  + "Learned stages (needs classifier, routing model and shadow-only adaptive telemetry) only add caution. Settings proof.*, learn.* and adaptive.*.",
              commands: ["proof"], tools: ["work_proof"]),
        .init(id: "folders", area: "Apps and work", title: "Folder mode and sync", page: "app",
              what: "Choose whether the studio works in your own folder and branch or in a private worktree, and move changes between the two. "
                  + "If you moved an app's folder, its page says so and takes the new place (`studio folder APP --moved PATH`); history and queue stay.",
              commands: ["folder", "sync", "workspace", "chat"], tools: ["set_folder_mode", "sync_app"]),
        .init(id: "factory", area: "Apps and work", title: "Factory: issues to pull requests", page: "app",
              what: "Label a GitHub issue and the studio plans, builds, tests and reviews it on a branch of its own and opens a pull request. It corrects failing checks, "
                  + "requested changes and conflicts itself. On trial you merge; on auto the studio merges what holds up and takes it back when the main branch fails.",
              commands: ["factory"], tools: ["factory"]),
        .init(id: "restore", area: "Apps and work", title: "Restore points", page: "restore",
              what: "Save the state of an app's code and data, and go back to it later.",
              commands: ["restore"], tools: ["restore_point"]),
        .init(id: "specialists", area: "Models and usage", title: "Specialists, models and providers", page: "specialists",
              what: "Where the next run of each specialist goes and why, how its runs held up and which tools it used; the provider, model, tier and token profile of each; token limits (budget per work item, debug rounds, lessons); add or remove providers and models; retry and failover rules.",
              commands: ["models"], tools: ["models_overview", "set_specialist", "set_work_model", "set_tier", "set_profile", "add_model", "onboard_provider",
                                            "add_provider", "remove_provider", "sign_out_provider", "set_reliability", "set_token_limit"]),
        .init(id: "usage", area: "Models and usage", title: "Usage, quota and run health", page: "usage",
              what: "Plan usage per provider (Claude Code and Codex on this Mac are asked, which costs no tokens), the reserve kept for your own use, and failure rate, retries and tokens per step.",
              commands: ["usage", "quota-set", "runs"], tools: ["usage_status", "set_quota_reserve", "refresh_usage", "set_usage"]),
        .init(id: "debug", area: "Models and usage", title: "Diagnostics and debug bundle", page: "diagnostics",
              what: "Find out why the studio misbehaves and fix it, or hand it to an outside agent. On the Diagnostics page, Health says what "
                  + "stops work now, what to do, and does the safe repairs with one click. Patterns groups the failures that keep happening by cause, so "
                  + "that red tests and waits for you are not mistaken for defects; it writes a brief for an agent, and after you mark one as fixed it counts "
                  + "calls until the fix is proven or the failure is back (studio diag patterns, brief, handled). Time shows where the hours of each item go "
                  + "and what every check catches. Then: each work item's span waterfall and diagnosis, a read-only SQL console over the redacted database, "
                  + "the logs, and System: what fills the disk (and frees the studio's share), the environment, and debug bundles: Debug export (also the stethoscope in the toolbar, or studio dump) writes a triage, the whole database as a redacted "
                  + "SQLite snapshot, logs, traces for Perfetto and OpenTelemetry, versions and replay.sh to rerun a work item on the simulated "
                  + "provider. Remote apps get the triage and traces; database queries and logs only when allowed under Privacy & Security.",
              commands: ["dump", "diag", "replay"], tools: ["studio_diagnostics", "diagnose_work"]),
        .init(id: "bench", area: "Models and usage", title: "Studio vs single agent benchmark", page: "diagnostics",
              what: "Run three fixed tasks (a one-button UI change, a device-only bug, a small feature; edit them once for your app) through the "
                  + "studio pipeline and through one Claude or Codex session with the same studio tools and no roles. One table compares fresh, "
                  + "cached and output tokens, wall time, owner interventions, tool failures and whether the result held up on a device (you mark it), "
                  + "so you can decide whether the role pipeline earns its cost. Results keep the newest 50 runs (bench.keep).",
              commands: ["bench"]),
        .init(id: "search", area: "Knowledge", title: "Knowledge search", page: "knowledge",
              what: "Each app's docs, code, failures and test evidence are indexed for the specialists when work on it starts. Keyword search always runs; with the embedding "
                  + "model installed, meaning (cosine similarity) is fused with it. Settings rag.semantic and rag.min_similarity control it. "
                  + "studio rag --add URL adds a page of an approved site (rag.approved_domains, such as developer.apple.com) for every app; it expires after rag.web_ttl_days.",
              commands: ["rag"]),
        .init(id: "prefs", area: "Knowledge", title: "Owner preferences", page: "knowledge",
              what: "Standing choices saved as plain rows and added to every specialist prompt, for every app or for one app.",
              commands: ["prefs"], tools: ["set_preference"]),
        .init(id: "lessons", area: "Knowledge", title: "Lessons learned", page: "knowledge",
              what: "Saved when a check, QA or the proof gate (device run, owner check, evidence audit) failed and a debug round fixed it — proof lessons only once the fix is proven, saying how; the most relevant go into later plan, build, debug and QA prompts. Each first-try result scores the lessons used: proven ones rank first, live longer and are shared with every app; ones that never help are retired.",
              commands: ["lessons"]),
        .init(id: "board", area: "Knowledge", title: "Agent board", page: "knowledge",
              what: "Shared blackboard between agents: build, fix, debug and QA results leave short notes (where code lives and what it does, causes checked and excluded), each bound to its file's git hash. Later agents in fresh sessions get the relevant notes while the file is unchanged, instead of exploring the code again; map notes carry over to later work on the same app, ruled-out causes stay within their work item and QA never sees them.",
              commands: ["board"]),
        .init(id: "workbench", area: "Knowledge", title: "Workbench for assistants", page: "guide",
              what: "For an AI assistant, or you, with a shell: find code without reading files, change a file by exact text, see that a test fails without the change, use any studio tool or the window of any Mac app, see a work item on one page, "
                  + "wait until it stops, look at what is on a connected iPhone or iPad, see how an earlier session did something and where its time went, leave a handoff note for the next session, and try things in a throwaway studio with a simulator of its own.",
              commands: ["outline", "edit", "red", "call", "window", "page", "device", "session", "audit", "show", "watch", "handoff", "scratch"], tools: ["handoff"]),
        .init(id: "components", area: "Knowledge", title: "Components and origins", page: "components",
              what: "What the studio is built from: every part tagged Studio, SwilChain, game-studio plugin or outside tool, a dependency map "
                  + "(what each part uses and what uses it), swap points, and switches to turn off meaning search, lessons, the agent board, "
                  + "agent web tools, A2A, the terminal sandbox, adaptive routing and failover. The toolbar's Origins switch shows or hides the tags.",
              commands: ["components"], tools: ["set_component"]),
        .init(id: "guide", area: "Knowledge", title: "Guide", page: "guide",
              what: "This catalogue of everything the studio can do, searchable, and readable by the Studio agent and remote clients through studio_guide.",
              commands: ["guide"], tools: ["studio_guide"]),
        .init(id: "agent", area: "Talking to the studio", title: "Studio agent", page: "agent",
              what: "Chat with an agent that operates the studio for you through the owner tools. Turn on Work directly (agent direct on) to let it do the work itself in an app's repository with the studio's file, terminal and web tools instead of creating work items.",
              commands: ["agent"]),
        .init(id: "phone", area: "Talking to the studio", title: "Phone chat and notifications", page: "chat",
              what: "Talk to the studio from your phone and get a push when it needs you.",
              commands: ["phone", "notify-setup", "notify-test", "notify-flush"]),
        .init(id: "remote", area: "Talking to the studio", title: "Remote access", page: "remote",
              what: "Let approved remote clients (for example ChatGPT or Claude) use the owner tools over an authenticated connection, and other agents delegate to the Studio agent over A2A (Agent2Agent).",
              commands: ["remote"]),
        .init(id: "connections", area: "Talking to the studio", title: "Connections: agents, apps and tools", page: "connections",
              what: "Which agents the studio runs and who pays for them (the plan of Claude Code, Codex or Gemini CLI, or an API key with a monthly limit), which apps use the studio (VS Code, Claude, Codex, Xcode, Cursor, Copilot CLI, Zed and more), and which servers give the agents tools. Each connection can be checked, repaired, switched on and off.",
              commands: ["connections", "connect", "mcp", "vscode-ext"], tools: ["connections", "vscode_extension", "app_ui"], bridges: ["github_", "vscode_", "xcode_"]),
        .init(id: "devtools", area: "Talking to the studio", title: "Studio's own files, terminal and web tools", page: "specialists",
              what: "Agents develop inside the studio: they read, search and edit files, run commands in a sandboxed terminal and search the web with Studio tools instead of each provider's built-in ones. A work item's window shows the commands live and has a Files tab to browse and edit the app's files. app_files lets you or the Studio agent read an app's code.",
              tools: ["app_files"]),
        .init(id: "health", area: "Safety", title: "Health and safety checks", page: "security",
              what: "Readiness checks, the security checkup (private data files, remote access, agent permissions), the tamper-evident audit log, tests on connected devices and fault-injection soak runs.",
              commands: ["doctor", "security", "audit-verify", "device-check", "soak"]),
        .init(id: "organisation", area: "Safety", title: "Rules of an organisation", page: "security",
              what: "A company fixes settings for its Macs with a configuration profile from any device management: which agents may run and who pays for them, remote access, phone chat, desktop control, the "
                  + "sandbox and updates. Nobody can change them in the studio. The audit log can go to a file as JSON lines, which a log collector (SIEM) reads.",
              commands: ["managed", "audit-export"]),
        .init(id: "updates", area: "Safety", title: "New versions of the app", page: "home",
              what: "The signed download asks GitHub once a day whether there is a newer version, says so on Home, and installs it with one click. It takes only an app with the same "
                  + "signature and Apple's ticket, and keeps the version before it with a copy of your data. A build from source is updated with git pull and build_app.sh --install.",
              commands: ["update"]),
        .init(id: "apple", area: "Safety", title: "Apple Developer account", page: "security",
              what: "Sign in to App Store Connect once with a team API key. The key is checked with Apple and stored for your macOS account only. Studio releases remain dry runs while automatic TestFlight upload is deferred for later validation; explicitly run gs release scripts use the same sign-in.",
              commands: ["apple"]),
        .init(id: "privacy", area: "Safety", title: "Screen privacy", page: "security",
              what: "A frame and a Stop button on every display while an agent views or controls the screen, desktop control that turns itself off, protected apps that block screen access while open, and automatic deletion of desktop screenshots.",
              commands: ["privacy", "screen-indicator"]),
    ]

    // ---------------------------------------------------------------- generated content

    /// Every capability with the live usage and description of its commands and tools.
    public static func capabilities() -> [JSON] {
        let cmds = Dictionary(CLI.commands.map { ($0.name, $0) }) { a, _ in a }
        let tools = Dictionary(OwnerMCP().own.map { ($0.name, $0) }) { a, _ in a }
        return catalogue.map { c in
            let groups: [JSON] = c.bridges.compactMap { p in
                guard let b = bridges[p], Connections.isActive(b.connection) else { return nil }
                return ["name": J(b.name), "tools": J(b.tools.map { p + $0 })]
            }
            return ["id": J(c.id), "area": J(c.area), "title": J(c.title), "what": J(c.what), "line": J(lines[c.id]?.line ?? ""), "icon": J(lines[c.id]?.icon ?? "circle"), "page": J(c.page), "status": J(status(c.id)),
                    "commands": .array(c.commands.compactMap { cmds[$0] }.map {
                        ["name": J($0.name), "line": J(("studio \($0.name) \($0.usage)").trimmed), "help": J($0.help)] }),
                    "tools": .array(c.tools.compactMap { tools[$0] }.map {
                        ["name": J($0.name), "params": J($0.params.map { $0.required ? $0.name : $0.name + "?" }.joined(separator: ", ")), "help": J($0.desc)] }),
                    "bridges": .array(groups)]
        }
    }

    /// Live state of a capability in a few words, or "".
    static func status(_ id: String) -> String {
        switch id {
        case "search":
            if let e = Embed.current { return "keyword + meaning (\(e.id))" }
            return Config.get("rag.semantic") == .bool(false) ? "keyword only (meaning switched off)" : "keyword only (no embedding model)"
        case "prefs": return "\(((try? Prefs.list()) ?? []).count) saved"
        case "board": return "\(((try? DB.one("SELECT COUNT(*) n FROM board")) ?? nil)?["n"].int ?? 0) notes"
        case "lessons": return "\(((try? Lessons.list()) ?? []).count) active"
        case "guide": return "\(((try? DB.one("SELECT COUNT(*) n FROM rag_fts WHERE scope=?", scope)) ?? nil)?["n"].int ?? 0) passages indexed"
        default: return ""
        }
    }

    /// Commands and owner tools missing from the catalogue, and catalogue names that no longer exist. Both empty = in sync.
    static func drift() -> (missing: [String], unknown: [String]) {
        let cmds = Set(CLI.commands.map(\.name)), tools = Set(OwnerMCP().own.map(\.name))
        let listedC = Set(catalogue.flatMap(\.commands)), listedT = Set(catalogue.flatMap(\.tools))
        return ((cmds.subtracting(listedC).map { "command " + $0 } + tools.subtracting(listedT).map { "tool " + $0 }).sorted(),
                (listedC.subtracting(cmds).map { "command " + $0 } + listedT.subtracting(tools).map { "tool " + $0 }
                    + catalogue.filter { pages[$0.page] == nil }.map { "page " + $0.page }).sorted())
    }

    /// The studio's manuals: studio/README.md and docs/studio/*.md in the toolkit repo.
    static func manuals() -> [(String, String)] {
        let repo = ((Config.toolkit() as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        let docs = Files.join(repo, "docs", "studio")
        let extra = ((try? FileManager.default.contentsOfDirectory(atPath: docs)) ?? []).filter { $0.hasSuffix(".md") }.sorted().map { Files.join(docs, $0) }
        return ([Files.join(repo, "studio", "README.md")] + extra).compactMap { p in Files.read(p).map { ((p as NSString).lastPathComponent, $0) } }
    }

    /// What gets indexed: one document per capability plus each manual.
    static func documents() -> [(source: String, title: String, kind: String, text: String)] {
        var out: [(String, String, String, String)] = []
        for c in capabilities() {
            var t = "# \(c["title"].s)\n\n\(c["what"].s)\n\nArea: \(c["area"].s). In the Mac app: \(pages[c["page"].s] ?? "Home")."
            if !c["commands"].arr.isEmpty { t += "\n\nCommands:\n" + c["commands"].arr.map { "- `\($0["line"].s)`: \($0["help"].s)" }.joined(separator: "\n") }
            if !c["tools"].arr.isEmpty { t += "\n\nOwner tools:\n" + c["tools"].arr.map { "- \($0["name"].s)(\($0["params"].s)): \($0["help"].s)" }.joined(separator: "\n") }
            for g in c["bridges"].arr { t += "\n\n\(g["name"].s) tools, as far as its server has them: " + g["tools"].strings.joined(separator: ", ") }
            out.append(("guide:" + c["id"].s, "Guide", "guide", t))
        }
        return out + manuals().map { ("manual:" + $0.0, $0.0, "manual", $0.1) }
    }

    // ---------------------------------------------------------------- index sync

    /// Bring the `studio` search scope in line with the guide and manuals. Cheap when nothing changed (one fingerprint comparison).
    @discardableResult
    public static func sync(force: Bool = false) throws -> JSON {
        let docs = documents(), model = Embed.current?.id ?? ""
        let print = sha256Hex(docs.map { $0.source + "\u{1}" + $0.title + "\u{1}" + $0.text }.joined(separator: "\u{2}") + "\u{3}" + model)
        var last = try DB.kvGet("guide.sync")
        if !force, last["fingerprint"].s == print { return Config.merge(last, ["changed": false]) }
        var counts: [String: Int] = [:]
        for d in docs { counts[String(try Rag.ingestText(scope, d.source, d.text, d.kind, title: d.title).prefix { $0 != ":" }), default: 0] += 1 }
        let keep = Set(docs.map(\.source))
        for d in try DB.q("SELECT id, source FROM rag_docs WHERE scope=?", scope) where !keep.contains(d["source"].s) {
            try Rag.dropChunks(d["id"].int)
            try DB.x("DELETE FROM rag_docs WHERE id=?", d["id"])
            counts["removed", default: 0] += 1
        }
        if let e = Embed.current {      // passages indexed before the model was installed, or by another model
            Rag.embed(try DB.q("SELECT f.rowid id, f.text FROM rag_fts f LEFT JOIN rag_vec v ON v.chunk=f.rowid WHERE f.scope=? AND (v.chunk IS NULL OR v.model<>?)",
                               scope, e.id).map { ($0["id"].int, $0["text"].s) })
        }
        last = ["fingerprint": J(print), "at": .double(now()), "documents": .int(docs.count), "model": J(model),
                "passages": .int(try DB.one("SELECT COUNT(*) n FROM rag_fts WHERE scope=?", scope)?["n"].int ?? 0)]
        try DB.kvSet("guide.sync", last)
        return Config.merge(last, ["changed": true, "counts": J(counts)])
    }

    /// Best guide and manual passages for a question (syncs first).
    public static func search(_ query: String, k: Int = 4) throws -> [JSON] {
        try sync()
        return try Rag.search(scope, query, k: k, includeShared: false)
    }

    /// Text for the studio_guide tool and `studio guide`: no topic lists the capabilities; a topic returns the best passages (at most 80 lines).
    public static func answer(_ topic: String?) -> String {
        let topic = (topic ?? "").trimmed
        let list = { catalogue.map { "- [\($0.area)] \($0.title): \(lines[$0.id]?.line ?? $0.what.cut(110))" } }
        if topic.isEmpty { return (["OK: capabilities (call studio_guide with a topic for commands, tools and manual text)"] + list()).joined(separator: "\n") }
        guard let hits = try? search(topic), !hits.isEmpty else { return (["FAIL: nothing about '\(topic)'; capabilities:"] + list()).joined(separator: "\n") }
        var lines = ["OK: guide '\(topic)'"]
        for h in hits where lines.count < 80 {
            let parts = h["text"].s.components(separatedBy: "\n")
            lines += ["## " + (parts.first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]"))] + parts.dropFirst().filter { !$0.trimmed.isEmpty && !$0.hasPrefix("# ") }
        }
        return lines.prefix(80).joined(separator: "\n")
    }

    /// Everything the Guide screen shows.
    public static func state() -> JSON {
        let synced = (try? sync()) ?? [:], d = drift()
        return ["capabilities": .array(capabilities()), "sync": synced, "missing": J(d.missing), "unknown": J(d.unknown),
                "manuals": J(manuals().map { $0.0 }), "path": (try? path()) ?? [:], "books": .array(books())]
    }
}

/// What the Knowledge screen shows and changes: semantic search, the index, and owner preferences.
public enum Knowledge {
    public static func state() -> JSON {
        let dir = Embed.modelDirs().first { Files.exists(Files.join($0, "info.json")) }
        let on = Config.get("rag.semantic") != .bool(false)
        let rows = (try? DB.q("SELECT d.scope, COUNT(DISTINCT d.id) docs, COUNT(f.rowid) passages, COUNT(v.chunk) vectors, SUM(d.stale) stale FROM rag_docs d "
            + "LEFT JOIN rag_fts f ON f.doc_id=d.id LEFT JOIN rag_vec v ON v.chunk=f.rowid GROUP BY d.scope ORDER BY d.scope")) ?? []
        return ["installed": .bool(dir != nil), "dir": J(dir ?? ""), "enabled": .bool(on), "model": J(Embed.current?.id ?? ""),
                "install_dir": J(Files.join(Config.gsHome(), "models", "embed")),
                "min_similarity": .double(Config.get("rag.min_similarity").dbl), "index": .array(rows), "prefs": .array((try? Prefs.list()) ?? [])]
    }

    public static func setSemantic(_ on: Bool) throws { try Config.set("rag.semantic", .bool(on)) }

    public static func setMinSimilarity(_ v: Double) throws {
        guard v >= 0, v <= 1 else { throw StudioError.value("the similarity cut-off is between 0 and 1") }
        try Config.set("rag.min_similarity", .double((v * 100).rounded() / 100))
    }
}
