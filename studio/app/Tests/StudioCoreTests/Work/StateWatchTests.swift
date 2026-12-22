// The window reads the studio's state again only when there can be news.
import Foundation
import XCTest
@testable import StudioCore

final class StateWatchTests: Base {
    /// A change by another program: every thread has its own database connection, as every process has.
    private func elsewhere(_ body: @escaping () throws -> Void) {
        let done = expectation(description: "changed")
        Thread { do { try body() } catch { XCTFail("\(error)") }; done.fulfill() }.start()
        wait(for: [done], timeout: 10)
    }

    func testAQuietStudioIsReadForNewsAndEveryHalfMinute() throws {
        try project()
        let watch = StateWatch(), start = Date()
        XCTAssertTrue(watch.due(at: start), "the first round always reads")
        XCTAssertFalse(watch.due(at: start + 5))
        elsewhere { try DB.kvSet("news", 1) }
        XCTAssertTrue(watch.due(at: start + 10), "the database changed")
        XCTAssertFalse(watch.due(at: start + 15))
        try Config.set("lessons.k", 5)
        XCTAssertTrue(watch.due(at: start + 20), "a setting changed")
        XCTAssertFalse(watch.due(at: start + 25))
        Presence.mark("Claude Code")
        XCTAssertTrue(watch.due(at: start + 30), "an app connected")
        XCTAssertFalse(watch.due(at: start + 59))
        XCTAssertTrue(watch.due(at: start + 60), "folders, disks and servers change without any of these")
        watch.failed()
        XCTAssertTrue(watch.due(at: start + 65), "an error is not shown for longer than a round")
        XCTAssertFalse(watch.due(at: start + 70))
    }

    func testEveryRoundReadsWhileWorkRunsAndOnceAfterIt() throws {
        try project()
        let watch = StateWatch(), start = Date(), scheduler = Scheduler(maxParallel: 1, runner: { _ in })
        XCTAssertTrue(watch.due(at: start))
        try scheduler.lock()
        XCTAssertTrue(watch.due(at: start + 5))
        XCTAssertTrue(watch.due(at: start + 10))
        scheduler.unlock()
        XCTAssertTrue(watch.due(at: start + 15), "the window must show that the work ended")
        XCTAssertFalse(watch.due(at: start + 20))
    }
}
