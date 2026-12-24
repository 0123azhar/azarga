// Rules the compiler cannot check, read from the sources. Stored state: the app, the CLI, the remote server, the phone service and
// the scheduler are separate processes on one studio.db, so a value computed from the stored one is written with DB.kvChange or inside
// DB.tx. Reading it, changing the copy and writing that back undoes what another process stored in between: a revoked app was signed in
// again, a throttled provider was started again. Layout: the app was once a single file of 4,500 lines, and StudioCore one folder of
// 70 files.
import Foundation
import XCTest

enum SourceRules {
    static let maxLines = 1000

    /// Functions that read a key and then write it with no transaction, and why another process cannot lose anything by it.
    static let reviewed = [
        "popup: \"popup_seen\"": "at worst the owner sees one reminder again",
        "sync: \"guide.sync\"": "a fingerprint of the bundled manual, the same from every process",
        "monitor: \"vscode_ext_tried\"": "the version that was tried, not computed from the stored one",
        "monitor: \"vscode_ext_issues\"": "the current issues, not computed from the stored ones",
        "autoRefresh: \"usage_refresh_ts\"": "the current time, not computed from the stored one",
        "runFallback: \"claude_probe_ts\"": "the current time, not computed from the stored one",
        "toolchain: \"toolchain\"": "a cache of what xcodebuild reports",
        "all: key": "the device attempts of one work item, whose steps run one at a time",
        "inject: \"sim\"": "the soak run is alone in its scratch home",
        "ownerRound: \"soak_answered\"": "the soak run is alone in its scratch home",
    ]

    private static func match(_ pattern: String, _ s: String) -> [String] {
        let rx = try! NSRegularExpression(pattern: pattern), t = s as NSString
        return rx.matches(in: s, range: NSRange(location: 0, length: t.length)).map { t.substring(with: $0.range(at: 1)) }
    }

    /// Each function's name, first line and lines, comments removed. A body ends at the brace indented like its `func`.
    static func functions(_ source: String) -> [(name: String, line: Int, body: [String])] {
        let lines = source.components(separatedBy: "\n").map { l in l.trimmingCharacters(in: .whitespaces).hasPrefix("//") ? "" : l }
        return lines.indices.compactMap { i in
            guard let name = match("\\bfunc\\s+(\\w+)", lines[i]).first else { return nil }
            let close = String(lines[i].prefix { $0 == " " }) + "}"
            let opens = lines[i].filter { $0 == "{" }.count, closes = lines[i].filter { $0 == "}" }.count
            let end = opens > 0 && opens == closes ? i : lines[i...].firstIndex { $0.hasPrefix(close) } ?? lines.count - 1
            return (name, i + 1, Array(lines[i...end]))
        }
    }

    /// JSON has a null of its own that `nil` also stands for: in `c ? nil : x` with a JSON x, `nil` is that null, and the result is never missing.
    static func nullViolations(file: String, _ source: String) -> [String] {
        functions(source).filter { $0.body[0].contains("-> JSON?") }.flatMap { f in
            f.body.enumerated().compactMap { n, line in match("(?:\\breturn\\b|\\{)[^(]*(?:\\([^()]*\\)[^(]*)*(\\?\\s*nil\\s*:|\\?[^?:]+:\\s*nil\\b)", line).isEmpty ? nil : "\(file):\(f.line + n) \(f.name)" }
        }
    }

    static func storedStateViolations(file: String, _ source: String) -> [String] {
        let key = "((?:[^(),]|\\([^()]*\\))+)"
        return functions(source).flatMap { f -> [String] in
            var read: Set<String> = [], out: [String] = []
            for (n, line) in f.body.enumerated() {
                if line.contains("DB.tx") || line.contains("try tx") { return out }              // from here on one write transaction
                read.formUnion(match("\\bkvGet\\(\(key)\\)", line))
                for k in match("\\bkvSet\\(\(key),", line) where read.contains(k) && !k.hasPrefix("\"sim_") {      // sim_*: test doubles
                    out.append("\(file):\(f.line + n) \(f.name): \(k)")
                }
                // `save(_ s: JSON)`: its callers hold a copy they read earlier.
                if f.body.count == 1, f.name != "kvSet", !match("\\{\\s*try[?!]?\\s+(?:DB\\.)?kvSet\\([^,]+,\\s*(\\w+)\\)\\s*\\}", line).isEmpty {
                    out.append("\(file):\(f.line) \(f.name) only stores its argument")
                }
            }
            return out
        }
    }
}

