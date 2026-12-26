// studio command line. `studio help` lists commands.
//
// Output: one sentinel line (OK/FAIL) plus at most 20 lines; exit code 1 on FAIL.
@_spi(Internal) import SwilChainCore
import Foundation

public enum CLI {
    public static let maxLines = 20

    struct Args {
        var pos: [String] = []
        private var opt: [String: String] = [:], flags = Set<String>()
        private let options: [String: Bool]

        /// `options`: what the command takes, true for an option with a value (`Command.options`). Anything else is a mistake worth
        /// naming: a mistyped option used to be ignored, together with the word after it.
        init(_ argv: [String], _ options: [String: Bool]) throws {
            self.options = options
            var rest = argv[...]
            while let a = rest.popFirst() {
                guard a.hasPrefix("--"), a.count > 2 else { pos.append(a); continue }
                let parts = a.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init), name = parts[0]
                guard let valued = options[name] else { throw StudioError.value("unknown option --\(name)") }
                guard valued else {
                    if parts.count > 1 { throw StudioError.value("--\(name) takes no value") }
                    flags.insert(name)
                    continue
                }
                guard let value = parts.count > 1 ? parts[1] : rest.popFirst() else { throw StudioError.value("--\(name) needs a value") }
                opt[name] = value
            }
        }

