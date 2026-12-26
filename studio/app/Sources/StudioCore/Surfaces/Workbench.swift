// Commands for whoever works on or with the studio from a shell, also an AI that has nothing else: find code, change a file, call a tool,
// see how a work item stands, wait for it. Each stands for a helper script that sessions wrote again and again.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainTools
import AppKit

enum Workbench {
    static let commands: [CLI.Command] = [
        .init(name: "outline", usage: "[PATH] [SYMBOL]",
              help: "where things are in code, without reading it: a file's declarations with their lines, a folder's files with their types, or the source of one SYMBOL (Shop.sell); any folder, Swift, JS, TS, Python, GDScript, Markdown",
              pos: 0...2) { a, o in raw(try outline(a.pos.first ?? ".", a.pos.count > 1 ? a.pos[1] : ""), &o) },
        .init(name: "edit", usage: "[<file>]",
              help: "change files by exact text, all or nothing; stdin holds blocks of whole lines: <<<<<<< / old / ======= / new / >>>>>>>; without <file> each block names its own: <<<<<<< path/to/file",
              pos: 0...1) { a, o in raw(try a.pos.first.map { try edit($0, stdin()) } ?? edits(stdin()), &o) },
        .init(name: "red", usage: "<command> [--base HEAD] [--minutes 15]",
              help: "do the tests fail without the change? Puts changed sources (not tests) back to --base, runs the command (in quotes), restores them; OK: it fails",
              pos: 1...1) { a, o in
            let r = try Red.run(a.pos[0], base: a["base"] ?? "HEAD", minutes: Double(try a.int("minutes") ?? 15))
            o.set(r.ok, r.head, r.rows)
        },
        .init(name: "call", usage: "[TOOL] [JSON|-] [--role owner] [--project P] [--steps FILE] [--save DIR]",
              help: "use a studio tool from the shell, as an MCP client would: no TOOL lists them; --role engineer|qa|… --project P for an app's own; --steps runs a JSON list of {tool, args, expect}; --save keeps the pictures",
              pos: 0...2) { a, o in try call(a, &o) },
        .init(name: "window", usage: "<PID|APP> [view|tap|type|key|scroll] [LABEL|TEXT|KEY|DY] [--in LABEL] [--save FILE]",
              help: "look at and use the window of any Mac app: view [FILTER] lists what is in it, tap LABEL, type TEXT --in LABEL, key cmd+s, scroll 300; --save keeps a picture",
              pos: 1...3) { a, o in raw(try window(a), &o) },
        .init(name: "page", usage: "<PAGE[/TAB]> --save FILE [--size 1240x1200]",
              help: "a picture of a page of the studio's own window, drawn in the background (nothing comes to the front, no mouse moves): home, app/NAME (specialists/NAME: with that row open; app/NAME@40: its last work as it was after 40%; app/NAME#26@40: that of item 26), usage (usage/claude: with the details of that plan), guide/QUESTION, diagnostics/patterns; long pages need a tall --size",
              pos: 1...1) { a, o in raw(try page(a.pos[0], save: a["save"] ?? "", size: a["size"] ?? "1240x1200"), &o) },
        .init(name: "device", usage: "[files APP [TEXT] | fetch APP FILE | crashes APP] [--device NAME] [--save DIR]",
              help: "what is on the connected iPhones and iPads, read only. Alone: is each ready, and does a Mac show its screen (then apps on it record silence); files: an app's, newest first; fetch: copy one here and say what is in it (how long and loud a sound is, the values of a .plist); crashes: the newest report",
              pos: 0...3) { a, o in try DeviceLook.command(a, &o) },
        .init(name: "session", usage: "[ID] [--folder TEXT] [--search TEXT] [--calls 40-45] [--story]",
              help: "what an earlier session of Claude Code or Codex did. Alone: the last ones; ID: what was asked, where its time and reading went, what failed; --search: how something was done; --calls: some of its calls in full; --story: what was said",
              pos: 0...1) { a, o in try Sessions.command(a, &o) },
        .init(name: "audit", usage: "<APP|FOLDER> [--commit C]",
              help: "the studio's own look at an app's code, as its test runs do it: faults that tests do not show, such as a recording nobody listens to; --commit: as the code was then",
              pos: 1...1) { a, o in try audit(a.pos[0], a["commit"], &o) },
        .init(name: "show", usage: "<work>", help: "a work item on one page: state, what it waits for, criteria, the last review and its findings, checks, commits, time, end of its log",
              pos: 1...1) { a, o in o.head = ""; o.rows = try show(try number(a.pos[0])) },
        .init(name: "watch", usage: "[<work>] [--minutes 9]",
              help: "wait until a work item (or all work) needs no more waiting, printing each step; OK: it stopped, FAIL: it still runs or nothing runs it",
              pos: 0...1) { a, o in try watch(a.pos.first.map(number), minutes: Double(try a.int("minutes") ?? 9), &o) },
        .init(name: "handoff", usage: "[APP | --project P] [--write TEXT|-]",
              help: "what the next assistant must know (state, next steps, traps), for the studio or an app: read it first, write it last; an empty TEXT removes it",
              pos: 0...1) { a, o in try handoff(a, &o) },
        .init(name: "scratch", usage: "[new [APP] | remove NAME | list] [--name N] [--simulator iphone|ipad]",
              help: "a throwaway studio to try things in: a copy of the data with a clone of APP, or without APP a sample app; simulated models, no messages, and with --simulator a simulator of its own",
              pos: 0...2) { a, o in try Scratch.command(a, &o) },
        .init(name: "demo", usage: "[--no-window]",
              help: "see the studio work in a minute, without an account and at no cost: a feature with two faults on its way through tests, review, your own look and proof; the agents follow a script, everything else is real",
              pos: 0...0) { a, o in try Demo.command(a, &o) },
    ]

