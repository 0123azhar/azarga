// Paths, defaults and binary discovery. All state lives under $GAME_STUDIO_HOME/studio.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Config {
    /// Test hook: path of the `studio` command-line binary (agents launch it as their MCP server).
    public static var studioBinOverride: String?
    /// Test hook: replaces binary discovery.
    static var binOverride: ((String) -> String)?

    static let defaultsText = """
    {"max_parallel": 2, "research_parallel": 3, "tick_s": 5, "vscode": {"auto_update": true, "check_s": 300},
     "reserve": {"five_hour": 20, "seven_day": 10},
     "quota_stale_s": 1800, "usage_refresh_s": 300, "plan_usage": true, "updates": true, "unknown_quota_runs_per_hour": 2,
     "max_attempts": 3, "call_retry": {"attempts": 2, "base_s": 5, "max_s": 60}, "capture": {"max_events": 2000, "keep_per_work": 20, "keep_fixtures": 10, "safe_names": ["sim_tool", "Read", "Write", "Edit", "MultiEdit", "Bash", "Glob", "Grep", "LS", "WebFetch", "WebSearch", "TodoWrite"]}, "failover": {"enabled": true, "on_failure": true}, "debug_rounds": 3, "small_fix": {"enabled": true, "max_chars": 600, "max_files": 6, "timeout_s": 180, "fails_to_escalate": 2}, "work_token_budget": 1500000, "node_token_budget": {"qa": 400000}, "xcode_stall_s": 600, "xcode_test_s": 120, "lessons": {"k": 3, "max_chars": 900, "ttl_days": 60}, "board": {"k": 8, "max_chars": 1500, "max_notes": 8, "max_entries": 300, "keep_days": 60}, "proof": {"device": true, "device_tests": true, "run_seconds": 20, "audit": "auto"},
     "learn": {"needs": {"enabled": true, "device": 0.75, "owner": 0.8}, "routing": {"enabled": true, "min_samples": 40, "min_support": 8, "escalate_below": 0.35}}, "adaptive": {"enabled": true, "min_samples": 40, "max_rows": 10000, "lambda_tokens": 0.000001, "lambda_wall": 0.0001, "lambda_owner": 0.1}, "repair": {"session_max_fresh": 90000, "deep_after_round": 3}, "lease_ttl_s": 1800, "factory": {"poll_s": 60, "max_rounds": 3, "watch_s": 3600}, "approval_ttl_s": 86400, "batch_interval_s": 14400,
     "providers": {
       "claude": {"bin": "", "pool": "claude_sub", "billing": "subscription", "models": {"cheap": "haiku", "standard": "sonnet", "deep": "opus"},
                  "model_list": ["haiku", "claude-haiku-4-5-20251001", "claude-haiku-5-5", "sonnet", "claude-sonnet-4-5-20250929", "claude-sonnet-4-6", "claude-sonnet-5", "claude-sonnet-5-5", "claude-sonnet-5-6", "opus", "claude-opus-4-5-20251101", "claude-opus-4-6", "claude-opus-4-7", "claude-opus-4-8", "claude-opus-5", "claude-opus-5-5", "claude-opus-5-6", "fable", "claude-fable-5", "claude-fable-5-1", "claude-fable-5-2"], "efforts": ["low", "medium", "high", "xhigh", "max"]},
       "codex": {"bin": "", "pool": "codex_sub", "billing": "subscription",
                 "models": {"cheap": "gpt-5.6-luna", "standard": "gpt-5.6-terra", "deep": "gpt-5.6-sol"},
                 "model_list": ["gpt-5.6-luna", "gpt-5.6-terra", "gpt-5.6-sol"], "efforts": ["minimal", "low", "medium", "high", "xhigh"]}},
     "security": {"providers": [], "sign_in": "any", "audit_file": "", "desktop_control": {"enabled": false}, "phone": {"allowed": true},
       "remote": {"allowed": true, "approvals": true, "diagnostics": false}, "provider_install": {"registry": "https://registry.npmjs.org/", "npm_path": "", "providers": {
       "codex": {"package": "@openai/codex", "version": "0.169.0", "integrity": "sha512-KhzYlkKPxoNssR8CEm45IjqnFWn7UtlF4CiD3tOJPea51xBs7MaHy0UQG9GSbCqk6Lrjn5QdJDV0QD1/FgWlGw==", "repository": "github.com/openai/codex", "publisher": "GitHub Actions"},
       "claude": {"package": "@anthropic-ai/claude-code", "version": "2.1.325", "integrity": "sha512-OUxCb0sx734zJh9zGTP9oF01gZ44DCGFaw7hgD4byepjRRGyvHzgUOwC7dlCgVIljV6CiEVDjq+anY3GUvKFQw==", "repository": "github.com/anthropics/claude-code", "publisher": "GitHub Actions"},
       "gemini": {"package": "@google/gemini-cli", "version": "0.68.0", "integrity": "sha512-eq7AWY+YCijNGKVwyiRjN+GuOdXU/djuOZhX18p+HDmNyUqFdqH7C5V6vDJLl1uffhRPhGijePV+YvY8lymrbQ==", "repository": "github.com/google-gemini/gemini-cli", "publisher": "google-wombot"}}}},
     "effort": {"cheap": "low", "standard": "medium", "deep": "high"},
     "agent_tools": {"provider_tools": []}, "terminal": {"sandbox": true, "network": false, "write_dirs": []}, "web": {"search_url": ""},
     "codex_features_off": ["apps", "browser_use", "browser_use_external", "computer_use", "image_generation", "multi_agent", "plugins", "remote_plugin", "skill_search", "tool_suggest", "goals", "sleep_tool", "in_app_browser", "worktrees", "view_image"],
     "privacy": {"session_minutes": 60, "desktop_screenshot_keep_days": 1, "protected_apps": ["com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.lastpass.LastPass", "com.dashlane.dashlane", "org.keepassxc.keepassxc", "com.apple.Wallet"]},
     "paid_api": {"authorized": false},
     "notify": {"channel": "local", "owner": {}, "popup": false, "ntfy": {"server": "https://ntfy.sh", "topic": "", "token": ""},
                "imessage": {"to": ""}},
     "apple": {"team_id": "", "simulator": "auto", "asc": {"key_id": "", "issuer_id": "", "key_path": ""}},
     "rag": {"approved_domains": ["developer.apple.com", "docs.swift.org", "support.apple.com"], "employer_terms": [], "web_ttl_days": 30, "semantic": true, "min_similarity": 0.6}}
    """

    private static let builtIn = JSON.parse(defaultsText)!

    public static func defaults() -> JSON { withProductsDir(builtIn) }

    /// Its default depends on where the toolkit is now, so it is looked up when it is asked for.
    private static func withProductsDir(_ settings: JSON) -> JSON {
        guard settings["products_dir"].isNull else { return settings }
        var s = settings
        s["products_dir"] = .string(productsDir())
        return s
    }

    public static func gsHome() -> String { env("GAME_STUDIO_HOME") ?? Files.join(NSHomeDirectory(), ".game-studio") }
    public static func home() -> String { Files.join(gsHome(), "studio") }
    public static func dbPath() -> String { Files.join(home(), "studio.db") }

    public static func artifacts(_ project: String, _ workId: Int? = nil) -> String {
        var p = Files.join(home(), "artifacts", project)
        if let w = workId { p = Files.join(p, "w\(w)") }
        try? Files.mkdir(p)
        return p
    }

    static func merge(_ base: JSON, _ over: JSON) -> JSON {
        var out = base.obj
        for (k, v) in over.obj {
            if case .object = v, case .object? = out[k] { out[k] = merge(out[k]!, v) } else { out[k] = v }
        }
        return .object(out)
    }

    /// config.json as it was last read, with the settings that it gives over the built-in ones. `valid` is false when it is not JSON.
    private struct Stored { let file: String, text: Data?, policy: Managed.Policy, valid: Bool, settings: JSON }
    private static var last: Stored?
    private static let lock = NSLock()
    /// Tests: how often the file was parsed.
    private(set) static var parsed = 0

    /// The window, the commands and the agents' servers all change this file, and what one stores holds for all at once. So it is read for
    /// each setting, which costs next to nothing, and parsed only when its content is another: its size and times can stay the same.
    private static func stored() -> Stored {
        let file = Files.join(home(), "config.json"), text = FileManager.default.contents(atPath: file), policy = Managed.policy()
        return lock.withLock {
            if let last, last.file == file, last.text == text, last.policy == policy { return last }
            parsed += 1
            let own = text.flatMap { JSON.parse(String(decoding: $0, as: UTF8.self)) }
            let new = Stored(file: file, text: text, policy: policy, valid: own != nil, settings: merge(merge(builtIn, own ?? [:]), policy.settings))
            last = new
            return new
        }
    }

    public static func load() -> JSON { withProductsDir(stored().settings) }

    public static func get(_ path: String) -> JSON {
        let s = stored().settings
        return (path == "products_dir" ? withProductsDir(s) : s).at(path)
    }

    /// Set when config.json cannot be read or is not JSON: a comma too many after an edit by hand, or empty after a full disk. No stored setting
    /// applies then, also none that switched a provider or remote approvals off, so no work starts. The same holds for an organisation's profile.
    static func damage() -> String? {
        let s = stored(), f = s.file
        if let why = s.policy.trouble { return why }
        guard s.text != nil else {
            return Files.exists(f) ? "\(f) cannot be read, so every setting has its default value and none can be changed. Correct its permissions." : nil
        }
        return s.valid ? nil : "\(f) is not valid JSON, so every setting has its default value and none can be changed. Correct the file by hand."
    }

    /// Change the stored overrides. A file that does not parse stays as it is: writing would replace every setting the owner has with
    /// just the one being changed.
    private static func edit(_ body: (JSON) -> JSON) throws {
        if let why = damage() { throw StudioError.value(why) }
        let f = Files.join(home(), "config.json")
        try Files.write(f, body(JSON.parse(Files.read(f)) ?? [:]).dump(indent: 1))
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f)    // may hold notification tokens
    }

    /// Persist one dotted key into config.json (only overrides are stored). Throws when it was not saved.
    public static func set(_ path: String, _ value: JSON) throws {
        if let why = Managed.refusal(path) { throw StudioError.value(why) }
        func put(_ node: JSON, _ keys: ArraySlice<Substring>) -> JSON {
            var n: JSON = .object(node.obj)
            let k = String(keys.first!)
            n[k] = keys.count == 1 ? value : put(node[k], keys.dropFirst())
            return n
        }
        try edit { stored in
            var cur = put(stored, path.split(separator: ".")[...])
            if path == "security.desktop_control.enabled" {      // every grant is time-boxed from the moment it is given (Privacy.desktopEnabled)
                var d = cur["security"]["desktop_control"]
                d["enabled_at"] = value.truthy ? .double(now()) : .null
                var sec = cur["security"]; sec["desktop_control"] = d; cur["security"] = sec
            }
            return cur
        }
        if path.hasPrefix("security.") || path.hasPrefix("paid_api.") || path.hasPrefix("privacy.") {
            var data: JSON = ["key": J(path)]
            switch value { case .bool, .int: data["value"] = value; default: break }
            _ = try? DB.audit("security.change", actor: "owner", data)
        }
    }

    /// Remove one persisted override. Defaults become visible again after the removal.
    public static func unset(_ path: String) throws {
        if let why = Managed.refusal(path) { throw StudioError.value(why) }
        func drop(_ node: JSON, _ keys: ArraySlice<Substring>) -> JSON {
            var object = node.obj
            let key = String(keys.first!)
            if keys.count == 1 { object.removeValue(forKey: key) }
            else {
                let child = drop(node[key], keys.dropFirst())
                if child.obj.isEmpty { object.removeValue(forKey: key) } else { object[key] = child }
            }
            return .object(object)
        }
        try edit { drop($0, path.split(separator: ".")[...]) }
    }

    /// The game-studio toolkit (plugins/game-studio): env override, the pointer in ~/.game-studio/toolkit, a walk up from here,
    /// or the copy build_app.sh puts inside the app (Contents/Resources/toolkit), which is what a Mac without the repo uses.
    public static func toolkit() -> String {
        let t = locateToolkit()
        // Python must not write __pycache__ into the app bundle: that would break its code signature.
        if inBundle(t) { setenv("PYTHONDONTWRITEBYTECODE", "1", 1) }
        return t
    }

    static func inBundle(_ path: String) -> Bool { path.contains(".app/Contents/Resources/") }

    /// The owner's own studio home, where the toolkit pointer lives even when GAME_STUDIO_HOME points elsewhere (tests use a scratch one).
    static var userStudioHome = Files.join(NSHomeDirectory(), ".game-studio")

    private static func locateToolkit() -> String {
        if let t = env("GAME_STUDIO_TOOLKIT"), Files.isDir(t) { return t }
        for home in [gsHome(), userStudioHome] {
            let ptr = Files.join(home, "toolkit")
            if Files.isDir(ptr) { return Files.resolve(ptr) }
            if let t = Files.read(ptr)?.trimmed, Files.isDir(t) { return t }
        }
        for start in [Bundle.main.executablePath ?? "", FileManager.default.currentDirectoryPath] where !start.isEmpty {
            var dir = Files.resolve(start)
            while dir != "/" && !dir.isEmpty {
                let t = Files.join(dir, "plugins", "game-studio")
                if Files.isDir(t) { return t }
                dir = (dir as NSString).deletingLastPathComponent
            }
        }
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let t = exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/toolkit/plugins/game-studio").path
            if Files.isDir(t) { return t }
        }
        return ""
    }

    /// Where new product repos are created by default: next to the toolkit repo, else ~/Documents.
    static func productsDir() -> String {
        let t = toolkit()
        if t.isEmpty || inBundle(t) { return Files.join(NSHomeDirectory(), "Documents") }
        return ((((t as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent) as NSString).deletingLastPathComponent
    }

    /// The `studio` command-line binary: override, $STUDIO_BIN, or the sibling of the running executable (CLI or app bundle).
    public static func studioBin() -> String {
        if let o = studioBinOverride { return o }
        if let e = env("STUDIO_BIN"), Files.executable(e) { return e }
        let me = Bundle.main.executablePath ?? CommandLine.arguments[0]
        if (me as NSString).lastPathComponent == "studio" { return me }
        return Files.join((me as NSString).deletingLastPathComponent, "studio")
    }

    /// Locate a provider or tool binary: config override, PATH, then known bundle locations.
    public static func findBin(_ name: String) -> String {
        if let o = binOverride { return o(name) }
        let cfg = get("providers.\(name).bin").s
        if !cfg.isEmpty, Files.executable(cfg) { return cfg }
        if let hit = Sh.which(name) { return hit }
        let h = NSHomeDirectory()
        func ext(_ prefix: String, _ rest: String) -> [String] {
            let dir = Files.join(h, ".vscode", "extensions")
            return Files.ls(dir).filter { $0.hasPrefix(prefix) }.sorted(by: >).map { Files.join(dir, $0, rest) }
        }
        var cands: [String] = []
        switch name {
        case "claude": cands = ext("anthropic.claude-code-", "resources/native-binary/claude")
        case "codex": cands = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"] + ext("openai.chatgpt-", "bin/macos-aarch64/codex")
        case "code": cands = ["/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"]
        default: break
        }
        return cands.first { Files.executable($0) } ?? ""
    }
}
