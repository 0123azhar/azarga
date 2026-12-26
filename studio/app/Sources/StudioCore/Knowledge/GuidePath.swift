// What the Guide screen shows besides the catalogue: each capability in one line, an answer while somebody types, the way of an item through
// the studio with what was recorded on it, and the manuals in sections.
@_spi(Internal) import SwilChainCore
import Foundation

extension Guide {
    // ---------------------------------------------------------------- in one line
    /// What each capability is for, in one line and in the words somebody would ask with. A test asks for a line for each.
    static let lines: [String: (line: String, icon: String)] = [
        "demo": ("Watch one feature go through every step, without an account.", "play.circle"),
        "apps": ("Start a new app or bring in one you have, and choose its devices.", "plus.app"),
        "work": ("Say what you want in plain words; pause, resume or cancel it.", "text.bubble"),
        "decisions": ("See what waits for your answer, and answer with one click.", "hand.raised"),
        "proof": ("See the proof for each thing you asked for, before it counts as done.", "checkmark.seal"),
        "folders": ("Let the studio work in your folder or in a copy of its own.", "folder"),
        "factory": ("Label a GitHub issue and get a tested pull request.", "arrow.triangle.pull"),
        "restore": ("Save an app's code and data, and go back to it later.", "arrow.counterclockwise"),
        "specialists": ("Choose who does which step, with which model and token limits.", "person.2"),
        "usage": ("See what is left of your plans, what used it, and when work goes on.", "chart.bar"),
        "debug": ("Find out why something keeps failing, and repair it.", "stethoscope"),
        "bench": ("Compare the studio with a single agent on the same tasks.", "gauge.with.dots.needle.50percent"),
        "search": ("Let the specialists look things up in your code, documents and tests.", "magnifyingglass"),
        "prefs": ("Say once what every specialist must always do.", "slider.horizontal.3"),
        "lessons": ("See what the studio learned from mistakes that it repaired.", "lightbulb"),
        "board": ("See the notes that agents leave for the next one.", "note.text"),
        "workbench": ("Commands for an assistant, or for you, in a terminal.", "terminal"),
        "components": ("See what the studio is built from, and switch parts off.", "square.stack.3d.up"),
        "guide": ("Find anything in here; agents and remote apps read it, too.", "questionmark.circle"),
        "agent": ("Ask in a chat, and let an agent operate the studio for you.", "sparkles"),
        "phone": ("Talk to the studio from your phone, and hear when it needs you.", "message"),
        "remote": ("Let ChatGPT or Claude use the studio from anywhere.", "globe"),
        "connections": ("Connect Claude Code, Codex, VS Code, Xcode and other tools.", "point.3.connected.trianglepath.dotted"),
        "devtools": ("What agents use to read, change and run an app's code.", "wrench.and.screwdriver"),
        "health": ("Check that everything is ready and safe.", "checkmark.shield"),
        "updates": ("Get the newest version with one click, and keep the one before.", "arrow.down.circle"),
        "organisation": ("Fix the rules for a company's Macs, and collect the audit log.", "building.2"),
        "apple": ("Sign in to App Store Connect for TestFlight and releases.", "key"),
        "privacy": ("See when an agent uses the screen, and stop it.", "eye"),
    ]