    /// Text that has its own OK or FAIL line and may be longer than a command's twenty lines.
    static func raw(_ text: String, _ o: inout CLI.Out) {
        o.ok = !text.hasPrefix("FAIL")
        o.head = ""
        o.rows = [text]
    }

    /// The window's program, beside this one: a build in progress draws its own pages, the installed app the installed ones. Replaced by tests.
    nonisolated(unsafe) static var windowProgram = { Files.join(((Bundle.main.executablePath ?? CommandLine.arguments[0]) as NSString).deletingLastPathComponent, "StudioApp") }

    static func page(_ page: String, save: String, size: String) throws -> String {
        guard !save.isEmpty else { throw StudioError.value("--save FILE is needed: where the picture goes") }
        guard let m = Rx("^(\\d{3,4})x(\\d{3,4})$").first(size), let w = Int(m[1]), let h = Int(m[2]), (900...4000).contains(w), (400...6000).contains(h) else {
            throw StudioError.value("--size is WIDTHxHEIGHT, from 900x400 to 4000x6000")
        }
        let program = windowProgram(), file = whole(save)
        guard Files.exists(program) else { throw StudioError.value("no window program at \(program): swift build --product StudioApp") }
        let r = Sh.run([program, "--picture", page, file, size], timeout: 90)
        return r.ok && Files.exists(file) ? "OK: \(file)" : "FAIL: no picture: \(Rx("^FAIL: ").sub(r.text.trimmed.tail(400), ""))"
    }

    static func number(_ s: String) throws -> Int {
        guard let n = Int(s.hasPrefix("#") ? String(s.dropFirst()) : s) else { throw StudioError.value("\(s) is not the number of a work item") }
        return n
    }

