// Proof ledger: work is complete only with evidence the studio recorded itself, per acceptance criterion and for the exact
// candidate commit. Agent statements are never proof.
//
// Evidence classes: automated (the project's checks passed at the commit and independent QA checked the criterion),
// real-device (it ran on physical hardware: a passing runtime probe for it, the studio's device run, or the owner's check),
// owner (a person saw it work). What a criterion needs comes from stages that only ever add:
//   1. rules on its text (free)                    2. the learned classifier (Learn.needs; free, local)
//   3. QA's declared method (already paid for)      4. the evidence audit (an independent agent; costly, so it runs only where
//                                                      agent-written proof decides the outcome, and it can only take a pass away)
// Criteria get stable ids AC1…ACn (AC0 = the reported behavior of a fix when no criterion carries its device need); runtime
// probes and the owner's quick checks use them.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Proof {
    static let reportedId = "AC0"
    static func id(_ i: Int) -> String { "AC\(i + 1)" }

    /// "AC3: text" -> ("AC3", "text"); plain text -> ("", text).
    static func split(_ s: String) -> (String, String) {
        if let m = Rx("^\\s*(?:\\[(AC\\d+)\\]\\s*[:.)-]?|(AC\\d+)\\s*[:.)-])\\s*(.*)$", ci: true).first(s) {
            return (firstNonEmpty(m[1], m[2]).uppercased(), m[3])
        }
        return ("", s)
    }

    /// The fix defaults are engineering discipline, checked by QA; they never need hardware or an owner by themselves.
    /// Learned needs for a criterion; replaceable in tests.
    nonisolated(unsafe) static var learned: (String) -> (device: Double, owner: Double, basis: String)? = Learn.needs

    static func isDiscipline(_ c: String) -> Bool {
        ["Establish the root cause", "Prove the reported behavior works", "Explain why the related earlier attempt"].contains { c.hasPrefix($0) }
    }

    /// QA's acceptance check for a criterion, by its text. A number ("AC2: …") says nothing here: the list can have changed since.
    static func qaCheck(_ report: JSON, _ criterion: String) -> JSON? {
        let want = Verification.norm(criterion)
        return report["acceptance_checks"].arr.first { [split($0["criterion"].s).1, $0["criterion"].s].map(Verification.norm).contains(want) }
    }

    /// The checks of a report that has just come in, each with the words of its criterion. QA may shorten those and give the number, which is
    /// right as long as `criteria` is the list that QA was given. Kept by number, a verdict moved on to the criterion that got the number later.
    static func named(_ report: JSON, _ criteria: [String]) -> JSON {
        let byNumber = { (cid: String) in report["acceptance_checks"].arr.first { [split($0["criterion"].s).0, $0["criterion"].s.trimmed.uppercased()].contains(cid) } }
        return .array(criteria.enumerated().compactMap { i, text in
            (qaCheck(report, text) ?? byNumber(id(i))).map { c in
                var c = c
                c["criterion"] = J(text)
                return c
            }
        })
    }

    /// What each criterion needs and which stage asked for it: [{id, criterion, needs, why, qa}].
    static func requirements(_ w: JSON, _ criteria: [String], _ report: JSON, extraOwner: Set<String> = []) -> [JSON] {
        let ml = Config.get("learn.needs"), tDev = ml["device"].optDbl ?? 0.75, tOwn = ml["owner"].optDbl ?? 0.8
        var out: [JSON] = [], anyDevice = false, anyOwner = false, unseen: [JSON] = []
        let game = ((try? DB.project(w["project"].s)) ?? nil)?["kind"].s == "game"
        for (i, c) in criteria.enumerated() {
            var why: [String: String] = [:]
            let discipline = isDiscipline(c)
            if !discipline, !Verification.asksAutomated(c) {         // that one says itself what proves it: its words are no reason for a phone
                let rule = Verification.inferredMethods(c)
                if rule.contains("real-device") { why["real-device"] = "rule" }
                if rule.contains("owner") { why["owner"] = "rule" }
                if let m = learned(c) {
                    if m.device >= tDev, why["real-device"] == nil { why["real-device"] = "learned \(Int(m.device * 100))%" }
                    if m.owner >= tOwn, why["owner"] == nil { why["owner"] = "learned \(Int(m.owner * 100))%" }
                    // A confident "automated only" outweighs a keyword rule hit; say so in `why`.
                    if !rule.isEmpty, m.device <= 1 - tDev, m.owner <= 1 - tOwn {
                        why = ["automated": "learned automated-only (device \(Int(m.device * 100))%, owner \(Int(m.owner * 100))%) overrides rule"]
                    }
                }
            }
            let q = qaCheck(report, c)
            if discipline {
                if let q, q["method"].s == "real-device" { unseen.append(q) }          // the words of the studio's own rule say nothing to a person
            } else if let q, q["method"].s == "real-device" || q["method"].s == "owner" {
                if why["real-device"] == nil { why["real-device"] = "QA" }
                if q["method"].s == "owner", why["owner"] == nil { why["owner"] = "QA" }
            }
            if extraOwner.contains(id(i)), why["owner"] == nil { why["owner"] = "audit" }
            if let o = why["owner"], why["real-device"] == nil { why["real-device"] = o }     // a person checks it on the hardware
            anyDevice = anyDevice || why["real-device"] != nil
            anyOwner = anyOwner || why["owner"] != nil
            out.append(["id": J(id(i)), "criterion": J(c), "needs": J(["automated"] + ["real-device", "owner"].filter { why[$0] != nil }),
                        "why": J(why), "qa": q ?? .null, "capture": .bool(Verification.needsCapture(c, game: game))])
        }
        // The report itself needs hardware or a person (rules on the title and instructions) but no criterion carries it.
        let work = Verification.inferredMethods(Verification.report(w))      // the criteria have been asked one by one
        let audited = extraOwner.contains(reportedId), capture = Verification.needsCapture(Verification.report(w), game: game)      // of the full text
        let heard = out.contains { $0["capture"].truthy && $0["needs"].strings.contains("real-device") }
        let dev = !unseen.isEmpty || (work.contains("real-device") && !anyDevice) || (capture && !heard), own = audited || (work.contains("owner") && !anyOwner)
        if dev || own {
            let reported = Verification.brief(w)
            let device = unseen.isEmpty ? "rule (reported)" : "QA", why: JSON = own ? ["real-device": J(device), "owner": audited ? "audit" : "rule (reported)"] : ["real-device": J(device)]
            let open = unseen.filter { !$0["passed"].truthy }                    // one that nobody has seen counts more than one that passed
            var qa = open.first ?? unseen.first ?? .null
            if open.count > 1 { qa["evidence"] = J(open.map { $0["evidence"].s.trimmed }.filter { !$0.isEmpty }.joined(separator: " ")) }
            out.insert(["id": J(reportedId), "criterion": J(sentences(reported)), "needs": J(own ? ["real-device", "owner"] : ["real-device"]),
                        "why": why, "qa": qa, "capture": .bool(capture)], at: 0)
        }
        return out
    }

    static let checkKinds: Set<String> = ["mac", "build-only", "simulator", "simulated", "command"]

    /// The ledger for `candidate`: each criterion with what it needs, the evidence that proves it, and what is missing or failed.
    static func ledger(_ w: JSON, criteria: [String], report: JSON, candidate: String, extraOwner: Set<String> = []) throws -> JSON {
        let rows = try DB.q("SELECT id, kind, check_name, target, device, result, summary, detail FROM evidence WHERE work_id=? AND commit_sha=? "
            + "ORDER BY id DESC", w["id"], candidate)
        let checks = rows.filter { checkKinds.contains($0["kind"].s) && $0["check_name"].s != "launch" }
        // A later compile can coexist with completed suites for this candidate. Keep each target's latest test result.
        var seenTests = Set<[String]>()
        let tests = checks.filter { $0["check_name"].s == "test" && seenTests.insert([$0["kind"].s, $0["target"].s]).inserted }
        // The studio's checks run side by side, so the last one to end says nothing about the others: every one of the last round has to pass.
        let rounds = checks.map { (JSON.parse($0["detail"].str) ?? [:])["round"].s }, last = rounds.first { !$0.isEmpty }
        let round = zip(checks, rounds).filter { last != nil && $0.1 == last }.map(\.0)
        let checksPass = checks.first?["result"].s == "pass" && (tests + round).allSatisfy { $0["result"].s == "pass" }
        let citations = tests.isEmpty ? Array(checks.prefix(1)) : tests
        var hw: [String: JSON] = [:], probes: [String: JSON] = [:], shown: [String: [String: JSON]] = [:], owner: [JSON] = []
        let types = try DB.project(w["project"].s).map { onMac($0, w) ? [] : DeviceRun.types($0, w) } ?? []
        for r in rows {                                          // newest first: keep the newest result per check
            switch r["kind"].s {
            case "real-device" where ["test", "build", "install+launch", "runtime", "crash"].contains(r["check_name"].s):
                if hw[r["check_name"].s] == nil { hw[r["check_name"].s] = r }
            case "runtime":
                let type = String(r["target"].s.lowercased().prefix { $0.isLetter })             // "iphone (iPhone 17)"
                if probes[r["check_name"].s] == nil { probes[r["check_name"].s] = r }
                if shown[r["check_name"].s]?[type] == nil { shown[r["check_name"].s, default: [:]][type] = r }
            case "owner-observed": owner.append(r)
            default: break
            }
        }
        let hwFailed = hw.values.filter { $0["result"].s == "fail" }.max { $0["id"].int < $1["id"].int }
        let hwPassed = hw.values.filter { $0["result"].s == "pass" && $0["check_name"].s != "build" }.max { $0["id"].int < $1["id"].int }
        func ownerRow(_ cid: String, _ text: String) -> JSON? {
            owner.first { r in                                   // by the words that the owner was asked; the number can have moved since
                let asked = (JSON.parse(r["detail"].s) ?? [:])["checks"].strings.map(Verification.norm)
                if asked.isEmpty { return [cid, "reported-behavior"].contains(r["check_name"].s) }
                if asked.contains(Verification.norm(text)) { return true }
                return [{ sentences($0) }, { $0.trimmed.cut(240) }].contains { (short: (String) -> String) in        // as `quickChecks` asks, and as it asked before
                    let mine = Verification.norm(short(text))
                    return asked.contains(mine) && (r["check_name"].s == cid || criteria.filter { Verification.norm(short($0)) == mine }.count < 2)
                }
            }
        }
        func cite(_ r: JSON) -> String {
            "#\(r["id"].int) \(r["kind"].s) \(r["check_name"].s)" + (r["device"].s.isEmpty ? "" : " on \(r["device"].s)") + ": \(r["summary"].s.cut(120))"
        }
        var items: [JSON] = []
        for var it in requirements(w, criteria, report, extraOwner: extraOwner) {
            let cid = it["id"].s, text = it["criterion"].s, q = it["qa"], capture = it["capture"].truthy
            var proof: [String: String] = [:], missing: [String] = [], failed = ""
            for need in it["needs"].strings {
                switch need {
                case "automated":
                    if checksPass, !q.isNull, q["passed"].truthy || ["real-device", "owner"].contains(q["method"].s) {
                        proof[need] = citations.prefix(4).map(cite).joined(separator: "; ") + (q["passed"].truthy ? "; QA: \(q["evidence"].s.cut(100))" : "")
                    } else if checksPass, let o = ownerRow(cid, text) {
                        // "owner confirms": QA could not show it, the checks pass, so the owner's answer for this criterion settles it
                        // (work 23: the owner's "Works" for AC2 was recorded but could never count, a dead end).
                        if o["result"].s == "pass" { proof[need] = "owner confirms " + cite(o) + "; checks: " + citations.prefix(2).map(cite).joined(separator: "; ") }
                        else { failed = "owner reports it still fails " + cite(o) }
                    } else { missing.append(need) }
                case "real-device":
                    // Microphone and camera differ from one kind of device to the other: each has to show it.
                    let each = capture ? Array((shown[cid] ?? [:]).values) : probes[cid].map { [$0] } ?? []
                    let left = capture ? types.subtracting((shown[cid] ?? [:]).filter { $0.value["result"].s == "pass" }.keys) : []
                    if let bad = each.first(where: { $0["result"].s == "fail" }) { failed = "runtime probe \(cid) failed " + cite(bad) }
                    else if let pr = probes[cid], pr["result"].s == "pass", left.isEmpty { proof[need] = "probe " + cite(pr) }
                    // When QA found nothing wrong but missed the sight of this very behaviour, it is no answer that the app starts there.
                    if proof[need] == nil, failed.isEmpty {
                        if let o = ownerRow(cid, text), o["result"].s == "pass" { proof[need] = "owner " + cite(o) }
                        else if let f = hwFailed { failed = "hardware run failed " + cite(f) }
                        else if let h = hwPassed, q["passed"].truthy || !report["gaps_only"].truthy, !capture { proof[need] = "device run " + cite(h) }
                        else {
                            missing.append(need)
                            if !left.isEmpty { it["devices"] = J(left.sorted()) }
                        }
                    }
                default:                                         // owner
                    if let o = ownerRow(cid, text) {
                        if o["result"].s == "pass" { proof[need] = "owner " + cite(o) } else { failed = "owner reports it still fails " + cite(o) }
                    } else { missing.append(need) }
                }
            }
            it["proof"] = J(proof)
            it["missing"] = J(missing)
            it["failed"] = J(failed)
            it["status"] = J(!failed.isEmpty ? "failed" : missing.isEmpty ? "proven" : "missing")
            if q["passed"] == .bool(false), !q["evidence"].s.trimmed.isEmpty { it["qa_note"] = J(sentences(q["evidence"].s, 300)) }
            it["qa"] = nil
            it["capture"] = nil
            items.append(it)
        }
        return ["candidate": J(candidate), "checks_pass": .bool(checksPass), "items": .array(items),
                "proven": .bool(items.allSatisfy { $0["status"].s == "proven" }), "failed": .array(items.filter { $0["status"].s == "failed" })]
    }

    /// Findings for the debug loop from failed proof (P1: the behavior does not hold on the evidence the studio recorded).
    static func findings(_ ledger: JSON) -> [JSON] {
        ledger["failed"].arr.map { ["severity": "P1", "title": J("\($0["id"].s) failed its proof"), "detail": J("\($0["criterion"].s) — \($0["failed"].s)".cut(600)), "file": ""] }
    }

    /// The whole sentences and lines that fit: a person is asked to do this, and "Expected: …" comes last. Where they are less than half of
    /// what fits, such as a title before one long sentence, the text is cut after a word instead.
    static func sentences(_ text: String, _ max: Int = 400) -> String {
        let t = text.trimmed
        guard t.count > max else { return t }
        let head = t.prefix(max)
        for i in head.indices.reversed() where head[i].isNewline || (".!?".contains(head[i]) && t[t.index(after: i)].isWhitespace) {
            let whole = String(head[...i]).trimmed
            if whole.count * 2 >= max { return whole }
        }
        let end = t[head.endIndex].isWhitespace ? head.endIndex : head.lastIndex(where: \.isWhitespace) ?? head.endIndex
        return String(head[..<end]).trimmed + "…"
    }

    /// All outstanding concrete checks for the owner, people-only observations first, each tied to its criterion id.
    static func quickChecks(_ ledger: JSON) -> [JSON] {
        // "owner confirms" items (only automated missing, checks passing) are answerable too, or nothing can ever clear them.
        let open = ledger["items"].arr.filter { $0["status"].s == "missing" && (!Set($0["missing"].strings).isDisjoint(with: ["owner", "real-device"])
            || (ledger["checks_pass"].truthy && $0["missing"].strings.contains("automated"))) }
        let rank = { (it: JSON) -> Int in it["missing"].strings.contains("owner") ? 0 : it["missing"].strings.contains("real-device") ? 1 : 2 }
        let ranked = (0...2).flatMap { r in open.filter { rank($0) == r } }  // stable: criterion order within a rank
        return ranked.map { ["id": $0["id"], "check": J(sentences($0["criterion"].s)), "how": J($0["qa_note"].s), "devices": $0["devices"]] }
    }

    static func ownerAction(_ checks: [JSON], candidate: String, mac: Bool, deviceRun: JSON) -> String {
        let list = checks.enumerated().map { "\($0.offset + 1). [\($0.element["id"].s)] \($0.element["check"].s)" }.joined(separator: " ")
        let target = candidate.isEmpty ? "this build" : "commit \(candidate.cut(10))"
        var pre = ""
        switch deviceRun["result"].s {
        case "blocked": pre = "The studio's device run is blocked (\(deviceRun["blocker"].s.cut(160))): fix that and choose try again, or check it yourself. "
        case "pass": pre = "The studio ran \(target) on \(firstNonEmpty(deviceRun["device"].s, "the device")) and it stayed up; only a person can confirm this. "
        default: break
        }
        var place = "On a physical iPhone or iPad"
        let types = Set(checks.flatMap { $0["devices"].strings })
        if !types.isEmpty {                                      // for the microphone or the camera
            let mirrored = ", while no Mac shows its screen (Device Hub, iPhone Mirroring): a Mac that does takes the microphone and the camera"
            place = "On a physical " + [("iphone", "iPhone"), ("ipad", "iPad")].filter { types.contains($0.0) }.map(\.1).joined(separator: " and then on a physical ") + mirrored
        }
        return pre + "\(mac ? "On this Mac" : place), check \(list.isEmpty ? "the reported behavior" : list) for \(target), "
            + "then answer Works, or name the check that fails."
    }

    /// Where hardware proof comes from: this Mac for a macOS-only app (or a macOS work item), else a connected iPhone/iPad.
    static func onMac(_ p: JSON, _ w: JSON) -> Bool {
        let plats = Set(p["platforms"].strings), want = w["payload"]["platform"].s
        return want == "macos" || (plats.isDisjoint(with: ["ios", "ipados"]) && plats.contains("macos"))
    }

    /// The costly stage: an independent agent audits agent-made proof. "auto" = high-risk work, or a criterion whose
    /// hardware proof is an agent-written runtime probe.
    static func auditNeeded(_ w: JSON, _ ledger: JSON) -> Bool {
        switch Config.get("proof.audit").s {
        case "off": return false
        case "always": return true
        default:
            return Verification.risk(w["id"].int, kind: w["kind"].s) == "high"
                || ledger["items"].arr.contains { $0["proof"]["real-device"].s.hasPrefix("probe") }
        }
    }

    /// Prompt lines for build/debug/QA when criteria need hardware proof: their ids and the probe convention.
    static func probeHint(_ w: JSON, _ p: JSON, _ acceptance: [String]) -> String {
        guard Checks.commands(p).isEmpty else { return "" }
        let rows = requirements(w, acceptance, [:]).filter { $0["needs"].strings.contains("real-device") }, ids = rows.map { $0["id"].s }, file = probeFile(p)
        guard !ids.isEmpty, !file.isEmpty else { return "" }
        return "RUNTIME PROOF: \(ids.joined(separator: ", "))\(ids.contains(reportedId) ? " (AC0 = the reported behavior)" : "") must be proven on real "
            + "hardware; after QA the studio runs the app on a device. Where the app itself can observe the outcome, call "
            + "StudioProbe.check(\"\(mark(w["id"].int))\(ids[0])\", passed, \"what was observed\") at that point (\(file); inert unless the "
            + "studio's run sets STUDIO_PROBE=1). \(mark(w["id"].int)) names this work item: a probe without it is from an earlier one, whose AC1 was "
            + "something else, and proves nothing here. Report only what the code observed; what only a person can perceive (sound, vibration, lock-screen UI) goes to the owner.\n\n"
            + (rows.contains { $0["capture"].truthy } ? "MICROPHONE AND CAMERA: a test that hands the app a finished file shows nothing "
                + "of them, and the Simulator uses the Mac's. On an iPhone they can give silence or no picture without an error although permission is "
                + "granted (a call, another app, a Mac that shows the screen in Device Hub or iPhone Mirroring). The app has to notice: check record(), read averagePower while it records, keep no "
                + "empty take and tell the person. Put the measured length and level into the probe's detail.\n\n" : "")
    }

    /// Where the probe helper is, beside the code of the app. "": its project does not take up new files by itself.
    static func probeFile(_ p: JSON) -> String {
        let folder = p["policy"]["write"].strings.isEmpty ? "App" : p["policy"]["apple"]["sources"].s
        return folder.isEmpty ? "" : folder + "/StudioProbe.swift"
    }

    /// Put the probe helper into a folder-synchronized Xcode project that lacks it (zero tokens; committed with the build).
    static func ensureProbe(_ p: JSON) {
        let wd = p["workdir"].s, proj = Apple.xcproject(p).0, place = probeFile(p), file = Files.join(wd, place)
        guard !wd.isEmpty, !proj.isEmpty, !place.isEmpty, Files.exists((file as NSString).deletingLastPathComponent), !Files.exists(file),
              (Files.read(Files.join(wd, proj, "project.pbxproj")) ?? "").contains("PBXFileSystemSynchronizedRootGroup") else { return }
        try? Files.write(file, probeSource)
    }

    /// What a probe's id begins with: every item counts its criteria from AC1, and the probes of earlier items stay in the app.
    static func mark(_ work: Int) -> String { "W\(work)." }

    /// The probes of a run as this item's criteria name them. Those of other items keep a name that is no criterion: what they saw is
    /// recorded, and repaired when it failed, but it proves nothing here.
    static func own(_ probes: [JSON], _ work: Int) -> [JSON] {
        probes.map { probe in
            var out = probe
            let id = probe["id"].s
            out["id"] = J(id.hasPrefix(mark(work)) ? String(id.dropFirst(mark(work).count)) : id.hasPrefix("W") ? id : "unnumbered \(id)")
            return out
        }
    }

    /// Probe lines from console output or the app's probe file for one run: [{id, pass, detail}], newest result per id.
    static func parseProbes(_ text: String, run: String) -> [JSON] {
        var out: [String: JSON] = [:], order: [String] = []
        for line in text.lines {
            guard let r = line.range(of: "STUDIO_PROBE ") else { continue }
            guard let j = JSON.parse(String(line[r.upperBound...]).trimmed), !j["id"].s.isEmpty else { continue }
            if !run.isEmpty, !j["run"].s.isEmpty, j["run"].s != run { continue }
            let id = j["id"].s.uppercased().cut(20)
            if out[id] == nil { order.append(id) }
            out[id] = ["id": J(id), "pass": .bool(j["pass"].truthy), "detail": J(DB.redact(j["detail"].s).cut(300))]
        }
        return order.compactMap { out[$0] }
    }

    /// The live ledger of a work item, recomputed from its saved run state (zero tokens).
    public static func report(_ workId: Int) throws -> JSON {
        guard let w = try DB.work(workId) else { throw StudioError.value("unknown work \(workId)") }
        let st = try DB.one("SELECT state FROM wf WHERE work_id=?", workId).flatMap { JSON.parse($0["state"].s) } ?? [:]
        let p = try DB.project(w["project"].s) ?? [:]
        let candidate = firstNonEmpty(st["candidate_sha"].s, Git.head(p["workdir"].s))
        var l = try ledger(w, criteria: Workflow.acceptance(st, w), report: st["qa"], candidate: candidate, extraOwner: Set(st["audit_owner"].strings))
        l["verification"] = st["verification"]
        l["device_run"] = st["device_run"]
        l["audit"] = st["audit"]
        // A small fix without criteria of its own ends with the studio's checks. No QA looks at it, so none is missing.
        if st["pipeline"].s == "small", Workflow.requestedCriteria(w).isEmpty, l["checks_pass"].truthy {
            l["proven"] = true
            l["small_fix"] = true
            l["items"] = .array(st["verify"]["results"].arr.map { ["id": "check", "criterion": $0["target"], "needs": ["automated"], "status": "proven", "proof": ["automated": $0["summary"]]] })
        }
        return l
    }

    public static func headline(_ workId: Int, _ l: JSON) -> String {
        "work \(workId) at \(l["candidate"].s.cut(10)): " + (l["small_fix"].truthy ? "proven by the studio's checks; a small fix without acceptance criteria gets no QA"
            : l["proven"].truthy ? "proven" : l["failed"].arr.isEmpty ? "proof missing" : "proof failed")
    }

    /// One line per criterion, then the device run and the audit when there were any.
    public static func lines(_ l: JSON) -> [String] {
        var out: [String] = l["items"].arr.map { it in
            "\(it["id"].s) \(it["status"].s) [needs \(it["needs"].strings.joined(separator: "+"))] \(it["criterion"].s.cut(90))"
                + (it["failed"].s.isEmpty ? "" : " | FAILED: \(it["failed"].s.cut(140))")
                + (it["missing"].arr.isEmpty ? "" : " | missing \(it["missing"].strings.joined(separator: ", "))")
                + it["proof"].obj.sorted { $0.key < $1.key }.map { " | \($0.key): \($0.value.s.cut(90))" }.joined()
        }
        if l["device_run"].truthy { out.append("device run: \(l["device_run"]["result"].s) \(l["device_run"]["summary"].s.cut(160))") }
        if l["audit"].truthy { out.append("audit: \(l["audit"]["verdict"].s) \(l["audit"]["summary"].s.cut(160))") }
        return out
    }

    /// Identical to templates/swift/App/StudioProbe.swift (a test keeps them equal).
    static let probeSource = #"""
    import Foundation

    /// Runtime proof for the studio. Its device runs launch the app with STUDIO_PROBE=1; each `check` then prints one line,
    /// `STUDIO_PROBE {"detail":"…","id":"W12.AC2","pass":true,…}`, and appends it to Library/Caches/studio-probe.jsonl. The studio
    /// records each line as evidence for that acceptance criterion of that work item on that hardware. Without STUDIO_PROBE it does nothing.
    /// Report only what the app itself observed (an authorization status, a scheduled request, a delivered callback, a measured
    /// frame time); never pass a check the code did not see happen.
    enum StudioProbe {
        static let enabled = ProcessInfo.processInfo.environment["STUDIO_PROBE"] == "1"
        static let run = ProcessInfo.processInfo.environment["STUDIO_PROBE_RUN"] ?? ""

        static func check(_ id: String, _ pass: Bool, _ detail: String = "") {
            guard enabled else { return }
            let fields: [String: Any] = ["id": id, "pass": pass, "detail": String(detail.prefix(300)), "run": run,
                                         "t": Date().timeIntervalSince1970]
            guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return }
            let line = Data("STUDIO_PROBE ".utf8) + data + Data("\n".utf8)
            try? FileHandle.standardOutput.write(contentsOf: line)
            guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
            let fd = open(dir.appendingPathComponent("studio-probe.jsonl").path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
            guard fd >= 0 else { return }
            line.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
            close(fd)
        }
    }

    """#
}