        func has(_ f: String) -> Bool {
            assert(options[f] == false, "the usage does not show the switch --\(f)")
            return flags.contains(f)
        }
        subscript(_ k: String) -> String? {
            assert(options[k] == true, "the usage does not show --\(k) with a value")
            return opt[k]
        }
        /// Apps go by their slug from here on, however they were typed; `first`: the first word is one.
        mutating func nameApps(first: Bool) throws {
            if first, let typed = pos.first { pos[0] = try Projects.slug(of: typed) }
            for key in ["project", "app"] { if let typed = opt[key] { opt[key] = try Projects.slug(of: typed) } }
        }
        func int(_ k: String) throws -> Int? {
            guard let v = self[k] else { return nil }
            guard let n = Int(v) else { throw StudioError.value("--\(k) must be a whole number") }
            return n
        }
    }

    struct Command {
        let name: String, usage: String, help: String, pos: ClosedRange<Int>
        let run: (Args, inout Out) throws -> Void

        /// The options that the usage shows, true for those shown with a value: "--project P" takes one, "[--all]" is a switch.
        var options: [String: Bool] {
            Rx(#"--([a-z][a-z-]*)( [^\s|\[\]-])?"#).all(usage).reduce(into: ["help": false]) { $0[$1[1]] = !$1[2].isEmpty }
        }

        /// Whether the usage begins with an app: "<project>", "[<app>", "[APP]"; not "<APP|FOLDER>", which may be a folder.
        var takesApp: Bool { Rx(#"^\[?<?(project|app)[>\] ]"#, ci: true).test(usage) }
    }

    public struct Out {
        public var ok = true, head = "", rows: [String] = []
        mutating func set(_ ok: Bool, _ head: String, _ rows: [String] = []) {
            self.ok = ok
            self.head = head
            self.rows = rows
        }

        public var text: String {
            var lines = ["\(ok ? "OK" : "FAIL"): \(head)"] + rows.prefix(CLI.maxLines)
            if rows.count > CLI.maxLines { lines.append("... \(rows.count - CLI.maxLines) more") }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    static func when(_ ts: JSON) -> String { fmtTime(ts.optDbl.flatMap { $0 == 0 ? nil : $0 }, "MM-dd HH:mm") }
    static func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
    static func lpad(_ s: String, _ n: Int) -> String { s.count >= n ? s : String(repeating: " ", count: n - s.count) + s }
    static func num(_ v: JSON) -> String { v.optDbl.map { Int(exactly: $0).map(String.init) ?? String($0) } ?? "?" }

    static func project(_ slug: String) throws -> JSON {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown project \(slug)") }
        return p
    }

    static func status(_ slug: String?, _ o: inout Out) throws {
        let st = try Projects.status(slug)
        var rows: [String] = []
        for p in st["projects"].arr {
            rows.append("\(p["slug"].s) [\(p["state"].s)] " + p["counts"].obj.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.int)" }.joined(separator: " "))
            for w in p["active"].arr {
                if Workflow.needsCheck(w) { rows.append("  #\(w["id"].int) \(w["kind"].s) \(AppState.words(w)): \(w["title"].s.cut(50))"); continue }
                rows.append("  #\(w["id"].int) \(w["kind"].s) \(w["state"].s) \(firstNonEmpty(w["stage"].s, "-")): \(w["title"].s.cut(50))"
                    + (w["blocker"].s.isEmpty ? "" : " | blocker: \(w["blocker"].s.cut(60))"))
            }
        }
        for r in try Approvals.pending(slug) {
            rows.append("approval \(r["id"].s) \(r["project"].s) \(r["action"].s): \(r["summary"].s.cut(60)) (expires \(when(r["expires"])))")
        }
        let n = st["projects"].arr.count
        o.set(true, "\(n) project\(n == 1 ? "" : "s")" + (st["paused_all"].truthy ? " (ALL PAUSED)" : ""), rows)
    }

    static func components(_ a: Args, _ o: inout Out) throws {
        guard let id = a.pos.first else { return o.set(true, "\(Components.switchable.count) switches", Components.switchRows()) }
        guard a.has("on") != a.has("off") else { return o.set(false, "pass --on or --off") }
        o.set(true, try Components.flip(id, on: a.has("on"), confirmed: a.has("yes")))
    }

    static func control(_ a: Args, _ action: String, _ o: inout Out) throws {
        if action != "cancel", a.has("all") {
            try Projects.pauseAll(action == "pause")
            return o.set(true, "studio \(action)d")
        }
        if let w = try a.int("work") { return o.set(true, "work #\(w): \(try Projects.setWorkState(w, action))") }
        if let p = a["project"] {
            try Projects.setProjectState(p, ["pause": "paused", "resume": "active", "cancel": "cancelled"][action]!)
            return o.set(true, "project \(p) \(["pause": "paused", "resume": "resumed", "cancel": "cancelled"][action]!)")
        }
        o.set(false, action == "cancel" ? "give --project or --work" : "give --project, --work or --all")
    }

    static func folder(_ a: Args, _ o: inout Out) throws {
        if let to = a["moved"] {
            let (what, lines) = try AppFolder.move(a.pos[0], to: to)
            return o.set(true, what, lines)
        }
        guard a.has("shared") != a.has("separate") else { return o.set(false, "pass --shared, --separate or --moved PATH") }
        let (changed, what, lines) = try Sync.setShared(a.pos[0], a.has("shared"))
        o.set(changed || what.contains("already"), what, lines)
    }

    static func factory(_ a: Args, _ o: inout Out) throws {
        guard let slug = a.pos.first else {
            let apps = try DB.q("SELECT slug FROM projects WHERE state!='deleted' ORDER BY slug").compactMap { try DB.project($0["slug"].s) }
            return o.set(true, "\(apps.filter { Factory.mode($0) != .off }.count) of \(apps.count) app(s) have the factory on", apps.map(Factory.headline))
        }
        var mode: Factory.Mode?
        if let m = a["mode"] { mode = Factory.Mode(rawValue: m); guard mode != nil else { throw StudioError.value("--mode takes off, trial or auto") } }
        try Factory.set(slug, mode: mode, label: a["label"], protected: a["protect"].map { $0.components(separatedBy: ",").map(\.trimmed).filter { !$0.isEmpty } })
        if let t = a["take"] {
            guard let n = Int(t.hasPrefix("#") ? String(t.dropFirst()) : t) else { throw StudioError.value("--take needs an issue number") }
            let i = try Factory.read(slug, issue: n), code = i["code"].s
            guard i["who"].s.isEmpty || a["read"] == code else {
                let again = a["read"] != nil
                return o.set(!again, "\(again ? "the text of issue #\(n) is another one now" : i["who"].s). This is all that the agents would get. To start it: studio factory \(slug) --take \(n) --read \(code)",
                             [i["title"].s + "\n\n" + i["text"].s])                          // one row, so that nothing of it is cut
            }
            try Factory.take(slug, issue: n, read: code)
        }
        if a.has("check"), try !Factory.round(slug) { return o.set(false, "the studio is looking at GitHub right now; try again in a moment") }
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        o.set(true, Factory.headline(p), try Factory.lines(p))
    }

    static func board(_ a: Args, _ o: inout Out) throws {
        if let f = a["forget"] { guard let id = Int(f) else { throw StudioError.value("--forget needs a note id") }; try Board.forget(id); o.set(true, "board note \(id) forgotten", []); return }
        var work: Int? = nil
        if let w = a["work"] { guard let n = Int(w) else { throw StudioError.value("--work needs a work id") }; work = n }
        let l = try Board.list(a["project"], work: work)
        o.set(true, "\(l.count) board notes", l.prefix(20).map { "#\($0["id"].int) [\($0["project"].s) #\($0["work_id"].int) \($0["node"].s)] \($0["kind"].s) \($0["file"].s)\($0["lines"].s.isEmpty ? "" : ":" + $0["lines"].s) — \($0["text"].s.cut(140))" })
    }

    static func proof(_ a: Args, _ o: inout Out) throws {
        guard let id = a.pos.first.flatMap({ Int($0) }) else {
            let st = Learn.status()
            return o.set(true, "learned stages (studio proof WORK_ID for a work item)", ["needs: " + st["needs"].dump(), "routing: " + st["routing"].dump(), "adaptive: " + Adaptive.status().dump()])
        }
        let l = try Proof.report(id)
        o.set(l["proven"].truthy, Proof.headline(id, l), Proof.lines(l))
    }

    static func models(_ a: Args, _ o: inout Out) throws {
        let p = a.pos
        switch p.first ?? "" {
        case "":
            let st = Models.state()
            var rows: [String] = []
            for pr in st["providers"].arr {
                rows.append("\(pr["name"].s): " + Models.tiers.map { "\($0)=\(pr["tiers"][$0].s)" }.joined(separator: " "))
                rows.append("  models: \(pr["models"].strings.joined(separator: ", "))")
                rows.append("  effort levels: \(pr["efforts"].strings.joined(separator: ", "))")
            }
            rows.append("token profile: \(st["profile"].str ?? "custom")")
            rows.append("effort by tier: " + Models.tiers.map { "\($0)=\(st["effort"][$0].s)" }.joined(separator: " "))
            for s in st["specialists"].arr {
                let c = ["provider", "model", "effort"].filter { !s[$0].s.isEmpty }.map { "\($0)=\(s[$0].s)" }.joined(separator: " ")
                rows.append("\(s["name"].s): tier \(s["tier"].s)" + (c.isEmpty ? "" : "; chosen: \(c)"))
            }
            o.set(true, "providers, models and effort (change: studio models profile|tier|effort|limit|specialist|work|add|onboard|remove|logout)", rows)
        case "crew":
            guard p.count < 3 else { throw StudioError.value("usage: studio models crew [<specialist>] [--app A] [--os O]") }
            if let app = a["app"], try DB.project(app) == nil { throw StudioError.value("unknown app \(app)") }
            o.set(true, p.count > 1 ? "\(p[1]): where its next run goes, how its runs held up, what it uses" : "who takes the next run of each step, and how their runs held up",
                  try Roster.lines(p.count > 1 ? p[1] : nil, app: a["app"] ?? "", os: a["os"] ?? ""))
        case "tier":
            guard p.count == 4 else { throw StudioError.value("usage: studio models tier <provider> <cheap|standard|deep> <model>") }
            try Models.setTier(p[1], p[2], p[3])
            o.set(true, "\(p[1]) \(p[2]) tier now uses \(p[3])")
        case "effort":
            guard p.count == 3 else { throw StudioError.value("usage: studio models effort <cheap|standard|deep> <level>") }
            try Models.setTierEffort(p[1], p[2])
            o.set(true, "\(p[1]) tier now runs at effort \(p[2])")
        case "profile":
            guard p.count == 2 else { throw StudioError.value("usage: studio models profile <\(Models.profiles.joined(separator: "|"))>") }
            try Models.setProfile(p[1])
            o.set(true, "token profile now \(p[1])", Models.state()["specialists"].arr.map { "\($0["name"].s): tier \($0["tier"].s)" })
        case "limit":
            if p.count == 3 { try Models.setLimit(p[1], Int(p[2]) ?? -1) }
            else if p.count == 4, p[1] == "work", let id = Int(p[2]) { try Models.setWorkBudget(id, p[3] == "default" ? nil : Int(p[3]) ?? -1) }
            else if p.count != 1 { throw StudioError.value("usage: studio models limit [<key> <value> | work <id> <tokens|default>]") }
            o.set(true, "token limits", Models.limitState().arr.map { "\($0["key"].s) = \($0["value"].int) (\($0["unit"].s); \($0["min"].int)...\($0["max"].int))" })
        case "add":
            guard p.count == 3 else { throw StudioError.value("usage: studio models add <provider> <model>") }
            try Models.add(p[1], p[2])
            o.set(true, "\(p[2]) added to the \(p[1]) model list")
        case "onboard":
            guard p.count == 2 else { throw StudioError.value("usage: studio models onboard <claude|codex|gemini>") }
            let s = try Models.onboardAndConnect(p[1]); o.set(true, "\(p[1]) onboarded with local authentication and Studio MCP", [s["message"].s])
        case "add-provider":
            guard p.count == 7 else { throw StudioError.value("usage: studio models add-provider <name> <claude|codex|gemini> <absolute-cli-path> <cheap-model> <standard-model> <deep-model>") }
            _ = try Models.addProvider(p[1], adapter: p[2], bin: p[3], models: Array(p[4...6]))
            o.set(true, "\(p[1]) added with the \(p[2]) local CLI adapter")
        case "remove":
            guard p.count == 2 else { throw StudioError.value("usage: studio models remove <provider>") }
            try Models.removeProviderAndDisconnect(p[1]); o.set(true, "\(p[1]) removed; its local login and run history were kept")
        case "logout":
            guard p.count == 2 else { throw StudioError.value("usage: studio models logout <provider>") }
            try Models.signOutProvider(p[1]); o.set(true, "\(p[1]) signed out and disabled in Studio")
        case "specialist", "work":
            guard p.count == 2 else { throw StudioError.value("usage: studio models \(p[0]) <\(p[0] == "work" ? "id" : "name")> [--provider P] [--model M] [--effort E] | --clear" + (p[0] == "work" ? "" : "  (scope with --app SLUG and/or --os ios|ipados|macos)")) }
            let (pr, m, e) = a.has("clear") ? (nil, nil, nil) : (a["provider"], a["model"], a["effort"])
            if !a.has("clear"), pr == nil, m == nil, e == nil { throw StudioError.value("give --provider, --model, --effort or --clear") }
            if p[0] == "work" {
                guard let id = Int(p[1]) else { throw StudioError.value("work id must be a number") }
                try Models.setWork(id, provider: pr, model: m, effort: e)
            } else { try Models.setSpecialist(p[1], provider: pr, model: m, effort: e, app: a["app"], os: a["os"]) }
            let said = [pr.map { "provider \($0)" }, m.map { "model \($0)" }, e.map { "effort \($0)" }].compactMap { $0 }.joined(separator: ", ")
            o.set(true, "\(p[0]) \(p[1]): " + (said.isEmpty ? "choice cleared (tier defaults apply)" : said))
        default: throw StudioError.value("unknown models command \(p[0]) (crew, tier, effort, specialist, work, add, add-provider, onboard, remove, logout)")
        }
    }

    static let commands = own + Workbench.commands
    private static let own: [Command] = [
        Command(name: "status", usage: "[--project P]", help: "projects, work and pending approvals", pos: 0...0) { a, o in try status(a["project"], &o) },
        Command(name: "usage", usage: "[--refresh] [--pool P] [--stop-at PCT]", help: "Claude and Codex usage by pool; --stop-at 97 fails once a window has that much used: time to bring the work to an end", pos: 0...0) { a, o in
            if a.has("refresh") { _ = try Quota.refresh(force: true) }
            let pools = try Quota.report() + Providers.names().filter { Accounts.mode($0) == .key }.map(Accounts.row)
            let all = pools.filter { r in a["pool"].map { r["pool"].s.hasPrefix($0) } ?? true }, limit = try a.int("stop-at")
            if all.isEmpty { throw StudioError.value("no pool \(a["pool"] ?? ""); there are " + Set(pools.map { $0["pool"].s }).sorted().joined(separator: ", ")) }
            if limit != nil, all.allSatisfy(\.["used_pct"].isNull) { return o.set(false, "nothing says how much is used; studio usage --refresh asks again, studio quota-set enters what you read yourself") }
            let over = all.filter { r in limit.map { !r["used_pct"].isNull && r["used_pct"].dbl >= Double($0) } ?? false }
            let head = over.isEmpty ? "usage by pool (labels say how each number was obtained)" : "stop here: " + over.map { "\($0["pool"].s) \($0["win"].s) \(num($0["used_pct"]))%, resets \(when($0["resets_at"]))" }.joined(separator: "; ")
            o.set(over.isEmpty, head, all.map { r in
                "\(pad(r["pool"].s, 13)) \(pad(r["win"].s, 10)) used \(lpad(num(r["used_pct"]), 5))%  resets \(when(r["resets_at"]))  \(r["label"].s)  \(r["billing"] == "key" ? r["members"].s : r["throttle"].s)"
            })
        },
        Command(name: "quota-set", usage: "<pool> <win> <used_pct> [--resets-at TS]", help: "store a manual usage reading", pos: 3...3) { a, o in
            guard let pct = Double(a.pos[2]) else { throw StudioError.value("used_pct must be a number") }
            try Quota.setManual(a.pos[0], a.pos[1], pct, resetsAt: a["resets-at"].map { Double($0) ?? .nan })
            o.set(true, "manual reading stored for \(a.pos[0]) \(a.pos[1])")
        },
        Command(name: "new", usage: "<name> [--kind app] [--platforms ios,ipados] [--bundle ID] [--parent DIR] [--no-scaffold] [--github private|public]", help: "create a product repo (optionally on GitHub via gh)",
                pos: 1...1) { a, o in
            let p = try Projects.new(a.pos[0], kind: a["kind"] ?? "app", platforms: (a["platforms"] ?? "ios,ipados").split(separator: ",").map(String.init),
                                     bundleId: a["bundle"], parent: a["parent"], scaffold: !a.has("no-scaffold"), github: a["github"])
            let slug = p["slug"].s, id = p["bundle_id"].s, apple = p["platforms"].strings.contains { Projects.apple.contains(Projects.family($0)) }
            o.set(true, "created \(slug) at \(p["workdir"].s)", ["workspace: \(p["workspace"].s)"] + (!apple ? [] : !Projects.isPlaceholder(id) ? ["identifier: \(id)"]
                : ["identifier: \(id) is a placeholder: Apple may refuse it on your own iPhone, and it cannot change after the first upload",
                   "  set yours: studio bundle \(slug) com.yourname.\(id.split(separator: ".").last ?? "app")   for all new apps: studio bundle --prefix com.yourname"]))
        },
        Command(name: "bundle", usage: "[<app> [<id>]] [--prefix P]", help: "the identifier Apple knows each app by: list or change it (before the first upload); --prefix is what new ones start with",
                pos: 0...2) { a, o in
            if let prefix = a["prefix"] {
                guard a.pos.isEmpty else { throw StudioError.value("--prefix is for all new apps; leave the app out") }
                try Projects.setBundlePrefix(prefix)
                return o.set(true, "new apps are called \(prefix).<name>")
            }
            if a.pos.count == 2 {
                let files = try Projects.setBundle(a.pos[0], a.pos[1])
                return o.set(true, "\(a.pos[0]) is \(a.pos[1])", files.isEmpty ? ["no file of the app was changed"] : files.map { "changed \($0)" })
            }
            let apps = try a.pos.isEmpty ? DB.q("SELECT slug, bundle_id FROM projects WHERE state<>'deleted' ORDER BY slug") : [project(a.pos[0])]
            o.set(true, "new apps are called \(Projects.bundlePrefix ?? "com.example (a placeholder; set yours with --prefix com.yourname)").<name>",
                  apps.map { "\($0["slug"].s): \(firstNonEmpty($0["bundle_id"].s, "no identifier"))" + (Projects.isPlaceholder($0["bundle_id"].s) ? " (placeholder)" : "") })
        },
        Command(name: "adopt", usage: "<repo> <name> [--kind app] [--platforms ios,ipados,macos] [--bundle ID] [--base BRANCH] [--check]", help: "adopt an existing repo (worked on in a worktree): its project says what it is for and where the code is; --check only reports",
                pos: 2...2) { a, o in
            if a.has("check") {
                let c = Projects.adoptCheck(a.pos[0], a.pos[1], base: a["base"] ?? "HEAD"), bl = c["blockers"].strings
                o.set(bl.isEmpty, bl.isEmpty ? "safe to adopt \(c["repo"].s) as \(c["slug"].s)" : "cannot adopt yet", bl.map { "blocker: " + $0 } + c["notes"].strings.map { "note: " + $0 })
                return
            }
            let found = Projects.adoptCheck(a.pos[0], a.pos[1], base: a["base"] ?? "HEAD")
            let p = try Projects.adopt(a.pos[0], a.pos[1], kind: a["kind"] ?? "app", platforms: a["platforms"]?.split(separator: ",").map(String.init),
                                       bundleId: a["bundle"] ?? "", base: a["base"] ?? "HEAD")
            o.set(true, "adopted \(p["slug"].s) for \(p["platforms"].strings.compactMap { AppState.platformNames[Projects.family($0)] }.joined(separator: ", ")); "
                  + "studio works in \(p["workdir"].s) (branch studio/\(p["slug"].s))", found["layout"].strings)
        },
        Command(name: "policy", usage: "<project> [--set JSON]", help: "show or merge project policy: checks, write, providers, guidance", pos: 1...1) { a, o in
            var p = try project(a.pos[0])
            if let set = a["set"] {
                guard let add = JSON.parse(set), case .object(let more) = add else { throw StudioError.value("--set must be a JSON object") }
                try DB.x("UPDATE projects SET policy=?, updated=? WHERE slug=?", JSON.object(p["policy"].obj.merging(more) { $1 }).dump(), now(), a.pos[0])
                try DB.audit("project.policy", project: a.pos[0], ["keys": J(more.keys.sorted())])
                if more["providers"] != nil { try Quota.releaseWaits() }                     // one that is allowed now may have room
                p = try project(a.pos[0])
            }
            o.set(true, "policy for \(a.pos[0])", p["policy"].dump(indent: 1).lines)
        },
        Command(name: "suggest", usage: "<project> [--os ios|ipados|macos] [--queue N] [--refresh]",
                help: "where the app stands in its life cycle and the work that moves it forward, best first; --queue N queues suggestion N of the last list; "
                    + "--refresh reads the app's GitHub issues for the next list and waits for them", pos: 1...1) { a, o in
            if a.has("refresh") { let r = try AppState.readIssues(a.pos[0]); return o.set(r.ok, r.what) }
            let r = try AppState.advise(a.pos[0], a["os"] ?? ""), sug = r["suggestions"].arr
            if let q = a["queue"] {
                let s = try AppState.suggestion(q, of: sug, a.pos[0], a["os"] ?? "")
                let res = AppState.enqueue(a.pos[0], s["kind"].s, s["title"].s, os: s["os"].s, details: s["details"].s, start: s["start"].s)
                return o.set(res["ok"].truthy, res["message"].s)
            }
            var rows = r["lifecycle"].arr.map { (AppState.platformNames[$0["os"].s].map { "\($0): " } ?? "") + $0["summary"].s }
            for l in r["lifecycle"].arr { rows += l["attention"].strings.map { "  needs you: \($0)" } }
            if !r["github"].s.isEmpty { rows.append(r["github"].s) }
            try AppState.remember(shown: sug, a.pos[0], a["os"] ?? "")
            rows += sug.enumerated().map { i, s in "\(i + 1). [\(s["kind"].s)\(s["os"].s.isEmpty ? "" : " · \(s["os"].s)")] \(s["title"].s)  (\(s["why"].s))" }
            o.set(true, "\(sug.count) suggestion(s) for \(a.pos[0])", rows)
        },
        Command(name: "enqueue", usage: "<project> <kind> <title> [--payload JSON] [--priority N] [--provider P] [--model M] [--effort E]",
                help: "queue work: product|feature|fix|release|qa, optionally on a chosen provider, model and effort", pos: 3...3) { a, o in
            var payload: [String: JSON] = [:]
            if let pl = a["payload"] {
                guard let v = JSON.parse(pl), case .object(let obj) = v else { throw StudioError.value("--payload must be a JSON object") }
                payload = obj
            }
            for (k, v) in try Models.validated(provider: a["provider"], model: a["model"], effort: a["effort"]) { payload[k] = .string(v) }
            let wid = try Projects.enqueue(a.pos[0], a.pos[1], a.pos[2], payload: .object(payload), priority: try a.int("priority") ?? 0)
            o.set(true, "queued work #\(wid)")
        },
        Command(name: "pause", usage: "--project P | --work N | --all", help: "pause a work item, a project or everything", pos: 0...0) { a, o in try control(a, "pause", &o) },
        Command(name: "resume", usage: "--project P | --work N | --all", help: "resume a work item, a project or everything", pos: 0...0) { a, o in try control(a, "resume", &o) },
        Command(name: "cancel", usage: "--project P | --work N", help: "cancel a work item or a project", pos: 0...0) { a, o in try control(a, "cancel", &o) },
        Command(name: "approve", usage: "<code> [--deny]", help: "answer an approval with its one-time code", pos: 1...1) { a, o in
            do {
                let r = try Approvals.respond(a.pos[0], a.has("deny") ? "deny" : "approve", NSUserName(), channel: "local")
                o.set(true, "\(r["id"].s) \(r["state"].s): \(r["project"].s) \(r["action"].s)" + (try DB.work(r["work_id"].int).map { " (work #\($0["id"].int) is \($0["state"].s))" } ?? ""))
            } catch StudioError.approval(let e) { o.set(false, e) }
        },
        Command(name: "approvals", usage: "[--project P]", help: "pending approvals", pos: 0...0) { a, o in
            let rows = try Approvals.pending(a["project"]).map { "\($0["id"].s) \($0["project"].s) \($0["action"].s) digest \($0["digest"].s.cut(12)): \($0["summary"].s.cut(60))" }
            o.set(true, "\(rows.count) pending (codes are in \(Notify.outboxPath()))", rows)
        },
        Command(name: "workspace", usage: "<project>", help: "write and show the VS Code workspace", pos: 1...1) { a, o in
            let (path, cmd) = try Projects.workspace(a.pos[0])
            o.set(true, path, [cmd.joined(separator: " ")])
        },
        Command(name: "chat", usage: "<project> <claude|codex> [--id ID]", help: "show or set the project's dev chat", pos: 2...2) { a, o in
            guard ["claude", "codex"].contains(a.pos[1]) else { throw StudioError.value("provider must be claude or codex") }
            let c = try Projects.chat(a.pos[0], a.pos[1], sessionId: a["id"])
            o.set(true, "\(a.pos[1]) chat for \(a.pos[0]): \(c["id"].str ?? "none yet")",
                  ["cd \(c["cwd"].s)"] + ["new", "resume", "vscode", "start", "note"].filter { !c[$0].isNull }.map { k in
                      "\(k): " + (c[k].str ?? c[k].strings.joined(separator: " "))
                  })
        },
        Command(name: "run", usage: "[--drain [--wait-quota]] [--ticks N]", help: "one scheduling round in the foreground (--drain: until nothing is runnable; --wait-quota: until nothing is left, also stay for quota waits and retries)", pos: 0...0) { a, o in
            let s = Scheduler()
            try s.lock()
            defer { s.unlock() }
            try s.recover()
            try? Updates.note()
            if a.has("drain") {
                try DB.audit("scheduler.start", ["wait_quota": .bool(a.has("wait-quota"))])
                let why = try s.drain(maxTicks: try a.int("ticks"), waitQuota: a.has("wait-quota"))
                try DB.audit("scheduler.exit", ["why": J(why), "waiting_quota": .int(try Scheduler.quotaWaiting()), "runnable": .int(try Decide.runnable())])
            } else { try s.tick(wait: true) }
            try Notify.popup()                                   // the run may have ended in a waiting state
            try status(nil, &o)
        },
        Command(name: "serve", usage: "", help: "run the scheduler service loop", pos: 0...0) { _, o in
            try? Updates.note()
            try Scheduler().loop()
            o.set(true, "scheduler stopped")
        },
        Command(name: "notify-setup", usage: "<ntfy|imessage> [--to X] [--topic T] [--server URL] [--off]", help: "turn a phone push channel on or off",
                pos: 1...1) { a, o in
            let ch = a.pos[0], how: [String], cur = Notify.channels()
            guard Notify.push.contains(ch) else { throw StudioError.value("channel must be ntfy or imessage") }
            if a.has("off") {
                try Config.set("notify.channels", J(cur.filter { $0 != ch }))
                return o.set(true, "\(ch) push off")
            }
            switch ch {
            case "ntfy":
                if let s = a["server"] { try Config.set("notify.ntfy.server", J(s)) }
                let topic = firstNonEmpty(a["topic"] ?? "", Config.get("notify.ntfy.topic").s, "studio-" + randomHex(14))
                try Config.set("notify.ntfy.topic", J(topic))
                how = ["1. Install the ntfy app on the phone and allow notifications.", "2. Subscribe to topic: \(topic)",
                       "   server: \(Config.get("notify.ntfy.server").s)", "3. Run `studio notify-test`.",
                       "The topic name is the only access control on a public server: keep it private. Approval codes are never pushed."]
            default:
                let to = firstNonEmpty(a["to"] ?? "", Config.get("notify.imessage.to").s)
                guard !to.isEmpty else { return o.set(false, "imessage needs --to PHONE_OR_APPLE_ID") }
                try Config.set("notify.imessage.to", J(to))
                how = ["1. Run `studio notify-test`; macOS asks once to let this terminal control Messages: allow it.",
                       "A message you send to your own Apple ID may arrive without a banner; a second number or address is more reliable."]
            }
            try Config.set("notify.channels", J(cur + (cur.contains(ch) ? [] : [ch])))
            o.set(true, "\(ch) push on; channels: \(Notify.channels().joined(separator: ", "))", how)
        },
        Command(name: "notify-test", usage: "", help: "send a test push to the phone", pos: 0...0) { _, o in
            let push = Notify.channels().filter { Notify.push.contains($0) }
            if push.isEmpty { return o.set(false, "no phone push channel is on (run `studio notify-setup ntfy` or `notify-setup imessage --to …`)") }
            let row: JSON = ["id": 0, "project": nil, "subject": "Test notification", "urgency": "blocking",
                             "body": "If you can read this on your phone, studio push works. Nothing needs you."]
            var rows: [String] = [], ok = true
            for c in push {
                do {
                    try Notify.pusher(c, row)
                    rows.append("\(c): sent")
                } catch {
                    ok = false
                    rows.append("\(c): FAILED: \("\(error)".cut(150))")
                }
            }
            o.set(ok, "push test", rows)
        },
        Command(name: "platforms", usage: "<project> [--set ios,macos]", help: "show or choose the OSes a project builds for", pos: 1...1) { a, o in
            var cur = try project(a.pos[0])["platforms"].strings
            if let set = a["set"] { cur = try Projects.setPlatforms(a.pos[0], Set(set.split(separator: ",").map { String($0).trimmed })) }
            o.set(true, "\(a.pos[0]) builds for: \(cur.joined(separator: ", "))")
        },
        Command(name: "models", usage: "[crew [<specialist>] | tier … | specialist … | limit … | add-provider <name> <adapter> <path> <cheap> <standard> <deep> | onboard <provider> | remove|logout <provider>] [--provider P] [--model M] [--effort E] [--clear] [--app SLUG] [--os ios|ipados|macos]",
                help: "show or choose providers, models and effort (per tier, specialist or work item)", pos: 0...7) { a, o in try models(a, &o) },
        Command(name: "ui", usage: "", help: "open the Studio app: status, what waits for you and why, a button per choice", pos: 0...0) { _, o in
            guard let app = AppBundle.any() else { return o.set(false, "the Studio app is not built yet: run studio/app/build_app.sh") }
            var e = environment()
            e["GAME_STUDIO_HOME"] = Config.gsHome()
            o.set(Sh.detach(["/usr/bin/open", app], env: e), "opening \(app)")
        },
        Command(name: "update", usage: "[--install]", help: "is there a newer version of the app; --install puts it in place and keeps the one before it. For the signed download: a build from source is updated with git",
                pos: 0...0) { a, o in
            let found = try AppUpdate.check()
            o.set(true, found)
            if a.has("install"), AppUpdate.offer() != nil { o.set(true, try AppUpdate.install(), ["What is open, the window or the phone service, goes on with the old version until it is started again."]) }
        },
        Command(name: "decide", usage: "[--dialogs]", help: "answer what the studio waits on (in the app, or with --dialogs one dialog per item)", pos: 0...0) { a, o in
            if !a.has("dialogs"), let app = AppBundle.any() {
                var e = environment()
                e["GAME_STUDIO_HOME"] = Config.gsHome()
                return o.set(Sh.detach(["/usr/bin/open", app], env: e), "opening the Studio app to decide")
            }
            let res = try Decide.run()
            o.set(true, "\(res.count) decision(s)", res.filter { !$0.isEmpty })
        },
        Command(name: "waiting", usage: "[--popup] [--auto on|off]", help: "what the studio waits on and why; --popup shows it now", pos: 0...0) { a, o in
            if let auto = a["auto"] {
                guard ["on", "off"].contains(auto) else { throw StudioError.value("--auto must be on or off") }
                try Config.set("notify.popup", .bool(auto == "on"))
            }
            let items = try Notify.waiting()
            if a.has("popup") { try Notify.popup(force: true) }
            o.set(true, "waiting on \(items.count) item(s); automatic pop-up \(Config.get("notify.popup").truthy ? "on" : "off")",
                  [try Decide.statusLine()] + items.flatMap { $0["line"].s.lines })
        },
        Command(name: "notify-flush", usage: "", help: "send batched notifications now", pos: 0...0) { _, o in
            o.set(true, "\(try Notify.flush(force: true)) notifications sent in a digest")
        },
        Command(name: "audit-verify", usage: "", help: "verify the audit hash chain", pos: 0...0) { _, o in
            let r = try DB.auditVerify()
            o.set(r.ok, "audit chain \(r.ok ? "intact" : "BROKEN at seq \(r.bad ?? 0)") (\(r.rows) rows verified)")
        },
        Command(name: "audit-export", usage: "FILE [--all]",
                help: "add the audit entries that FILE does not have yet, as JSON lines for a log collector (--all: from the first one, for an empty file)", pos: 1...1) { a, o in
            let n = try AuditLog.export(to: Workbench.whole(a.pos[0]), all: a.has("all"))
            o.set(true, "\(n) new audit \(n == 1 ? "entry" : "entries") in \(a.pos[0])")
        },
        Command(name: "managed", usage: "[--example FILE]",
                help: "the settings that your organisation fixed for this Mac; --example writes a configuration profile with every rule, for your device management", pos: 0...0) { a, o in
            if let f = a["example"] {
                let path = Workbench.whole(f)
                guard !Files.exists(path) else { throw StudioError.value("\(path) is there already") }
                try Files.write(path, Managed.example())
                return o.set(true, "wrote \(path): take out what you do not want to fix, then send it with your device management")
            }
            if let why = Managed.policy().trouble { throw StudioError.value(why) }
            let rows = Managed.rows(), unknown = Managed.unknown()
            o.set(unknown.isEmpty, rows.isEmpty ? "no organisation manages the settings on this Mac" : "your organisation manages \(rows.count) \(rows.count == 1 ? "setting" : "settings")",
                  rows.map { "\($0.name): \($0.value.dump())" + (unknown.contains($0.name) ? " · Azarga does not know this name" : "") })
        },
        Command(name: "rag", usage: "[--scope S] [--query Q] [--keyword] [--add URL]", help: "refresh the index (and embed new passages), search a scope (--keyword skips semantic ranking), or add a page of an approved site to the shared sources", pos: 0...0) { a, o in
            if let url = a["add"] {
                let result = try Rag.ingestURL(url), added = !result.hasPrefix("excluded")
                return o.set(added, "\(url): \(result)", added ? [] : ["approved sites (rag.approved_domains): " + Config.get("rag.approved_domains").strings.joined(separator: ", ")])
            }
            if let q = a["query"] {
                guard let scope = a["scope"] else { return o.set(false, "--query needs --scope (project:<slug> or shared)") }
                if scope.hasPrefix("project:") { _ = try project(String(scope.dropFirst("project:".count))) }
                return o.set(true, q + (Embed.current == nil ? " (keyword only: no embedding model installed)" : ""), try Rag.search(scope, q, semantic: !a.has("keyword")).map {
                    "\($0["source"].s) (\($0["kind"].s), rev \(firstNonEmpty($0["revision"].s, "-"))\($0["similarity"].truthy ? ", similarity \($0["similarity"].dbl)" : "")): \(J($0["text"].s.cut(100)).dump())"
                })
            }
            let r = try Rag.refresh(a["scope"]).obj.sorted { $0.key < $1.key }, left = r.filter { $0.value["skipped"].truthy }.count
            o.set(left == 0, left == 0 ? "refreshed" : "refreshed, but the files of \(left) app\(left == 1 ? "" : "s") cannot be read",
                  r.map { "\($0.key): \($0.value["skipped"].str ?? ($0.value.isNull ? "unchanged" : $0.value.dump()))" })
        },
        Command(name: "guide", usage: "[topic…] [--refresh]", help: "what the studio can do: no topic lists capabilities, a topic searches the guide and manuals; --refresh re-indexes the guide", pos: 0...12) { a, o in
            if a.has("refresh") { let r = try Guide.sync(force: true); return o.set(true, "guide indexed: \(r["documents"].int) documents, \(r["passages"].int) passages") }
            let d = Guide.drift(), lines = Guide.answer(a.pos.joined(separator: " ")).components(separatedBy: "\n")
            o.set(lines[0].hasPrefix("OK") && d.missing.isEmpty, String(lines[0].drop { $0 != " " }.dropFirst()) + (d.missing.isEmpty ? "" : " (not in the guide: \(d.missing.joined(separator: ", ")))"), Array(lines.dropFirst()))
        },
        Command(name: "doctor", usage: "", help: "readiness checks without provider calls", pos: 0...0) { _, o in
            Setup.invalidate()
            _ = Setup.report(wait: true)
            let setup = Setup.verdict()
            var ok = setup.ok, rows = ["claude", "codex", "code", "git"].map { b in "bin \(b): \(firstNonEmpty(Config.findBin(b), "MISSING"))" }
            let chain = try DB.auditVerify()
            rows.append("audit chain: \(chain.ok ? "ok" : "BROKEN") (\(chain.rows) rows)")
            ok = ok && chain.ok
            rows.append("vscode: \(VSCodeBridge.report(ping: true)["head"].s)")
            rows.append("providers: \(Providers.names().joined(separator: ", ")); paid API authorized: \(Config.get("paid_api.authorized").truthy)")
            rows.append("notify channels: \(Notify.channels().joined(separator: ", ")); release default: prepare (dry-run)")
            let builtIns = Config.get("agent_tools.provider_tools").strings
            rows.append("agent tools: \(builtIns.isEmpty ? "Studio files, terminal and web" : "provider built-ins kept for \(builtIns.joined(separator: ", "))"); terminal sandbox: "
                        + "\(Seatbelt.available ? "on" : "OFF"), network \(Config.get("terminal.network").truthy ? "allowed" : "blocked")")
            rows.append("home: \(Config.home())")
            if let damage = Config.damage() {
                rows.append("settings: \(damage)")
                ok = false
            }
            for (slug, line, active) in try AppFolder.report() {
                rows.append("app \(slug): \(line)")
                ok = ok && !active
            }
            let unnamed = try DB.q("SELECT slug, platforms FROM projects WHERE state='active' AND bundle_id LIKE 'com.example.%' ORDER BY slug")
                .filter { (JSON.parse($0["platforms"].s) ?? []).strings.contains { Projects.apple.contains(Projects.family($0)) } }.map { $0["slug"].s }
            if !unnamed.isEmpty {
                rows.append("app identifier: \(unnamed.prefix(5).joined(separator: ", ")) still \(unnamed.count == 1 ? "has" : "have") the placeholder com.example.… → studio bundle APP ID, before the first upload")
            }
            rows += Setup.missingLines()
            o.set(ok, "doctor (no provider calls)" + (setup.note.isEmpty || ok != setup.ok ? "" : ": \(setup.note)"), rows)
        },
        Command(name: "apple", usage: "connect --issuer ID [--key AuthKey_X.p8] [--key-id ID] [--team TEAMID] | status | disconnect",
                help: "sign in to App Store Connect with an API key (verified with Apple, then used for uploads)", pos: 1...1) { a, o in
            switch a.pos[0] {
            case "connect":
                guard let issuer = a["issuer"] else { throw StudioError.value("connect needs --issuer ID (App Store Connect > Users and Access > Integrations)") }
                let r = try ASC.connect(key: a["key"], keyId: a["key-id"], issuer: issuer, team: a["team"])
                o.set(true, "Apple account connected: key \(r["key_id"].s), team \(r["team_id"].s.isEmpty ? "unknown (add --team TEAMID)" : r["team_id"].s)",
                      ["key stored at \(r["key_path"].s) (owner-only)", "\(r["apps"].arr.count) app(s) visible to this key:"]
                      + r["apps"].arr.prefix(15).map { "  \($0["name"].s) (\($0["bundle_id"].s))" }
                      + ["Studio releases remain dry runs; automatic TestFlight upload is deferred for later validation"])
            case "status":
                guard let c = ASC.credentials() else { return o.set(false, "Apple account not connected", ["run: studio apple connect --issuer ID"]) }
                let apps = try ASC.get("/v1/apps?limit=200&fields%5Bapps%5D=name,bundleId", c)["data"].arr
                let rd = try Apple.readiness()
                o.set(true, "Apple account connected: key \(c.keyId), team \(c.team.isEmpty ? "unknown" : c.team)",
                      ["Apple accepted the key; \(apps.count) app(s) visible", "signing identities: \(rd["signing_identities"].strings.joined(separator: ", "))",
                       "iOS Simulator: " + rd["simulator"]["state"].s + " - " + rd["simulator"]["detail"].s,
                       "Studio automatic upload: disabled (dry run; deferred for later validation)"])
            case "disconnect":
                try ASC.disconnect()
                o.set(true, "Apple account disconnected", ["the key file stays on disk; revoke it in App Store Connect to disable it"])
            default: throw StudioError.value("unknown apple command \(a.pos[0]) (connect, status, disconnect)")
            }
        },
        Command(name: "device-check", usage: "<project> [--device NAME]", help: "tests, iOS compile and install+launch on connected devices", pos: 1...1) { a, o in
            let slug = a.pos[0], p = try project(slug)
            var rows = ["commit \(Git.head(p["workdir"].s))"], ok = true
            for (plat, act) in [(Workflow.runsOnMac(p) ? "macos" : "ios-sim", "test"), ("ios-build", "build")] {
                let r = try Apple.xcode(slug, nil, plat, act)
                rows.append("\(plat) \(act): \(r["result"].s) - \(r["summary"].s.cut(80))")
                ok = ok && r["result"].s == "pass"
            }
            for d in try Apple.devices() {
                if let want = a["device"], want != d["name"].s, want != d["udid"].s { continue }
                if !d["available"].truthy {
                    rows.append("\(d["name"].s): not available (\(d["state"].s)) - connect and unlock it")
                    continue
                }
                let b = try Apple.xcode(slug, nil, "ios-device", "build", device: d)
                let r = b["result"].s == "pass" ? try Apple.installLaunch(slug, nil, d) : b
                rows.append("\(d["name"].s) (\(d["os"].s)): \(r["result"].s) - \(r["summary"].description.cut(90))")
            }
            o.set(ok, "device-check \(slug)", rows)
        },
        Command(name: "soak", usage: "[--seconds 60] [--projects 3] [--seed 0]", help: "fault-injection soak on the simulator (scratch GAME_STUDIO_HOME only)",
                pos: 0...0) { a, o in
            let r = try Soak.run(seconds: a["seconds"].flatMap(Double.init) ?? 60, projects: try a.int("projects") ?? 3, seed: try a.int("seed") ?? 0)
            let detail: JSON = ["work": r["work"], "faults": r["faults"], "invariants": r["invariants"]]
            o.set(r["ok"].truthy, "soak \(num(r["seconds"]))s, \(r["rounds"].int) rounds, \(r["restarts"].int) restarts", detail.dump(indent: 1).lines)
        },
        Command(name: "mcp", usage: "--role R --project P [--work N]", help: "MCP server for agents (stdio); not for interactive use", pos: 0...0) { a, o in
            if a["role"] == "owner" {                                // chat apps: the owner's tools, no project
                OwnerMCP(actor: env("STUDIO_ACTOR") ?? "chat").serve()
                o.head = ""
                return
            }
            guard let role = a["role"], let proj = a["project"] else { throw StudioError.value("mcp needs --role and --project (or --role owner)") }
            try MCPServer(role: role, project: proj, workId: try a.int("work"), actor: env("STUDIO_ACTOR") ?? "agent:\(role)").serve()
            o.head = ""                                          // stdout belongs to the protocol: print nothing
        },
        Command(name: "connections", usage: "[check [ID] | repair ID | on ID | off ID | key PROVIDER | plan PROVIDER | forget PROVIDER | limit PROVIDER AMOUNT] [--url GATEWAY|none] [--limit AMOUNT]",
                help: "what the studio is connected to and whether it works; `key` pays a provider's runs with your API key (asked for, or from a pipe)", pos: 0...3) { a, o in
            let r = try Connections.command(a.pos, url: a["url"], limit: a["limit"]) {
                if isatty(0) != 0 {                              // not getpass, which cuts a key after 128 characters
                    var typed = [CChar](repeating: 0, count: 4200)
                    return readpassphrase("API key (not shown): ", &typed, typed.count, 0) == nil ? "" : String(cString: typed)
                }
                return readLine() ?? ""
            }
            o.set(r.ok, r.head, r.rows)
        },
        Command(name: "connect", usage: "[claude-desktop|claude-code|codex|xcode|vscode|gemini|cursor|copilot|opencode|…|all] [--remove]",
                help: "attach the studio to Claude, Codex, Xcode and VS Code chats (owner MCP tools; release approvals stay with you on the Mac)", pos: 0...1) { a, o in
            let exe = env("STUDIO_BIN") ?? ((try? FileManager.default.destinationOfSymbolicLink(atPath: "/opt/homebrew/bin/studio")).map { _ in "/opt/homebrew/bin/studio" }
                ?? CommandLine.arguments[0])
            let lines = OwnerMCP.connect(a.pos.first ?? "all", remove: a.has("remove"), studio: exe), bad = lines.filter { $0.hasPrefix("FAIL") }.count
            let done = a.has("remove") ? "detached from" : "attached to"
            o.set(bad == 0, bad == 0 ? "studio \(done) chat apps" : "studio could not be \(done) \(bad) of \(lines.count) chat app\(lines.count == 1 ? "" : "s")", lines)
        },
        Command(name: "prefs", usage: "[--project P] [--set KEY --value V] [--all]", help: "owner preferences added to every specialist prompt; --set saves one (no --project = every app, empty --value removes it)", pos: 0...0) { a, o in
            if let k = a["set"] { try Prefs.set(a["project"] ?? "", k, a["value"] ?? ""); o.set(true, "preference \(k) \((a["value"] ?? "").isEmpty ? "removed" : "saved")", []); return }
            let l = try Prefs.list(a.has("all") ? nil : a["project"] ?? "")
            o.set(true, "\(l.count) preferences", l.map { "[\(firstNonEmpty($0["project"].s, "every app"))] \($0["key"].s): \($0["value"].s.cut(160))" })
        },
        Command(name: "proof", usage: "[WORK_ID]", help: "a work item's proof ledger: per acceptance criterion what evidence it needs, what proves it, what is missing or failed; no id = the learned stages' status", pos: 0...1) { a, o in try proof(a, &o) },
        Command(name: "lessons", usage: "[--project P] [--forget ID]", help: "lessons saved from fixed failures (added to later build/debug/qa prompts); --forget removes one", pos: 0...0) { a, o in
            if let f = a["forget"] { guard let id = Int(f) else { throw StudioError.value("--forget needs a lesson id") }; try Lessons.forget(id); o.set(true, "lesson \(id) forgotten", []); return }
            let l = try Lessons.list(a["project"])
            o.set(true, "\(l.count) lessons", l.prefix(20).map { "#\($0["id"].int) [\($0["project"].s)] \($0["text"].s.replacingOccurrences(of: "\n", with: " ").cut(160))" })
        },
        Command(name: "board", usage: "[--project P] [--work N] [--forget ID]", help: "notes agents left for later agents (file map, ruled-out causes), shown while the file is unchanged; --forget removes one", pos: 0...0) { a, o in try board(a, &o) },
        Command(name: "trace", usage: "WORK_ID", help: "span tree of a work item: steps, agent calls, tool calls with durations, tokens, cost, errors", pos: 1...1) { a, o in
            guard let w = Int(a.pos[0]) else { throw StudioError.value("usage: studio trace WORK_ID") }
            guard try DB.work(w) != nil else { return o.set(false, "no work #\(w)") }
            let t = try Spans.tree(w)
            o.set(true, "\(t.count) spans for work \(w)", t)
        },
        Command(name: "dump", usage: "[WORK_ID]", help: "debug bundle for an outside AI agent: triage, redacted database snapshot, logs, traces, environment, replay.sh", pos: 0...1) { a, o in try dump(a, &o) },
        Command(name: "diag", usage: "triage | patterns | brief PATTERN | handled PATTERN WHY | expected PATTERN WHY | time | schema | sql QUERY | logs | log FILE [--line N] | grep FILE PATTERN | trace WORK_ID | diagnose WORK_ID | disk [--offset N]",
                help: "live read-only diagnostics of the studio, secrets redacted (owner tool studio_diagnostics)", pos: 1...200) { a, o in try diag(a, &o) },
        Command(name: "bench", usage: "start PROJECT TASK --mode studio|single [--provider P] | report | mark RUN held|broke | tasks",
                help: "studio pipeline vs one agent with the same tools on fixed tasks: tokens, wall time, owner actions, held on device", pos: 1...3) { a, o in try bench(a, &o) },
        Command(name: "replay", usage: "BUNDLE WORK_ID [--from-start] [--ticks N]", help: "rerun a work item from a debug bundle on the Sim provider in a new scratch GAME_STUDIO_HOME (the bundle's replay.sh sets it)", pos: 2...2) { a, o in try replay(a, &o) },
        Command(name: "runs", usage: "[--days N] [--project P]", help: "run health per step: failure rate, retries, provider switches, tokens, cost", pos: 0...0) { a, o in
            let d = try Spans.stats(days: Double(a["days"] ?? "7") ?? 7, project: a["project"])
            let lines = d["steps"].arr.prefix(20).map { s in "\(s["step"].s): runs=\(s["runs"].int) fail=\(s["failures"].int) retry=\(s["retries"].int) in=\(s["input"].int) cached=\(s["cached"].int) out=\(s["output"].int) $\(s["cost_usd"].dbl) avg=\(s["avg_s"].int)s" }
            o.set(true, "\(d["works"].int) works, \(d["step_runs"].int) steps, \(d["failure_rate"].dbl)% failed, \(d["retries"].int) retries, \(d["provider_switches"].int) provider switches, \(num(d["item_min"])) min per item (median), \(num(d["tests_pct"]))% of the time in tests", Array(lines))
        },
        Command(name: "components", usage: "[<id> --on|--off [--yes]]",
                help: "list the component switches, or turn one on or off (--yes to turn off a risky one, like the terminal sandbox)",
                pos: 0...1) { a, o in try components(a, &o) },
        Command(name: "folder", usage: "<app> --shared|--separate|--moved PATH",
                help: "where the studio works: your own folder and branch (shared) or a private worktree on studio/<app> (separate); --moved: the app's folder is now at PATH",
                pos: 1...1) { a, o in try folder(a, &o) },
        Command(name: "sync", usage: "<app> [--status|--combine|--deliver|--save|--discard|--reset|--undo]",
                help: "bring the studio branch up to date with the owner's base branch (backup kept; merge aborts on conflict)", pos: 1...1) { a, o in
            if a.has("status") { let s = try Sync.status(a.pos[0]); return o.set(true, "sync status", [s.dump()]) }
            if a.has("combine") { let (c, what, lines) = try Sync.combine(a.pos[0]); return o.set(c || what.contains("already"), what, lines) }
            let (changed, what, lines) = try Sync.run(a.pos[0], a.has("undo") ? .undo : a.has("save") ? .save : a.has("discard") ? .discard : a.has("reset") ? .reset : a.has("deliver") ? .deliver : .merge)
            o.set(changed || what.contains("up to date") || what.contains("nothing to sync"), what, lines)
        },
        Command(name: "factory", usage: "[APP] [--mode off|trial|auto] [--label L] [--protect GLOB,GLOB] [--take ISSUE] [--read CODE] [--check]",
                help: "GitHub issues with the app's label become pull requests; trial: you merge them, auto: the studio merges what holds up; --protect: files that need you in every mode; --take: start one issue by number; it shows a stranger's issue first, and --read is your word that you have read it; --check: look at GitHub now",
                pos: 0...1) { a, o in try factory(a, &o) },
        Command(name: "restore", usage: "save [REPO] [--note TEXT] [--push] [--no-app] | list | back NAME [--no-code] [--no-app] [--data]",
                help: "restore points: repo (incl. uncommitted files) as tag restore/NAME + installed app + studio data; back saves the current state first", pos: 1...2) { a, o in
            switch a.pos[0] {
            case "save":
                let m = try Restore.save(repo: a.pos.count == 2 ? a.pos[1] : FileManager.default.currentDirectoryPath, note: a["note"] ?? "", push: a.has("push"), withApp: !a.has("no-app"))
                o.set(m["push_error"].isNull, "restore point \(m["name"].s) saved (\(m["saved"].strings.joined(separator: ", ")))" + (m["push_error"].isNull ? "" : ", but not pushed: \(m["push_error"].s)"),
                      ["tag \(m["tag"].s) in \(m["repo"].s)" + (m["pushed"].truthy ? " (pushed to origin)" : ""), "undo later: studio restore back \(m["name"].s)"])
            case "list":
                let l = Restore.list()
                o.set(true, "\(l.count) restore points", l.map { "\($0["name"].s) \($0["auto"].truthy ? "auto " : "")[\($0["saved"].strings.joined(separator: ","))] \($0["repo"].s.components(separatedBy: "/").last ?? "") \($0["head"].s) \($0["note"].s.cut(50))" })
            case "back":
                guard a.pos.count == 2 else { throw StudioError.value("usage: studio restore back NAME") }
                let (_, lines) = try Restore.restore(a.pos[1], code: !a.has("no-code"), app: !a.has("no-app"), data: a.has("data"))
                o.set(true, "restored \(a.pos[1])", lines)
            default: throw StudioError.value("unknown restore command \(a.pos[0]) (save, list, back)")
            }
        },
        Command(name: "vscode-ext", usage: "[status|install|remove|reload] [--window PID]",
                help: "the Azarga MCP extension (VS Code language tools for the studio and VS Code chat): report it, install or update it, remove it, reload windows", pos: 0...1) { a, o in
            let (head, lines) = try VSCodeBridge.manage(a.pos.first ?? "install", window: try a.int("window"))
            o.set(true, head, lines)
        },
        Command(name: "security", usage: "[--verify]",
                help: "security checkup: data permissions, remote access, agent permissions; --verify also recomputes the audit chain", pos: 0...0) { a, o in
            Security.hardenHome()
            let rows = Security.checkup(verifyAudit: a.has("verify"))
            let open = rows.filter { $0["state"].s != "ok" }
            o.set(!rows.contains { $0["state"].s == "bad" }, open.isEmpty ? "all \(rows.count) checks pass" : "\(open.count) of \(rows.count) checks need a look",
                  rows.map { "[\($0["state"].s)] \($0["title"].s): \($0["detail"].s)" })
        },
        Command(name: "privacy", usage: "[--stop | --resume | --purge] [--session-minutes 0|15|60|480] [--keep-days N] [--protect BUNDLE_ID] [--unprotect BUNDLE_ID]",
                help: "screen privacy: who is using the screen, stop it, auto-off time for desktop control, desktop screenshot retention, protected apps", pos: 0...0) { a, o in
            if a.has("stop") { try Privacy.stop() }
            if a.has("resume") { Privacy.resume() }
            if let n = try a.int("session-minutes") { try Privacy.setSessionMinutes(n) }
            if let n = try a.int("keep-days") { try Privacy.setKeepDays(n) }
            if let id = a["protect"] { try Privacy.protect(id, true) }
            if let id = a["unprotect"] { try Privacy.protect(id, false) }
            let purged = a.has("purge") ? Privacy.purgeScreenshots(all: true) : nil
            let s = Privacy.state(), mins = s["session_minutes"].int, keep = s["keep_days"].int
            o.set(true, a.has("stop") ? "screen access stopped" : purged.map { "\($0) desktop screenshots deleted" } ?? (s["session"].isNull ? "screen not in use" : "screen in use by \(s["session"]["who"].s)"), [
                "desktop control: " + (s["desktop"].truthy ? "on" + (s["desktop_expires"].optDbl.map { ", turns off at \(fmtTime($0, "HH:mm"))" } ?? ", no time limit") : "off"),
                "auto-off: " + (mins == 0 ? "never" : "\(mins) minutes after it is enabled"),
                "desktop screenshots: \(s["screenshots"].int) on disk, " + (keep <= 0 ? "deleted after use" : "kept \(keep) \(keep == 1 ? "day" : "days")"),
                "protected apps: " + s["protected_apps"].strings.joined(separator: ", "),
            ] + (s["stopped_until"].optDbl.map { ["app driving paused until \(fmtTime($0, "HH:mm")) (--resume lifts it)"] } ?? []))
        },
        Command(name: "screen-indicator", usage: "", help: "internal: the screen-in-use frame and Stop button, started automatically", pos: 0...0) { _, _ in
            ScreenIndicator.run()
        },
        Command(name: "remote", usage: "start [--port N] [--tunnel NAME --hostname HOST] | stop | status | revoke [CLIENT_ID|--all]",
                help: "remote access for ChatGPT: Cloudflare tunnel + OAuth sign-in confirmed with a code from the Mac app", pos: 1...2) { a, o in
            switch a.pos[0] {
            case "start":
                guard let port = UInt16(exactly: try a.int("port") ?? Int(Remote.defaultPort)), port > 0 else { throw StudioError.value("--port must be 1 to 65535") }
                o.head = ""
                try Remote.run(port: port, tunnel: a["tunnel"], hostname: a["hostname"]) { line in
                    print(line)
                    fflush(stdout)
                }
            case "stop": o.set(true, try Remote.stop() ? "remote access stopping" : "remote access was not running")
            case "status":
                let st = try Remote.status()
                o.set(true, st["running"].truthy ? "remote access on: \(st["mcp_url"].s.isEmpty ? "waiting for the tunnel address" : st["mcp_url"].s)" : "remote access off",
                      (st["ended"].s.isEmpty ? [] : ["it stopped: \(st["ended"].s)"])
                      + (st["agent_card_url"].s.isEmpty ? [] : ["A2A agent card: \(st["agent_card_url"].s)"])
                      + st["pending"].arr.map { "sign-in code \($0["code"].s) for \($0["client"].s)" }
                      + st["clients"].arr.map { "client \($0["id"].s) \($0["name"].s)\($0["signed_in"].truthy ? " (signed in)" : "")" })
            case "revoke":
                guard a.has("all") || a.pos.count == 2 else { throw StudioError.value("give a client id or --all") }
                try Remote.revoke(a.has("all") ? nil : a.pos[1])
                o.set(true, a.has("all") ? "all remote clients revoked" : "client \(a.pos[1]) revoked")
            default: throw StudioError.value("unknown remote command \(a.pos[0]) (start, stop, status, revoke)")
            }
        },
        Command(name: "agent", usage: "ask TEXT [--new] [--provider P] | history | reset | provider P | effort LEVEL|default | direct on|off",
                help: "the studio agent: knows the whole studio and acts only through its owner tools; direct on lets it do the work itself", pos: 1...2) { a, o in
            switch a.pos[0] {
            case "ask":
                guard a.pos.count == 2 else { throw StudioError.value("usage: studio agent ask \"question\"") }
                let r = try StudioAgent.ask(a.pos[1], provider: a["provider"], fresh: a.has("new"))
                o.set(true, "answered by \(r["provider"].s)", r["reply"].s.components(separatedBy: "\n"))
            case "history":
                let rows: [String] = StudioAgent.status()["history"].arr.map { h in h["role"].s + ": " + h["text"].s.cut(200) }
                o.set(true, "app conversation", rows)
            case "reset": StudioAgent.reset(); o.set(true, "started a fresh conversation")
            case "provider":
                guard a.pos.count == 2 else { throw StudioError.value("usage: studio agent provider auto|PROVIDER|PROVIDER:MODEL") }
                try StudioAgent.setProvider(a.pos[1]); o.set(true, "studio agent answers with \(a.pos[1])")
            case "effort":
                guard a.pos.count == 2 else { throw StudioError.value("usage: studio agent effort LEVEL|default") }
                try StudioAgent.setEffort(a.pos[1]); o.set(true, "studio agent effort is \(a.pos[1])")
            case "direct":
                guard a.pos.count == 2, ["on", "off"].contains(a.pos[1]) else { throw StudioError.value("usage: studio agent direct on|off") }
                try StudioAgent.setDirect(a.pos[1] == "on")
                o.set(true, a.pos[1] == "on" ? "studio agent works directly in app repositories" : "studio agent queues work items")
            default: throw StudioError.value("unknown agent command \(a.pos[0])")
            }
        },
        Command(name: "phone", usage: "setup [--provider P] | start | stop | status | pair | unpair | provider P | ask TEXT | run",
                help: "phone chat over Telegram with no tunnel (outgoing requests only); setup reads the BotFather token from stdin", pos: 1...2) { a, o in
            switch a.pos[0] {
            case "setup":
                try? FileHandle.standardError.write(contentsOf: Data("Paste the BotFather token, then Enter: ".utf8))
                let (bot, code) = try ChatBot.setup(token: readLine(strippingNewline: true) ?? "")
                if let p = a["provider"] { try ChatBot.setProvider(p) }
                o.set(true, "bot @\(bot) ready", ["In Telegram open https://t.me/\(bot) and send:  /pair \(code)   (valid 15 minutes)",
                                                  "Then run `studio phone start` (or use the app's Phone chat page)."])
            case "start": o.set(true, try ChatBot.start())
            case "stop": o.set(true, ChatBot.stop())
            case "pair":
                let c = try ChatBot.newPairing()
                o.set(true, "send /pair \(c) to @\(ChatBot.load()["bot"].s) within 15 minutes (replaces the current pairing)")
            case "unpair": try ChatBot.unpair(); o.set(true, "unpaired; run `studio phone pair` to pair again")
            case "provider":
                guard a.pos.count == 2 else { throw StudioError.value("usage: studio phone provider auto|claude|codex") }
                try ChatBot.setProvider(a.pos[1]); o.set(true, "phone chat answers with \(a.pos[1])")
            case "status":
                let st = ChatBot.status()
                o.set(true, st["configured"].truthy ? "bot @\(st["bot"].s): \(st["running"].truthy ? "running" : "stopped"), "
                      + (st["paired"].truthy ? "paired with \(st["username"].s)" : st["pair_code"].s.isEmpty ? "not paired" : "pairing code \(st["pair_code"].s)")
                      + ", provider \(st["provider"].s)" : "not set up (run `studio phone setup`)")
            case "ask":                                          // answer locally, as the phone chat would (no Telegram)
                guard a.pos.count == 2 else { throw StudioError.value("usage: studio phone ask \"question\"") }
                let pref = ChatBot.load()["provider"].str ?? "auto"
                let (text, _, used) = try ChatBot.answer(a.pos[1], nil, pref == "auto" ? (Providers.names().first ?? "claude") : pref)
                o.set(true, "answered with \(used)", text.components(separatedBy: "\n"))
            case "run":
                o.head = ""
                try ChatBot.run()
            default: throw StudioError.value("unknown phone command \(a.pos[0])")
            }
        },
        Command(name: "state", usage: "", help: "everything the app shows, as JSON", pos: 0...0) { _, o in
            o.head = ""
            o.rows = [try AppState.state().dump(indent: 1)]
        },
    ]

    /// Why a command failed, as the window shows it: its FAIL line without that word, else the end of what it printed.
    public static func reason(_ output: String) -> String {
        guard let l = output.components(separatedBy: "\n").first(where: { $0.hasPrefix("FAIL") }) else { return String(output.trimmed.suffix(300)) }
        return l.replacingOccurrences(of: "^FAIL:? *", with: "", options: .regularExpression)
    }

    /// Run one command. Returns the exit code and the text to print.
    public static func main(_ argv: [String]) -> (code: Int32, out: String) {
        if argv.count > 1, argv[0] == "help" { return main([argv[1], "--help"]) }
        var o = Out()
        guard let name = argv.first, !["help", "-h", "--help"].contains(name) else {
            o.set(true, "studio <command>; `studio help <command>` shows its options; commands:", [])
            return (0, o.text + commands.map { "  \(pad($0.name, 13)) \($0.help)" }.joined(separator: "\n") + "\n")
        }
        guard let cmd = commands.first(where: { $0.name == name }) else {
            o.set(false, "unknown command \(name) (studio help lists commands)")
            return (1, o.text)
        }
        let usage = "usage: studio \(cmd.name) \(cmd.usage)"
        var a: Args
        do { a = try Args(Array(argv.dropFirst()), cmd.options) } catch { o.set(false, "\(error)", [usage]); return (1, o.text) }
        do {
            if a.has("help") || !cmd.pos.contains(a.pos.count) { o.set(a.has("help"), usage, [cmd.help]) } else {
                try a.nameApps(first: cmd.takesApp)
                if cmd.options["project"] == true, let slug = a["project"], !slug.isEmpty { _ = try project(slug) }    // "0 lessons" hid a misspelled name
                try cmd.run(a, &o)
            }
        } catch { o.set(false, "\(error)".cut(300)) }
        if o.head.isEmpty { return (o.ok ? 0 : 1, o.rows.isEmpty ? "" : o.rows.joined(separator: "\n") + "\n") }
        return (o.ok ? 0 : 1, o.text)
    }
}
