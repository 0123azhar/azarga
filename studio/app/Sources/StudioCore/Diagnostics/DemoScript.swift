// The app of `studio demo`, and what its agents say and write. Both faults are of the kind that agents make: the first one a test finds, the second one
// only somebody who reads the code. Each step looks at the code as it stands, so the story also goes on when the visitor says no.
@_spi(Internal) import SwilChainCore
import Foundation

enum DemoScript {
    static let goals = ["After the last tide of today, the first one of tomorrow is shown.", "The time is the harbour's own, wherever the user is.", "The line is easy to read at a glance."]
    static let code = "Sources/Tides/NextTide.swift", tests = "Tests/TidesTests/NextTideTests.swift", clockTests = "Tests/TidesTests/ClockTests.swift"

    static let start = [
        ".gitignore": ".build/\n",
        "Package.swift": """
        // swift-tools-version:6.0
        import PackageDescription

        let package = Package(name: "Tides", platforms: [.macOS(.v14)], targets: [
            .target(name: "Tides"),
            .testTarget(name: "TidesTests", dependencies: ["Tides"]),
        ])

        """,
        "Sources/Tides/Harbour.swift": """
        import Foundation

        /// High or low water.
        public struct Tide: Equatable, Sendable {
            public enum Kind: String, Sendable { case high = "High tide", low = "Low tide" }
            public let kind: Kind, time: Date

            public init(_ kind: Kind, at time: Date) {
                self.kind = kind
                self.time = time
            }
        }

        /// A place with a clock of its own and its tides, the earliest first.
        public struct Harbour: Sendable {
            public let name: String, zone: TimeZone, tides: [Tide]

            public init(_ name: String, zone: TimeZone, tides: [Tide]) {
                self.name = name
                self.zone = zone
                self.tides = tides.sorted { $0.time < $1.time }
            }
        }

        """,
        "Tests/TidesTests/HarbourTests.swift": """
        import Foundation
        import Testing
        @testable import Tides

        func at(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

        @Test("a harbour has its tides in the order of time") func order() {
            let harbour = Harbour("Brest", zone: .gmt, tides: [Tide(.low, at: at("2026-06-01T21:40:00Z")), Tide(.high, at: at("2026-06-01T15:30:00Z"))])
            #expect(harbour.tides.map(\\.kind) == [.high, .low])
        }

        """,
    ]

    private static let today = """
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return tides.first { $0.time > now && calendar.isDate($0.time, inSameDayAs: now) }
    """, anyDay = "        tides.first { $0.time > now }"
    private static let noZone = "        clock.dateFormat = \"HH:mm\"\n", ownZone = noZone + "        clock.timeZone = zone\n"
    private static let long = #""\(tide.kind.rawValue) at \(clock.string(from: tide.time)), in"#, short = #""\(clock.string(from: tide.time)) \(tide.kind.rawValue.lowercased()), in"#

    private static let first = """
    import Foundation

    extension Harbour {
        /// The next high or low water.
        public func next(after now: Date) -> Tide? {
    \(today)
        }

        /// One line for the top of the screen.
        public func line(at now: Date) -> String {
            guard let tide = next(after: now) else { return "No more tides" }
            let clock = DateFormatter()
            clock.locale = Locale(identifier: "en_US_POSIX")
    \(noZone)        let minutes = Int(tide.time.timeIntervalSince(now) / 60)
            return \(long) \\(minutes / 60) h \\(minutes % 60) min"
        }
    }

    """
    private static let firstTests = """
    import Foundation
    import Testing
    @testable import Tides

    private let brest = Harbour("Brest", zone: TimeZone(identifier: "Europe/Paris")!, tides: [
        Tide(.low, at: at("2026-06-01T09:20:00Z")), Tide(.high, at: at("2026-06-01T15:30:00Z")),
        Tide(.low, at: at("2026-06-01T21:40:00Z")), Tide(.high, at: at("2026-06-02T03:55:00Z")),
    ])

    @Test("the next tide is the first one after now") func firstAfterNow() {
        #expect(brest.next(after: at("2026-06-01T13:20:00Z"))?.time == at("2026-06-01T15:30:00Z"))
    }

    @Test("after the last tide of today, tomorrow's first one is shown") func overMidnight() {
        #expect(brest.next(after: at("2026-06-01T21:45:00Z"))?.time == at("2026-06-02T03:55:00Z"))
    }

    @Test("the line says which water comes, and how long it takes") func line() {
        let line = brest.line(at: at("2026-06-01T13:20:00Z"))
        #expect(line.lowercased().contains("high tide"))
        #expect(line.hasSuffix("in 2 h 10 min"))
    }

    """
    private static let ownClock = """
    import Foundation
    import Testing
    @testable import Tides

    @Test("the time is the harbour's own, wherever the user is", arguments: [("Europe/Paris", "17:30"), ("America/New_York", "11:30")])
    func ownClock(zone: String, clock: String) {
        let harbour = Harbour("Anywhere", zone: TimeZone(identifier: zone)!, tides: [Tide(.high, at: at("2026-06-01T15:30:00Z"))])
        #expect(harbour.line(at: at("2026-06-01T13:20:00Z")).contains(clock))
    }

    """

