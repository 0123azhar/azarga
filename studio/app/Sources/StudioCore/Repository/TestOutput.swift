// What `swift test` says about the tests that it ran: how many passed, and which failed and why. XCTest and Swift Testing have words of their own, each
// target is counted alone, and the last line of a failed run names no test. Pure: it reads what was printed.
@_spi(Internal) import SwilChainCore
import Foundation

struct TestOutput {
    private(set) var passed = 0, failed = 0, skipped = 0
    /// Each failed test with the first thing that it said: `evenNumbers(_:): Expectation failed: half(n) * 2 == n`.
    private(set) var failures: [String] = []
    /// The lines that tell more: the place of each failure, and the values that were compared.
    private(set) var issues: [String] = []
    /// Tests that had begun and did not end: a run that crashed or hung did it in one of them.
    private(set) var open: [String] = []

    /// The words that the rest of the studio reads, the same as for a run of Xcode.
    var summary: String { (["\(passed) passed, \(failed) failed, \(skipped) skipped"] + failures.prefix(5)).joined(separator: "; ") }

    private static let old = Rx(#"^Test Case '-\[\S+ (\w+)\]' (started|passed|failed|skipped)"#), oldIssue = Rx(#":\d+: error: -\[\S+ (\w+)\] : (.*)$"#)
    /// The sign in front of these depends on the terminal. A name in quotes can have quotes in it.
    private static let new = Rx(#"^\S+ Test ("(.*)"|[^\s(]+\(\S*\))(?: with \d+ test cases?)? (started|passed after|failed after|skipped)\b"#)
    private static let newIssue = Rx(#"^\S+ Test ("(.*)"|[^\s(]+\(\S*\)) recorded an issue (?:with \d+ arguments? .*?)?at \S+:\d+:\d+: (.*)$"#)
    private static let total = Rx(#"^\S+ Test run with (\d+) tests? "#), side = Rx(#"^\[\d+/(\d+)\] Testing \S+/\S+$"#)

    /// nil: no test ran, or this is the output of something else.
    init?(_ log: String) {
        var first: [(name: String, why: String)] = [], more = false                      // `more`: the line before belongs to an issue
        var run = (passed: 0, failed: 0, skipped: 0, said: Set<String>()), beside = 0, xctest = (passed: 0, failed: 0)
        func says(_ name: String, _ why: String = "") {
            if let i = first.firstIndex(where: { $0.name == name }) { if first[i].why.isEmpty { first[i].why = why } } else { first.append((name, why)) }
        }
        func ends(_ name: String) { if let i = open.firstIndex(of: name) { open.remove(at: i) } }
        for line in log.lines {
            if more, line.hasPrefix("↳") { issues[issues.count - 1] += " ↳ " + line.dropFirst().trimmingCharacters(in: .whitespaces); continue }
            more = false
            guard line.contains("Test") || line.contains(" error: -[") else { continue }
            if let m = Self.old.first(line) {
                let name = m[1] + "()"
                if m[2] == "started" { open.append(name); continue }
                ends(name)
                switch m[2] {
                case "passed": xctest.passed += 1
                case "failed": xctest.failed += 1; says(name)
                default: skipped += 1
                }
            } else if let m = Self.oldIssue.first(line) {
                says(m[1] + "()", m[2]); issues.append(line.trimmed)
            } else if let m = Self.newIssue.first(line) {
                let name = m[2].isEmpty ? m[1] : "“\(m[2])”"
                says(name, m[3]); run.said.insert(name); issues.append(line.trimmed); more = true
            } else if let m = Self.new.first(line) {
                let name = m[2].isEmpty ? m[1] : "“\(m[2])”"
                if m[3] == "started" { open.append(name); continue }
                ends(name)
                switch m[3] {
                case "passed after": run.passed += 1
                case "failed after": run.failed += 1; says(name)
                default: run.skipped += 1
                }
            } else if let m = Self.total.first(line), let n = Int(m[1]) {
                let bad = max(run.failed, run.said.count)                                // a quiet run prints the issues alone
                (passed, failed, skipped) = (passed + max(0, n - bad - run.skipped), failed + bad, skipped + run.skipped)
                run = (0, 0, 0, [])
            } else if let m = Self.side.first(line) { beside = Int(m[1]) ?? 0 }
        }
        (passed, failed, skipped) = (passed + run.passed, failed + max(run.failed, run.said.count), skipped + run.skipped)     // the last one did not get to its count
        (passed, failed) = (passed + max(xctest.passed, beside - xctest.failed), failed + xctest.failed)       // side by side, XCTest prints only what failed
        failures = first.map { $0.why.isEmpty ? $0.name : "\($0.name): \($0.why)".cut(300) }
        if passed + failed + skipped == 0, open.isEmpty { return nil }
    }
}

extension Checks {
    private static let placed = Rx(#"^[^\s:][^:]*\.\w+:\d+:(?:\d+:)? (?:fatal )?error: (?!-\[)"#)

    /// What is kept of a check: one line for the owner, and first what a repair has to know. For most commands that is how their output ends.
    static func told(_ text: String, ok: Bool) -> (summary: String, errors: [String]) {
        let lines = text.lines.filter { !$0.trimmed.isEmpty }, last = (lines.last ?? "no output").cut(200), run = TestOutput(text)
        if ok { return (run?.summary ?? last, []) }
        let found = Apple.errorsOf(text), place = found.filter { placed.test($0) }
        guard let run else { return (place.isEmpty ? last : place.prefix(3).joined(separator: " | "), Array((place + lines.suffix(40)).prefix(40))) }
        var summary = run.summary, reason: [String] = []
        if !run.open.isEmpty {
            reason = [found.first { $0.contains("Fatal error") || $0.contains("Assertion failure") } ?? found.last ?? last]
            summary += " | crashed \(run.open.count == 1 ? "in \(run.open[0])" : "while \(run.open.prefix(5).joined(separator: ", ")) ran"): \(reason[0])"
        } else if run.failed == 0 { summary += " | " + (place.first ?? found.last ?? last) }                 // the tests are fine, and something else is not
        return (summary, Array((reason + run.issues.prefix(20) + place + lines.suffix(10)).prefix(40)))
    }
}
