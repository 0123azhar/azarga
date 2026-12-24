// An answer that the owner clicked by mistake. "I tested it on the device: it works" used to be recorded at once, and seconds later the studio
// had closed the work on it. The window now holds such an answer for a moment, with an Undo. Nothing is recorded before that time is over, so
// there is nothing to repair afterwards; when the app is closed meanwhile, the question simply stays open.
@_spi(Internal) import SwilChainCore
import Foundation

public struct HeldAnswers {
    public static let seconds = 8.0

    public struct Answer: Identifiable, Equatable {
        public let id: Int, work: Int, question: String, choice: String, until: Date

        /// The answer without the sign that its button starts with.
        public var said: String { choice.components(separatedBy: "  ").dropFirst().joined(separator: "  ") }
        /// Whole seconds left, never less than 1: at 0 it is no longer held.
        public func left(at now: Date) -> Int { max(1, Int(until.timeIntervalSince(now).rounded(.up))) }
    }

    public private(set) var all: [Answer] = []
    private var count = 0
    public init() {}

    /// What goes on record or lets something out for good. Trying again, looking at the evidence and "later" change nothing that needs an
    /// Undo, and cancelling asks first.
    public static func holds(_ choice: String) -> Bool {
        [Decide.verified, Decide.stillFails, Decide.approve, Decide.deny].contains(choice) || choice.hasPrefix(Decide.failsPrefix)
    }

    /// The answer to this question (`Question.key`). One work item can ask two things at once.
    public func about(_ question: String) -> Answer? { all.first { $0.question == question } }

    /// Whether an answer about this work is on its way. Nothing else may move the work on until then: the answer would come too late.
    public func waits(_ work: Int) -> Bool { all.contains { $0.work == work } }

    /// Nil while another answer to the same question is held: that one has to be taken back first.
    public mutating func hold(_ question: String, of work: Int, _ choice: String, now: Date = Date()) -> Answer? {
        guard about(question) == nil else { return nil }
        count += 1
        let a = Answer(id: count, work: work, question: question, choice: choice, until: now.addingTimeInterval(Self.seconds))
        all.append(a)
        return a
    }

    /// Takes the answer back. False when it is too late.
    public mutating func undo(_ answer: Answer) -> Bool { take(answer) }

    /// Its time is over: true when it is to be recorded now, false when it was taken back, also if the same question has a new answer.
    public mutating func take(_ answer: Answer) -> Bool {
        guard let i = all.firstIndex(where: { $0.id == answer.id }) else { return false }
        all.remove(at: i)
        return true
    }
}