    /// What the agent of this step does and answers. The simulated provider has filled `data` with any words that fit.
    static func answer(_ spec: RunSpec, _ data: inout JSON) {
        let own = (try? DB.one("SELECT MIN(id) AS id FROM work WHERE project=?", Demo.app))??["id"].optInt, now = Files.read(Files.join(spec.cwd, code)) ?? ""
        func does(_ line: String, _ seconds: Double = 0.8) {
            if let id = spec.workId { Activity.append(id, line) }
            Thread.sleep(forTimeInterval: seconds * Demo.pace)
        }
        func writes(_ file: String, _ text: String, tool: String = "file_write") {
            try? Files.write(Files.join(spec.cwd, file), text)
            does("🔧 \(tool) \(file)", 1.2)
        }
        for (k, v) in data.obj where v == "simulated" { data[k] = "" }                                  // its filler says nothing to a visitor
        guard spec.workId == own else {
            data["status"] = "blocked"; data["acceptance"] = []
            data["blocked_reason"] = "The agents of the demo know only their one story. In your own studio Claude Code, Codex or Gemini does this; `studio doctor` says what is missing for it."
            return
        }
        switch spec.node {
        case "plan":
            does("🔧 file_outline Sources/Tides/Harbour.swift")
            data["summary"] = "One function finds the next tide, one line shows it."
            data["mvp_features"] = ["the next high or low water", "one line that shows it"]; data["out_of_scope"] = ["a chart", "messages before a tide"]
            data["acceptance"] = J(goals); data["deployment_target"] = "macOS 14"; data["engine"] = "Swift package"
            does("🔧 file_search tides", 1.2)
        case "build":
            does("🔧 file_read Sources/Tides/Harbour.swift")
            does("🔧 file_read Tests/TidesTests/HarbourTests.swift")
            writes(code, first)
            writes(tests, firstTests)
            data["status"] = "done"; data["files_changed"] = J([code, tests]); data["tests_added"] = ["firstAfterNow", "overMidnight", "line"]
            data["summary"] = "The next tide of the day, and the line that shows it, with 3 tests."
        case "debug":
            does("🔧 file_read \(code)")
            var changed = now
            if now.contains(today) {
                (data["root_cause"], data["fix_summary"]) = ("Only the tides of the same day were looked at.", "The search goes on after midnight.")
                changed = now.replacingOccurrences(of: today, with: anyDay)
            } else if !now.contains(ownZone) {
                does("💬 First the review's test, to see it fail", 0.6)
                if let p = try? DB.project(Demo.app) { _ = try? Checks.run(p, spec.workId) }
                (data["root_cause"], data["fix_summary"]) = ("The clock had no time zone, so it took that of the device.", "The clock has the harbour's time zone.")
                changed = now.replacingOccurrences(of: noZone, with: ownZone)
            } else {
                let isLong = now.contains(long)
                (data["root_cause"], data["fix_summary"]) = ("The line did not read well.", isLong ? "The time comes first now." : "What comes is first again, then the time.")
                changed = now.replacingOccurrences(of: isLong ? long : short, with: isLong ? short : long)
            }
            writes(code, changed, tool: "file_edit")
            data["files_changed"] = J([code]); data["confidence"] = "high"
        case "qa":
            does("🔧 repo_diff")
            does("🔧 file_read \(code)", 1.4)
            let good = now.contains(ownZone), again = Files.exists(Files.join(spec.cwd, clockTests)), title = "The time is shown in the time zone of the user, not of the harbour"
            let passes = (try? DB.one("SELECT count(*) AS n FROM steps WHERE work_id=? AND node='qa' AND state='done'", spec.workId))??["n"].int ?? 0
            if !again { writes(clockTests, ownClock); data["tests_added"] = ["ownClock"] }
            data["verdict"] = J(good ? "pass" : "fail")
            data["summary"] = J(!good ? title + "." : passes > 1 ? "Only the words have changed, and every test still passes." : "The line shows the harbour's own time now, and a test proves it.")
            data["findings"] = good && !again ? [] : [[
                "severity": "P1", "title": J(title), "file": J(code), "kind": J(good ? "fixed" : "defect"), "explains_report": false, "scope": "in-scope",
                "detail": J(good ? "The clock has the harbour's time zone." : "`line(at:)` gives its clock no time zone, so it takes that of the device: in New York the tide of Brest is hours off. "
                    + "The new test has a harbour in each of these places. On any device one of the two is wrong."),
            ]]
            let printed = now.contains(long) ? "High tide at 17:30, in 2 h 10 min" : "17:30 high tide, in 2 h 10 min"
            data["acceptance_checks"] = [
                ["criterion": J(goals[0]), "method": "automated", "passed": true, "evidence": "the test overMidnight asks at 23:45 and gets the tide of 05:55"],
                ["criterion": J(goals[1]), "method": "automated", "passed": .bool(good), "evidence": J(good ? "the test ownClock, with a harbour in Paris and one in New York" : "the new test ownClock fails")],
                ["criterion": J(goals[2]), "method": "owner", "passed": false, "evidence": J("It prints “\(printed)”. Whether that reads well, only a person can say.")],
            ]
            data["files_changed"] = nil
        default: break
        }
    }
}
