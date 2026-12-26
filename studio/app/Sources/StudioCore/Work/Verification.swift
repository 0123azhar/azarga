// Completion intelligence: cheap repeated-work context, fix acceptance defaults, QA evidence checks and owner evidence (gate: Proof).
@_spi(Internal) import SwilChainCore
import Foundation

public enum Verification {
    static let stop = Set(["about", "after", "again", "apple", "before", "broken", "change", "device", "does", "error", "fail", "feature", "from",
                           "have", "into", "issue", "make", "problem", "should", "system", "that", "this", "when", "with", "work", "fix", "fixed", "failing",
                           "doesn", "didn", "could", "cannot", "still", "back", "once", "even", "while", "instead",      // how a complaint is worded
                           "unit", "test", "show", "prove"])     // how a criterion begins ("A unit test shows that …"), whatever it is about

    /// Old product items often store the same generic suggestion in both idea and instructions.
    /// Keep the owner's title and every distinct detail in their original order.
    static func brief(_ w: JSON) -> String {
        let p = w["payload"]
        var parts: [String] = []
        for field in [w["title"], p["instructions"], p["details"], p["idea"]] {
            let text = field.s.trimmed
            if !text.isEmpty, !parts.contains(text) { parts.append(text) }
        }
        return parts.joined(separator: "\n")
    }

    /// What was reported, without the criteria.
    static func report(_ w: JSON) -> String {
        w["payload"]["by"].s == "factory" ? w["title"].s : brief(w)             // the issues of one repository share the words of its template
    }

    static func text(_ w: JSON) -> String {
        w["payload"]["by"].s == "factory" ? w["title"].s : ([brief(w)] + w["payload"]["acceptance"].strings).joined(separator: " ")
    }

    static func terms(_ text: String) -> Set<String> {
        Set(Rx("[A-Za-z0-9_]{4,}").all(text.lowercased()).map { raw in
            let s = raw[0]
            return s.count > 5 && s.hasSuffix("s") && !s.hasSuffix("ss") && !s.hasSuffix("us") && !s.hasSuffix("is") ? String(s.dropLast()) : s
        }.filter { !stop.contains($0) })
    }

    /// An earlier item of the same app: the words of its symptom, and those of all its text.
    private typealias Earlier = (row: JSON, symptom: Set<String>, text: Set<String>)

    private static func earlier(than workId: Int, _ cur: JSON) -> [Earlier] {
        let rows = (try? DB.q("SELECT * FROM work WHERE project=? AND id<? AND kind IN ('feature','fix') AND payload NOT LIKE '%\"delivery\":%' ORDER BY id DESC LIMIT 40",
                              cur["project"], workId)) ?? []
        return rows.map { row in
            var w = row
            w["payload"] = JSON.parse(row["payload"].s) ?? [:]
            return (row, symptom(w), terms(text(w)))
        }
    }

    /// The words that say what is wrong: those of the title, or of the description under a title like "Fix this bug again".
    private static func symptom(_ w: JSON) -> Set<String> {
        let title = terms(w["title"].s)
        return title.count > 1 ? title : terms(report(w))
    }

    /// Words in every other item are what the app is about ("alarm" in an alarm clock). They say nothing unless a rarer one is shared too.
    private static func everyday(_ mine: Set<String>, _ old: [Earlier]) -> Set<String> {
        old.count < 6 ? [] : mine.filter { t in old.filter { $0.text.contains(t) }.count * 2 > old.count }
    }

    /// Earlier work that shares words with this item, for its brief. This is deterministic and free: no embedding or agent call.
    public static func similar(_ workId: Int, limit: Int = 5) -> [JSON] {
        guard let cur = try? DB.work(workId), cur["payload"]["delivery"].isNull else { return [] }     // a correction repeats nothing
        let mine = terms(text(cur))
        guard !mine.isEmpty else { return [] }
        let old = earlier(than: workId, cur), everyday = everyday(mine, old)
        return Array(old.filter { o in
            let common = mine.intersection(o.text)
            guard !common.subtracting(everyday).isEmpty else { return false }
            return common.count >= 2 || min(mine.count, o.text.count) <= 3
        }.map(\.row).prefix(limit))
    }

