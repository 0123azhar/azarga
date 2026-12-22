// The window's database worker: jobs keep their order, and timer refreshes do not pile up behind a slow job.
import XCTest
@testable import StudioCore

final class DatabaseWorkerTests: XCTestCase {
    func testRefreshesDoNotPileUpBehindASlowJob() {
        let worker = DatabaseWorker(), answered = DispatchSemaphore(value: 0), last = expectation(description: "the last job ran")
        var ran: [String] = []                                                  // changed on the worker's thread only, read after `last`
        worker.start()
        worker.run { answered.wait() }                                          // macOS asks the owner whether the app may read a disk
        for _ in 0..<720 { worker.run("refresh") { ran.append("refresh") } }    // what the timer adds in an hour
        worker.run { ran.append("click") }
        worker.run("refresh") { ran.append("a second refresh") }
        worker.run { ran.append("another click") }                              // jobs without a name always run
        worker.run("triage") { ran.append("triage") }
        worker.run { last.fulfill() }
        answered.signal()
        wait(for: [last], timeout: 10)
        XCTAssertEqual(ran, ["refresh", "click", "another click", "triage"])
    }

    /// An action refreshes the window when it ends: that refresh must run although one has just started.
    func testARefreshThatHasStartedDoesNotReplaceTheNextOne() {
        let worker = DatabaseWorker(), last = expectation(description: "the second refresh ran")
        var ran: [String] = []
        worker.start()
        worker.run("refresh") {
            ran.append("first")
            worker.run("refresh") { ran.append("second"); last.fulfill() }
        }
        wait(for: [last], timeout: 10)
        XCTAssertEqual(ran, ["first", "second"])
    }
}
