@testable import StudioCore
import XCTest

/// The owner of the pilot app clicked "it works" by mistake: four checks were on record and the work closed four seconds later.
final class HeldAnswersTests: XCTestCase {
    func testAnAnswerThatIsTakenBackIsNeverRecorded() throws {
        var held = HeldAnswers()
        let a = try XCTUnwrap(held.hold("tested?", of: 26, Decide.verified))
        XCTAssertEqual(held.about("tested?"), a)
        XCTAssertTrue(held.undo(a))
        XCTAssertNil(held.about("tested?"))
        XCTAssertFalse(held.take(a), "its time ran out after the Undo")
        XCTAssertFalse(held.undo(a))
    }

    func testAnAnswerIsRecordedOnceWhenItsTimeIsOver() throws {
        var held = HeldAnswers()
        let a = try XCTUnwrap(held.hold("tested?", of: 26, Decide.verified))
        XCTAssertTrue(held.take(a))
        XCTAssertFalse(held.take(a))
        XCTAssertFalse(held.undo(a), "too late: it is on record")
    }

    /// The time of the first answer must not record the second one early.
    func testANewAnswerAfterAnUndoHasItsOwnTime() throws {
        var held = HeldAnswers()
        let first = try XCTUnwrap(held.hold("tested?", of: 26, Decide.verified))
        XCTAssertNil(held.hold("tested?", of: 26, Decide.stillFails), "two answers to one question")
        XCTAssertTrue(held.undo(first))
        let second = try XCTUnwrap(held.hold("tested?", of: 26, Decide.stillFails))
        XCTAssertFalse(held.take(first))
        XCTAssertTrue(held.take(second))
    }

    /// A finished item asks for its pull request while a step that ran again asks something else: "it works" was shown on both.
    func testTwoQuestionsAboutOneWorkAreHeldApart() throws {
        var held = HeldAnswers()
        let tested = try XCTUnwrap(held.hold("tested?", of: 26, Decide.verified))
        XCTAssertNil(held.about("pull request?"))
        let sent = try XCTUnwrap(held.hold("pull request?", of: 26, Decide.approve))
        XCTAssertTrue(held.undo(tested))
        XCTAssertEqual(held.all, [sent])
        XCTAssertTrue(held.waits(26), "resuming the work now would overtake the answer")
        XCTAssertTrue(held.take(sent))
        XCTAssertFalse(held.waits(26))
    }

    func testOnlyWhatGoesOnRecordIsHeld() {
        for c in [Decide.verified, Decide.stillFails, Decide.failsPrefix + "AC2", Decide.approve, Decide.deny] { XCTAssertTrue(HeldAnswers.holds(c), c) }
        for c in [Decide.retry, Decide.evidence, Decide.later, Decide.cancel] { XCTAssertFalse(HeldAnswers.holds(c), c) }
    }

    func testTheNoticeSaysWhatIsRecordedAndWhen() throws {
        var held = HeldAnswers()
        let start = Date(), a = try XCTUnwrap(held.hold("tested?", of: 26, Decide.verified, now: start))
        XCTAssertEqual(a.said, "I tested it on the device: it works")
        XCTAssertEqual([0, 0.5, 7.2, 9].map { a.left(at: start.addingTimeInterval($0)) }, [8, 8, 1, 1])
    }
}