    /// Earlier problems with the same symptom, in any state: two words in common, and at least half of those of the shorter one. A whole
    /// description does not tell: with a careful one, any two items of an app have a few words in common, and pilot app #28 "repeated" five.
    static func sameSymptom(_ workId: Int, _ cur: JSON) -> [JSON] {
        guard cur["payload"]["delivery"].isNull else { return [] }                 // a correction repeats nothing
        let mine = symptom(cur), old = earlier(than: workId, cur), everyday = everyday(mine, old)
        return old.filter { o in
            let common = mine.intersection(o.symptom), sizes = (min(mine.count, o.symptom.count), max(mine.count, o.symptom.count))
            guard reportsProblem(o.row), common.count >= 2 || (!mine.isEmpty && mine == o.symptom), common.count * 2 >= sizes.0 else { return false }
            return !common.subtracting(everyday).isEmpty || common.count * 4 >= sizes.1 * 3          // the fifth report in the same words, too
        }.map(\.row)
    }

    /// Files an item's build, quick-fix and debug rounds changed (from their step results).
    static func filesChanged(_ workId: Int) -> Set<String> {
        let rows = (try? DB.q("SELECT result FROM steps WHERE work_id=? AND node IN ('build','quick_fix','debug') AND state='done'", workId)) ?? []
        return Set(rows.flatMap { (JSON.parse($0["result"].s) ?? [:])["files_changed"].strings })
    }

    /// Whether an item says that something is wrong: every fix, and a feature whose title does (pilot app #21 "… could not schedule … Fix it
    /// permanently"). A new feature of an app shares the app's everyday words with its earlier fixes and repeats none of them.
    static func reportsProblem(_ w: JSON) -> Bool {
        w["kind"].s == "fix" || (w["kind"].s == "feature" && complaint.test(w["title"].s.replacingOccurrences(of: "’", with: "'")))
    }
    private static let complaint = Rx("\\b(fix|bugs?|again|broken|wrong|stuck|crash(es|ed|ing)?|fail(s|ed|ing)?|cannot|no longer|still|is back|came back"
        + "|(does|did|is|are|was|could|can|will) not)\\b|n't\\b", ci: true)

    /// Files that more than half of the app's finished items changed. Nearly every fix of a small app is in its one big file, so two that
    /// share it can be about anything. Too few items to tell: none.
    private static func filesOfEveryFix(before workId: Int, _ project: JSON) -> Set<String> {
        let ids = ((try? DB.q("SELECT id FROM work WHERE project=? AND id<? AND state='done' ORDER BY id DESC LIMIT 40", project, workId)) ?? []).map { $0["id"].int }
        let changed = ids.map(filesChanged).filter { !$0.isEmpty }
        guard changed.count >= 4 else { return [] }
        return Set(changed.flatMap { $0 }).filter { f in changed.filter { $0.contains(f) }.count * 2 > changed.count }
    }

    /// Earlier items closed as done that this one repeats: the same symptom (`sameSymptom`), or an earlier fix that changed at least half of
    /// the files this fix changed. When those are files that every fix changes, a telling word has to be shared as well. A repeat means the
    /// earlier fix did not hold: pilot app #15–#22 closed the same alarm symptom six times on simulator proof while a repeating
    /// notification left by the first build kept firing. [{id, title, root_cause, files}]
    public static func repeats(_ workId: Int, files: [String] = []) -> [JSON] {
        earlierReports(workId, files).filter { $0["state"].s == "done" }.sorted { $0["id"].int < $1["id"].int }.suffix(5).map { r in
            let st = ((try? DB.one("SELECT state FROM wf WHERE work_id=?", r["id"].int)) ?? nil).flatMap { JSON.parse($0["state"].str) } ?? [:]
            return ["id": r["id"], "title": J(r["title"].s.cut(120)), "root_cause": J(st["build"]["root_cause"].s.cut(240)),
                    "files": J(Array(filesChanged(r["id"].int)).sorted().prefix(8).map { $0 })]
        }
    }