final class SourceRulesTests: XCTestCase {
    private func sources() throws -> [(path: String, text: String)] {
        let root = FrameworkBoundaryTests.root.appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(atPath: root.path)).compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
        return try files.sorted().map { ($0, try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8)) }
    }

    func testStoredStateIsChangedInATransaction() throws {
        let found = try sources().flatMap { SourceRules.storedStateViolations(file: $0.path, $0.text) }
        XCTAssertEqual(found.filter { v in !SourceRules.reviewed.keys.contains { v.hasSuffix(" " + $0) } }, [],
                       "use DB.kvChange, or add the function to SourceRules.reviewed with the reason")
        for known in SourceRules.reviewed.keys.sorted() { XCTAssertTrue(found.contains { $0.hasSuffix(" " + known) }, "\(known) is no longer needed") }
    }

    func testAMissingValueIsNoNull() throws {
        XCTAssertEqual(try sources().flatMap { SourceRules.nullViolations(file: $0.path, $0.text) }, [], "write `guard … else { return nil }`")
        let source = """
        func a() -> JSON? { load().flatMap { old($0) ? nil : $0 } }
        func b() -> JSON? {
            return ready ? value : nil
        }
        func c() -> JSON? { guard ready else { return nil }; return value ?? other }
        func d() -> String? { ready ? "x" : nil }
        func e() -> JSON? {
            try mark(until == 0 ? nil : until)
            return value
        }
        """
        XCTAssertEqual(SourceRules.nullViolations(file: "X.swift", source), ["X.swift:1 a", "X.swift:3 b"])
    }

    func testSourcesAreSmallFilesInFeatureFolders() throws {
        for (path, text) in try sources() {
            let lines = text.components(separatedBy: "\n").count - 1
            XCTAssertLessThanOrEqual(lines, SourceRules.maxLines, "\(path): split it by feature")
            XCTAssertTrue(path.hasPrefix("studio/") || path.components(separatedBy: "/").count > 2, "\(path): move it into the folder of its feature")
        }
    }

    /// An endless animation also repeats every layout change that happens to be in the same update. The device light in the toolbar slid
    /// back and forth like that and kept half a processor core busy for as long as the window was open.
    func testNoViewAnimatesForever() throws {
        let found = try sources().filter { $0.text.contains("repeatForever") && !$0.path.hasSuffix("/Scratch.swift") }.map(\.path)      // the sample app does it on purpose
        XCTAssertEqual(found, [], "use symbolEffect, which touches only its symbol")
    }

    // The checker itself, on code with known answers.
    func testCheckerFindsStaleWrites() {
        let source = """
        enum X {
            static func load() -> JSON { (try? DB.kvGet(kvKey)) ?? [:] }
            static func save(_ s: JSON) { try? DB.kvSet(kvKey, s) }
            static func lost(_ p: String) throws {
                var all = try DB.kvGet("throttle")
                all[p] = 1
                try DB.kvSet("throttle", all)
            }
            static func keyed(_ slug: String) throws {
                let list = try DB.kvGet(followUpKey(slug)).arr
                // try DB.tx is only mentioned here
                try DB.kvSet(followUpKey(slug), .array(list + [1]))
            }
            static func safe(_ p: String) throws {
                try DB.kvChange("throttle") { $0[p] = 1 }
                try DB.tx {
                    var all = try DB.kvGet("track")
                    all[p] = 1
                    try DB.kvSet("track", all)
                }
            }
            static func other() throws {
                let paused = try DB.kvGet("paused").truthy
                try DB.kvSet("resumed", .bool(!paused))
                try DB.kvSet("sim_calls", .int(try DB.kvGet("sim_calls").int + 1))
            }
        }
        """
        XCTAssertEqual(SourceRules.storedStateViolations(file: "X.swift", source),
                       ["X.swift:3 save only stores its argument", "X.swift:7 lost: \"throttle\"", "X.swift:12 keyed: followUpKey(slug)"])
    }
}
