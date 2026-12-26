// A work item on its way through the pipeline, for an owner who watches: what is being made right now, by whom, how far it is, and what sent it back.
// Everything comes from what the studio writes down while it works (activity log, steps, checks, proofs, commits, pictures); nothing here asks a model or
// changes anything. `Track.plan` reads an item once. `Plan.at` shows one moment and is pure: now for who watches, moving for who plays it again.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Track {
    public enum Kind: String, Sendable { case begin, read, change, test, look, device, say, review, note, warn, end }

    /// One thing that happened, in words for a person. Repeats that follow each other are one event with a `count`.
    public struct Event: Equatable, Identifiable, Sendable {
        public let id: Int, kind: Kind
        public var ts: Double, text: String, file = "", count = 1
        /// What a test run has counted so far.
        public var passed: Int?, failed: Int?
        /// Whether a test run or a build that has ended was good; nil while it runs, and for everything else.
        public var ok: Bool?
        /// What is tested or built, and where: two runs side by side are two lines. Of a failure: the test.
        var run = ""
        public var short: String { (file as NSString).lastPathComponent }
    }

    /// A criterion of the work: what the owner asked for. It is proven when its proof is recorded, not when an agent says so.
    public struct Goal: Equatable, Identifiable, Sendable {
        public enum State: String, Sendable { case open, proven, failed, yours, closed }
        public let id: String, text: String
        public var state: State, by: String, at: Double?
        public init(id: String, text: String, state: State, by: String = "", at: Double? = nil) { (self.id, self.text, self.state, self.by, self.at) = (id, text, state, by, at) }
    }

    public struct Stage: Equatable, Sendable {
        public let node: String, from: Double, to: Double?
        public var model = "", told = "", why = "", proven: [Bool] = []
    }
    public struct CodeLine: Equatable, Sendable { public let mark: Character, text: String }
    public struct Commit: Equatable, Sendable {
        public let ts: Double, sha: String, title: String
        public var files: [String: (Int, Int)] = [:], hunks: [String: [[CodeLine]]] = [:]
        public static func == (a: Commit, b: Commit) -> Bool { a.sha == b.sha && a.ts == b.ts && a.hunks == b.hunks }
    }

    public struct Picture: Equatable, Sendable {
        public var stage = "", crew = "", icon = "", model = "", doing = "", since = 0.0, live = false
        public var goals: [Goal] = [], rounds: [Round] = [], feed: [Event] = [], files: [(name: String, times: Int, added: Int, deleted: Int)] = []
        public var code: [CodeLine] = [], codeFile = "", codeFrom = "", shot = "", shotAt = 0.0
        public var edits = 0, passed: Int?, failed = 0, minutes = 0.0
        public var proven: Int { goals.filter { $0.state == .proven }.count }
        public static func == (a: Picture, b: Picture) -> Bool {
            a.stage == b.stage && a.doing == b.doing && a.goals == b.goals && a.rounds == b.rounds && a.feed == b.feed && a.code == b.code && a.shot == b.shot && a.live == b.live
                && a.edits == b.edits && a.passed == b.passed && Int(a.minutes) == Int(b.minutes) && a.files.count == b.files.count
        }
    }

    // MARK: Who works at which step

    static let crews: [String: (name: String, icon: String, does: String)] = [
        "research": ("Scout", "binoculars.fill", "looks around"), "decide": ("Architect", "ruler.fill", "decides the approach"), "plan": ("Architect", "ruler.fill", "draws the plan"),
        "build": ("Engineer", "hammer.fill", "is building"), "quick_fix": ("Engineer", "hammer.fill", "makes a small fix"), "debug": ("Repair engineer", "wrench.and.screwdriver.fill", "looks for the cause"),
        "verify": ("Test bench", "checklist", "builds and tests"), "qa": ("Independent reviewer", "eye.fill", "looks for faults"), "device": ("Device bench", "iphone", "runs it on a real device"),
        "audit": ("Auditor", "doc.text.magnifyingglass", "compares the proof with what you asked for"), "acceptance_gate": ("Acceptance", "checkmark.seal.fill", "checks the proofs"),
        "owner": ("You", "person.fill", "look at it yourself"), "package": ("Packer", "shippingbox.fill", "packs the app"), "release": ("Release", "paperplane.fill", "publishes")]
    public static func crew(_ node: String) -> (name: String, icon: String, does: String) { crews[node] ?? (node.isEmpty ? "Studio" : node.replacingOccurrences(of: "_", with: " ").capitalized, "gearshape.fill", "works") }

    // MARK: The log

    private static let places = ["ios-sim": "in the Simulator", "ios-device": "on a real device", "macos": "on this Mac", "mac": "on this Mac", "ios-build": "for a real device"]

    /// One line of the activity log as an event; nil for what says nothing to a person.
    static func event(_ line: String, _ id: Int, _ ts: Double) -> Event? {
        func e(_ k: Kind, _ t: String, _ file: String = "") -> Event { Event(id: id, kind: k, ts: ts, text: t.cut(400), file: file) }
        func rest(_ mark: String) -> String? { line.hasPrefix(mark) ? String(line.dropFirst(mark.count)).trimmed : nil }
        if let r = rest("🔧") {
            let parts = r.split(separator: " ", maxSplits: 1).map(String.init), tool = parts.first ?? "", arg = parts.count > 1 ? parts[1].trimmed : ""
            let name = (arg as NSString).lastPathComponent
            switch Patterns.own(tool) {
            case "file_read", "file_outline", "Read": return e(.read, "reads \(name)", arg)
            case "file_search", "Grep", "Glob": return e(.read, arg.isEmpty ? "searches the code" : "searches \(arg.cut(60))")
            case "file_edit", "Edit": return e(.change, "changes \(name)", arg)
            case "file_write", "Write": return e(.change, "writes \(name)", arg)
            case "repo_diff": return e(.review, arg.isEmpty ? "reads the whole change" : "reads what changed in \(name)")
            case "ui_launch": return e(.look, "opens the app \(places[arg] ?? "")".trimmed)
            case "ui_tap", "ui_type", "ui_key", "ui_scroll", "ui_steps", "ui_swipe": return e(.look, "tries the app by hand")
            case "ui_view", "ui_screenshot", "app_ui": return e(.look, "looks at the screen")
            case "term_run", "Bash", "shell", "exec_command", "$":
                let command = Rx(#"^/bin/\w+ -l?c ["']?(.*?)["']?$"#).first(arg)?[1] ?? arg                   // Codex names the shell, too
                return e(.look, command.isEmpty ? "runs a command" : "runs \(command.cut(80))")
            case "WebSearch", "WebFetch", "web_search", "web_fetch": return e(.read, "looks something up \(arg.cut(60))".trimmed)
            case "StructuredOutput", "ui_quit", "apple_test", "apple_build", "TodoWrite", "": return nil                      // the bench reports its runs itself
            default: return e(.look, "uses \(tool.replacingOccurrences(of: "_", with: " "))\(arg.isEmpty ? "" : " " + arg.cut(60))")
            }
        }
        if let r = rest("✏️") { return e(.change, "changes \((r as NSString).lastPathComponent)", r) }              // Codex, for each file: `events` splits them
        if line.hasPrefix("💭") { return nil }                                                                   // what an agent thinks is not what it does
        if let r = rest("🔎") { return r.hasPrefix("audit:") ? e(.review, plain(String(r.dropFirst(6)))) : e(.read, "looks something up \(r.cut(60))") }
        if let r = rest("💬") { return r.isEmpty ? nil : e(.say, r) }
        if let r = rest("🛠") {
            if r.hasPrefix("⚠︎") {                                           // the compiler's words, without the folders; its drawing of the place says nothing here
                if let m = compiler(r) {
                    guard let test = Rx(#"^-\[\S+ (\w+)(?:\] : (.*))?"#).first(m.text) else { return e(.warn, "\(m.file):\(m.line): \(m.text)", m.file) }
                    var out = e(.warn, "“\(sentence(test[1]))” fails" + (test[2].isEmpty ? "" : ": \(test[2])"), m.file)
                    out.run = test[1]
                    return out
                }
                let t = String(r.dropFirst("⚠︎".count)).trimmed
                return t.hasPrefix("|") || t.hasPrefix("`-") ? nil : e(.warn, t)
            }
            if let m = Rx(#"^✗ Test Case '-\[\S+ (\w+)\]'"#).first(r) {
                var out = e(.warn, "“\(sentence(m[1]))” fails")
                out.run = m[1]
                return out
            }
            guard let m = Rx(#"Xcode (\w+) ([\w-]+)"#).first(r) else { return e(.test, r) }
            let what = m[1] == "test" ? "tests" : "builds", at = places[m[2]] ?? m[2]
            var out = e(.test, "\(what) the app \(at)")
            func n(_ of: String) -> Int? { Rx("(\\d+) \(of)").first(r).flatMap { Int($0[1]) } }
            (out.passed, out.failed, out.run) = (n("passed"), n("failed"), out.text)
            if r.contains(" finished:") { out.ok = (out.failed ?? 0) == 0 } else if r.contains(" failed (") { out.ok = false }
            if let c = n("compiled"), out.passed == nil { out.text += ", \(c) files compiled" }
            if let p = out.passed { out.text += ": \(p) tests passed" + (out.failed.map { $0 > 0 ? ", \($0) failed" : "" } ?? "") }
            if out.ok == false, (out.failed ?? 0) == 0 { out.text += ": does not pass" }
            return out
        }
        if let r = rest("📱") ?? rest("🖥") {
            return e(r.contains("run fail") ? .warn : .device, r)
        }
        if let r = rest("✓") {
            var out = e(.test, r.replacingOccurrences(of: ", 0 failed, 0 skipped", with: "").replacingOccurrences(of: " on exactly this code already, not repeated", with: ", already known for this code"))
            out.passed = Rx("(\\d+) passed").first(r).flatMap { Int($0[1]) }
            out.ok = true
            return out
        }
        if let r = rest("▶︎") ?? rest("▶") { return e(.begin, r) }
        if line.hasPrefix("✅") { return e(.end, "has finished") }
        if line.hasPrefix("QA:") || line.hasPrefix("QA ") { return e(.review, line) }
        if let r = rest("⚠︎") ?? rest("⚠️") ?? rest("✗") ?? rest("❌") ?? rest("⇄") ?? rest("↻") { return e(.warn, r) }
        if let r = rest("📝") { return r.hasPrefix("using ") ? nil : e(.note, r) }
        if line.hasPrefix("📌") || line.hasPrefix("📚") || line.hasPrefix("↺") { return nil }              // its own bookkeeping
        if let r = rest("→") ?? rest("↩︎") { return e(.note, r) }
        return line.trimmed.isEmpty ? nil : e(.note, line)
    }

    /// The log's lines carry the time of day only. Their days are those of the recorded steps, so that as many lines as possible stand in one. Without
    /// steps they are counted back from the last line, with which the file was `written`.
    static func events(_ log: String, written: Double, steps: [ClosedRange<Double>] = [], calendar: Calendar = .current) -> [Event] {
        let rx = Rx(#"^\[(\d\d):(\d\d):(\d\d)\] (.*)$"#), start = { (t: Double) in calendar.startOfDay(for: Date(timeIntervalSince1970: t)) }
        let lines = log.lines.enumerated().compactMap { i, l -> (id: Int, clock: Int, text: String)? in
            guard let m = rx.first(l), let h = Int(m[1]), let min = Int(m[2]), let s = Int(m[3]), h < 24, min < 60, s < 60 else { return nil }
            return (i, h * 3600 + min * 60 + s, m[4])
        }
        func at(_ day: Date, _ clock: Int) -> Double { (calendar.date(bySettingHour: clock / 3600, minute: clock / 60 % 60, second: clock % 60, of: day) ?? day).timeIntervalSince1970 }
        let days = Set(steps.flatMap { [start($0.lowerBound), start($0.upperBound)] } + [start(written)]).sorted().suffix(30).map { $0 }
        var place = [Date](repeating: start(written), count: lines.count)
        if days.count < 2 {
            var later = 86_400
            for k in lines.indices.reversed() {
                if k + 1 < lines.count { place[k] = place[k + 1] }
                if lines[k].clock > later + 5 { place[k] = calendar.date(byAdding: .day, value: -1, to: place[k]) ?? place[k] }             // a few seconds back is two writers, not a night
                later = lines[k].clock
            }
        } else {
            // The cheapest way through the days, line by line: outside of every step costs 1, a clock that goes back within a day costs 10.
            let busy = days.map { d -> [ClosedRange<Int>] in
                let from = d.timeIntervalSince1970
                return steps.compactMap { s in s.upperBound < from || s.lowerBound >= from + 86_400 ? nil : Int(max(0, s.lowerBound - from)) - 60...Int(min(86_400, s.upperBound - from)) + 60 }
            }
            var cost = [Int](repeating: 0, count: days.count), came: [[Int]] = []
            for (k, l) in lines.enumerated() {
                var next = cost, from = [Int](repeating: 0, count: days.count), least = Int.max, which = 0
                for d in days.indices {
                    let stay = cost[d] + (k > 0 && l.clock < lines[k - 1].clock - 5 ? 10 : 0)
                    (next[d], from[d]) = least < stay ? (least, which) : (stay, d)
                    if !busy[d].contains(where: { $0.contains(l.clock) }) { next[d] += 1 }
                    if cost[d] <= least { (least, which) = (cost[d], d) }
                }
                cost = next; came.append(from)
            }
            var d = days.indices.last { cost[$0] == cost.min() } ?? days.count - 1
            for k in lines.indices.reversed() { place[k] = days[d]; d = came[k][d] }
        }
        return lines.indices.flatMap { k -> [Event] in
            let l = lines[k], ts = at(place[k], l.clock)
            if l.text.hasPrefix("✏️") { return l.text.dropFirst("✏️".count).components(separatedBy: ", ").enumerated().compactMap { n, f in event("✏️ " + f.trimmed, l.id * 100 + min(n, 99), ts) } }
            return event(l.text, l.id * 100, ts).map { [$0] } ?? []
        }
    }

    /// What follows each other and says the same is one line: six files read, one file changed four times, a test run that counts up.
    static func merged(_ all: some Sequence<Event>) -> [Event] {
        var out: [Event] = [], names: [String] = []
        for e in all {
            // Runs go side by side: each is one line, from its start until it says how it ended.
            if e.kind == .test, !e.run.isEmpty, let i = out.lastIndex(where: { $0.run == e.run }), out[i].ok == nil {
                var run = out.remove(at: i)
                (run.text, run.passed, run.failed, run.ok, run.ts) = (e.text, e.passed ?? run.passed, e.failed ?? run.failed, e.ok, e.ts)
                out.append(run); names = []
                continue
            }
            guard var last = out.last, last.kind == e.kind else { out.append(e); names = [e.short]; continue }
            switch e.kind {
            case .read:
                if !e.short.isEmpty, !names.contains(e.short) { names.append(e.short) }
                last.count += 1
                let files = names.filter { !$0.isEmpty }
                last.text = files.isEmpty ? "searches the code" : files.count == 1 ? "reads \(files[0])" : "reads \(files.count) files: \(files.suffix(3).joined(separator: ", "))"
            case .change where e.file == last.file: last.count += 1
            case .look where e.text == last.text: last.count += 1
            case .note where e.text == last.text: break
            case .warn where !e.run.isEmpty && e.run == last.run: break                                             // a test says why it fails, and then that it did
            default: out.append(e); names = [e.short]; continue
            }
            last.ts = e.ts
            out[out.count - 1] = last
        }
        return out
    }

    /// How many tests pass. A device runs a part of them only, so the largest run since the last change counts.
    static func passing(_ all: some Sequence<Event>) -> Int? {
        var most: Int?, changed = false
        for e in all {
            if e.kind == .change { changed = true }
            if let n = e.passed { (most, changed) = (changed ? n : max(n, most ?? 0), false) }
        }
        return most
    }

    // MARK: The code

    /// The pieces of a `git diff`, per file: only their changed lines with a line around them.
    static func hunks(_ diff: String) -> [String: [[CodeLine]]] {
        var out: [String: [[CodeLine]]] = [:], file = "", now: [CodeLine] = [], inside = false
        func close() { if now.contains(where: { $0.mark != " " }) { out[file, default: []].append(Array(now.prefix(60))) }; now = [] }
        for l in diff.lines {
            if l.hasPrefix("diff --git ") { close(); inside = false; file = "" }
            else if !inside, l.hasPrefix("+++ b/") { file = String(l.dropFirst(6)); if file.hasSuffix("\t") { file.removeLast() } }       // git ends a path with a space in it so
            else if l.hasPrefix("@@") { close(); inside = !file.isEmpty }
            else if inside, let m = l.first, "+- ".contains(m) { now.append(CodeLine(mark: m, text: String(l.dropFirst()).replacingOccurrences(of: "\t", with: "    ").cut(200))) }
        }
        close()
        return out
    }
    /// Without the spaces that all of its lines begin with.
    static func flush(_ code: [CodeLine]) -> [CodeLine] {
        let deep = code.filter { !$0.text.trimmed.isEmpty }.map { $0.text.prefix { $0 == " " }.count }.min() ?? 0
        return deep == 0 ? code : code.map { CodeLine(mark: $0.mark, text: String($0.text.dropFirst(deep))) }
    }
    private static func counts(_ numstat: String) -> [String: (Int, Int)] {
        numstat.lines.reduce(into: [:]) { let p = $1.split(separator: "\t").map(String.init); if p.count == 3 { $0[p[2]] = (Int(p[0]) ?? 0, Int(p[1]) ?? 0) } }
    }
    /// A commit never changes, and an item is read again every second while somebody works.
    private static let seen = NSCache<NSString, Kept>()
    private final class Kept { let commit: Commit; init(_ c: Commit) { commit = c } }

    private static func commits(_ dir: String, _ range: String) -> [Commit] {
        let git = { (a: [String]) in Sh.run(["git", "-C", dir, "-c", "core.quotepath=off"] + a, timeout: 20) }
        let list = git(["log", "--reverse", "--no-merges", "-40", "--format=%ct%x09%h%x09%s", range])
        return !list.ok ? [] : list.out.lines.compactMap { l in
            let p = l.split(separator: "\t", maxSplits: 2).map(String.init)
            guard p.count == 3, let ts = Double(p[0]) else { return nil }
            let key = "\(dir) \(p[1])" as NSString
            if let k = seen.object(forKey: key) { return k.commit }
            var c = Commit(ts: ts, sha: p[1], title: p[2])
            c.files = counts(git(["show", "--format=", "--numstat", p[1]]).out)
            c.hunks = hunks(git(["show", "--format=", "-U1", "--no-color", p[1]]).out.cut(400_000))
            seen.setObject(Kept(c), forKey: key)
            return c
        }
    }

    // MARK: A work item

    public struct Plan: Sendable {
        public let work: Int, title: String, kind: String, live: Bool, needsOwner: Bool, needsApproval: Bool, done: Bool, stopped: Bool
        public let from: Double, to: Double
        let events: [Event], goals: [Goal], needs: Set<String>, stages: [Stage], checks: [Check], commits: [Commit], shots: [(ts: Double, path: String)]
        /// Work without a break of more than ten minutes: a time-lapse does not show a night.
        public let shifts: [ClosedRange<Double>]
    }

    /// The item to watch in an app: the one that runs, else the one that ran last.
    public static func work(_ project: String) throws -> Int? {
        if let w = try DB.one("SELECT id FROM work WHERE project=? AND state='running' ORDER BY updated DESC LIMIT 1", project) { return w["id"].int }
        return try DB.one("SELECT work_id FROM steps WHERE project=? AND work_id IS NOT NULL ORDER BY id DESC LIMIT 1", project)?["work_id"].int
    }

    /// A studio that was ended in the middle leaves its item "running" until the next start.
    private static func live(_ w: JSON) -> Bool { w["state"].s == "running" && Scheduler.isRunning() }

    /// Changes when there is something new to see, and costs no more than two looks at files and one at the database.
    public static func mark(_ id: Int) -> String {
        let log = (try? FileManager.default.attributesOfItem(atPath: Activity.path(id))) ?? [:]
        let row = ((try? DB.one("SELECT state, stage, updated, (SELECT MAX(id) FROM evidence WHERE work_id=work.id) AS e FROM work WHERE id=?", id)) ?? nil) ?? [:]
        return "\(id) \(log[.size] ?? 0) \(row["state"].s) \(live(row)) \(row["stage"].s) \(row["updated"].dbl) \(row["e"].int)"
    }

    public static func plan(_ id: Int) throws -> Plan {
        guard let w = try DB.work(id), let p = try DB.project(w["project"].s) else { throw StudioError.value("no work #\(id)") }
        let live = live(w), done = w["state"].s == "done", now = Date().timeIntervalSince1970
        let written = ((try? FileManager.default.attributesOfItem(atPath: Activity.path(id)))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? now
        var stages = try DB.q("SELECT name, started, ended FROM spans WHERE work_id=? AND kind='step' ORDER BY started", id).map {
            Stage(node: $0["name"].s, from: $0["started"].dbl, to: $0["ended"].optDbl)
        }
        let steps = try DB.q("SELECT node, model, started, ended, state, summary, result FROM steps WHERE work_id=? ORDER BY id", id)
        if stages.isEmpty { stages = steps.map { Stage(node: $0["node"].s, from: $0["started"].dbl, to: $0["ended"].optDbl) } }          // older than the traces that are kept
        stages = stages.map { s in
            let step = steps.last { $0["node"].s == s.node && $0["started"].dbl >= s.from - 2 && $0["started"].dbl <= (s.to ?? now) }
            var out = Stage(node: s.node, from: s.from, to: s.to ?? (live ? nil : max(s.from, written)))
            guard let step else { return out }
            let report = JSON.parse(step["result"].s) ?? [:]
            let told = step["summary"].s.trimmed, whole = told.last.map { ".!?)”".contains($0) } ?? true               // kept summaries are cut
            (out.model, out.told, out.why) = (step["model"].s, plain(told) + (whole ? "" : "…"), ["qa", "audit"].contains(s.node) ? why(s.node, report, step["summary"].s) : "")
            if s.node == "audit" { out.proven = report["items"].arr.map { $0["proven"].truthy } }
            return out
        }
        // Agents of a command line name files by their full path.
        let dir = p["workdir"].s, events = Track.events(Activity.tail(id, maxBytes: 400_000), written: written, steps: stages.map { $0.from...max($0.from, $0.to ?? now) }).map { e -> Event in
            var e = e
            if e.file.hasPrefix(dir + "/") { e.file = String(e.file.dropFirst(dir.count + 1)) }
            return e
        }
        let checks = try DB.q("SELECT ts, kind, check_name, target, result, summary FROM evidence WHERE work_id=? ORDER BY ts, id", id).compactMap { e -> Check? in
            let kind = e["kind"].s, name = e["check_name"].s, told = e["summary"].s
            guard let at: Station = kind == "owner-observed" ? .you : (kind == "real-device" && name != "agent-test") || kind == "runtime" ? .device : ["mac", "simulator", "command"].contains(kind) && name != "launch" ? .test : nil else { return nil }
            func n(_ of: String) -> Int? { Rx("(\\d+) \(of)").first(told).flatMap { Int($0[1]) } }
            return Check(ts: e["ts"].dbl, station: at, place: kind == "command" ? name : e["target"].s, passed: n("passed"), failed: name == "runtime" ? nil : n("failed"), ok: e["result"].s == "pass", told: told, probe: kind == "runtime")
        }
        // What the owner saw is a step of the way, too.
        stages = (stages + checks.filter { $0.station == .you }.map { Stage(node: "owner", from: $0.ts, to: $0.ts) }).sorted { $0.from < $1.from }

        let seen = try DB.q("SELECT id, ts FROM evidence WHERE work_id=?", id).reduce(into: [Int: Double]()) { $0[$1["id"].int] = $1["ts"].dbl }
        let items = ((try? Proof.report(id)) ?? [:])["items"].arr, hands = Checks.commands((try? DB.project(w["project"].s)) ?? [:]).isEmpty      // else no step of this work runs on a device
        let needs = Set(items.flatMap { $0["needs"].strings }).subtracting(hands ? [] : ["real-device"])
        let goals = items.map { i -> Goal in
            let proof = i["proof"].obj.sorted { $0.key < $1.key }.map(\.value.s), told = proof.joined(separator: " ") + i["failed"].s
            let at = Rx("#(\\d+) ").all(told).compactMap { Int($0[1]).flatMap { seen[$0] } }.max()
            let state: Goal.State = i["status"].s == "proven" ? .proven : i["status"].s == "failed" ? .failed : done ? .closed : !live && !Set(i["missing"].strings).isDisjoint(with: ["owner", "real-device"]) ? .yours : .open
            return Goal(id: i["id"].s, text: i["criterion"].s.trimmed, state: state, by: state == .proven ? by(i["proof"].obj.mapValues(\.s)) : state == .failed ? i["failed"].s.cut(200) : "", at: at)
        }

        let s = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", id)?["state"].s) ?? [:]
        var commits: [Commit] = s["base"].s.isEmpty ? [] : Track.commits(dir, "\(s["base"].s)..\(live ? "HEAD" : firstNonEmpty(s["tip"].s, s["candidate_sha"].s, "HEAD"))")
        if live {
            let open = Sh.run(["git", "-C", dir, "-c", "core.quotepath=off", "diff", "HEAD", "-U1", "--no-color"], timeout: 20)
            let new = Sh.run(["git", "-C", dir, "-c", "core.quotepath=off", "ls-files", "--others", "--exclude-standard"], timeout: 20)
            let added = !new.ok ? [] : new.out.lines.filter { !$0.isEmpty }.prefix(40).compactMap { f -> (String, [CodeLine])? in
                let full = Files.join(dir, f)
                guard Files.size(full) < 200_000, let text = Files.read(full), !text.contains("\0") else { return nil }
                return (f, (text.hasSuffix("\n") ? text.lines.dropLast() : text.lines[...]).map { CodeLine(mark: "+", text: $0.replacingOccurrences(of: "\t", with: "    ").cut(200)) })
            }
            if (open.ok && !open.out.isEmpty) || !added.isEmpty {
                var c = Commit(ts: .infinity, sha: "", title: "being written")
                c.files = counts(Sh.run(["git", "-C", dir, "-c", "core.quotepath=off", "diff", "HEAD", "--numstat"], timeout: 20).out)
                c.hunks = hunks(open.out.cut(400_000))
                for (f, code) in added { c.files[f] = (code.count, 0); c.hunks[f] = [Array(code.prefix(60))] }          // git shows no difference for a file it does not know yet
                commits.append(c)
            }
        }
        let folder = Files.join(Config.home(), "artifacts", w["project"].s, "w\(id)")
        let shots = Files.ls(folder).filter { $0.hasPrefix("ui-") && $0.hasSuffix(".png") }.compactMap { n -> (ts: Double, path: String)? in
            let f = Files.join(folder, n)
            return ((try? FileManager.default.attributesOfItem(atPath: f))?[.modificationDate] as? Date).map { ($0.timeIntervalSince1970, f) }
        }.sorted { $0.ts < $1.ts }

        let times = (events.map(\.ts) + stages.map(\.from) + stages.compactMap(\.to) + (live ? [now] : [])).sorted(), from = times.first ?? w["created"].dbl
        // A step can be silent for longer than that. One of many hours was cut off, and its end is the next start of the studio.
        let whole = stages.map { $0.from...max($0.from, $0.to ?? now) }.filter { $0.upperBound - $0.lowerBound < 4 * 3600 }
        let shifts = (times.map { $0...$0 } + whole).sorted { $0.lowerBound < $1.lowerBound }.reduce(into: [ClosedRange<Double>]()) { all, r in
            if let last = all.last, r.lowerBound - last.upperBound < 600 { all[all.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound) } else { all.append(r) }
        }
        return Plan(work: id, title: w["title"].s, kind: w["kind"].s, live: live, needsOwner: Workflow.needsCheck(w), needsApproval: w["state"].s == "waiting_approval", done: done, stopped: w["state"].s == "blocked", from: from, to: live ? now : times.last ?? from,
                    events: events, goals: goals, needs: needs, stages: stages, checks: checks, commits: commits, shots: shots, shifts: shifts)
    }

    /// What showed a goal, from its proofs (`Proof`): each names its source, and "owner …" is the owner's word, also where a test or a device was needed.
    static func by(_ proof: [String: String]) -> String {
        var out: [String] = []
        func shown(_ need: String) -> String? { proof[need].flatMap { $0.hasPrefix("owner ") ? nil : $0 } }
        if let tests = shown("automated") { out.append(Rx("(\\d+) passed").first(tests).map { $0[1] == "1" ? "1 test" : "\($0[1]) tests" } ?? "tests") }
        if shown("real-device") != nil { out.append("a real device") }
        if proof.values.contains(where: { $0.hasPrefix("owner ") }) { out.append("you") }
        return out.isEmpty ? "" : "shown by " + (out.count > 1 ? out.dropLast().joined(separator: ", ") + " and " + out.last! : out[0])
    }
}

extension Track.Plan {
    /// The work at a moment.
    public func at(_ t: Double) -> Track.Picture {
        var p = Track.Picture()
        let past = events.prefix { $0.ts <= t }, now = stages.last { $0.from <= t && ($0.to ?? .infinity) > t } ?? stages.last { $0.from <= t }
        let working = live && t >= to - 5
        p.live = working
        p.minutes = shifts.reduce(0) { $0 + max(0, min(t, $1.upperBound) - $1.lowerBound) } / 60
        p.feed = Track.merged(past.suffix(80)).suffix(14)
        let crew = Track.crew(now?.node ?? "")
        (p.stage, p.crew, p.icon, p.model, p.since) = (now?.node ?? "", crew.name, crew.icon, now?.model ?? "", now?.from ?? from)
        let act = p.feed.last { ![.note, .begin, .say, .end].contains($0.kind) && $0.ts >= p.since - 1 }
        p.doing = act.map { ["read", "change", "look", "review", "test"].contains($0.kind.rawValue) && !$0.text.hasPrefix("QA") && $0.text.first?.isLowercase == true ? $0.text : crew.does } ?? crew.does

        // What has its proof by then is proven. How the others end is not known before the end.
        p.goals = goals.map { g in
            guard g.at.map({ $0 > t }) ?? (t < to) else { return g }
            return Track.Goal(id: g.id, text: g.text, state: .open)
        }
        p.rounds = rounds(t, p.goals, working: working)
        // An audit has said by then which of them are proven.
        if t < to, let said = p.rounds.flatMap(\.cells).last(where: { $0.station == .proof && $0.to != nil && $0.goals.count == p.goals.count })?.goals {
            for i in p.goals.indices where said[i] && p.goals[i].state == .open { p.goals[i].state = .proven }
        }

        let edited = past.filter { $0.kind == .change }
        p.edits = edited.count
        let counted = past.last { $0.passed != nil || $0.failed != nil }
        (p.passed, p.failed) = (counted?.failed ?? 0) > 0 ? (counted?.passed, counted?.failed ?? 0) : (Track.passing(past), 0)
        let done = commits.filter { $0.ts <= t || ($0.ts == .infinity && working) }
        var size: [String: (Int, Int)] = [:], times: [String: Int] = [:], order: [String] = []
        for e in edited where !e.file.isEmpty { times[e.file, default: 0] += 1; order.removeAll { $0 == e.file }; order.append(e.file) }
        for c in done { for (f, n) in c.files { size[f] = ((size[f]?.0 ?? 0) + n.0, (size[f]?.1 ?? 0) + n.1); if !order.contains(f) { order.insert(f, at: 0) } } }
        p.files = order.reversed().map { ($0, times[$0] ?? 0, size[$0]?.0 ?? 0, size[$0]?.1 ?? 0) }

        // The code of the last change: the piece of the commit that holds it, or of what is being written.
        if let e = edited.last(where: { e in commits.contains { $0.ts >= e.ts - 1 && $0.hunks[e.file] != nil } }), let c = commits.first(where: { $0.ts >= e.ts - 1 && $0.hunks[e.file] != nil }), let all = c.hunks[e.file], !all.isEmpty {
            let start = commits.last { $0.ts < e.ts - 1 }?.ts ?? 0, k = edited.filter { $0.file == e.file && $0.ts > start }.count
            (p.code, p.codeFile, p.codeFrom) = (Track.flush(all[max(0, k - 1) % all.count]), e.file, c.sha)
        } else if let c = done.last, let (f, all) = c.hunks.sorted(by: { $0.key < $1.key }).first { (p.code, p.codeFile, p.codeFrom) = (Track.flush(all[0]), f, c.sha) }
        if let s = shots.last(where: { $0.ts <= t }) { (p.shot, p.shotAt) = (s.path, s.ts) }
        return p
    }

    /// The moment that a time-lapse shows after `share` (0…1) of its length: breaks are left out.
    public func moment(_ share: Double) -> Double {
        let all = shifts.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        var left = all * min(1, max(0, share))
        for s in shifts { let d = s.upperBound - s.lowerBound; if left <= d { return s.lowerBound + left }; left -= d }
        return to
    }
    /// The other way round: where on the line a moment is.
    public func share(_ t: Double) -> Double {
        let all = shifts.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        return all <= 0 ? 1 : min(1, shifts.reduce(0) { $0 + max(0, min(t, $1.upperBound) - $1.lowerBound) } / all)
    }
    /// The steps as pieces of that line.
    public var pieces: [(node: String, from: Double, to: Double)] {
        stages.map { ($0.node, share($0.from), share($0.to ?? to)) }.filter { $0.2 > $0.1 }
    }
}