    /// The `links` of an item (from `repeats`) that today's rule still makes. An earlier item that is open again by now stays linked.
    static func stillRepeats(_ workId: Int, _ links: [JSON], files: [String]) -> [JSON] {
        let ids = links.isEmpty ? [] : Set(earlierReports(workId, files).map { $0["id"].int })
        return links.filter { ids.contains($0["id"].int) }
    }

    /// Earlier items, in any state, with the same symptom or a fix in the same files.
    private static func earlierReports(_ workId: Int, _ files: [String]) -> [JSON] {
        guard let cur = try? DB.work(workId), reportsProblem(cur), cur["payload"]["delivery"].isNull else { return [] }
        var rows = sameSymptom(workId, cur)
        let mine = Set(files)
        if cur["kind"].s == "fix", !mine.isEmpty {
            let seen = Set(rows.map { $0["id"].int }), usual = filesOfEveryFix(before: workId, cur["project"]), telling = mine.subtracting(usual)
            let words = symptom(cur), old = earlier(than: workId, cur), everyday = everyday(words, old)
            for o in old where o.row["kind"].s == "fix" && !seen.contains(o.row["id"].int) {
                let shared = filesChanged(o.row["id"].int).intersection(mine), told = shared.subtracting(usual)
                guard shared.count * 2 >= mine.count else { continue }
                if !told.isEmpty && told.count * 2 >= telling.count || !words.intersection(o.symptom).subtracting(everyday).isEmpty { rows.append(o.row) }
            }
        }
        return rows
    }

    /// Completion criteria for a repeat: the cause is found in history, proven by a test that failed first, and every way the earlier
    /// builds still deliver the old behaviour is cleaned up — on a real device, so a pass needs device or owner proof, never a simulator.
    static func repeatCriteria(_ linked: [JSON]) -> [String] {
        guard !linked.isEmpty else { return [] }
        let ids = linked.map { "#\($0["id"].int)" }.joined(separator: ", ")
        return ["History: search git history (repo_log search/regex) for the code paths changed by earlier fix(es) \(ids), and name every path that still delivers the old behaviour.",
                "A regression test failed before this fix and passes after it (name the test and show its failing run on the old code).",
                "Every earlier delivery path is cleaned up on upgrade on a real device: pending or repeating requests (notifications, alarms, timers) and stored state left by earlier builds."]
    }

    /// Builder/QA brief for a repeat: what the earlier fixes changed and believed, so the agent starts from why they did not hold.
    static func repeatPrompt(_ linked: [JSON]) -> String {
        guard !linked.isEmpty else { return "" }
        return "REPEATED SYMPTOM: earlier item(s) were closed as done but the problem came back, so their cause was wrong or incomplete:\n"
            + linked.map { "- #\($0["id"].int) \($0["title"].s)" + ($0["root_cause"].s.isEmpty ? "" : " | believed cause: \($0["root_cause"].s)")
                           + ($0["files"].arr.isEmpty ? "" : " | files: " + $0["files"].strings.joined(separator: ", ")) }.joined(separator: "\n")
            + "\nBefore editing: search history (repo_log with search/regex and path) for the old code paths those fixes touched, and list every way "
            + "earlier builds still deliver the behaviour (pending or repeating requests, stored state on the device). Write a test that fails "
            + "on the current code first, then fix, then make the fix clean up what earlier builds left behind.\n\n"
    }

    static func historyPrompt(_ workId: Int) -> String {
        let rows = similar(workId)
        guard !rows.isEmpty else { return "" }
        let lines = rows.map { "- #\($0["id"].int) [\($0["state"].s)] \($0["title"].s.cut(120))" }.joined(separator: "\n")
        return "RELATED EARLIER WORK (do not assume it solved the symptom; inspect its diff/evidence only if useful):\n\(lines)\n\n"
    }

