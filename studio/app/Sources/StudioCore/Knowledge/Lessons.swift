// Cross-run memory: a short lesson is saved when verify, QA or the proof gate (device run, owner check, evidence audit) failed
// and a debug round then fixed it — a proof lesson only once the gate passes, so it says how the fix was proven. The few most relevant,
// unexpired lessons go into later plan/build/debug/qa prompts within a fixed character budget. Stored in the RAG index (kind 'lesson').
// Each lesson has a track record (kv 'lesson_track'): a first-try pass after it was used counts as helped, a failure as missed.
// Proven lessons rank first and live longer; lessons that never help are retired. Every project gets a lesson that helped twice, and at once a
// fact about Apple's platform that real hardware or the owner has proven. What names a part of the app it comes from is never shared.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Lessons {
    /// Remember what the debug round found; it becomes a lesson only once the fix is verified. A round that changed nothing
    /// fixed nothing: its "no defect here" conclusion must not become a lesson (work 22 learned exactly that, and later rounds
    /// were primed with it while the real defect stayed in the code).
    static func pending(_ s: inout JSON, _ failing: JSON, _ debug: JSON, changed: Bool) {
        guard changed else { s["lesson_pending"] = .null; return }
        let symptom = (failing.arr.first.map { firstNonEmpty($0["summary"].s, $0["title"].s, $0["detail"].s) } ?? failing.dump()).cut(240)
        s["lesson_pending"] = ["symptom": J(symptom), "cause": J(debug["root_cause"].s.cut(300)), "fix": J(debug["fix_summary"].s.cut(300)),
                              "origin": J(firstNonEmpty(s["proof_failure"].s, s["qa"]["passed"] == .bool(false) ? "qa" : "verify"))]
    }

    /// The fix passed `node` (verify, qa, or proof for device/owner/audit/checks failures): save the pending lesson, if any.
    static func confirm(_ s: inout JSON, _ slug: String, _ node: String, proof: String = "") {
        if node == "proof" { shareFact(s, slug) }
        let l = s["lesson_pending"], origin = l["origin"].s
        guard l.truthy, (["verify", "qa"].contains(origin) ? origin : "proof") == node, !l["cause"].s.isEmpty || !l["fix"].s.isEmpty else { return }
        s["lesson_pending"] = .null
        let text = "Symptom (\(origin)): \(l["symptom"].s)\nCause: \(l["cause"].s)\nFix: \(l["fix"].s)" + (proof.isEmpty ? "" : "\nProven by: \(proof.cut(200))")
        let r = try? Rag.ingestText("project:\(slug)", "lesson:work-\(s["work_id"].int)-\(s["debug_round"].int)", text, "lesson",
                                title: "lesson", ttlDays: max(1, Config.get("lessons")["ttl_days"].dbl))
        if r == "added" || r == "updated" { Activity.append(s["work_id"].int, "📝 lesson saved: \(l["cause"].s.cut(100))") }
    }

    /// Where a fact can come from: the kinds of evidence that say how the platform really behaves. A Simulator, a Mac or a build cannot.
    private static let observed = "(kind IN ('runtime','owner-observed') OR (kind='real-device' AND check_name IN ('test','install+launch','runtime')))"

    /// The work is proven. When its newest round reported how Apple's platform behaves (`platform_fact`), and the proof is from real hardware or
    /// the owner, every app gets that sentence now: the next one should not have to find it out on a device again. One per work item.
    private static func shareFact(_ s: JSON, _ slug: String) {
        let wid = s["work_id"].int
        guard let p = (try? DB.project(slug)) ?? nil,
              let step = (try? DB.one("SELECT result FROM steps WHERE work_id=? AND state='done' AND node IN ('build','quick_fix','debug') ORDER BY id DESC LIMIT 1", wid)) ?? nil,
              let told = JSON.parse(step["result"].s)?["platform_fact"].s, !told.trimmed.isEmpty else { return }
        let fact = told.replacingOccurrences(of: "`", with: "").trimmed, commit = firstNonEmpty(s["candidate_sha"].s, Git.head(p["workdir"].s))
        let proof = (try? DB.q("SELECT kind, device FROM evidence WHERE work_id=? AND commit_sha=? AND result='pass' AND " + observed, wid, commit)) ?? []
        guard !proof.isEmpty, (30...300).contains(fact.count), platform.test(fact), !namesApp(fact, p, devices: proof.map { $0["device"].s }) else { return }
        let r = try? Rag.ingestText("shared", "lesson:fact-work-\(wid)", "Platform fact: \(fact)", "lesson", title: "lesson",
                                    ttlDays: max(1, Config.get("lessons")["ttl_days"].dbl) * 3)
        guard r == "added" || r == "updated" else { return }
        _ = try? DB.audit("lesson.shared", project: slug, work: wid, ["fact": J(fact)])
        Activity.append(wid, "📝 platform fact proven; now shared with every app: \(fact.cut(100))")
    }

    /// Something of Apple's that a fact about the platform names.
    private static let platform = Rx("\\b(iOS|iPadOS|macOS|watchOS|tvOS|visionOS|iPhone|iPad|Xcode|App Store|TestFlight|SwiftUI|Info\\.plist|UserDefaults|FileManager|[A-Z][A-Za-z]+Kit|(NS|UN|UI|CF|CG|CL|CM|AV|SK|WK|PH|BG|MK|CB)[A-Z][A-Za-z]+)\\b")

    /// Content, people, devices, places on a disk, files and work items, whatever the app: quoted text, @, an absolute path, "Kim's iPhone", #12, AC3.
    private static let particular = Rx("[\"“”„«»@~]|://|(^|\\s)/\\w|['’]s (iPhone|iPad|Mac|Apple)|#\\d|\\bAC\\d|\\d{6}|"
        + "\\b(?!Info\\.plist)[\\w+-]+\\.(swift|m|mm|h|json|plist|xcconfig|entitlements|xcprivacy|x?cstrings|strings|storyboard|xib|xcodeproj|pbxproj|storekit|caf|wav|aiff?|m4a|mp3|mov|mp4|"
        + "png|jpe?g|heic|svg|pdf|md|txt|csv|sqlite|db|py|sh|gd|tscn)\\b")

    /// The owner's answer about the work was a mistake: what only that answer had proven is no lesson.
    static func withdraw(_ workId: Int) throws {
        for d in try DB.q("SELECT d.id FROM rag_docs d WHERE d.kind='lesson' AND d.source LIKE ? "
            + "AND EXISTS (SELECT 1 FROM rag_fts f WHERE f.doc_id=d.id AND f.text LIKE ?)", "lesson:work-\(workId)-%", "%\nProven by: \(byOwner)%") { try forget(d["id"].int) }
        guard try DB.one("SELECT 1 FROM evidence WHERE work_id=? AND result='pass' AND " + observed + " LIMIT 1", workId) == nil else { return }
        for d in try DB.q("SELECT id FROM rag_docs WHERE kind='lesson' AND source IN (?,?)", "lesson:fact-work-\(workId)", "lesson:repeat-work-\(workId)") { try forget(d["id"].int) }
    }
    /// How a lesson says that no device run, but the owner's answer has proven it.
    static let byOwner = "owner check"

    /// Whether a text names a part of the app that it comes from: its name, identifier or code, or something that `particular` finds. It would mean
    /// nothing in another app and tells what this one is about, so it stays here. When that cannot be told, it does too.
    static func namesApp(_ text: String, _ p: JSON?, devices: [String] = []) -> Bool {
        if particular.test(text) || DB.redact(text) != text { return true }
        let names = [p?["name"].s, p?["slug"].s, p?["bundle_id"].s, NSFullUserName(), NSUserName()].compactMap { $0 } + devices
        if names.contains(where: { $0.count > 2 && Rx("(?<![\\w])" + NSRegularExpression.escapedPattern(for: $0) + "(?![\\w])", ci: true).test(text) }) { return true }
        // Names from code, like ToneLibrary, playNext or last_tone. The app's own ones are those that its files declare or have as a string.
        let tokens = Set(Rx("\\b\\w*([a-z][A-Z]|_)\\w*\\b").all(text).map { $0[0] }).subtracting(["iOS", "iPadOS", "macOS", "watchOS", "tvOS", "visionOS", "iPhone", "iPad", "SwiftUI", "TestFlight"]).sorted()
        guard !tokens.isEmpty else { return false }
        guard let p, Files.isDir(p["workdir"].s) else { return true }
        let any = "(" + tokens.joined(separator: "|") + ")"
        return Sh.run(["git", "-C", p["workdir"].s, "grep", "-qE", "-e", "(struct|class|enum|actor|protocol|typealias|func|var|let|case|def|const)[ \t]+\(any)([^A-Za-z0-9_]|$)", "-e", "\"\(any)\"",
                       "--", "*.swift", "*.m", "*.mm", "*.h", "*.c", "*.cpp", "*.gd", "*.py", "*.js", "*.ts"]).code != 1      // 1: none of them
    }

    /// A repeat (the symptom came back after earlier "done" fixes) passed the proof gate: save why the earlier fixes missed it, so the
    /// next report of a similar symptom starts from the real cause and the cleanup it needed. Once per work item.
    static func repeatCase(_ s: JSON, _ w: JSON, _ slug: String) {
        let linked = s["repeat_of"].arr, cause = firstNonEmpty(s["latest_cause"].s, s["build"]["root_cause"].s)
        guard !linked.isEmpty, !cause.isEmpty else { return }
        let believed = linked.map { $0["root_cause"].s }.filter { !$0.isEmpty }.last ?? "not recorded"
        let text = "Repeated symptom: \(w["title"].s.cut(160)) (closed as done in " + linked.map { "#\($0["id"].int)" }.joined(separator: ", ")
            + " but it came back)\nEarlier belief: \(believed.cut(240))\nReal cause: \(cause.cut(300))\nRule: when a symptom returns, search history "
            + "for every old delivery path, write a failing test first, and prove on a device that what earlier builds left behind is cleaned up."
        let r = try? Rag.ingestText("project:\(slug)", "lesson:repeat-work-\(s["work_id"].int)", text, "lesson", title: "lesson",
                                    ttlDays: max(1, Config.get("lessons")["ttl_days"].dbl))
        if r == "added" || r == "updated" { Activity.append(s["work_id"].int, "📝 lesson saved: repeat of " + linked.map { "#\($0["id"].int)" }.joined(separator: ", ")) }
    }

    /// Saved lessons, newest first, optionally for one project: {id, project, source, text, saved, expires}.
    public static func list(_ slug: String? = nil, limit: Int = 50) throws -> [JSON] {
        let track = (try? DB.kvGet(trackKey)) ?? [:]
        return try DB.q("SELECT d.id, CASE WHEN d.scope='shared' THEN 'all apps' ELSE substr(d.scope, 9) END project, d.source, d.retrieved saved, d.expires, "
            + "(SELECT group_concat(f.text, ' ') FROM rag_fts f WHERE f.doc_id=d.id) text FROM rag_docs d "
            + "WHERE d.kind='lesson' AND (? IS NULL OR d.scope='project:' || ? OR d.scope='shared') AND (d.expires IS NULL OR d.expires>?) "
            + "ORDER BY d.retrieved DESC LIMIT ?", slug, slug, now(), limit)
            .map { var j = $0; j["text"] = J(j["text"].s.replacingOccurrences(of: "[lesson]\n", with: ""))
                   let r = track[String(j["id"].int)]; j["used"] = .int(r["used"].int); j["helped"] = .int(r["helped"].int); j["missed"] = .int(r["missed"].int)
                   return j }
    }

    /// Forget one lesson so it is no longer added to prompts.
    public static func forget(_ id: Int) throws {
        guard try DB.one("SELECT id FROM rag_docs WHERE id=? AND kind='lesson'", id) != nil else { throw StudioError.value("no lesson \(id)") }
        try Wiring.lessons.forget(String(id))
        try DB.audit("lesson.forgotten", ref: "rag:\(id)")
    }

    static let trackKey = "lesson_track", usedKey = "lesson_used"

    /// Proven lessons first (helped minus missed); relevance breaks ties. The ranking of `Wiring.lessons`.
    static func byMerit(_ items: [MemoryItem]) -> [MemoryItem] {
        let rec = (try? DB.kvGet(trackKey)) ?? [:]
        let merit = { (m: MemoryItem) -> Int in let r = rec[m.id]; return r["helped"].int - r["missed"].int }
        return items.enumerated().sorted { (merit($0.element), -$0.offset) > (merit($1.element), -$1.offset) }.map(\.element)
    }

    /// Prompt block with the top relevant lessons (proven ones first), or "" when none or disabled (lessons.k = 0, or the lessons component off).
    /// Recall (SwilChainMemory's RetrieverMemory, `Wiring.lessons`) keeps k lessons within `lessons.max_chars`, deduplicated, without
    /// injection suspects. `track`: remember which lessons this work item was given, so its first verify can score them (see `outcome`).
    static func forPrompt(_ slug: String, _ query: String, work: Int? = nil, track: Bool = false) -> String {
        let cfg = Config.get("lessons")
        guard Components.isOn("lessons"), let items = try? Wiring.lessons.recall(query.cut(2000), scope: "project:\(slug)", k: cfg["k"].int, maxChars: cfg["max_chars"].int),
              !items.isEmpty else { return "" }
        let rec = (try? DB.kvGet(trackKey)) ?? [:]
        var out = "", used = 0, ids: [Int] = []
        for it in items {
            let r = rec[it.id]
            out += "- " + (r["helped"].int > 0 ? "(helped \(r["helped"].int)x) " : "") + it.text.replacingOccurrences(of: "\n", with: "; ") + "\n"
            used += it.text.count
            ids.append(Int(it.id) ?? 0)
        }
        if let w = work, used > 0 {
            Activity.append(w, "📝 using \(ids.count) lesson(s) from earlier runs")
            if track {
                try? DB.tx {
                    var u = try DB.kvGet(usedKey); if u.isNull { u = [:] }
                    u[String(w)] = J(Array(Set(u[String(w)].arr.map(\.int) + ids)).sorted())
                    try DB.kvSet(usedKey, u)
                }
            }
        }
        return out.isEmpty ? "" : "LESSONS FROM EARLIER RUNS (advisory; verify before relying on them):\n" + out + "\n"
    }

    /// The first verify after a build: score the lessons that plan/build were given. A pass counts as helped (the lesson lives
    /// longer; after 2 it is shared with every project, unless it names a part of this one), a failure as missed (3 misses and no help retires it).
    static func outcome(_ work: Int, passed: Bool) {
        try? DB.tx {
            var u = try DB.kvGet(usedKey)
            let ids = u[String(work)].arr.map(\.int)
            guard !ids.isEmpty else { return }
            u[String(work)] = .null
            try DB.kvSet(usedKey, u)
            var rec = try DB.kvGet(trackKey); if rec.isNull { rec = [:] }
            let ttl = max(1, Config.get("lessons")["ttl_days"].dbl) * 86400
            for id in ids {
                guard let d = try DB.one("SELECT scope, source FROM rag_docs WHERE id=? AND kind='lesson'", id) else { rec[String(id)] = .null; continue }
                var r = rec[String(id)]; if r.isNull { r = [:] }
                r["used"] = .int(r["used"].int + 1)
                r[passed ? "helped" : "missed"] = .int(r[passed ? "helped" : "missed"].int + 1)
                rec[String(id)] = r
                if passed {
                    try DB.x("UPDATE rag_docs SET expires=? WHERE id=?", now() + ttl * Double(min(r["helped"].int + 1, 6)), id)
                    if r["helped"].int == 2, d["scope"].s != "shared",
                       let text = try DB.one("SELECT group_concat(text, '\n') t FROM rag_fts WHERE doc_id=?", id)?["t"].str {
                        // how it was proven names a device of the owner's
                        let general = text.replacingOccurrences(of: "[lesson]\n", with: "").lines.filter { !$0.hasPrefix("Proven by: ") }.joined(separator: "\n")
                        if namesApp(general, try DB.project(String(d["scope"].s.dropFirst("project:".count)))) {
                            Activity.append(work, "📝 a lesson helped twice; it names parts of this app, so it stays with this app")
                        } else {
                            _ = try? Rag.ingestText("shared", d["source"].s, general, "lesson", title: "lesson", ttlDays: ttl / 86400 * 3)
                            try DB.audit("lesson.shared", ref: "rag:\(id)")
                            Activity.append(work, "📝 a lesson helped twice; now shared with every app")
                        }
                    }
                } else if r["missed"].int >= 3, r["helped"].int == 0 {
                    try DB.x("UPDATE rag_docs SET expires=? WHERE id=?", now() - 1, id)
                    try DB.audit("lesson.retired", ref: "rag:\(id)", ["missed": r["missed"]])
                    Activity.append(work, "📝 a lesson that never helped was retired")
                }
            }
            try DB.kvSet(trackKey, rec)
        }
    }
}
