// Agent and remote tool arguments are bounded in one place (MCPServer.bounded), so the bug-hunt pattern of an unchecked
// Int.min / Int.max / negative count / megabyte of text reaching core code cannot come back through a new tool.
import Foundation
import XCTest
@testable import StudioCore
@_spi(Internal) import SwilChainTools

final class BoundsTests: Base {
    typealias Param = MCPServer.Param
    /// The only arguments allowed `anyInt`: looked up or stored as given, never a size, count, offset, distance or duration.
    static let lookups: Set<String> = ["id", "work", "session", "window", "since_id", "priority", "value"]

    func everyTool() throws -> [MCPServer.Tool] {
        _ = try Projects.new("Demo", parent: tmp, scaffold: false)
        return try MCPServer(role: "engineer", project: "demo").all() + OwnerMCP().all()
    }

    func testEveryIntegerArgumentDeclaresARange() throws {
        let tools = try everyTool()
        XCTAssertGreaterThan(tools.count, 50)
        for t in tools {
            for p in t.params where p.type == "integer" {
                guard let r = p.range else { XCTFail("\(t.name).\(p.name) has no range"); continue }
                if r == MCPServer.anyInt { XCTAssertTrue(Self.lookups.contains(p.name), "\(t.name).\(p.name) is a size or count: give it a real range") }
            }
        }
    }

    // The shapes of the fixed bugs, replayed through the real dispatcher: prefix(k * 4) trapped for k < 0 (5c08385),
    // abs(Int.min) trapped (fd62e7f), from + n - 1 overflowed near Int.max (cb8aeec). With bounds the handler never sees them.
    func testHostileIntegersNeverReachATool() throws {
        let tool = MCPServer.Tool(name: "replay", desc: "", params: [Param(name: "k", type: "integer", required: false, range: 0...8),
                                                                    Param(name: "dy", type: "integer", required: false, range: MCPServer.coord),
                                                                    Param(name: "offset", type: "integer", required: false, range: MCPServer.offset)]) { a in
            let k = Array([1, 2, 3].prefix(a["k"].int * 4)).count, dy = abs(a["dy"].int), end = a["offset"].int + 150 - 1
            return "OK \(k) \(dy) \(end)"
        }
        for v in [Int.min, -1, Int.max] {
            let a = try MCPServer.bounded(tool, ["k": .int(v), "dy": .int(v), "offset": .int(v)])
            XCTAssertTrue(try tool.call(a).hasPrefix("OK"), "\(v)")
        }
        XCTAssertEqual(try MCPServer.bounded(tool, ["k": 5, "dy": -300, "offset": 12]), ["k": 5, "dy": -300, "offset": 12])  // in range: untouched
        // Every real tool: Int.min and Int.max land inside the declared range.
        for t in try everyTool() {
            for p in t.params where p.type == "integer" {
                for v in [Int.min, Int.max] {
                    let got = try MCPServer.bounded(t, [p.name: .int(v)])[p.name].int
                    XCTAssertTrue(p.range!.contains(got), "\(t.name).\(p.name) \(v) → \(got)")
                }
            }
        }
    }

    // Wired into both dispatchers: a megabyte of text and an infinite number are refused before the tool runs.
    func testBothDispatchersRefuseOversizeTextAndInfiniteNumbers() throws {
        _ = try everyTool()
        let huge = String(repeating: "x", count: MCPServer.maxText + 1)
        XCTAssertTrue(try MCPServer(role: "engineer", project: "demo").call("rag_search", ["query": J(huge)]).contains("at most \(MCPServer.maxText)"))
        XCTAssertTrue(OwnerMCP().call("studio_guide", ["topic": J(huge)]).contains("at most \(MCPServer.maxText)"))
        XCTAssertTrue(OwnerMCP().call("set_quota_reserve", ["win": "five_hour", "pct": .double(.infinity)]).contains("must be a finite number"))
    }
}

final class BugHuntReliabilityTests: Base {
    // set_reliability wrote its numbers straight to config, skipping the min/max set_token_limit checks: lessons.k = 1 000 000
    // was stored (and k + 3 overflows near Int.max in Lessons), and retries or research parallelism had no bound at all.
    func testReliabilityNumbersAreCheckedLikeTokenLimits() {
        let o = OwnerMCP()
        for (key, bad) in [("lessons.k", 1_000_000), ("call_retry.attempts", 99), ("call_retry.attempts", -1), ("research_parallel", 0)] {
            let before = Config.get(key)
            XCTAssertTrue(o.call("set_reliability", ["key": J(key), "value": .int(bad)]).contains("\(key) must be"), "\(key) \(bad)")
            XCTAssertEqual(Config.get(key), before, key)
        }
        XCTAssertTrue(o.call("set_reliability", ["key": "lessons.k", "value": 3]).hasPrefix("OK"))
        XCTAssertEqual(Config.get("lessons.k").int, 3)
        XCTAssertTrue(o.call("set_reliability", ["key": "failover.enabled", "value": 7]).hasPrefix("OK"))
        XCTAssertTrue(Config.get("failover.enabled").truthy)
    }
}