    /// Replaced by tests.
    nonisolated(unsafe) static var stdin: () -> String = { String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
    nonisolated(unsafe) static var say: (String) -> Void = { try? FileHandle.standardOutput.write(contentsOf: Data(($0 + "\n").utf8)) }

    // MARK: Code

    /// A path as somebody typed it, from the folder they are in.
    static func whole(_ path: String) -> String {
        let p = (path as NSString).expandingTildeInPath
        return p.hasPrefix("/") ? p : Files.join(FileManager.default.currentDirectoryPath, p)
    }

    static func outline(_ path: String, _ symbol: String = "", from cwd: String = FileManager.default.currentDirectoryPath) throws -> String {
        let here = Files.resolve(cwd), full = Files.resolve(path.hasPrefix("/") ? path : Files.join(cwd, path))
        guard Files.exists(full) else { return "FAIL: \(path) does not exist" }
        if full == here { return try AgentFiles.outline(here, symbol: symbol) }
        if full.hasPrefix(here + "/") { return try AgentFiles.outline(here, String(full.dropFirst(here.count + 1)), symbol: symbol) }
        if Files.isDir(full) { return try AgentFiles.outline(full, symbol: symbol) }
        return try AgentFiles.outline((full as NSString).deletingLastPathComponent, (full as NSString).lastPathComponent, symbol: symbol)
    }

    /// The blocks of `studio edit`. They hold whole lines, so nothing has to be escaped and a block without new lines deletes the old ones.
    static func blocks(_ text: String) throws -> [(old: [String], new: [String])] {
        var out: [(old: [String], new: [String])] = [], old: [String] = [], new: [String] = [], part = 0
        for l in text.components(separatedBy: "\n") {
            switch part {
            case 0 where l.hasPrefix("<<<<<<<"): (old, new, part) = ([], [], 1)
            case 0 where !l.trimmed.isEmpty: throw StudioError.value("text outside a block: \(l.cut(80)); a block is <<<<<<< / old lines / ======= / new lines / >>>>>>>")
            case 1 where l == "=======": part = 2
            case 1: old.append(l)
            case 2 where l.hasPrefix(">>>>>>>"): out.append((old, new)); part = 0
            case 2: new.append(l)
            default: break
            }
        }
        guard part == 0 else { throw StudioError.value("the last block is not closed (>>>>>>>)") }
        guard !out.isEmpty else { throw StudioError.value("no blocks on stdin; a block is <<<<<<< / old lines / ======= / new lines / >>>>>>>") }
        return out
    }

    /// Blocks for several files: all of them fit, or none is changed.
    static func edits(_ text: String, from cwd: String = FileManager.default.currentDirectoryPath) throws -> String {
        var order: [(name: String, full: String)] = [], per: [String: String] = [:], now = "", inside = false       // by the full path: one file can be named in two ways
        for l in text.components(separatedBy: "\n") {
            if !inside, l.hasPrefix("<<<<<<<") {
                let named = String(l.dropFirst(7)).trimmed
                if !named.isEmpty { now = Files.resolve(named.hasPrefix("/") ? named : Files.join(cwd, named)) }
                guard !now.isEmpty else { throw StudioError.value("the first block names no file: <<<<<<< path/to/file, or studio edit FILE") }
                if per[now] == nil { order.append((named, now)) }
                inside = true
            } else if inside, l.hasPrefix(">>>>>>>") { inside = false; per[now, default: ""] += l + "\n"; continue }
            if inside { per[now, default: ""] += l + "\n" } else if !l.trimmed.isEmpty { throw StudioError.value("text outside a block: \(l.cut(80))") }
        }
        guard !order.isEmpty else { _ = try blocks(text); return "" }
        let kept = try order.map { f in (f.name, try changed(f.full, per[f.full]!, from: cwd)) }          // every file is judged before the first is written
        for (_, c) in kept { try Files.write(c.full, c.text) }
        return kept.map { "OK: edited \($0.0) at line \($0.1.places)" }.joined(separator: "\n")
    }

    static func edit(_ path: String, _ text: String, from cwd: String = FileManager.default.currentDirectoryPath) throws -> String {
        let c = try changed(path, text, from: cwd)
        try Files.write(c.full, c.text)
        return "OK: edited \(path) at line \(c.places)"
    }

    private static func changed(_ path: String, _ text: String, from cwd: String) throws -> (full: String, text: String, places: String) {
        let full = Files.resolve(path.hasPrefix("/") ? path : Files.join(cwd, path)), all = try blocks(text), now = try AgentFiles.text(full, path)
        var lines = now.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }, places: [String] = []
        let ended = lines.last == ""                                     // the file ends with a line end: what comes after it is no line
        if ended { lines.removeLast() }
        func same(_ a: String, _ b: String) -> Bool { a == b || a == b + "\r" }
        for (k, b) in all.enumerated() {
            let which = all.count > 1 ? "edit \(k + 1): " : "", n = b.old.count
            guard n > 0 else { throw StudioError.value(which + "a block needs at least one old line, to say where") }
            guard b.old != b.new else { throw StudioError.value(which + "old and new are the same") }
            func at(_ fits: (String, String) -> Bool) -> [Int] { lines.count < n ? [] : (0...lines.count - n).filter { i in (0..<n).allSatisfy { fits(lines[i + $0], b.old[$0]) } } }
            let hits = at(same)
            guard let i = hits.first else {
                let like = at { $0.trimmed == $1.trimmed }.first
                throw StudioError.value(which + "old lines not found in \(path): \(b.old[0].trimmed.cut(80)); whole lines must match"
                    + (like.map { ". They are at line \($0 + 1) with other spaces at the start or end" } ?? ""))
            }
            guard hits.count == 1 else { throw StudioError.value(which + "the old lines occur \(hits.count) times in \(path), at lines \(hits.prefix(6).map { "\($0 + 1)" }.joined(separator: ", ")); add a line around them") }
            let end = lines[i].hasSuffix("\r") ? "\r" : ""
            lines.replaceSubrange(i..<i + n, with: b.new.map { $0 + end })
            places.append(b.new.count > 1 ? "\(i + 1)-\(i + b.new.count)" : "\(i + 1)")
        }
        return (full, lines.joined(separator: "\n") + (ended && !lines.isEmpty ? "\n" : ""), places.joined(separator: ", "))
    }

