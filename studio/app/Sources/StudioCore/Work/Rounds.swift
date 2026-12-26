// The rounds of a work item, for `Track`: each goes through the stations of the pipeline as far as it holds. What does not hold sends the work back, with a
// cause, and the next round begins with the repair. Pure: it reads what `Track.plan` has collected.
@_spi(Internal) import SwilChainCore
import Foundation

extension Track {
    /// The stations in their order. `you` is the owner: some things only a person can see.
    public enum Station: Int, CaseIterable, Comparable, Sendable {
        case plan, build, test, review, device, you, proof, release
        public static func < (a: Station, b: Station) -> Bool { a.rawValue < b.rawValue }
        static func of(_ node: String) -> Station? {
            switch node {
            case "research", "decide", "plan": return .plan
            case "build", "quick_fix", "debug": return .build
            case "verify": return .test
            case "qa": return .review
            case "device": return .device
            case "owner": return .you
            case "acceptance_gate", "audit": return .proof
            case "package", "gate", "release": return .release
            default: return nil                                              // a step that only decides where to go
            }
        }
        public var name: String { ["Plan", "Build", "Tests", "Review", "Device", "You", "Proof", "Release"][rawValue] }
        public var icon: String { ["ruler", "hammer", "checklist", "eye", "iphone", "person", "checkmark.seal", "paperplane"][rawValue] }
    }

    /// One recorded result: a test run, a run on a device, an answer of the owner.
    struct Check: Equatable, Sendable {
        let ts: Double, station: Station, place: String, passed: Int?, failed: Int?, ok: Bool, told: String
        /// One thing that the app itself looked at while it ran on a device.
        var probe = false
    }

    /// What one station did in one round.
    public struct Cell: Equatable, Identifiable, Sendable {
        public enum State: String, Sendable { case works, good, bad, waits }
        public let station: Station, from: Double
        public var to: Double?, state: State, seconds: Double
        /// Tests: of the run that says most. `total`: how many there were the last time, to fill up.
        public var passed: Int?, failed = 0, total = 0
        /// Each run, in words.
        public var runs: [String] = []
        public var files = 0, added = 0, deleted = 0, lines: [CodeLine] = []
        /// For each goal in its order: is it proven?
        public var goals: [Bool] = []
        /// What the agent, the check or the owner said, and why it did not go on.
        public var told = "", why = "", model = ""
        public var id: Int { station.rawValue }
    }

    public struct Round: Equatable, Identifiable, Sendable {
        public let id: Int
        public var cells: [Cell]
        /// Why this round was needed, from which station; empty for the first, and when the same work was only looked at again.
        public var cause = "", from: Station?
        /// Before anybody has begun.
        public static let empty = Round(id: 1, cells: [])
        public subscript(_ s: Station) -> Cell? { cells.first { $0.station == s } }
    }

