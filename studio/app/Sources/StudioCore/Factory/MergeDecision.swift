// What to do next with a pull request that the studio opened. One pure function decides, so that every rule can be read here and has a test
// of its own (MergeDecisionTests). FactoryRound carries the decision out.
@_spi(Internal) import SwilChainCore
import Foundation

/// A pull request as `gh pr view` tells it, reduced to what the decision needs.
struct PullRequest {
    struct Check: Equatable {
        enum Result { case pass, fail, pending, stopped }
        let name: String, result: Result, url: String
        /// The run in GitHub Actions, whose log says what failed.
        var run: String? { Rx(#"/actions/runs/(\d+)"#).first(url)?[1] }

        init(name: String, result: Result, url: String) { self.name = name; self.result = result; self.url = url }

        /// A check run (GitHub Actions and apps; upper case from `gh`, lower case from the API) or a commit status.
        init(_ j: JSON) {
            name = firstNonEmpty(j["name"].s, j["context"].s, "a check")
            url = firstNonEmpty(j["detailsUrl"].s, j["details_url"].s, j["targetUrl"].s)
            switch firstNonEmpty(j["conclusion"].s, j["state"].s).uppercased() {
            case _ where !j["status"].s.isEmpty && j["status"].s.uppercased() != "COMPLETED": result = .pending
            case "SUCCESS", "NEUTRAL", "SKIPPED": result = .pass
            case "FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE": result = .fail
            case "CANCELLED", "ACTION_REQUIRED", "STALE": result = .stopped
            default: result = .pending
            }
        }
    }

    let state: String, head: String, mergeable: String, mergedAs: String, draft: Bool, needsReview: Bool, checks: [Check]
    /// The last word of each reviewer on the team, oldest first. A comment does not take a request for changes back.
    let reviews: [(who: String, asksForChanges: Bool, commit: String, body: String)]

    init(_ j: JSON) {
        state = j["state"].s; head = j["headRefOid"].s; mergeable = j["mergeable"].s; mergedAs = j["mergeCommit"]["oid"].s
        draft = j["isDraft"].truthy; needsReview = j["reviewDecision"].s == "REVIEW_REQUIRED"
        checks = j["statusCheckRollup"].arr.map(Check.init)
        var last: [String: JSON] = [:]
        let words = j["reviews"].arr.filter { Factory.trusted.contains($0["authorAssociation"].s) && ["APPROVED", "CHANGES_REQUESTED", "DISMISSED"].contains($0["state"].s) }
        for r in words.sorted(by: { $0["submittedAt"].s < $1["submittedAt"].s }) { last[r["author"]["login"].s] = r }
        reviews = last.values.sorted { $0["submittedAt"].s < $1["submittedAt"].s }
            .map { ($0["author"]["login"].s, $0["state"].s == "CHANGES_REQUESTED", $0["commit"]["oid"].s, $0["body"].s) }
    }
}

enum MergeDecision {
    /// What the owner has said to this very change.
    enum Answer { case none, pending, approved, denied }

    enum Fix: Equatable { case checks([PullRequest.Check]), review([String]), conflict }

    enum Step: Equatable {
        case merged(String), closed        // somebody has finished it
        case fix(Fix)                      // back to the agents
        case wait(String)                  // for something that ends by itself or by somebody else's hand
        case ask([String])                 // the owner decides, for these reasons
        case update                        // the base branch has moved: take it in and check both together
        case merge
        case leave(String)                 // the studio does nothing more with it
    }

    /// `head`: the commit that the studio delivered. `behind`: the base branch has commits that it lacks. `reasons`: why the owner has to agree.
    /// `starting`: the commit is new and the repository has workflows, so checks that GitHub does not list yet may be on their way.
    static func next(_ pr: PullRequest, head: String, behind: Bool, reasons: [String], answer: Answer, starting: Bool = false) -> Step {
        if pr.state == "MERGED" { return .merged(pr.mergedAs) }
        if pr.state == "CLOSED" { return .closed }
        if pr.head != head { return .leave("somebody else has pushed to its branch, and the studio has not checked those commits") }
        if answer == .denied { return .leave("you decided against merging it") }

        if pr.mergeable == "CONFLICTING" { return .fix(.conflict) }
        let failed = pr.checks.filter { $0.result == .fail }
        if !failed.isEmpty { return .fix(.checks(failed)) }
        let asking = pr.reviews.filter(\.asksForChanges), new = asking.filter { $0.commit == head }
        if !new.isEmpty { return .fix(.review(new.map { "\($0.who): \($0.body)" })) }

        if let r = asking.first { return .wait("\(r.who) to look at it again") }
        if let c = pr.checks.first(where: { $0.result == .stopped }) { return .wait("the check “\(c.name)”, which was stopped: run it again on GitHub") }
        if let c = pr.checks.first(where: { $0.result == .pending }) { return .wait("the check “\(c.name)”") }
        if starting, pr.checks.isEmpty { return .wait("its checks to start") }
        if pr.draft { return .wait("somebody to mark it as ready for review") }
        if pr.needsReview { return .wait("a review that the repository requires") }
        if pr.mergeable != "MERGEABLE" { return .wait("GitHub to say whether it can be merged") }

        if !reasons.isEmpty, answer != .approved { return answer == .pending ? .wait("your answer") : .ask(reasons) }
        return behind ? .update : .merge
    }
}