    /// High risk (one model tier up) from the second report of a symptom: one closed earlier item it repeats, or two in any state.
    static func risk(_ workId: Int, kind: String, linked: [JSON]? = nil) -> String {
        guard kind == "fix" || (kind == "feature" && !(linked ?? []).isEmpty) else { return "low" }
        if !(linked ?? repeats(workId)).isEmpty { return "high" }
        return ((try? DB.work(workId)) ?? nil).map { sameSymptom(workId, $0).count >= 2 } ?? false ? "high" : "low"
    }

    /// Guardrails every fix needs even when the queue request omitted acceptance criteria.
    static func fixCriteria(_ workId: Int) -> [String] {
        var out = [
            "Establish the root cause with reproduction or concrete evidence before claiming the fix.",
            "Prove the reported behavior works; do not merely hide an error, swallow a failure, or substitute a weaker fallback. Add a regression test, or name the device/manual check automation cannot prove."
        ]
        if let cur = try? DB.work(workId), !sameSymptom(workId, cur).isEmpty {
            out.append("Explain why the related earlier attempt(s) did not prove or resolve this symptom, and verify the original behavior end to end.")
        }
        return out
    }

    static func inferredMethods(_ w: JSON, _ criteria: [String]) -> Set<String> {
        inferredMethods(([report(w)] + criteria.filter { !asksAutomated($0) }).joined(separator: " "))
    }

    /// Prose only: quoted strings, `code` and dotted/camelCase identifiers ("sample.alarm", alarmEnabled) never imply hardware or a person.
    static func prose(_ text: String) -> String {
        var s = text
        for p in ["`[^`]*`", "\"[^\"]*\"", "[“”][^“”]*[“”]", "\\b\\w+(\\.\\w+)+\\b", "\\b[a-z]+[A-Z]\\w*\\b"] {
            s = s.replacingOccurrences(of: p, with: " ", options: .regularExpression)
        }
        return s.lowercased()
    }

    /// The criterion itself asks for an automated test ("A unit test shows …", "A UI check in the iOS Simulator shows …"): its words add no
    /// device/owner need. QA, which has read the test, and the audit still can.
    static func asksAutomated(_ c: String) -> Bool {
        if Rx("\\b(real|physical|actual) (\\w+ )?(iphone|ipad|device|phone|watch|hardware)", ci: true).test(c) { return false }        // a test that runs there
        return Rx("^\\s*(an? )?(unit|ui|automated|regression|integration)? ?(tests?|(tests?|checks?) in the (ios |ipados |watchos |tvos |visionos )?simulator) "
            + "(shows?|proves?|verif(y|ies)|asserts?|confirms?|checks?)\\b", ci: true).test(c)
    }

    /// Only the microphone or the camera of a real device can show it. An app that merely stays up there has shown nothing of it, and one
    /// kind of device says nothing about the other: a pilot app recorded on the iPad and saved silence on the iPhone.
    /// The camera of a `game` is a point of view, unless the words say that it is the device's.
    static func needsCapture(_ text: String, game: Bool = false) -> Bool {
        let words = prose(text)
        if game, realCamera.test(words) { return true }
        return capture.test(words.replacingOccurrences(of: game ? "\\bcameras?\\b" : gameCamera, with: " ", options: .regularExpression))
    }
    static let realCamera = Rx("\\b(front|back|rear|selfie|phone|device)(-facing|'s)? cameras?\\b|\\bcameras? (access|permission|roll|feed)\\b", ci: true)
    /// "Record" is a noun, too ("a sound when a new record is set"), and a history records what is no sound.
    static let capture: Rx = {
        let sound = "(voice|audio|sounds?|speech|videos?)", verb = "((?<!\\b(a|the|new|best|high|last|personal|world|every|each) )\\brecords?|\\brecord(ed|ing|ings))"
        return Rx("\\b(microphones?|cameras?|dictat\\w+)\\b|\\b\(sound) ([\\w']+ ){0,3}record(ed|ings?|ers?)\\b"
            + "|(?<!\\b(a|the|new|best|high|last|personal|world|every|each) )\\brecords ([\\w']+ ){0,3}\(sound)\\b"
            + "|((?<!\\b(a|the|new|best|high|last|personal|world|every|each) )\\brecord|\\brecord(ed|ing|ings)) ([\\w']+ ){0,6}\(sound)\\b"
            + "|\(verb) (an?|another|the|their|your|one|more|new|several) (\\w+ ){0,2}(memos?|takes?|clips?|notes?|messages?)\\b", ci: true)
    }()
    static let gameCamera = "\\b(follow|chase|orbit|virtual|in-game|game|scene|(third|first)-person|isometric|top-down) cameras?\\b"
        + "|\\bcameras? (\\w+ly )?(follows?|shakes?|orbits?|pans?|tracks?|stays?|moves?|cent(er|re)s?)\\b"

