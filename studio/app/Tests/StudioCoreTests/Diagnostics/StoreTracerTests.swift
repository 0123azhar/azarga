import XCTest
import os
@testable import StudioCore

/// fw/02-store: the studio's Spans is a Tracer over the spans table (the framework half lives in SwilChain).
final class StoreTracerTests: Base {
    func testSpansIsATracerOverTheSpansTable() throws {
        let t: SyncTracer = Wiring.tracer
        let id = t.with("step", "build", SpanAttributes(run: 9, scope: "demo")) { t.open("agent", "build:dev", SpanAttributes(run: 9), parent: nil, started: nil) }
        t.close(id, SpanEnd(ok: false, error: "boom", usage: ["input": 3]))
        let rows = try DB.q("SELECT kind, parent, ok, error, input FROM spans WHERE work_id=9 ORDER BY id")
        XCTAssertEqual(rows.map { $0["kind"].s }, ["step", "agent"])
        XCTAssertEqual(rows[1]["parent"].int, try XCTUnwrap(DB.one("SELECT id FROM spans WHERE kind='step' AND work_id=9"))["id"].int)
        XCTAssertEqual(rows[1]["error"].s, "boom")
        XCTAssertEqual(rows[1]["input"].int, 3)
        XCTAssertTrue(rows[0]["ok"].truthy)
    }
}
