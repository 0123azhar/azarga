// A question of the studio as the window asks it (an item of `decisions` in AppState.state): its answers, the quick checks that can fail one by
// one, and whether trying again would help.
@_spi(Internal) import SwilChainCore
import Foundation

extension Workflow {
    /// A finished item that only lacks what a person can see (`Proof.ownerAction` says what that is). For the owner it is not stuck.
    static func needsCheck(_ w: JSON) -> Bool { w["state"].s == "blocked" && w["blocker"].s.hasPrefix("verification needed:") && w["next_action"].truthy }
}

public struct Question: Identifiable {
    public let work: Int, app: String, text: String, options: [String]
    /// Tells this question from the next one about the same work (`Decide.key`).
    public let key: String

    public init(_ decision: JSON) {
        (work, app, text, options, key) = (decision["work"].int, decision["app"].s, decision["text"].s, decision["options"].strings, decision["key"].s)
    }

    /// A finished item can ask for its pull request while a step that ran again asks something else.
    public var id: String { "\(work) \(options.first ?? "")" }

    /// The quick checks, when there are several: each can have failed by itself.
    public var checks: [(id: String, text: String)] {
        options.filter(Self.isFailedCheck).map { o in
            let parts = o.dropFirst(Decide.failsPrefix.count).components(separatedBy: " — ")
            return (parts[0], parts.dropFirst().joined(separator: " — "))
        }
    }

    /// The answers that get a button each. A failed check has none: `failing` names them all in one answer.
    public var buttons: [String] { options.filter { !Self.isFailedCheck($0) } }

    private static func isFailedCheck(_ option: String) -> Bool { option.hasPrefix(Decide.failsPrefix) }

    /// One answer that names all checks in `failed`, in their order. The studio records the others as working, so two answers would contradict
    /// each other.
    public func failing(_ failed: Set<String>) -> String { Decide.failsPrefix + checks.map(\.id).filter(failed.contains).joined(separator: ", ") }

    /// Whether trying again can get the item on. While nothing but the owner's answer is missing, it comes back with the same question.
    public var canRetry: Bool { options.contains(Decide.retry) }

    /// What the owner is asked to check, without the numbered checks: they are listed after it.
    static func ask(_ nextAction: String) -> String {
        guard let from = nextAction.range(of: "check 1. ["), let to = nextAction.range(of: " for commit ", options: .backwards) ?? nextAction.range(of: " for this build", options: .backwards),
              from.upperBound <= to.lowerBound else { return firstNonEmpty(nextAction, "try it on a real device, then answer.") }
        return "\(nextAction[..<from.lowerBound])check the points below\(nextAction[to.lowerBound...])"
    }

    /// The questions about one app, in the order they are asked.
    public static func about(_ slug: String, in state: JSON) -> [Question] { state["decisions"].arr.map(Question.init).filter { $0.app == slug } }

    public static func about(work: Int, in state: JSON) -> Question? { state["decisions"].arr.first { $0["work"].int == work }.map(Question.init) }
}
