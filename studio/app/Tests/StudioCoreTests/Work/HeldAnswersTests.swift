@testable import StudioCore
import XCTest

/// The owner of the pilot app clicked "it works" by mistake: four checks were on record and the work closed four seconds later.
final class HeldAnswersTests: XCTestCase {
    func testAnAnswerThatIsTakenBackIsNeverRecorded() throws {
        var held = HeldAnswers()
        let a = try XCTUnwrap(held.hold(26, Decide.verified))
        XCTAssertEqual(held.about(26), a)
        XCTAssertTrue(held.undo(26))
        XCTAssertNil(held.about(26))
        XCTAssertFalse(held.take(a), "its time ran out after the Undo")
        XCTAssertFalse(held.undo(26))
    }

    func testAnAnswerIsRecordedOnceWhenItsTimeIsOver() throws {
        var held = HeldAnswers()
        let a = try XCTUnwrap(held.hold(26, Decide.verified))
        XCTAssertTrue(held.take(a))
        XCTAssertFalse(held.take(a))
        XCTAssertFalse(held.undo(26), "too late: it is on record")
    }

    /// The time of the first answer must not record the second one early.
    func testANewAnswerAfterAnUndoHasItsOwnTime() throws {
        var held = HeldAnswers()
        let first = try XCTUnwrap(held.hold(26, Decide.verified))
        XCTAssertNil(held.hold(26, Decide.stillFails), "two answers to one question")
        XCTAssertNotNil(held.hold(27, Decide.stillFails))
        XCTAssertTrue(held.undo(26))
        let second = try XCTUnwrap(held.hold(26, Decide.stillFails))
        XCTAssertFalse(held.take(first))
        XCTAssertEqual(held.all.map(\.work), [27, 26])
        XCTAssertTrue(held.take(second))
    }

    func testOnlyWhatGoesOnRecordIsHeld() {
        for c in [Decide.verified, Decide.stillFails, Decide.failsPrefix + "AC2", Decide.approve, Decide.deny] { XCTAssertTrue(HeldAnswers.holds(c), c) }
        for c in [Decide.retry, Decide.evidence, Decide.later, Decide.cancel] { XCTAssertFalse(HeldAnswers.holds(c), c) }
    }

    func testTheNoticeSaysWhatIsRecordedAndWhen() throws {
        var held = HeldAnswers()
        let start = Date(), a = try XCTUnwrap(held.hold(26, Decide.verified, now: start))
        XCTAssertEqual(a.said, "I tested it on the device: it works")
        XCTAssertEqual([0, 0.5, 7.2, 9].map { a.left(at: start.addingTimeInterval($0)) }, [8, 8, 1, 1])
    }
}