    // ---------------------------------------------------------------- while somebody types
    private static let small: Set<String> = ["a", "an", "and", "the", "to", "of", "in", "on", "for", "with", "is", "are", "do", "does", "i", "my", "me", "it", "how", "what", "can", "should", "when", "where", "why", "which", "who", "from", "or", "be", "into", "get", "use", "make"]
    /// Words that people use for something that the catalogue calls by another name.
    private static let also: [String: [String]] = [
        "demo": ["try", "trial", "tour", "example", "sample", "free", "first"],
        "updates": ["update", "upgrade", "latest", "download", "install"],
        "organisation": ["company", "enterprise", "mdm", "policy", "profile", "admin", "siem", "compliance", "managed", "organization"],
        "work": ["feature", "bug", "fix", "task", "change", "build", "stop", "queue"], "decisions": ["approve", "approval", "waiting", "answer", "question"], "proof": ["test", "evidence", "done", "iphone", "ipad", "device"],
        "specialists": ["model", "review", "reviews", "reviewer", "opus", "sonnet", "haiku", "effort", "budget", "cheaper", "tokens"], "usage": ["limit", "limits", "quota", "cost", "price", "money", "tokens", "week", "reserve", "reset", "plan"],
        "debug": ["error", "broken", "fail", "failing", "stuck", "slow", "crash", "log", "logs", "disk"], "phone": ["push", "notification", "notifications", "iphone", "imessage", "telegram"], "restore": ["undo", "backup", "snapshot", "back"],
        "connections": ["cursor", "zed", "gemini", "mcp", "api", "key", "plugin", "copilot", "chatgpt"], "apple": ["testflight", "release", "publish", "upload", "app", "store"], "privacy": ["record", "recording", "camera", "mouse"], "apps": ["create", "project", "game", "import", "existing"]]