    /// The compiler's words without the folders.
    static func compiler(_ s: String) -> (file: String, line: String, text: String)? {
        Rx(#"([^/:|]+\.\w+):(\d+):(?:\d+:)? *(?:fatal )?error: ([^|]*)"#).first(s).map { ($0[1], $0[2], $0[3].trimmed) }
    }
    /// A failed check in words: the name of a test is a sentence without its spaces.
    static func why(_ told: String) -> String {
        guard let m = Rx(#"(\d+) failed.*?; (?:“(.+?)”|(?:\w+\.)?(\w+)\([\w:]*\))"#).first(told), let n = Int(m[1]), n > 0 else {
            if let e = compiler(told) { return "\(e.file):\(e.line): \(e.text)" }
            return plain(told.hasPrefix("0 passed, 0 failed, 0 skipped | ") ? String(told.dropFirst(32)) : told).cut(240)
        }
        return "\(n == 1 ? "1 test fails" : "\(n) tests fail\(n > 1 ? ", first" : "")"): “\(m[2].isEmpty ? sentence(m[3]) : m[2])”"
    }
    /// The same for one line on a page: no folders of this Mac, no signs that only separate, no more than it takes.
    static func failure(_ told: String) -> String {
        let s = why(told).replacingOccurrences(of: #"(?:/[^/\s:|"']+)+/([^/\s:|"']+)"#, with: "$1", options: .regularExpression)
        let out = s.replacingOccurrences(of: #"\s*[-=_]{4,}\s*|\s+"#, with: " ", options: .regularExpression).replacingOccurrences(of: " | ", with: ": ").trimmed.cut(220)
        guard out.count > 120, let end = out.last, !".!?)”\"".contains(end), let word = out.lastIndex(of: " ") else { return out }
        return out[..<word] + "…"                                                   // what was kept ends in the middle of a word
    }
    static func sentence(_ name: String) -> String {
        let a = Array(name.hasPrefix("test") && name.count > 4 ? String(name.dropFirst(4)) : name)
        var out = ""
        for (i, c) in a.enumerated() {
            if c == "_" { out += " "; continue }
            if c.isUppercase, i > 0, a[i - 1] != "_", !a[i - 1].isUppercase || (i + 1 < a.count && a[i + 1].isLowercase) { out += " " }
            out.append(c)
        }
        return out.split(separator: " ").map { $0.count > 1 && $0.allSatisfy { $0.isUppercase || $0.isNumber } ? String($0) : $0.lowercased() }.joined(separator: " ")
    }
    /// Agents call the criteria AC1, AC2; the page numbers them. The name of a test becomes its sentence.
    static func plain(_ s: String) -> String {
        let s = Set(Rx(#"\b(test[A-Z]\w{8,})(?!\w|\.swift)"#).all(s).map { $0[1] }).reduce(s) {
            $0.replacingOccurrences(of: "\\b\($1)(\\(\\))?(?!\\w|\\.swift)", with: "“\(sentence($1))”", options: .regularExpression)
        }
        return Set(Rx(#"\bAC(\d+)\b"#).all(s).map { $0[1] }).reduce(s) { $0.replacingOccurrences(of: "\\bAC\($1)\\b", with: "criterion \($1)", options: .regularExpression) }.trimmed
    }

    /// Why a review or an audit did not let the work go on, from its report.
    static func why(_ node: String, _ report: JSON, _ summary: String) -> String {
        if node == "audit" {
            // A count, not their numbers: criteria can be added later, and then the numbers are others.
            let all = report["items"].arr, open = all.filter { !$0["proven"].truthy }
            if open.count == 1 { return "1 of \(all.count) criteria has no proof yet: \(plain(open[0]["reason"].s))".cut(240) }
            if !open.isEmpty { return "\(open.count) of \(all.count) criteria have no proof yet" }
        }
        let found = report["findings"].arr.filter { $0["kind"].s != "proof-gap" }.sorted { $0["severity"].s < $1["severity"].s }
        if let f = found.first, !f["title"].s.isEmpty { return plain(f["title"].s) + (found.count > 1 ? ", and \(found.count - 1) more" : "") }
        return plain(summary).cut(240)
    }
}

extension Track.Plan {
    /// The stations that this work passes or will pass: the same at every moment, so that a time-lapse does not jump.
    public var stations: [Track.Station] {
        var all = Set(stages.compactMap { Track.Station.of($0.node) })
        if ["feature", "fix", "product"].contains(kind) { all.formUnion([.build, .test, .review, .proof]) }
        if needsOwner || needs.contains("owner") { all.insert(.you) }
        if needs.contains("real-device") { all.insert(.device) }
        return all.sorted()
    }

    func rounds(_ t: Double, _ goals: [Track.Goal], working: Bool) -> [Track.Round] {
        var out = way(t, working: working)
        var most: [Track.Station: Int] = [:], read: [Track.CodeLine] = []
        for r in out.indices {
            let begin = out[r].cells[0].from, end = r + 1 < out.count ? out[r + 1].cells[0].from : .infinity
            let mine = checks.filter { $0.ts >= begin && $0.ts < end && $0.ts <= t }
            // Git knows whole seconds only. What is being written belongs to who works now.
            let made = commits.filter { ($0.ts >= begin.rounded(.down) && $0.ts < end.rounded(.down) && $0.ts <= t) || ($0.ts == .infinity && working && r == out.count - 1) }
            for i in out[r].cells.indices {
                var c = out[r].cells[i]
                switch c.station {
                case .build:
                    let files = made.reduce(into: [String: (Int, Int)]()) { all, m in for (f, n) in m.files { all[f] = ((all[f]?.0 ?? 0) + n.0, (all[f]?.1 ?? 0) + n.1) } }
                    c.files = files.isEmpty ? Set(events.filter { $0.kind == .change && $0.ts >= begin && $0.ts < end && $0.ts <= t }.map(\.file)).count : files.count
                    (c.added, c.deleted) = files.values.reduce((0, 0)) { ($0.0 + $1.0, $0.1 + $1.1) }
                    c.lines = Array(made.flatMap { m in m.hunks.keys.sorted().flatMap { m.hunks[$0]!.flatMap { $0 } } }.filter { $0.mark != " " }.prefix(400))
                    if !c.lines.isEmpty { read = c.lines }
                case .review: c.lines = read
                case .test, .device:
                    let all = mine.filter { $0.station == c.station && !$0.probe }, probes = mine.filter { $0.probe && $0.station == c.station && !$0.ok }, places = all.reduce(into: [String: Track.Check]()) { $0[$1.place] = $1 }       // the last of each place counts
                    if c.state == .works {                                                                                                         // it counts up while it runs
                        let now = events.last { !$0.run.isEmpty && $0.ts >= c.from && $0.ts <= t && $0.passed != nil }
                        (c.passed, c.failed) = (now?.passed, now?.failed ?? 0)
                    } else if let say = places.values.filter({ $0.passed != nil }).max(by: { ($0.failed ?? 0, $0.passed ?? 0) < ($1.failed ?? 0, $1.passed ?? 0) }) {
                        let dead = places.values.contains { !$0.ok && ($0.failed ?? 0) == 0 }                                                      // one place did not even start: what passed elsewhere is not the news
                        (c.passed, c.failed) = (dead && (say.failed ?? 0) == 0 ? nil : say.passed, say.failed ?? 0)
                    } else if let e = events.last(where: { $0.passed != nil && $0.ts >= begin && $0.ts <= (c.to ?? t) + 1 }) { (c.passed, c.failed) = (e.passed, e.failed ?? 0) }
                    if c.state != .works, c.failed == 0 { c.failed = probes.count }
                    c.runs = places.values.sorted { $0.place < $1.place }.map { "\($0.place): \($0.told)" } + probes.map { Track.plain($0.told) }
                    c.total = max(most[c.station] ?? 0, (c.passed ?? 0) + c.failed)
                    most[c.station] = c.total
                    if let bad = all.last(where: { !$0.ok }) ?? probes.last { c.why = Track.why(bad.told) }
                    if c.state == .good, i == out[r].cells.count - 1, !probes.isEmpty || places.values.contains(where: { !$0.ok }) { c.state = .bad }       // red also before a repair begins
                case .you:
                    if let say = mine.last(where: { $0.station == .you }) { c.told = say.told; if !say.ok { (c.state, c.why) = (.bad, say.told) } }
                case .proof:
                    if c.goals.isEmpty { c.goals = goals.map { $0.state == .proven && ($0.at ?? 0) <= (c.to ?? t) } }
                    if c.why.isEmpty { c.why = goals.first { $0.state != .proven }.map { "no proof yet: \($0.text)" } ?? "" }
                case .plan, .release: break
                }
                out[r].cells[i] = c
            }
            guard r > 0, let last = out[r - 1].cells.last, last.state == .bad else { continue }
            let warned = events.last { $0.kind == .warn && $0.ts >= last.from && $0.ts <= begin }?.text
            (out[r].from, out[r].cause) = (last.station, firstNonEmpty(last.why, warned ?? "", "sent the work back"))
        }
        return out
    }

    /// The way that the work took: a new round begins where it goes back.
    private func way(_ t: Double, working: Bool) -> [Track.Round] {
        var out: [Track.Round] = []
        for s in stages where s.from <= t {
            guard let at = Track.Station.of(s.node) else { continue }
            let ended = s.to.flatMap { $0 <= t ? $0 : nil }
            var new = Track.Cell(station: at, from: s.from, to: ended, state: ended == nil ? .works : .good, seconds: (ended ?? min(t, to)) - s.from)
            new.model = s.model
            if ended != nil { (new.told, new.why, new.goals) = (s.told, s.why, s.proven) }                                 // a time-lapse knows a report only once it is written
            guard var r = out.last, let last = r.cells.last else { out.append(Track.Round(id: 1, cells: [new])); continue }
            if last.station == .proof, at == .device || at == .you, r.cells.dropLast().last.map({ $0.station < at }) ?? true { r.cells.removeLast() }          // the proof waited for this one
            else if last.station == at {
                var c = last
                (c.to, c.state, c.seconds) = (new.to, new.state, c.seconds + new.seconds)
                if !new.told.isEmpty { (c.told, c.why) = (new.told, new.why) }
                if !new.goals.isEmpty { c.goals = new.goals }
                if !new.model.isEmpty { c.model = new.model }
                r.cells[r.cells.count - 1] = c
                out[out.count - 1] = r
                continue
            } else if last.station > at {
                if at <= .build { r.cells[r.cells.count - 1].state = .bad }
                out[out.count - 1] = r
                out.append(Track.Round(id: r.id + 1, cells: [new]))
                continue
            }
            r.cells.append(new)
            out[out.count - 1] = r
        }
        guard !working, t >= to, var r = out.last, let last = r.cells.last else { return out }
        // How it stands when nobody works.
        if needsOwner {
            if last.station == .proof { r.cells.removeLast() }
            if r.cells.last?.station != .you { r.cells.append(Track.Cell(station: .you, from: to, to: nil, state: .waits, seconds: 0)) } else { r.cells[r.cells.count - 1].state = .waits }
        } else if needsApproval { r.cells[r.cells.count - 1].state = .waits }
        else if stopped { r.cells[r.cells.count - 1].state = .bad }
        else if !done, last.station == .proof { r.cells[r.cells.count - 1].state = .waits }
        out[out.count - 1] = r
        return out
    }
}
