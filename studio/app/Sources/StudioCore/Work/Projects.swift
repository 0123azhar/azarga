// Projects, their work queue, and repository / VS Code / chat associations.
//
// New products get their own repo under `products_dir`. Adopted repos are worked on in a git worktree under
// $GAME_STUDIO_HOME/studio/worktrees/<slug> on a `studio/<slug>` branch, so the owner's checkout is never touched.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Projects {
    static let states = ["active", "paused", "cancelled", "deleted"]
    public static let apple = ["ios", "ipados", "macos"], kinds = ["app", "game", "tool"]

    /// The name in plain letters, for the app's folder, branch and identifier, whatever script it is written in: "Café Погода" → "cafe-pogoda".
    public static func slugify(_ name: String) -> String {
        let latin = name.applyingTransform(StringTransform("Any-Latin; Latin-ASCII"), reverse: false) ?? name
        return Rx("[^a-z0-9]+").sub(latin.lowercased(), "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// The app that a name stands for: its slug ("myapp"), or its name as its owner writes it ("MyApp"). A name that no app has stays as it is.
    static func slug(of name: String) throws -> String {
        guard try DB.project(name) == nil else { return name }
        let slug = slugify(name)
        return try DB.project(slug) == nil ? name : slug
    }

    /// The toolkit's own settings (`gs config`), next to the studio's folder.
    private static var toolkitSettings: String { Files.join(Config.gsHome(), "config.json") }

    /// What the identifiers of the owner's new apps start with, like com.yourname; nil until it is set. `gs config bundle_prefix` is the same setting.
    public static var bundlePrefix: String? {
        let prefix = JSON.parse(Files.read(toolkitSettings))?["bundle_prefix"].s.trimmed ?? ""
        return prefix.isEmpty ? nil : prefix
    }

    public static func setBundlePrefix(_ prefix: String) throws {
        try check(bundle: prefix)
        var settings: JSON = [:]
        if let text = Files.read(toolkitSettings), !text.trimmed.isEmpty {
            guard let stored = JSON.parse(text), case .object = stored else { throw StudioError.value("\(toolkitSettings) is not valid JSON. Correct the file by hand.") }
            settings = stored
        }
        settings["bundle_prefix"] = J(prefix)
        try Files.write(toolkitSettings, settings.dump(indent: 1))
        try DB.audit("owner.bundle_prefix", ["prefix": J(prefix)])
    }

    /// The identifier a new app gets unless its owner names one.
    public static func defaultBundle(_ slug: String, prefix: String? = bundlePrefix) -> String {
        "\(prefix ?? "com.example").\(slug.replacingOccurrences(of: "-", with: ""))"
    }

    /// com.example is what stands in for the owner's own prefix. Apple knows it from many other developers' first projects, so it may already
    /// refuse such an identifier for a first run on an iPhone; and none can be changed after the first upload.
    public static func isPlaceholder(_ bundle: String) -> Bool { bundle.lowercased().hasPrefix("com.example.") }

    /// Whether Apple takes this as an identifier (CFBundleIdentifier): letters, digits, hyphens and periods.
    public static func isBundle(_ id: String) -> Bool { Rx("^[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+\\z").test(id) }

    private static func check(bundle id: String) throws {
        guard isBundle(id) else { throw StudioError.value("“\(id)” is no app identifier: use letters, digits, hyphens and periods, like com.yourname.app") }
    }

    /// Give the app another identifier: in the studio, and in one commit wherever the app's own files name the old one or something built on it
    /// (com.me.tide.tests, group.com.me.tide). Returns the files that changed; none when no file names an identifier.
    @discardableResult
    public static func setBundle(_ slug: String, _ id: String) throws -> [String] {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        try check(bundle: id)
        if let t = AppFolder.trouble(p) { throw StudioError.value("\(t.why) \(t.fix)") }
        let root = p["workdir"].s, stored = p["bundle_id"].s, holder = "bundle:\(ProcessInfo.processInfo.processIdentifier):\(randomHex(4))"
        // A commit of no work item would hold a pull request back, and one on a branch that has been merged would be lost.
        let branch = Git.run(root, "rev-parse", "--abbrev-ref", "HEAD")
        if Factory.used(p), try DB.one("SELECT 1 n FROM deliveries WHERE project=? AND branch=?", slug, branch) != nil {
            throw StudioError.value("\(slug) is on \(branch), the branch of a pull request; queue the change instead: studio enqueue \(slug) fix \"Change the app identifier to \(id)\"")
        }
        guard try DB.leaseAcquire("repo:\(slug)", holder) else { throw StudioError.value("work is running on \(slug); pause it or wait until it finishes") }
        defer { _ = try? DB.leaseRelease("repo:\(slug)", holder) }
        // An adopted app has none in the studio, and what is there may not be what the project builds: the project decides.
        let old = try builtBundle(root, stored: stored)
        if id == old, id == stored { return [] }
        var files: [String: String] = [:]
        if !old.isEmpty, old != id {
            let hits = Sh.run(["git", "-C", root, "grep", "-lzF", "-e", old, "--", "*.xcconfig", "*.pbxproj", "*.plist", "*.entitlements", "*.storekit", "*.swift", "*.cfg", ".game/state.json"])
            guard hits.code <= 1 else { throw StudioError.runtime("git grep: \(hits.err.trimmed.cut(300))") }      // 1: no file names it
            let whole = Rx("(?<![A-Za-z0-9-])" + NSRegularExpression.escapedPattern(for: old) + "(?![A-Za-z0-9-])")
            for f in hits.out.components(separatedBy: "\0") where !f.isEmpty {
                guard let text = Files.read(Files.join(root, f)) else { throw StudioError.runtime("cannot read \(f)") }
                let new = whole.sub(text, id)
                if new != text { files[f] = new }
            }
        }
        let changed = files.keys.sorted(), open = Set(Git.changed(root)).intersection(changed)
        guard open.isEmpty else { throw StudioError.value("commit or undo the changes in \(open.sorted().joined(separator: ", ")) first") }
        if !changed.isEmpty {
            do {
                for f in changed { try Files.write(Files.join(root, f), files[f]!) }
                let r = Sh.run(["git", "-C", root, "-c", "user.name=studio", "-c", "user.email=studio@localhost", "commit", "-q", "-m", "chore: app identifier \(id)", "--"] + changed)
                guard r.ok else { throw StudioError.runtime("git commit: \(firstNonEmpty(r.err, r.out).trimmed.cut(300))") }
            } catch {
                Git.revert(root, changed)
                throw error
            }
        }
        try DB.x("UPDATE projects SET bundle_id=?, updated=? WHERE slug=?", id, now(), slug)
        try DB.audit("project.bundle", project: slug, ["bundle_id": J(id), "was": J(old), "files": J(changed)])
        return changed
    }

    /// The identifier that the project's own files give the app: `stored` when one of them names it, else the one that the others are built on
    /// (com.me.tide of com.me.tide and com.me.tide.tests). "" when they name none.
    static func builtBundle(_ root: String, stored: String) throws -> String {
        let r = Sh.run(["git", "-C", root, "grep", "-hE", "PRODUCT_BUNDLE_IDENTIFIER[^=]*=", "--", "*.xcconfig", "*.pbxproj"])
        guard r.code <= 1 else { throw StudioError.runtime("git grep: \(r.err.trimmed.cut(300))") }                  // 1: no file names one
        let named = Set(Rx("PRODUCT_BUNDLE_IDENTIFIER[^=\\n]*=\\s*\"?([A-Za-z0-9.-]+)\"?\\s*(;|\\n|$)").all(r.out).map { $0[1] }.filter(isBundle))
        if named.isEmpty || named.contains(stored) { return stored }
        let base = named.filter { b in named.allSatisfy { $0 == b || $0.hasPrefix(b + ".") } }
        guard let one = base.first else {
            throw StudioError.value("the project has several identifiers (\(named.sorted().prefix(4).joined(separator: ", "))) and none is known as the app's; nothing was changed. Change it in Xcode")
        }
        return one
    }

    /// The platforms as they are stored. The owner and the agents call a system "macos"; the toolkit wants to know how the app is given out:
    /// through the App Store, or for a tool directly (Developer ID).
    static func normalized(_ platforms: [String], kind: String) -> [String] {
        var seen = Set<String>()
        return platforms.map { $0.trimmed.lowercased() }.map { $0 == "macos" ? (kind == "tool" ? "macos-direct" : "macos-appstore") : $0 }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func insert(_ slug: String, _ name: String, _ repo: String, _ kind: String, _ platforms: [String], _ bundleId: String,
                       _ workdir: String) throws -> JSON {
        if try DB.project(slug) != nil { throw StudioError.value("project \(slug) exists") }
        try DB.x("INSERT INTO projects(slug,name,repo,kind,platforms,bundle_id,workdir,policy,created,updated) VALUES(?,?,?,?,?,?,?,?,?,?)",
                 slug, name, repo, kind, J(platforms).dump(), bundleId, workdir, "{}", now(), now())
        try DB.audit("project.created", project: slug, ["repo": J(repo), "workdir": J(workdir), "kind": J(kind)])
        try workspace(slug)
        return try DB.project(slug)!
    }

    /// Create a product repo (scaffolded from the toolkit templates) and register it.
    @discardableResult
    public static func new(_ name: String, kind: String = "app", platforms: [String] = ["ios", "ipados"], bundleId: String? = nil,
                           engine: String = "swift", parent: String? = nil, scaffold: Bool = true, github: String? = nil) throws -> JSON {
        if let g = github, !["private", "public"].contains(g) { throw StudioError.value("github must be private or public") }
        guard kinds.contains(kind) else { throw StudioError.value("kind must be app, game or tool, not \(kind)") }
        let name = name.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        let slug = slugify(name)
        // Checked before anything is written: an empty slug would scaffold into the products folder itself, a taken one would
        // leave a scaffolded folder behind that no app owns.
        if slug.isEmpty { throw StudioError.value("the name needs at least one letter or digit") }
        if try DB.project(slug) != nil { throw StudioError.value("project \(slug) exists") }
        let root = Files.join(parent ?? Config.get("products_dir").s, slug)
        if Files.exists(root), !Files.ls(root).isEmpty { throw StudioError.value("\(root) exists and is not empty") }
        let bundle = bundleId ?? defaultBundle(slug), platforms = normalized(platforms, kind: kind)
        try check(bundle: bundle)
        if scaffold {
            let script = Files.join(Config.toolkit(), "scripts", "new_project.py")
            guard Files.exists(script) else { throw StudioError.runtime("toolkit not found (set GAME_STUDIO_TOOLKIT); cannot scaffold") }
            var e = environment()
            e["GAME_STUDIO_HOME"] = Config.gsHome()
            let r = Sh.run(["python3", script, root, "--name", name, "--slug", slug, "--kind", kind, "--engine", engine,
                            "--platforms", platforms.joined(separator: ","), "--bundle", bundle], env: e)
            if !r.ok { throw StudioError.runtime("scaffold failed: \(firstNonEmpty(r.err, r.out).trimmed.cut(300))") }
        } else {
            try Files.mkdir(root)
        }
        if !Files.exists(Files.join(root, ".git")) { try Git.check(root, "init", "-q") }
        if Git.head(root) == "none" {
            Git.run(root, "add", "-A")
            try Git.check(root, "-c", "user.name=studio", "-c", "user.email=studio@localhost", "commit", "-q", "--allow-empty", "-m", "chore: scaffold \(name)")
        }
        let p = try insert(slug, name, root, kind, platforms, bundle, root)
        if let g = github { try createGitHubRepo(root, slug, visibility: g) }
        return p
    }

    static var ghPath: String? { Sh.which("gh") ?? ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { Files.executable($0) } }

    /// Test hook: run a gh command (args without "gh") in a directory.
    package static var gh: ([String], String) -> ShResult = { args, cwd in
        guard let bin = ghPath else {
            return ShResult(code: 127, out: "", err: "gh is not installed (brew install gh)")
        }
        return Sh.run([bin] + args, cwd: cwd, timeout: 300)
    }

    /// Create a GitHub repo under the signed-in gh account from a local repo, set it as origin and push.
    public static func createGitHubRepo(_ root: String, _ name: String, visibility: String) throws {
        let r = gh(["repo", "create", name, "--\(visibility)", "--source", root, "--remote", "origin", "--push"], root)
        if r.code != 0 { throw StudioError.runtime("app created locally, but GitHub repo failed: \(firstNonEmpty(r.err, r.out).trimmed.cut(300))") }
    }

    /// Read-only safety check before adopting an existing repo: what would happen, what blocks it, and what to know first.
    /// Never changes the repo. `blockers` must be empty for `adopt` to go ahead; `notes` are for the owner to read.
    public static func adoptCheck(_ repo: String, _ name: String, base: String = "HEAD") -> JSON {
        let picked = Files.resolve((repo as NSString).expandingTildeInPath)
        let slug = slugify(name), wt = Files.join(Config.home(), "worktrees", slug), branch = "studio/\(slug)"
        var blockers: [String] = [], notes: [String] = []
        var out: JSON = ["repo": J(picked), "slug": J(slug), "branch": J(branch), "workdir": J(wt)]
        func done() -> JSON { out["blockers"] = J(blockers); out["notes"] = J(notes); return out }
        guard Files.isDir(picked) else { blockers.append("\(picked) is not a folder"); return done() }
        let top = Sh.run(["git", "-C", picked, "rev-parse", "--show-toplevel"]).out.trimmed
        guard !top.isEmpty else {
            blockers.append("\(picked) is not a git repository. In that folder run `git init`, then commit your files, and try again.")
            return done()
        }
        let root = Files.resolve(top)
        out["repo"] = J(root)
        if root != picked { notes.append("Using the whole repository at \(root) (you picked a folder inside it).") }
        guard Files.isDir(Files.join(root, ".git")) else {
            blockers.append("\(root) is a linked worktree or submodule. Pick the repository's main folder instead.")
            return done()
        }
        guard Sh.run(["git", "-C", root, "rev-parse", "-q", "--verify", "HEAD"]).ok else {
            blockers.append("This repository has no commits yet. Commit your files first, so the studio has a starting point.")
            return done()
        }
        let current = Git.run(root, "branch", "--show-current"), locals = Git.branches(root, prefix: "").filter { !$0.hasPrefix("studio/") }
        out["current"] = J(current); out["branches"] = J(locals)
        out["suggested"] = J(["main", "master"].first { locals.contains($0) } ?? current)
        if base != "HEAD", !locals.contains(base) { blockers.append("Branch \(base) does not exist in this repository.") }
        if base == "HEAD", current.isEmpty { notes.append("No branch is checked out (detached HEAD); the studio starts from the current commit.") }
        if slug.isEmpty { blockers.append("Enter a name for the app.") }
        else if let old = (try? DB.project(slug)) ?? nil {
            // An app deleted from the studio keeps its row and history; adopting the same repository under the same name brings it back.
            if old["state"].s == "deleted", !old["repo"].s.isEmpty, Files.resolve(old["repo"].s) == root {
                out["revive"] = true
                notes.append("\(old["name"].s) was deleted from the studio earlier; it comes back with its history.")
            } else { blockers.append("An app called \(slug) already exists\(old["state"].s == "deleted" ? " (deleted, for another folder)" : ""). Choose another name.") }
        }
        for p in (try? DB.q("SELECT slug,repo,workdir,state FROM projects")) ?? [] where p["slug"].s != slug {
            if [p["repo"].s, p["workdir"].s].contains(where: { !$0.isEmpty && Files.resolve($0) == root }) {
                blockers.append(p["state"].s == "deleted" ? "This repository was in the studio as \(p["slug"].s) and was deleted. Use that name to bring it back."
                                                           : "This repository is already in the studio as \(p["slug"].s).")
            }
        }
        if root.hasPrefix(Files.resolve(Config.home()) + "/") { blockers.append("This folder belongs to the studio itself. Pick your own checkout.") }
        if !slug.isEmpty {
            if Files.exists(wt) {
                let common = Sh.run(["git", "-C", wt, "rev-parse", "--path-format=absolute", "--git-common-dir"]).out.trimmed
                if common.isEmpty || Files.resolve(common) != Files.join(root, ".git") {
                    blockers.append("The studio folder \(wt) already exists and belongs to something else. Move it away or choose another name.")
                } else { notes.append("A studio copy of this repository already exists and will be reused.") }
            } else if !Git.run(root, "branch", "--list", branch).isEmpty {
                notes.append("Branch \(branch) already exists; the studio continues from it instead of starting fresh.")
            }
        }
        let dirty = Git.changed(root).count
        out["dirty"] = .int(dirty)
        if dirty > 0 { notes.append("\(dirty) uncommitted file\(dirty == 1 ? "" : "s") stay only in your folder. The studio starts from the last commit, so commit what it should see.") }
        if Files.exists(Files.join(root, ".gitmodules")) { notes.append("Submodules are not checked out in the studio's copy.") }
        if base == "HEAD" || locals.contains(base) {                               // what the studio's copy will hold
            let found = Layout(root, at: Git.run(root, "branch", "--list", branch).isEmpty ? base : branch, slug: slug)
            out["policy"] = .object(found.policy); out["platforms"] = J(found.platforms); out["bundle_id"] = J(found.bundleId); out["layout"] = J(found.notes)
            notes += found.notes
        }
        if Restore.isSelf(root) { notes.append("This is the studio's own source: a restore point is saved automatically before each work item.") }
        return done()
    }

    /// Register an existing repo; all studio work happens in a separate worktree on branch studio/<slug>.
    /// Runs `adoptCheck` first and refuses on any blocker. `base` = the branch to start from and follow (stored as policy
    /// `base`); "HEAD" starts from the current commit and follows main/master. A failed adoption leaves nothing behind.
    /// `platforms` and `bundleId`: what the project itself says, unless they are given. Its layout goes into the policy (`Layout`).
    @discardableResult
    public static func adopt(_ repo: String, _ name: String, kind: String = "app", platforms: [String]? = nil, bundleId: String = "",
                             base: String = "HEAD") throws -> JSON {
        let c = adoptCheck(repo, name, base: base), said = c["platforms"].strings
        if let b = c["blockers"].strings.first { throw StudioError.value(b) }
        let repo = c["repo"].s, slug = c["slug"].s, wt = c["workdir"].s, branch = c["branch"].s
        let platforms = normalized(platforms ?? (said.isEmpty ? ["ios", "ipados"] : said), kind: kind)
        var madeTree = false, madeBranch = false
        do {
            if !Files.exists(wt) {
                try Files.mkdir((wt as NSString).deletingLastPathComponent)
                madeBranch = Git.run(repo, "branch", "--list", branch).isEmpty
                if madeBranch { try Git.check(repo, "worktree", "add", "-b", branch, wt, base) }
                else { try Git.check(repo, "worktree", "add", wt, branch) }
                madeTree = true
            }
            if c["revive"].truthy {
                try DB.x("UPDATE projects SET state='active', name=?, repo=?, workdir=?, kind=?, platforms=?, updated=? WHERE slug=?",
                         name, repo, wt, kind, J(platforms).dump(), now(), slug)
                try DB.audit("project.restored", project: slug, ["repo": J(repo), "workdir": J(wt)])
                try workspace(slug)
            } else { _ = try insert(slug, name, repo, kind, platforms, firstNonEmpty(bundleId, c["bundle_id"].s), wt) }
            // What the owner has set before the app was deleted stays.
            let found = c["policy"].obj, mine = try DB.project(slug)!["policy"].obj
            var policy = found.merging(mine) { $1 }
            if let apple = found["apple"]?.obj, let own = mine["apple"]?.obj { policy["apple"] = .object(apple.merging(own) { $1 }) }
            if base != "HEAD" { policy["base"] = J(base) }
            if policy != mine {
                try DB.x("UPDATE projects SET policy=? WHERE slug=?", JSON.object(policy).dump(), slug)
                try DB.audit("project.policy", project: slug, ["keys": J(policy.keys.filter { policy[$0] != mine[$0] }.sorted()), "from": "adopt"])
            }
            return try DB.project(slug)!
        } catch {
            if madeTree { Git.run(repo, "worktree", "remove", "--force", wt) }
            if madeBranch { Git.run(repo, "branch", "-D", branch) }
            throw error
        }
    }

    /// Write the per-project VS Code workspace; returns (path, command to open it in a new window).
    @discardableResult
    public static func workspace(_ slug: String) throws -> (String, [String]) {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown project \(slug)") }
        let f = Files.join(Config.home(), "workspaces", "\(slug).code-workspace")
        // MCP for VS Code agents (Copilot agent mode, MCP extensions): this app's engineer tools (repo-scoped build/test/Xcode/GitHub,
        // audited as "vscode") and the owner tools. Kept in the workspace file, outside the repo, so agents never commit it.
        let bin = J(Config.studioBin()), env: JSON = ["GAME_STUDIO_HOME": J(Config.gsHome()), "STUDIO_ACTOR": "vscode"]
        // Adopted app: open the owner's own checkout (the studio worktree is the studio's; hand edits there block sync).
        // Its engineer tools act on the studio worktree, so only the owner tools are offered there.
        let own = Sync.adopted(p) && Files.exists(p["repo"].s)
        var servers: JSON = ["game-studio": ["type": "stdio", "command": bin, "args": ["mcp", "--role", "owner"], "env": env]]
        if !own { servers["studio-\(slug)"] = ["type": "stdio", "command": bin, "args": ["mcp", "--role", "engineer", "--project", J(slug)], "env": env] }
        let ws: JSON = ["folders": [["name": J(p["name"].s), "path": own ? p["repo"] : p["workdir"]]],
                        "settings": ["window.title": J("\(p["name"].s) — studio"), "mcp": ["servers": servers]]]
        try Files.write(f, ws.dump(indent: 1))
        try DB.x("UPDATE projects SET workspace=?, updated=? WHERE slug=?", f, now(), slug)
        return (f, [firstNonEmpty(Config.findBin("code"), "code"), "-n", f])
    }

    /// The project's development chat per provider. Claude ids are chosen up front (--session-id); Codex ids come from
    /// `thread.started`. Returns the stored id and how to reopen it.
    public static func chat(_ slug: String, _ provider: String, sessionId: String? = nil) throws -> JSON {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown project \(slug)") }
        var chats = p["chats"]
        if let s = sessionId { chats[provider] = .string(s) }
        else if provider == "claude", !chats["claude"].truthy { chats["claude"] = .string(uuid()) }
        try DB.x("UPDATE projects SET chats=?, updated=? WHERE slug=?", chats.dump(), now(), slug)
        guard let sid = chats[provider].str, !sid.isEmpty else { return ["provider": J(provider), "id": nil, "start": ["codex"], "cwd": p["workdir"]] }
        if provider == "claude" {
            return ["provider": J(provider), "id": J(sid), "cwd": p["workdir"], "new": ["claude", "--session-id", J(sid)],
                    "resume": ["claude", "--resume", J(sid)]]
        }
        return ["provider": J(provider), "id": J(sid), "cwd": p["workdir"], "resume": ["codex", "resume", J(sid)]]
    }

    // ---------------------------------------------------------------- queue and control
    public static let workKinds = ["product", "feature", "fix", "qa", "release"]

    @discardableResult
    public static func enqueue(_ slug: String, _ kind: String, _ title: String, payload: JSON = [:], priority: Int = 0) throws -> Int {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown project \(slug)") }
        guard workKinds.contains(kind) else { throw StudioError.value("kind must be \(workKinds.dropLast().joined(separator: ", ")) or \(workKinds.last!), not \(kind)") }
        guard p["state"].s != "deleted" else { throw StudioError.value("\(slug) was deleted from the studio; adopt its repository again to bring it back") }
        let wid = try DB.x("INSERT INTO work(project,kind,title,payload,priority,created,updated) VALUES(?,?,?,?,?,?,?)",
                           slug, kind, title, payload.dump(), priority, now(), now()).lastRowId
        try DB.audit("work.queued", project: slug, work: wid, ["kind": J(kind), "title": J(title)])
        return wid
    }

    public static func setProjectState(_ slug: String, _ state: String) throws {
        guard states.contains(state) else { throw StudioError.value("state must be one of \(states.joined(separator: ", "))") }
        guard try DB.project(slug) != nil else { throw StudioError.value("unknown app \(slug)") }
        try DB.x("UPDATE projects SET state=?, updated=? WHERE slug=?", state, now(), slug)
        if state == "cancelled" {
            for w in try DB.q("SELECT id FROM work WHERE project=? AND state NOT IN ('done','failed','cancelled')", slug) { try setWorkState(w["id"].int, "cancel") }
        }
        try DB.audit("project.\(state)", project: slug)
    }

    /// Hide an app from the studio without deleting its repository or history. It must be paused first and have no agent step running.
    public static func delete(_ slug: String) throws -> JSON {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        guard p["state"].s == "paused" else { throw StudioError.value("deactivate the app before deleting it") }
        if try Scheduler.isRunning() && DB.one("SELECT id FROM steps WHERE project=? AND state='running' LIMIT 1", slug) != nil {
            throw StudioError.value("an agent is still stopping; try deleting again when it has finished")
        }
        try setProjectState(slug, "deleted")
        return ["ok": true, "message": J("Deleted \(p["name"].s) from the studio. Its repository and studio history were kept.")]
    }

    static func family(_ platform: String) -> String { String(platform.split(separator: "-").first ?? "") }

    /// Throws for an OS that work on this app cannot be about: not one of Apple's, nor another platform that a tool runs on.
    static func check(os: String, _ p: JSON?) throws {
        let known = apple + (p?["platforms"].strings.map(family).filter { !apple.contains($0) } ?? [])
        guard known.contains(os) else { throw StudioError.value("unknown OS \(os) (choose from \(known.joined(separator: ", ")))") }
    }

    /// Owner choice of target OS: add or remove ios | ipados | macos.
    @discardableResult
    public static func setPlatform(_ slug: String?, _ fam: String, _ on: Bool) throws -> [String] {
        guard let slug = slug, let p = try DB.project(slug), apple.contains(fam) else { throw StudioError.value("unknown project or platform") }
        let has = Set(p["platforms"].strings.map(family)).intersection(apple)
        return try setPlatforms(slug, on ? has.union([fam]) : has.subtracting([fam]))
    }

    /// Build for exactly these of ios | ipados | macos; nothing changes when one is unknown or none is left. Apps and games keep at least
    /// one; a tool may keep only its other platforms (e.g. python). A tool's macOS target defaults to a direct (Developer ID) build, an
    /// app's to the App Store.
    @discardableResult
    public static func setPlatforms(_ slug: String, _ want: Set<String>) throws -> [String] {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown project \(slug)") }
        let odd = want.subtracting(apple).sorted(), kind = p["kind"].s, tool = kind == "tool"
        guard odd.isEmpty else { throw StudioError.value("unknown OS \(odd.joined(separator: ", ")) (choose from \(apple.joined(separator: ", ")))") }
        let had = p["platforms"].strings
        var cur = had.filter { !apple.contains(family($0)) || want.contains(family($0)) }
        cur += normalized(apple.filter { fam in want.contains(fam) && !had.contains { family($0) == fam } }, kind: kind)
        if cur.isEmpty || (["app", "game"].contains(p["kind"].s) && want.isEmpty) {
            throw StudioError.value(tool ? "a tool needs at least one platform" : "an app must build for at least one OS")
        }
        cur = cur.enumerated().sorted { a, b in
            let x = apple.firstIndex(of: family(a.element)) ?? 9, y = apple.firstIndex(of: family(b.element)) ?? 9
            return x != y ? x < y : a.offset < b.offset
        }.map { $0.element }
        try DB.x("UPDATE projects SET platforms=?, updated=? WHERE slug=?", J(cur).dump(), now(), slug)
        try DB.audit("project.platforms", project: slug, ["platforms": J(cur)])
        return cur
    }

    private static let selfUpdates = SelfUpdateBatch()

    /// Close the last preview, rebuild the current sources, and launch the app again for quick visual iteration.
    public static func rebuildRelaunch(_ slug: String) throws -> JSON {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        let studioBuild = Files.join(p["repo"].s, "studio", "app", "build_app.sh")
        if Files.exists(studioBuild) {
            selfUpdates.enqueue {
                let r = Sh.run([studioBuild, "--install"], cwd: Files.join(p["repo"].s, "studio", "app"), timeout: 2400)
                guard r.ok else { throw StudioError.runtime("Could not rebuild Game Studio: \(r.text.trimmed.tail(500))") }
            }
            do {
                _ = try selfUpdates.flush(saveRestorePoint: {
                    _ = try Restore.save(repo: p["repo"].s, note: "before studio self-update", auto: true)
                }, relaunch: {})
                return ["ok": true, "message": "Rebuilt Game Studio; relaunching…", "relaunch_studio": true]
            } catch { return ["ok": false, "message": J("Could not rebuild Game Studio: \(error)")] }
        }
        let families = p["platforms"].strings.map(Projects.family)
        let platform = families.contains("macos") ? "macos" : families.contains(where: { ["ios", "ipados"].contains($0) }) ? "ios-sim" : ""
        guard !platform.isEmpty else { throw StudioError.value("this app has no macOS, iOS, or iPadOS target to preview") }
        let r = try UIDrive.launch(slug, nil, platform, window: true)
        return ["ok": .bool(r["result"].s == "pass"), "message": J(r["result"].s == "pass" ? "Rebuilt and relaunched \(p["name"].s)." : "Could not relaunch \(p["name"].s): \(r["summary"].s)")]
    }

    /// pause | resume | cancel one work item; returns the state it has now. A running item stops at its next checkpoint (Experts.control).
    /// A failed one can still be tried again or cancelled, as in the window (Decide). Throws for one that has ended. Cancelling also withdraws
    /// its request for approval and undoes what its agents had not finished: now, or when the run or other work in the app's folder has ended.
    @discardableResult
    public static func setWorkState(_ workId: Int, _ action: String, actor: String = "studio") throws -> String {
        guard let w = try DB.work(workId) else { throw StudioError.value("unknown work \(workId)") }
        let st = w["state"].s
        if ["done", "cancelled"].contains(st) || (st == "failed" && !["resume", "cancel"].contains(action)) {
            throw StudioError.value("#\(workId) is \(st); there is nothing to \(action)")
        }
        if action == "remove" {     // only owner-added (chat/app) work that never started, e.g. still waiting for quota
            let pl = w["payload"].str.flatMap(JSON.parse) ?? w["payload"]
            guard pl["by"].s == "owner" else { throw StudioError.value("#\(workId) was not added by you; cancel it instead") }
            guard ["queued", "waiting_quota", "paused"].contains(st), w["attempts"].int == 0,
                  try DB.q("SELECT 1 FROM steps WHERE work_id=? LIMIT 1", workId).isEmpty else {
                throw StudioError.value("#\(workId) has already started; cancel it instead")
            }
            try DB.x("DELETE FROM wf WHERE work_id=?", workId)
            try DB.x("DELETE FROM work WHERE id=?", workId)
            try DB.audit("work.removed", project: w["project"].str, work: workId, ["title": w["title"]])
            return "removed"
        }
        guard let newState = ["pause": "paused", "resume": "queued", "cancel": "cancelled"][action] else { throw StudioError.value("unknown action \(action)") }
        if action == "resume", !["paused", "blocked", "failed", "waiting_quota"].contains(st) { return st }   // blocked, failed: owner resolved it; quota: retry now
        var f: [String: JSONable?] = ["state": newState]
        if action == "resume" {
            f["not_before"] = 0
            f["blocker"] = ""
            // A run that ended blocked has a finished checkpoint: without a fresh check it would only report the old block again.
            // That includes one paused after it blocked (work 22); reopen leaves a run paused mid-way untouched.
            if st != "waiting_quota", try Workflow.reopen(workId) || st == "failed" { f["attempts"] = 0 }
        }
        try DB.workSet(workId, f)
        if action != "resume" {     // the step's session is kept: resuming continues it (Experts.dispatch picks up paused steps)
            try DB.x("UPDATE steps SET state=? WHERE work_id=? AND state='running'", action == "pause" ? "paused" : "cancelled", workId)
        }
        try DB.audit("work.\(action)", actor: actor, project: w["project"].str, work: workId)
        if action == "cancel" {
            try Approvals.withdraw(workId)
            let lease = "repo:\(w["project"].s)", holder = "cancel:\(ProcessInfo.processInfo.processIdentifier)"
            if let p = try DB.project(w["project"].s), AppFolder.trouble(p) == nil, try DB.leaseAcquire(lease, holder) {
                defer { _ = try? DB.leaseRelease(lease, holder) }
                _ = try? OwnerEdits.dropCancelled(p)
            }
        }
        return newState
    }

    public static func pauseAll(_ on: Bool = true) throws {
        try DB.kvSet("paused_all", .bool(on))
        try DB.audit(on ? "studio.pause_all" : "studio.resume_all")
    }

    /// Compact per-project status for the CLI, the MCP status tool and the assistant.
    public static func status(_ slug: String? = nil) throws -> JSON {
        var out: [JSON] = []
        for var p in try DB.q("SELECT slug,name,state,workdir FROM projects WHERE " + (slug != nil ? "slug=?" : "state<>'deleted'") + " ORDER BY slug",
                              args: slug.map { [$0] } ?? []) {
            var counts: JSON = [:]
            for r in try DB.q("SELECT state, COUNT(*) n FROM work WHERE project=? GROUP BY state", p["slug"]) { counts[r["state"].s] = r["n"] }
            p["counts"] = counts
            p["active"] = .array(try DB.q("SELECT id,kind,title,state,stage,next_action,CASE state WHEN 'failed' THEN last_result ELSE blocker END blocker "
                + "FROM work WHERE project=? AND state NOT IN ('done','cancelled') ORDER BY state='failed', priority DESC, id LIMIT 5", p["slug"]))
            out.append(p)
        }
        return ["paused_all": .bool(try DB.kvGet("paused_all").truthy), "projects": .array(out)]
    }
}
