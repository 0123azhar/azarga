import XCTest
@testable import StudioCore

final class SelfUpdateBatchTests: XCTestCase {
    func testInstallsQueuedItemsOnceAndRelaunchesOnce() throws {
        let batch = SelfUpdateBatch(); var saves = 0; var installs = 0; var relaunches = 0
        batch.enqueue { installs += 1 }; batch.enqueue { installs += 1 }
        XCTAssertEqual(try batch.flush(saveRestorePoint: { saves += 1 }, relaunch: { relaunches += 1 }), 2)
        XCTAssertEqual(saves, 1); XCTAssertEqual(installs, 2); XCTAssertEqual(relaunches, 1)
        batch.enqueue { installs += 1 }
        XCTAssertEqual(try batch.flush(saveRestorePoint: { saves += 1 }, relaunch: { relaunches += 1 }), 1)
        XCTAssertEqual(saves, 2); XCTAssertEqual(installs, 3); XCTAssertEqual(relaunches, 2)
        XCTAssertEqual(try batch.flush(saveRestorePoint: { saves += 1 }, relaunch: { relaunches += 1 }), 0)
        XCTAssertEqual(saves, 2); XCTAssertEqual(relaunches, 2)
    }

    func testFailedBatchCanBeRetried() throws {
        let batch = SelfUpdateBatch()
        var attempts = 0, relaunches = 0
        batch.enqueue {
            attempts += 1
            if attempts == 1 { throw StudioError.value("retry") }
        }
        XCTAssertThrowsError(try batch.flush(saveRestorePoint: {}, relaunch: { relaunches += 1 }))
        XCTAssertEqual(batch.count, 1)
        XCTAssertEqual(try batch.flush(saveRestorePoint: {}, relaunch: { relaunches += 1 }), 1)
        XCTAssertEqual(batch.count, 0)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(relaunches, 1)
    }

    func testFailedRelaunchRestoresBatchAndRestorePointCanBeSavedAgain() throws {
        let batch = SelfUpdateBatch(); var saves = 0; var installs = 0; var relaunches = 0
        batch.enqueue { installs += 1 }
        XCTAssertThrowsError(try batch.flush(saveRestorePoint: { saves += 1 }, relaunch: {
            relaunches += 1
            throw StudioError.value("relaunch failed")
        }))
        XCTAssertEqual(batch.count, 1)
        XCTAssertEqual(saves, 1); XCTAssertEqual(installs, 1); XCTAssertEqual(relaunches, 1)
        XCTAssertEqual(try batch.flush(saveRestorePoint: { saves += 1 }, relaunch: { relaunches += 1 }), 1)
        XCTAssertEqual(saves, 2); XCTAssertEqual(installs, 2); XCTAssertEqual(relaunches, 2)
    }
}
