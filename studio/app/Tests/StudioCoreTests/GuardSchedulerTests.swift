// Characterization (FRAMEWORK.md step 00) of scheduler fairness, which stays in StudioCore but sits on the DB facade (leases,
// work rows) that step 02 rewires: least recently served project first, priority then age within a project, one item per project,
// paused/inactive/not-yet-due work skipped, a held repo lease skipped, and round-robin service across projects over a drain.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class GuardSchedulerTests: Base {
    override func setUpWithError() throws {
        try super.setUpWithError()
        for (slug, served) in [("a", 300.0), ("b", 100.0), ("c", 200.0)] {
            try DB.x("INSERT INTO projects(slug,name,repo,kind,platforms,workdir,created,served) VALUES(?,?,?,?,?,?,?,?)",
                     slug, slug.uppercased(), "", "app", "[\"ios\"]", "", now(), served)
        }
    }

    @discardableResult
    func item(_ project: String, priority: Int = 0, state: String = "queued", notBefore: Double = 0) throws -> Int {
        try DB.x("INSERT INTO work(project,kind,title,state,priority,not_before,created,updated) VALUES(?,?,?,?,?,?,?,?)",
                 project, "fix", "t", state, priority, notBefore, now(), now()).lastRowId
    }
    /// One pick, then the repo leases it took are released so the next pick starts clean.
    func pick(_ n: Int, _ s: Scheduler = Scheduler(maxParallel: 3, runner: { _ in })) throws -> [Int] {
        defer { _ = try? DB.x("DELETE FROM leases") }
        return try s.pick(n).map { $0["id"].int }
    }

    func testLeastRecentlyServedProjectFirstThenPriorityThenAge() throws {
        let a1 = try item("a"), b1 = try item("b"), b2 = try item("b", priority: 5), c1 = try item("c"), c2 = try item("c")
        XCTAssertEqual(try pick(3), [b2, c1, a1])                          // b served longest ago; its higher priority beats age
        XCTAssertEqual(try pick(2), [b2, c1])
        XCTAssertEqual(try pick(0), [])
        _ = (b1, c2)
        try DB.x("UPDATE projects SET served=50 WHERE slug='a'")
        XCTAssertEqual(try pick(3), [a1, b2, c1])
    }

    func testSkipsWorkThatIsNotRunnableNow() throws {
        try item("a", state: "blocked")
        try item("a", state: "waiting_approval")
        try item("a", state: "done")
        let later = try item("b", notBefore: now() + 600)
        let quota = try item("b", state: "waiting_quota", notBefore: now() - 1)          // a quota wait that has passed is runnable
        let paused = try item("c")
        try DB.x("UPDATE projects SET state='paused' WHERE slug='c'")
        XCTAssertEqual(try pick(3), [quota])
        _ = (later, paused)
        try DB.kvSet("paused_all", true)
        XCTAssertEqual(try pick(3), [])
    }

    func testAHeldRepoLeaseSkipsOnlyThatProject() throws {
        let a1 = try item("a"), b1 = try item("b"), b2 = try item("b")
        XCTAssertTrue(try DB.leaseAcquire("repo:b", "sync:owner"))
        XCTAssertEqual(try Scheduler(maxParallel: 3, runner: { _ in }).pick(3).map { $0["id"].int }, [a1])
        XCTAssertEqual(try DB.one("SELECT holder FROM leases WHERE resource='repo:a'")?["holder"].s, "work:\(a1)")   // pick takes the lease
        _ = (b1, b2)
    }

    func testDrainServesProjectsRoundRobinOneAtATime() throws {
        var order: [String] = []
        for p in ["a", "b", "c"] { for _ in 0..<2 { try item(p) } }
        try DB.x("UPDATE projects SET served=0")
        let lock = NSLock()
        let s = Scheduler(maxParallel: 1) { w in
            let p = try DB.work(w)!["project"].s
            lock.lock(); order.append(p); lock.unlock()
        }
        var tick = now()
        s.clock = { tick += 1; return tick }
        XCTAssertEqual(try s.drain(), "nothing runnable")
        XCTAssertEqual(order, ["a", "b", "c", "a", "b", "c"])
        XCTAssertEqual(try DB.one("SELECT COUNT(*) n FROM work WHERE state='done'")!["n"].int, 6)
        XCTAssertEqual(try DB.q("SELECT resource FROM leases").count, 0)        // every run gave its repo lease back
        let served = try DB.q("SELECT served FROM projects ORDER BY slug").map { $0["served"].dbl }
        XCTAssertTrue(served.allSatisfy { $0 > 0 })
    }
}