    static func inferredMethods(_ text: String) -> Set<String> {
        let all = prose(text)
        let device = Rx("\\b(alarmkit|alarm|push notification|local notification|notification (delivery|sound|arriv)|background (execution|delivery|task)|camera|microphone|bluetooth|healthkit|motion|location|biometric|face id|touch id|storekit|in-app purchase|receipt|apns|entitlement|permission|physical device|real device|haptics?|vibrat\\w*|gps|accelerometer|gyroscope|arkit|nfc|lock screen|live activit(y|ies)|game center|icloud|frame rate|fps|battery|thermal)\\b", ci: true)
        let observed = Rx("\\b(alarm (rings?|rang|sounds?|goes off|went off|fires?)|ring|rings|rang|wake|wakes|go off|goes off|went off|on time|set time|plays? sound|haptic|vibrates?|audible|hears?|notification arrives?|banner appears?)\\b", ci: true)
        var out = Set<String>()
        if device.test(all) || needsCapture(text) { out.insert("real-device") }
        if observed.test(all) { out.insert("owner") ; out.insert("real-device") }
        return out
    }

    static func norm(_ s: String) -> String { s.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }

    /// Criteria an independent QA answer omitted or claimed without non-device evidence become real QA findings, not a pass.
    /// `report` has its checks by the words of the criteria (`Proof.named`).
    static func qaFindings(_ criteria: [String], _ report: JSON) -> [JSON] {
        criteria.enumerated().compactMap { i, criterion in
            guard let c = Proof.qaCheck(report, criterion) else {
                return ["severity": "P1", "title": "Acceptance criterion was not checked", "detail": J("\(Proof.id(i)): \(criterion)"), "file": ""]
            }
            if ["real-device", "owner"].contains(c["method"].s) { return nil } // the gate enforces provenance (Proof.requirements drops owner on discipline criteria) // provenance is enforced by the proof gate
            guard c["passed"].truthy, !c["evidence"].s.trimmed.isEmpty else {
                return ["severity": "P1", "title": "Acceptance criterion lacks passing evidence",
                        "detail": J("\(Proof.id(i)): \(criterion) — \(c["evidence"].s)"), "file": ""]
            }
            return nil
        }
    }

    @discardableResult
    static func recordOwner(_ w: JSON, candidate: String, passed: Bool, detail: String, checks: [String] = [], checkId: String = "reported-behavior") throws -> Int {
        // The words of the check say where to look. Nothing here claims a device that the owner did not name.
        let what = checks.isEmpty ? "the reported behavior" : checks.joined(separator: "; ")
        let summary = firstNonEmpty(detail, passed ? "owner confirms: \(what)" : "owner reports that this still fails: \(what)").cut(1500)
        let id = try DB.x("INSERT INTO evidence(ts,project,work_id,kind,check_name,target,device,result,summary,commit_sha,detail) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                          now(), w["project"], w["id"], "owner-observed", checkId, "the owner's own check", "owner",
                          passed ? "pass" : "fail", summary, candidate, (["checks": J(checks), "owner_note": J(detail)] as JSON).dump()).lastRowId
        try DB.audit("evidence.owner_observed", project: w["project"].s, work: w["id"].int, ref: "evidence:\(id)",
                     ["result": J(passed ? "pass" : "fail"), "commit": J(candidate), "check": J(checkId)])
        return id
    }
}