    /// The capabilities that a question is about, the best first: by whole words and beginnings of words, without the index, so that it can
    /// answer at each key. Most words that say something have to be found, or one of them in the entry's name.
    public static func find(_ question: String, limit: Int = 5) -> [String] {
        func words(_ t: String) -> [String] { t.cut(4000).lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let asked = Array(Set(words(question).filter { !small.contains($0) && ($0.count > 1 || $0.first!.isNumber) }).sorted().prefix(12))
        guard !asked.isEmpty else { return [] }
        let scores = catalogue.map { c -> [Double] in
            let fields: [(Double, [String])] = [(6, words(c.title)), (5, also[c.id] ?? []), (4, words(lines[c.id]?.line ?? "")), (3, (c.commands + c.tools).flatMap(words)), (1, words(c.what))]
            return asked.map { w in
                fields.map { weight, all in all.contains(w) ? weight : all.contains { $0.count > 2 && w.count > 2 && ($0.hasPrefix(w) || (w.count - $0.count < 4 && w.hasPrefix($0))) } ? weight * 0.7 : 0 }.max() ?? 0
            }
        }
        // A word that few entries have says more than one that is everywhere.
        let rare = asked.indices.map { i in 1 + 1 / Double(max(1, scores.filter { $0[i] > 0 }.count)) }
        let hits = scores.enumerated().compactMap { n, s -> (Double, Int, String)? in
            let found = s.filter { $0 > 0 }.count, sum = zip(s, rare).reduce(0) { $0 + $1.0 * $1.1 }
            guard found * 2 > asked.count || (found > 0 && sum >= 5) else { return nil }
            return (sum + Double(found) / Double(asked.count) * 4, n, catalogue[n].id)
        }
        return hits.sorted { ($0.0, $1.1) > ($1.0, $0.1) }.prefix(limit).map(\.2)
    }

    // ---------------------------------------------------------------- the way of an item
    struct Station { let id: String, name: String, icon: String, nodes: [String], studio: String, you: String, more: String }
    static let stations: [Station] = [
        .init(id: "describe", name: "Describe", icon: "text.bubble", nodes: [], studio: "Turns your words into a work item with things that can be checked, and gives it to the plan that has room.",
              you: "Say what you want on the app's page, in plain words. A picture or a voice note is fine, too.", more: "work"),
        .init(id: "plan", name: "Plan", icon: "ruler", nodes: ["research", "decide", "plan"], studio: "Looks around in the code and decides how to do it. Small changes go without this step.",
              you: "Nothing, unless it asks which of two ways you prefer.", more: "decisions"),
        .init(id: "build", name: "Build", icon: "hammer", nodes: ["build", "quick_fix", "debug"], studio: "An engineer changes the code on a branch. What a test or the reviewer sends back is repaired here.",
              you: "Nothing. Watch it live on the app's page, or open its terminal.", more: "specialists"),
        .init(id: "test", name: "Test", icon: "checklist", nodes: ["verify"], studio: "Builds the app for each of its devices and runs its tests. No agent and no tokens are needed for that.",
              you: "Nothing.", more: "work"),
        .init(id: "review", name: "Review", icon: "eye", nodes: ["qa", "qa_unresolved", "audit"], studio: "Another specialist, who did not write the code, looks for faults and sends the work back when it finds one.",
              you: "Nothing.", more: "specialists"),
        .init(id: "proof", name: "Proof", icon: "checkmark.seal", nodes: ["acceptance_gate", "device"], studio: "Asks for proof of each thing you wanted, and runs the app on your connected iPhone, iPad or this Mac.",
              you: "Connect the device and leave it unlocked.", more: "proof"),
        .init(id: "you", name: "Your check", icon: "person", nodes: ["owner"], studio: "Lists the few things that only you can see, hear or feel, all at once.",
              you: "Try them and answer Works or Still fails. Still fails sends the item back with your words.", more: "decisions"),
        .init(id: "release", name: "Release", icon: "shippingbox", nodes: ["package", "release"], studio: "Packs the app and tries the release without publishing it.",
              you: "Publishing is always yours.", more: "apple"),
    ]

    /// The stations with how many items passed each, which stand there now, and how often one was sent back for a repair.
    public static func path() throws -> JSON {
        let steps = try DB.q("SELECT name, COUNT(DISTINCT work_id) n, COUNT(*) runs FROM spans WHERE kind='step' GROUP BY 1")
        let passed = try DB.q("SELECT DISTINCT name, work_id FROM spans WHERE kind='step' AND work_id IS NOT NULL")
        let works = try DB.q("SELECT * FROM work WHERE state<>'cancelled'"), owned = try DB.one("SELECT COUNT(DISTINCT work_id) n FROM evidence WHERE kind='owner-observed'")?["n"].int ?? 0
        var stand: [String: [JSON]] = [:]
        for w in works where w["state"].s != "done" {
            let yours = w["state"].s == "waiting_approval" || Workflow.needsCheck(w), queued = ["queued", "waiting_quota"].contains(w["state"].s)
            let at = yours ? "you" : queued ? "describe" : stations.first { $0.nodes.contains(w["stage"].s) }?.id ?? "describe"
            stand[at, default: []].append(["work": w["id"], "app": w["project"], "title": w["title"], "state": w["state"]])
        }
        return ["back": J(steps.filter { $0["name"].s == "debug" }.reduce(0) { $0 + $1["runs"].int }), "stations": .array(stations.map { s in
            let n = s.id == "describe" ? works.count : s.id == "you" ? owned : Set(passed.filter { s.nodes.contains($0["name"].s) }.map { $0["work_id"].int }).count
            return ["id": J(s.id), "name": J(s.name), "icon": J(s.icon), "studio": J(s.studio), "you": J(s.you), "more": J(s.more), "n": J(n), "now": .array(stand[s.id] ?? [])]
        })]
    }

    // ---------------------------------------------------------------- the manuals
    /// A manual in the parts that its headings of the second level make, with what stands before the first one. A "#" in a code block is no heading.
    static func sections(_ text: String) -> (title: String, parts: [(title: String, text: String)]) {
        var title = "", parts: [(String, [String])] = [("", [])], code = false
        for line in text.components(separatedBy: "\n") {
            if line.trimmed.hasPrefix("```") { code.toggle() }
            if !code, line.hasPrefix("# "), title.isEmpty { title = String(line.dropFirst(2)).trimmed }
            else if !code, line.hasPrefix("## ") { parts.append((String(line.dropFirst(3)).trimmed, [])) }
            else { parts[parts.count - 1].1.append(line) }
        }
        return (title, parts.map { ($0.0, $0.1.joined(separator: "\n").trimmed) }.filter { !$0.0.isEmpty || !$0.1.isEmpty })
    }

    /// The manuals for a reader: {file, title, parts: [{title, text}]}.
    public static func books() -> [JSON] {
        manuals().map { file, text in
            let s = sections(text)
            return ["file": J(file), "title": J(s.title.isEmpty ? file : s.title), "parts": .array(s.parts.map { ["title": J($0.title.isEmpty ? "In short" : $0.title), "text": J($0.text)] })]
        }
    }
}