    /// What the test runs of an app check in its code. `commit`: in a copy of that state, so that a fault can be seen before and after its fix.
    private static func audit(_ what: String, _ commit: String?, _ o: inout CLI.Out) throws {
        let p = what.contains("/") || what == "." ? nil : try DB.project(Files.isDir(what) ? what : Projects.slug(of: what))
        var dir = p?["workdir"].s ?? (what.hasPrefix("/") ? what : Files.join(FileManager.default.currentDirectoryPath, what))
        guard Files.isDir(dir) else { throw StudioError.value("\(what) is neither an app of the studio nor a folder") }
        let copy = Files.join(NSTemporaryDirectory(), "studio-audit-\(randomHex(6))")
        defer { try? FileManager.default.removeItem(atPath: copy) }
        if let commit {
            guard Rx(#"^[\w./~^-]+$"#).test(commit), !commit.hasPrefix("-") else { throw StudioError.value("\(commit) is not a commit") }
            // Asked where the names of branches mean what the caller means: a clone has others.
            let sha = Sh.run(["git", "-C", dir, "rev-parse", "--verify", "-q", "\(commit)^{commit}"], timeout: 30).out.trimmed
            guard !sha.isEmpty else { throw StudioError.value("\(what) has no commit \(commit)") }
            let r = Sh.run(["git", "clone", "-q", "--shared", "--no-checkout", dir, copy], timeout: 120), c = r.ok ? Sh.run(["git", "-C", copy, "checkout", "-q", "--detach", sha], timeout: 120) : r
            guard c.ok else { throw StudioError.value("cannot look at \(commit): \(c.text.trimmed.tail(200))") }
            dir = copy
        }
        var found = CaptureAudit.audit(workdir: dir)
        if commit == nil, let p {                          // what the last build holds says nothing about another commit
            for platform in ["ios-device", "ios-sim", "macos"] { found += InfoPlistAudit.audit(workdir: dir, app: Apple.appPath(p["slug"].s, platform), platform: platform) }
        }
        var seen = Set<String>()
        found = found.filter { seen.insert($0).inserted }
        o.set(found.isEmpty, found.isEmpty ? "nothing found in \(what)\(commit.map { " at \($0)" } ?? "")" : "\(found.count) found in \(what)\(commit.map { " at \($0)" } ?? "")", found)
    }

    // MARK: Tools

    /// The tools of one role and the way to call them: the same objects that an MCP client reaches through `studio mcp`.
    static func server(_ role: String, _ project: String?) throws -> (tools: () -> [MCPServer.Tool], own: () -> [MCPServer.Tool], handle: (JSON) -> JSON?) {
        if role == "owner" {
            let s = OwnerMCP(actor: env("STUDIO_ACTOR") ?? "cli")
            return ({ s.tools }, { s.own }, { s.handle($0) })
        }
        guard let project else { throw StudioError.value("--role \(role) needs --project") }
        let s = try MCPServer(role: role, project: project, actor: env("STUDIO_ACTOR") ?? "agent:\(role)")
        return ({ s.tools }, { s.tools }, { s.handle($0) })
    }

    static func line(_ t: MCPServer.Tool) -> String {
        "\(t.name)(" + t.params.map { $0.required ? $0.name : $0.name + "?" }.joined(separator: ", ") + ")"
    }

    private static func call(_ a: CLI.Args, _ o: inout CLI.Out) throws {
        let s = try server(a["role"] ?? "owner", a["project"]), save = a["save"]
        if let save { try Files.mkdir(save) }
        if let file = a["steps"] {
            guard let steps = JSON.parse(Files.read(file)), !steps.arr.isEmpty else { throw StudioError.value("\(file) is no JSON list of {tool, args, expect}") }
            let bad = steps.arr.enumerated().filter { k, step in !run(step, k + 1, s.handle, save) }.count
            return o.set(bad == 0, "\(steps.arr.count - bad) of \(steps.arr.count) steps as expected")
        }
        guard let name = a.pos.first else {
            o.head = ""
            o.rows = s.tools().map { "\(line($0))  \($0.desc.components(separatedBy: ". ")[0].cut(150))" }
            return
        }
        guard let t = s.own().first(where: { $0.name == name }) ?? s.tools().first(where: { $0.name == name }) else {
            let near = s.tools().map(\.name).filter { n in name.split(separator: "_").contains { $0.count > 2 && n.contains($0) } }
            throw StudioError.value("no tool \(name) for \(a["role"] ?? "owner")" + (near.isEmpty ? "; `studio call` lists them" : "; similar: " + near.prefix(8).joined(separator: ", ")))
        }
        let given = a.pos.count < 2 ? nil : a.pos[1] == "-" ? stdin() : a.pos[1]
        if given == nil, t.params.contains(where: \.required) { return o.set(false, "\(line(t)) needs arguments as JSON", [t.desc]) }
        guard let args = JSON.parse(given ?? "{}"), case .object = args else { throw StudioError.value("the arguments are no JSON object: \((given ?? "").cut(120))") }
        let r = ask(name, args, s.handle, save, 1)
        raw(r, &o)
    }

    /// The tool's text. Its picture goes to `save`; without one the text says that there was one.
    static func ask(_ tool: String, _ args: JSON, _ handle: (JSON) -> JSON?, _ save: String?, _ k: Int) -> String {
        let reply = handle(["jsonrpc": "2.0", "id": .int(k), "method": "tools/call", "params": ["name": J(tool), "arguments": args]]) ?? .null
        guard reply["error"].isNull else { return "FAIL: \(tool): \(reply["error"]["message"].s)" }
        var text: [String] = []
        for c in reply["result"]["content"].arr {
            guard c["type"].s == "image" else { text.append(c["text"].s); continue }
            guard let save, let d = Data(base64Encoded: c["data"].s) else { text.append("(with a picture; --save DIR keeps it)"); continue }
            let f = Files.join(save, "\(k).\(c["mimeType"].s.components(separatedBy: "/").last ?? "png")")
            text.append((try? d.write(to: URL(fileURLWithPath: f))) == nil ? "(the picture could not be written to \(f))" : "picture: \(f)")
        }
        return text.joined(separator: "\n")
    }

    /// One line per step, and what the tool said when it was not what `expect` (or `without`) asks for.
    private static func run(_ step: JSON, _ k: Int, _ handle: (JSON) -> JSON?, _ save: String?) -> Bool {
        let started = Date(), out = ask(step["tool"].s, step["args"], handle, save, k), want = step["expect"].s, not = step["without"].s
        let ok = want.isEmpty ? !out.hasPrefix("FAIL") : out.contains(want), clean = not.isEmpty || !out.contains(not), good = ok && clean
        say("\(good ? "ok " : "BAD") \(k) \(String(format: "%.1f", Date().timeIntervalSince(started))) s \(step["tool"].s) \(step["args"].dump().cut(160))"
            + (ok ? "" : want.isEmpty ? " | failed" : " | wants “\(want)”") + (clean ? "" : " | must not say “\(not)”"))
        if !good || step["show"].truthy { say("      " + out.cut(1500).replacingOccurrences(of: "\n", with: "\n      ")) }
        return good
    }

    /// The driver of `app_ui` on an app that is no app of the studio, such as Azarga itself. It works on whatever a session names.
    private static func window(_ a: CLI.Args) throws -> String {
        let who = a.pos[0], what = a.pos.count > 2 ? a.pos[2] : "", into = a["in"] ?? "", s = "window"
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited }
        guard let app = apps.first(where: { "\($0.processIdentifier)" == who }) ?? apps.first(where: { $0.localizedName?.lowercased() == who.lowercased() }) else {
            throw StudioError.value("no app \(who) is running; there are " + apps.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName).sorted().joined(separator: ", "))
        }
        // The owner's Stop, and the apps that are never to be looked at, count here as for the agents.
        if let id = app.bundleIdentifier, Config.get("privacy.protected_apps").strings.contains(id) { throw StudioError.value("\(app.localizedName ?? who) is a protected app (Privacy & Security)") }
        try Privacy.use("app", s)
        var session: JSON = ["platform": "macos"]
        StoredProcess.remember(app.processIdentifier, in: &session)
        try Files.write(UIDrive.sessionPath(s), session.dump())
        defer { try? FileManager.default.removeItem(atPath: UIDrive.sessionPath(s)); rmdir(Config.artifacts(s)) }
        var done = ""
        switch a.pos.count > 1 ? a.pos[1] : "view" {
        case "view": break
        case "tap": done = try UIDrive.tap(s, id: nil, label: what, x: nil, y: nil)
        case "type": done = try UIDrive.type(s, what, id: nil, label: into)
        case "key": done = try UIDrive.key(s, what)
        case "scroll": done = try UIDrive.scroll(s, dy: Int(what) ?? 300, id: nil, label: into)
        default: throw StudioError.value("window takes view, tap, type, key or scroll")
        }
        let (ok, text) = UIDrive.view(s, query: done.isEmpty ? what : "", max: 200)
        var picture = ""
        if ok, let file = a["save"] {
            let (shot, why) = UIDrive.screenshot(s, nil)
            if shot.isEmpty { picture = "\nno picture: \(why)" } else {
                try? FileManager.default.removeItem(atPath: file)
                try FileManager.default.moveItem(atPath: shot, toPath: file)
                picture = "\npicture: \(file)"
            }
        }
        return "\(ok ? "OK" : "FAIL"): \(done.isEmpty ? app.localizedName ?? who : done)\n\(text)\(picture)"
    }

    // MARK: Work

    static func show(_ id: Int) throws -> [String] {
        guard let w = try DB.work(id) else { throw StudioError.value("no work #\(id)") }
        let s = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", id)?["state"].s) ?? [:], t = CLI.when
        var out = ["#\(id) \(w["kind"].s) in \(w["project"].s): \(w["title"].s)",
                   "state: \(AppState.words(w))\(w["stage"].s.isEmpty ? "" : ", step \(w["stage"].s)"), since \(t(w["updated"]))"]
        out += try AppState.diagnose(id)["verdict"].strings.map { "  " + $0 }
        if !w["next_action"].s.isEmpty { out.append("next: " + w["next_action"].s.cut(600)) }

        if let l = try? Proof.report(id), !l["criteria"].arr.isEmpty || !Proof.lines(l).isEmpty {
            out.append("criteria: " + Proof.headline(id, l))
            out += Proof.lines(l).map { "  " + $0.replacingOccurrences(of: "\n", with: " ").cut(220) }
        }
        let qa = s["qa"]
        if !qa.isNull {
            out.append("last review\(qa["commit"].s.isEmpty ? "" : " of \(qa["commit"].s.prefix(7))"): \(firstNonEmpty(qa["verdict"].s, qa["passed"].truthy ? "passed" : "not passed"))" + (qa["summary"].s.isEmpty ? "" : ": " + qa["summary"].s.cut(500)))
            out += qa["findings"].arr.map { "  \($0["severity"].s) \($0["kind"].s): \($0["title"].s) | \($0["detail"].s.replacingOccurrences(of: "\n", with: " ").cut(400))" }
        }
        let ev = try DB.q("SELECT * FROM evidence WHERE work_id=? ORDER BY id DESC LIMIT 6", id)
        if !ev.isEmpty { out.append("last checks:") }
        out += ev.map { "  \(t($0["ts"])) \($0["check_name"].s) \($0["kind"].s) \($0["result"].s) at \($0["commit_sha"].s.prefix(7)): \($0["summary"].s.replacingOccurrences(of: "\n", with: " ").cut(160))" }

        if let p = try DB.project(w["project"].s), !s["base"].s.isEmpty {
            let r = Sh.run(["git", "-C", p["workdir"].s, "log", "--oneline", "-12", "\(s["base"].s)..\(firstNonEmpty(s["tip"].s, "HEAD"))"], timeout: 20)
            if r.ok, !r.out.trimmed.isEmpty { out.append("commits:"); out += r.out.lines.filter { !$0.isEmpty }.map { "  " + $0.cut(160) } }
        }
        let cost = [Spans.timeLine(id), Spans.costLine(id)].filter { !$0.isEmpty }
        if !cost.isEmpty { out.append("spent: " + cost.joined(separator: "; ")) }
        let log = Activity.tail(id, maxBytes: 12_000).lines.filter { !$0.trimmed.isEmpty }.suffix(12)
        if !log.isEmpty { out.append("end of \(Activity.path(id)):"); out += log.map { "  " + $0.cut(260) } }
        return out
    }

    /// Whether something will still happen to an item without anybody's help. An item that waits for quota or a retry counts as over: that
    /// can take hours.
    private static func moves(_ w: JSON) -> Bool { w["state"].s == "running" || w["state"].s == "queued" && w["not_before"].dbl <= now() + 60 }

    static func watch(_ id: Int?, minutes: Double, _ o: inout CLI.Out, every: Double = 2) throws {
        if let id, try DB.work(id) == nil { throw StudioError.value("no work #\(id)") }
        let until = Date().addingTimeInterval(minutes * 60)
        var seen: [Int: String] = [:], idle = 0
        while true {
            let all = try id.map { [try DB.work($0) ?? [:]] } ?? DB.q("SELECT * FROM work WHERE state IN ('running','queued') ORDER BY id")
            for (n, before) in seen where !all.contains(where: { $0["id"].int == n }) {        // of all work: one that is over now
                if let w = try DB.work(n) { say("\(fmtTime(now(), "HH:mm:ss")) #\(n) \(before) → \(ended(w))") }
                seen[n] = nil
            }
            for w in all {
                let n = w["id"].int, s = "\(w["state"].s) \(w["stage"].s)".trimmed
                if seen[n] != s { say("\(fmtTime(now(), "HH:mm:ss")) #\(n) \(s)"); seen[n] = s }
            }
            let open = all.filter(moves)
            if open.isEmpty {
                guard let id, let w = all.first else { return o.set(true, "nothing is running or about to") }
                return o.set(true, "#\(id) \(ended(w))", w["next_action"].s.isEmpty ? [] : [w["next_action"].s.cut(600)])
            }
            idle = Scheduler.isRunning() ? 0 : idle + 1              // a scheduler that starts itself again is gone for a moment
            if idle > 5 { return o.set(false, "nothing runs this work: the studio is not started or paused (`studio run --drain` or `studio call start_studio`)",
                                       try AppState.diagnose(open[0]["id"].int)["verdict"].strings) }
            if Date() > until { return o.set(false, "still running after \(Int(minutes)) min: \(open.map { "#\($0["id"].int) \($0["stage"].s)" }.joined(separator: ", ")); run the command again to go on waiting") }
            Thread.sleep(forTimeInterval: every)
        }
    }

    private static func ended(_ w: JSON) -> String {
        "\(AppState.words(w))" + (firstNonEmpty(w["blocker"].s, w["last_result"].s).isEmpty ? "" : ": \(firstNonEmpty(w["blocker"].s, w["last_result"].s).cut(300))")
    }

    // MARK: Notes for the next one

    private static func handoff(_ a: CLI.Args, _ o: inout CLI.Out) throws {
        let app = a.pos.first ?? a["project"] ?? ""
        guard let text = a["write"] else { return raw(try Handoff.text(app), &o) }
        o.set(true, try Handoff.write(app, text == "-" ? stdin() : text, by: env("STUDIO_ACTOR") ?? "cli"))
    }
}
