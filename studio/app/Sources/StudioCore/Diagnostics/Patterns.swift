// What keeps going wrong: the failures of the last days in a few patterns, each with its cause (so it is plain who has to act), what it
// means, what to do, and whether it still happens. A decision about one is kept with its reason, and the pattern speaks up when it returns.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Patterns {
    /// Where a failure comes from. Only some of them are defects: a red test is what tests are for.
    public enum Cause: String, CaseIterable, Sendable {
        case studio, provider, setup, unknown, limit, model, app, owner

        public var label: String {
            switch self {
            case .studio: return "Studio"
            case .provider: return "Provider"
            case .setup: return "This Mac or device"
            case .unknown: return "Not known yet"
            case .limit: return "Budget"
            case .model: return "Agent's slip"
            case .app: return "App under test"
            case .owner: return "Waits for you"
            }
        }
        /// Somebody has to change something, or it goes on. The others correct themselves or are no failures.
        public var needsFix: Bool { [.studio, .provider, .setup, .unknown].contains(self) }
    }

    /// Whether it still happens. `untested`: not seen since the last change, but too few calls to tell.
    public enum State: String, Sendable { case active, returned, untested, gone, expected }

    struct Rule {
        let id: String, cause: Cause, title: String
        var kinds: Set<String> = ["tool", "agent", "step", "retry", "work"]
        var name: Rx? = nil, error: Rx? = nil
        /// One pattern for each tool or step; without it one for all of them.
        var each = false
        let means: String, todo: String
        var look: [String] = []
    }

    /// Only what talks to a model can fail because of a provider. A red build says "401" too, as a line number.
    private static let talks: Set<String> = ["agent", "retry", "step", "work"]
    private static let noCheck = Rx("^(?!(verify|device)$)")

    /// The first that fits decides. `%` in a title stands for the tool or step.
    static let rules: [Rule] = [
        Rule(id: "owner-check", cause: .owner, title: "Finished work waits for your check", kinds: ["work", "step"],
             error: Rx("^(verification needed|QA findings need the owner|waiting:)|needs? the owner|owner (check|confirms)", ci: true),
             means: "The studio has done its part. A real device or your eyes have to confirm the rest.", todo: "Answer the question on Home."),
        Rule(id: "budget", cause: .limit, title: "Items used up their token budget",
             error: Rx("token budget", ci: true), means: "The item stopped instead of spending more tokens than you allow.",
             todo: "Look at what it spent them on (Work item). A smaller task costs less than a larger budget; the budget is under Run settings."),
        Rule(id: "model-refused", cause: .provider, title: "A plan does not offer the chosen model", kinds: talks, name: noCheck,
             error: Rx("model is not supported|model_not_found|does not exist or you do not have access|not have access to (the )?model", ci: true),
             means: "Every call with this model fails, so its steps go to another provider or stop.", todo: "Choose another model for the specialist (Specialists), or update the provider's command line tool.",
             look: ["Sources/StudioCore/Models/Models.swift"]),
        Rule(id: "sign-in", cause: .provider, title: "A provider is signed out", kinds: talks, name: noCheck,
             error: Rx("not logged in|please (run /)?login|invalid api key|authentication_error|(status|http|error|code):?\\s*\\(?401\\b", ci: true),
             means: "No step can use this provider.", todo: "Sign in again: Run settings, Manage providers."),
        Rule(id: "provider-limit", cause: .provider, title: "A provider was busy or out of quota", kinds: talks, name: noCheck,
             error: Rx("usage limit|rate.?limit|hit your .*limit|no eligible provider|overloaded|(status|http|error|code):?\\s*\\(?(429|529|503)\\b", ci: true),
             means: "The studio waits or changes to another provider by itself.", todo: "Nothing, unless it stops work often: then set a second provider or change the reserve (Usage)."),
        Rule(id: "no-such-tool", cause: .studio, title: "Agents call tools by names that do not exist", kinds: ["tool"],
             error: Rx("no such tool available|unknown tool|tool .*not found", ci: true),
             means: "Each such call costs the agent a turn until it finds the full name.", todo: "Name the tools in the instructions as the agent sees them, or give the role the missing tool.",
             look: ["Sources/StudioCore/Work/Experts.swift", "Sources/StudioCore/Surfaces/MCPServer.swift"]),
        Rule(id: "tool-timeout", cause: .studio, title: "% took longer than the agent waits", kinds: ["tool"],
             error: Rx("timed out awaiting tools/call|tool call timed out", ci: true), each: true,
             means: "The tool may still finish, but the agent never sees the answer and calls it again.", todo: "Raise the time the provider's command line tool waits for a tool, or make the tool answer sooner.",
             look: ["Sources/StudioCore/Models/Providers.swift", "SwilChain: Sources/SwilChainBackends/CodexBackend.swift"]),
        Rule(id: "silent", cause: .studio, title: "% failed without a reason", error: Rx("^\\s*(failed|error|unknown error)?\\s*$", ci: true), each: true,
             means: "Nobody can learn from it, neither you nor the next agent.", todo: "Record what the tool answered where the failure is written down.",
             look: ["Sources/StudioCore/Diagnostics/Spans.swift", "SwilChain: Sources/SwilChainBackends/CLIStream.swift"]),
        Rule(id: "answer-form", cause: .model, title: "Agents' final answers had the wrong form", kinds: ["tool"],
             error: Rx("InputValidationError|not match required schema|could not be parsed as JSON", ci: true),
             means: "The answer is refused and the agent sends it again. It costs a turn, nothing is lost.", todo: "If it grows, make the schema of that answer smaller.",
             look: ["Sources/StudioCore/Composition/Schemas.swift"]),
        Rule(id: "setup", cause: .setup, title: "%: this Mac was not ready",
             error: Rx("approve the studio once|no VS Code window|Simulator\\.app did not open|(Accessibility|Screen Recording) permission|command not found|not installed|No space left|screen is locked", ci: true), each: true,
             means: "The tool works, but needs something that was missing or closed.", todo: "Do what the message asks for, once."),
        Rule(id: "device", cause: .setup, title: "The iPhone or iPad did not take part",
             error: Rx("install or launch failed|install\\+launch|device .*(locked|unavailable|not (connected|found))|provisioning|Developer Mode|unlock", ci: true),
             means: "Installing or starting the app on the device failed, so its check has to run again.", todo: "Connect and unlock the device and keep it awake, then run the check again."),
        Rule(id: "red", cause: .app, title: "Tests and builds of your apps were red", kinds: ["tool", "step"],
             name: Rx("apple_(test|build)|project_check|RunSomeTests|RunAllTests|BuildProject|^verify$|^device$"),
             means: "That is what they are for: the agent sees what is wrong and repairs it.", todo: "Nothing. Whether an item goes round in circles is under Time."),
        Rule(id: "stopped", cause: .owner, title: "Items stopped and asked you", kinds: ["work"],
             means: "The studio could not go on without an answer.", todo: "Answer on Home, or cancel the item."),
        Rule(id: "refused", cause: .model, title: "% refused what an agent asked for", kinds: ["tool"], error: Rx("^\\s*FAIL\\b"), each: true,
             means: "The tool said why, and the agent went on.", todo: "If it grows, say the rule in the tool's description or accept what agents mean.",
             look: ["Sources/StudioCore/Surfaces/MCPServer.swift"]),
    ]
    static let other = Rule(id: "other", cause: .unknown, title: "% failed", means: "No known cause fits this message.",
                            todo: "Open the work item and read what led to it.")

    static func rule(_ kind: String, _ name: String, _ error: String) -> Rule {
        rules.first { r in r.kinds.contains(kind) && (r.name?.test(name) ?? true) && (r.error?.test(error) ?? true) } ?? other
    }
    static func cause(_ kind: String, _ name: String, _ error: String) -> Cause { rule(kind, bare(name), error).cause }

    /// The short name of a tool of the studio; any other name stays as it is. Claude Code and Codex write mcp__studio__term_run, Gemini CLI mcp_studio_term_run.
    static func own(_ name: String) -> String {
        for start in ["mcp__studio__", "mcp_studio_"] where name.hasPrefix(start) { return String(name.dropFirst(start.count)) }
        return name
    }

    /// `mcp__studio__term_run` and `term_run` are the same tool to a reader; a shell command is "shell".
    public static func bare(_ name: String) -> String {
        let name = own(name)
        if name.hasPrefix("shell:") { return "shell" }
        guard name.hasPrefix("mcp__"), let r = name.dropFirst(5).range(of: "__") else { return name }
        return String(name[r.upperBound...])
    }

    public struct Pattern {
        public let id: String, cause: Cause, title: String, means: String, todo: String
        var look: [String] = [], kind = ""
        /// Failures in the period, in the one before it, and for each day of it (oldest first).
        public internal(set) var count = 0, before = 0, days: [Int] = []
        /// The tools or steps it happened in, how often these were called, how often the agent's next try worked, and the seconds it took.
        public internal(set) var names: [String] = [], calls = 0, recovered = 0, lost = 0.0
        public internal(set) var works: [Int] = [], last = 0.0, examples: [JSON] = []
        /// Since the version or the decision `since`: failures, calls, and how many calls without a failure would prove that it is gone.
        public internal(set) var state = State.active, since = "", after = 0, chances = 0, needed = 0
        public internal(set) var history: [JSON] = []
        /// Decided, and waiting for proof or accepted.
        var decided = false
        /// Different items or days it happened in: ten failures of one item in one minute are one incident.
        var incidents = 0

        /// Worth a look now: somebody has to act, it was more than a slip, and nobody has yet.
        public var attention: Bool {
            guard cause.needsFix else { return false }
            return state == .returned || (count >= 3 && incidents >= 2 && !decided && (state == .active || state == .untested))
        }
        public var json: JSON {
            ["id": J(id), "cause": J(cause.rawValue), "cause_label": J(cause.label), "title": J(title), "means": J(means), "todo": J(todo), "count": .int(count), "before": .int(before),
             "days": .array(days.map { .int($0) }), "names": J(names), "calls": .int(calls), "recovered": .int(recovered), "lost_s": .double(lost), "works": .array(works.map { .int($0) }),
             "last": .double(last), "examples": .array(examples), "state": J(state.rawValue), "since": J(since), "after": .int(after), "chances": .int(chances), "needed": .int(needed),
             "history": .array(history), "attention": .bool(attention), "decided": .bool(decided), "proof": J(proof), "extent": J(extent)]
        }
        /// How much of it there was: "12 of 79 calls of term_run. After 10 of them the next try worked. They took 4 min."
        public var extent: String {
            let what = names.prefix(4).joined(separator: ", ")
            guard ["tool", "agent", "step"].contains(kind), calls >= count else { return "\(Diag.count(count, "time")) in \(Diag.count(works.count, "work item"))." }
            return "\(count) of \(calls) \(kind == "tool" ? "calls" : "runs") of \(what)." + (recovered > 0 ? " After \(recovered) of them the next try worked." : "") + (lost >= 1 && cause != .owner ? " They took \(Diag.dur(lost))." : "")
        }
        /// Why it is in its state, in one sentence.
        public var proof: String {
            switch state {
            case .active: return since.isEmpty ? "" : "Still happens: \(after)× since \(since)."
            case .returned: return "It came back: \(after)× since it was marked as fixed."
            case .untested: return chances == 0 ? "Not tried since \(since). About \(needed) calls without a failure would prove that it is gone."
                                                : "Not seen in \(chances) call\(chances == 1 ? "" : "s") since \(since). \(needed) would prove that it is gone."
            case .gone: return "Gone: not once in \(chances) calls since \(since)."
            case .expected: return "Accepted as it is."
            }
        }
    }

    /// The patterns of the last `days`, those that need somebody first.
    public static func find(days: Int = 7) throws -> [Pattern] { try find(days: days, db: Diag.Handle(Config.dbPath())) }

    static func find(days: Int = 7, db: Diag.Handle) throws -> [Pattern] {
        let t = now(), span = Double(max(1, days)) * 86400, from = t - span
        let read = try db.rows("SELECT id, parent, work_id, kind, name, COALESCE(provider,'') provider, CASE WHEN ok=0 THEN COALESCE(error,'') END error, started, dur_s, ok "
            + "FROM spans WHERE started>=? AND ended IS NOT NULL AND COALESCE(error,'') NOT LIKE ? ORDER BY id", [from - span, Diag.cutOff + "%"])
        let rows = read.rows.map { JSON.object(Dictionary(zip(read.cols, $0), uniquingKeysWith: { a, _ in a })) }
        // A failed call fails its agent, that the step and that the item: only the innermost counts.
        let carried = Set(rows.filter { !$0["ok"].truthy && ["agent", "step"].contains($0["kind"].s) }.map { $0["parent"].int })
        var good: [String: Int] = [:]                                  // the newest success of a tool in an agent's run
        for r in rows where r["ok"].truthy && r["kind"].s == "tool" { good["\(r["parent"].int) \(bare(r["name"].s))"] = r["id"].int }
        var found: [String: Pattern] = [:], hits: [String: [JSON]] = [:]
        for r in rows where !r["ok"].truthy && !(["step", "work"].contains(r["kind"].s) && carried.contains(r["id"].int)) {
            let kind = r["kind"].s, name = bare(r["name"].s), error = r["error"].s, rule = rule(kind, name, error)
            var id = rule.id
            if rule.each { id += "-" + slugged(name) }
            if rule.id == "other" { id += "-" + slugged(name).cut(24) + "-" + String(sha256Hex(kind + name + Diag.signature(error)).prefix(6)) }
            if found[id] == nil {
                let what = kind == "tool" ? name : "\(kind) \(name.cut(60))"
                found[id] = Pattern(id: id, cause: rule.cause, title: rule.title.replacingOccurrences(of: "%", with: what), means: rule.means, todo: rule.todo, look: rule.look, kind: kind)
            }
            hits[id, default: []].append(r)
        }
        let marks = (try? DB.kvGet(key)) ?? [:], update = Updates.latest(), today = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: t))
        return found.values.compactMap { p in
            var p = p
            let all = hits[p.id] ?? [], mine = all.filter { $0["started"].dbl >= from }
            guard !mine.isEmpty else { return nil }
            p.count = mine.count; p.before = all.count - mine.count
            p.days = (0..<max(1, days)).reversed().map { back in
                let start = Calendar.current.date(byAdding: .day, value: -back, to: today)!.timeIntervalSince1970, end = back == 0 ? .infinity : start + 86400
                return mine.filter { ($0["started"].dbl >= start || back == days - 1) && $0["started"].dbl < end }.count
            }
            p.names = Array(NSOrderedSet(array: mine.map { bare($0["name"].s) })) as? [String] ?? []
            // A retry is recorded for failures only: what was tried are the agents' runs.
            let names = Set(p.names), kinds = Set(mine.map { $0["kind"].s }).subtracting(["retry"])
            let tried = rows.filter { kinds.isEmpty ? $0["kind"].s == "agent" : kinds.contains($0["kind"].s) && names.contains(bare($0["name"].s)) }
            p.calls = tried.filter { $0["started"].dbl >= from }.count
            p.recovered = mine.filter { ($0["kind"].s == "tool") && (good["\($0["parent"].int) \(bare($0["name"].s))"] ?? 0) > $0["id"].int }.count
            p.lost = mine.reduce(0) { $0 + $1["dur_s"].dbl }
            p.works = Array(Set(mine.map { $0["work_id"].int }).subtracting([0])).sorted()
            p.incidents = max(p.works.count, p.days.filter { $0 > 0 }.count)
            p.last = mine.map { $0["started"].dbl }.max() ?? 0
            var seen = Set<String>()
            for r in mine.reversed() where seen.insert(Diag.signature(r["error"].s)).inserted && p.examples.count < 3 {
                p.examples.append(["span": r["id"], "work": r["work_id"], "at": r["started"], "name": J(bare(r["name"].s)), "error": J(Diag.flat(Diag.scrub(tags.sub(r["error"].s, "")).replacingOccurrences(of: "\\n", with: " "), 240))])
            }

            // still there? Judged from the last decision, else from the last update of the studio
            let mark = marks[p.id], base = mark["state"].s == "fixed" ? mark["at"].dbl : update?.at ?? 0
            p.history = mark["history"].arr
            p.decided = ["fixed", "expected"].contains(mark["state"].s)
            p.since = mark["state"].s == "fixed" ? "it was marked as fixed" : update?.version ?? ""
            guard mark["state"].s != "expected" else { p.state = .expected; return p }
            guard base > 0 else { return p }
            p.after = all.filter { $0["started"].dbl > base }.count
            p.chances = tried.filter { $0["started"].dbl > base }.count
            let earlier = tried.count - p.chances, rate = earlier > 0 ? min(1, Double(all.count - p.after) / Double(earlier)) : 1
            p.needed = calls(toProve: rate)
            if p.after > 0 { p.state = p.decided ? .returned : .active } else { p.state = p.chances >= p.needed ? .gone : .untested }
            return p
        }.sorted { a, b in
            (a.attention ? 0 : 1, a.cause.needsFix ? 0 : 1, a.state == .gone || a.state == .expected ? 1 : 0, -a.count, a.id)
                < (b.attention ? 0 : 1, b.cause.needsFix ? 0 : 1, b.state == .gone || b.state == .expected ? 1 : 0, -b.count, b.id)
        }
    }

    /// How many calls in a row without the failure leave less than 5% for luck, when a share `rate` of them failed before. One good run proves little.
    static func calls(toProve rate: Double) -> Int {
        guard rate < 1 else { return 3 }
        guard rate > 0 else { return 1 }
        return max(3, Int((log(0.05) / log(1 - rate)).rounded(.up)))
    }

    /// What a command line tool puts around an error.
    private static let tags = Rx("^\\s*(<tool_use_error>)?\\s*Error: |</?tool_use_error>")

    static func slugged(_ s: String) -> String { Rx("[^a-z0-9]+").sub(s.lowercased(), "-").trimmingCharacters(in: CharacterSet(charactersIn: "-")) }

    // MARK: decisions

    static let key = "diagnostics_patterns"

    /// Remember what was decided about a pattern: `fixed` (it is watched and speaks up when it returns), `expected` (never again) or `open`.
    public static func mark(_ id: String, as state: String, note: String, by actor: String = "studio") throws {
        guard ["fixed", "expected", "open"].contains(state) else { throw StudioError.value("a pattern is marked as fixed, expected or open") }
        guard let p = try find(days: 30).first(where: { $0.id == id }) else { throw StudioError.value("no failure pattern \(id) in 30 days; `studio diag patterns` lists them") }
        let why = DB.redact(note).trimmed.cut(400)
        guard state == "open" || !why.isEmpty else { throw StudioError.value("say what was changed, or why it is accepted: the next one who looks at it will want to know") }
        let entry: JSON = ["state": J(state), "note": J(why), "at": .double(now()), "by": J(actor), "version": J(Updates.latest()?.version ?? "")]
        try DB.kvChange(key) { all in
            let old = all[id]["history"].arr
            all[id] = ["state": J(state), "at": entry["at"], "title": J(p.title), "history": .array((state == "open" && why.isEmpty ? old : old + [entry]).suffix(20).map { $0 })]
        }
        try DB.audit("diagnostics.marked", actor: actor, ref: id, ["state": J(state), "note": J(why)])
    }

    // MARK: hand it over

    /// Everything somebody needs who has never seen the failure: what happens, how it looks, where to look, what was tried, and when it is done.
    public static func brief(_ id: String, days: Int = 7) throws -> String {
        var found = try find(days: days).first { $0.id == id }
        if found == nil { found = try find(days: 30).first { $0.id == id } }
        guard let p = found else { throw StudioError.value("no failure pattern \(id); `studio diag patterns` lists them") }
        var out = ["# Fix a failure that keeps happening in Game Studio: \(impersonal(p.title))", "",
                   "In \(p.days.count) days: \(impersonal(p.extent)) \(Diag.count(p.works.count, "work item")); the \(p.days.count) days before: \(p.before)×. Cause: \(p.cause.label.lowercased()). \(p.means)",
                   "Suggested: \(p.todo)", "", "## How it looks (secrets and names removed)"]
        for e in p.examples {
            out.append("- \(impersonal(e["name"].s)), work #\(e["work"].int), \(fmtTime(e["at"].dbl, "d MMM HH:mm")): \(impersonal(e["error"].s))")
            let near = try DB.q("SELECT name FROM (SELECT id, name FROM spans WHERE parent=(SELECT parent FROM spans WHERE id=?) AND id BETWEEN ? AND ? ORDER BY id)",
                                e["span"], e["span"].int - 3, e["span"].int + 2).map { $0["name"].s.hasPrefix("shell:") ? "shell" : impersonal(Diag.scrub($0["name"].s)).cut(60) }   // a shell call is named after its command
            if near.count > 1 { out.append("  calls around it: " + near.joined(separator: " → ")) }
        }
        out += ["", "## Where to look (in azarga/studio/app)"] + (p.look.isEmpty ? ["- `studio outline Sources \(p.names.first ?? "")`"] : p.look.map { "- \($0)" })
        out.append("- `studio diag trace \(p.works.last ?? 0)` shows a run with it")
        if !p.history.isEmpty {
            out += ["", "## Tried before. Do not repeat what did not hold"] + p.history.map { h in
                "- \(fmtTime(h["at"].dbl, "d MMM yyyy")) \(h["version"].s) \(h["state"].s): \(impersonal(h["note"].s))"
            }
            if !p.proof.isEmpty { out.append("- Now: \(p.proof)") }
        }
        out += ["", "## Done when", "1. A test shows the failure without the change: `studio red \"swift test --filter …\"`.", "2. The checks pass: `./check.sh pinned`.",
                "3. `studio diag handled \(id) \"what was changed\"`. The pattern then counts calls and says by itself whether it is gone or came back."]
        return out.joined(separator: "\n")
    }

    /// Recorded text without what tells whose Mac and which app it was: a brief is pasted into other tools, and from there into public repositories.
    static func impersonal(_ text: String) -> String {
        var s = text
        for p in ((try? DB.q("SELECT name, slug, bundle_id, workdir FROM projects")) ?? []) {
            for (secret, instead) in [(p["workdir"].s, "APP"), (p["bundle_id"].s, "com.example.app"), (p["name"].s, "pilot app"), (p["slug"].s, "pilot-app")] where secret.count > 2 {
                s = Rx("(?<![\\w])" + NSRegularExpression.escapedPattern(for: secret) + "(?![\\w])", ci: true).sub(s, instead)
            }
        }
        s = s.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        s = s.replacingOccurrences(of: "(\\p{Lu}[\\p{L}-]+ ){0,2}\\p{Lu}[\\p{L}-]+['’]s (iPhone|iPad|Mac|Apple)", with: "the owner's $2", options: .regularExpression)
        for name in [NSFullUserName(), NSUserName()] where name.count > 2 { s = Rx("\\b" + NSRegularExpression.escapedPattern(for: name) + "\\b", ci: true).sub(s, "the owner") }
        return s
    }

    /// For `studio diag patterns` and the owner's tool: one line each, two for those that need somebody.
    static func lines(_ all: [Pattern]) -> [String] {
        all.flatMap { p -> [String] in
            let head = "\(p.attention ? "!" : "·") \(p.id): \(p.count)× \(p.title) [\(p.cause.label)]" + (p.before > 0 ? ", \(p.before)× in the period before" : "")
            return [head] + (p.attention || p.decided ? ["    " + [p.proof, "→ " + p.todo].filter { !$0.isEmpty }.joined(separator: " ")] : [])
        }
    }
}

/// Which versions of the studio ran since when, so that a failure from before an update is not taken for one that goes on.
public enum Updates {
    static let key = "studio_versions"

    /// The version of the toolkit that the studio uses, which is its own.
    public static func running() -> String { JSON.parse(Files.read(Files.join(Config.toolkit(), ".claude-plugin", "plugin.json")))?["version"].s ?? "" }

    /// The window and the scheduler call this when they start. Without `at`, the first record of an installed app is when it was installed.
    public static func note(_ version: String = running(), at: Double? = nil) throws {
        guard !version.isEmpty, latest()?.version != version else { return }
        let installed = Bundle.main.bundlePath.hasSuffix(".app") ? Files.mtime(Files.join(Bundle.main.bundlePath, "Contents", "Info.plist")) : 0
        try DB.kvChange(key) { all in
            let list = all["list"].arr
            guard list.last?["version"].s != version else { return }
            all["list"] = .array((list + [["version": J(version), "at": .double(at ?? (installed > 0 ? installed : now()))]]).suffix(50).map { $0 })
        }
    }

    public static func latest() -> (version: String, at: Double)? {
        guard let last = (try? DB.kvGet(key))?["list"].arr.last else { return nil }
        return (last["version"].s, last["at"].dbl)
    }
}
