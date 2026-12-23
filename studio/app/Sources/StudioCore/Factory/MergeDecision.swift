// What to do next with a pull request that the studio opened. One pure function decides, so that every rule can be read here and has a test
// of its own (MergeDecisionTests). FactoryRound carries the decision out.
@_spi(Internal) import SwilChainCore
import Foundation

/// A pull request as `gh pr view` tells it, reduced to what the decision needs.
struct PullRequest {
    struct Check: Equatable {
        enum Result { case pass, skipped, fail, pending, stopped }
        let name: String, workflow: String, result: Result, url: String
        /// Two workflows can have a job of the same name.
        var id: String { "\(workflow)/\(name)" }
        private let started: String, ended: String
        /// The run in GitHub Actions, whose log says what failed.
        var run: String? { Rx(#"/actions/runs/(\d+)"#).first(url)?[1] }

        init(name: String, result: Result, url: String) { self.name = name; self.result = result; self.url = url; workflow = ""; started = ""; ended = "" }

        /// A check run (GitHub Actions and apps; upper case from `gh`, lower case from the API) or a commit status.
        init(_ j: JSON) {
            name = firstNonEmpty(j["name"].s, j["context"].s, "a check"); workflow = j["workflowName"].s
            url = firstNonEmpty(j["detailsUrl"].s, j["details_url"].s, j["targetUrl"].s, j["target_url"].s)
            started = firstNonEmpty(j["startedAt"].s, j["started_at"].s); ended = firstNonEmpty(j["completedAt"].s, j["completed_at"].s)
            switch firstNonEmpty(j["conclusion"].s, j["state"].s).uppercased() {
            case _ where !j["status"].s.isEmpty && j["status"].s.uppercased() != "COMPLETED": result = .pending
            case "SUCCESS": result = .pass
            case "NEUTRAL", "SKIPPED": result = .skipped
            case "FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE": result = .fail
            case "CANCELLED", "ACTION_REQUIRED", "STALE": result = .stopped
            default: result = .pending
            }
        }

        /// The runs that still count. GitHub also lists those that a later run of the same check has replaced: one that was stopped says nothing
        /// next to one that was not, and one that failed counts no more when the check was started again after it. Two that ran at the same time,
        /// for a push and for its pull request, both count.
        static func current(_ runs: [JSON]) -> [Check] {
            let all = runs.map(Check.init)
            return all.filter { c in
                !all.contains { o in
                    guard o.id == c.id, o.result != .stopped else { return false }
                    return c.result == .stopped || (c.result == .fail && (o.result == .pending || (!c.ended.isEmpty && o.started > c.ended)))
                }
            }
        }
    }

    let state: String, head: String, base: String, mergeable: String, mergedAs: String, draft: Bool, needsReview: Bool, checks: [Check]
    /// The last word of each reviewer on the team, oldest first. A comment does not take a request for changes back.
    let reviews: [(who: String, asksForChanges: Bool, commit: String, body: String)]
    /// Comments of the team that start with /fix. GitHub lets nobody ask for changes on their own pull request, and the studio opens them in the owner's name.
    let orders: [(who: String, at: String, body: String)]

    init(_ j: JSON) {
        state = j["state"].s; head = j["headRefOid"].s; base = j["baseRefName"].s; mergeable = j["mergeable"].s; mergedAs = j["mergeCommit"]["oid"].s
        draft = j["isDraft"].truthy; needsReview = j["reviewDecision"].s == "REVIEW_REQUIRED"
        checks = Check.current(j["statusCheckRollup"].arr)
        let team = { (field: String) in j[field].arr.filter { Factory.trusted.contains($0["authorAssociation"].s) } }
        var last: [String: JSON] = [:]
        let words = team("reviews").filter { ["APPROVED", "CHANGES_REQUESTED", "DISMISSED"].contains($0["state"].s) }
        for r in words.sorted(by: { $0["submittedAt"].s < $1["submittedAt"].s }) { last[r["author"]["login"].s] = r }
        reviews = last.values.sorted { $0["submittedAt"].s < $1["submittedAt"].s }
            .map { ($0["author"]["login"].s, $0["state"].s == "CHANGES_REQUESTED", $0["commit"]["oid"].s, $0["body"].s) }
        orders = team("comments").filter { !$0["body"].s.contains(GitHubBridge.mark) }.compactMap { c in
            Rx(#"^\s*/fix\s+([\s\S]+)"#).first(Factory.plain(c["body"].s)).map { (c["author"]["login"].s, c["createdAt"].s, $0[1].trimmed) }
        }.sorted { $0.1 < $1.1 }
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

    /// `head`, `base`: the commit that the studio delivered, and the branch that it goes into. `behind`: that branch has commits that it lacks.
    /// `reasons`: why the owner has to agree. `heard`: the time of the last comment that was answered. `settled`: false while GitHub may not
    /// have listed all the checks of a new commit yet.
    static func next(_ pr: PullRequest, head: String, base: String, behind: Bool, reasons: [String], answer: Answer, heard: String = "", settled: Bool = true) -> Step {
        if pr.state == "MERGED" { return .merged(pr.mergedAs) }
        if pr.state == "CLOSED" { return .closed }
        if pr.head != head { return .leave("somebody else has pushed to its branch, and the studio has not checked those commits") }
        if pr.base != base { return .leave("it goes into \(pr.base) now, and the studio has checked it for \(base)") }
        if answer == .denied { return .leave("you decided against merging it") }

        if pr.mergeable == "CONFLICTING" { return .fix(.conflict) }
        let failed = pr.checks.filter { $0.result == .fail }
        if !failed.isEmpty { return .fix(.checks(failed)) }
        let asking = pr.reviews.filter(\.asksForChanges)
        let new = asking.filter { $0.commit == head }.map { "\($0.who): \($0.body)" } + pr.orders.filter { $0.at > heard }.map { "\($0.who): \($0.body)" }
        if !new.isEmpty { return .fix(.review(new)) }

        if let r = asking.first { return .wait("\(r.who) to look at it again") }
        if let c = pr.checks.first(where: { $0.result == .stopped }) { return .wait("the check “\(c.name)”, which was stopped: run it again on GitHub") }
        if let c = pr.checks.first(where: { $0.result == .pending }) { return .wait("the check “\(c.name)”") }
        if !settled { return .wait(pr.checks.isEmpty ? "its checks to start" : "one more look at its checks") }
        if pr.draft { return .wait("somebody to mark it as ready for review") }
        if pr.needsReview { return .wait("a review that the repository requires") }
        if pr.mergeable != "MERGEABLE" { return .wait("GitHub to say whether it can be merged") }

        if !reasons.isEmpty, answer != .approved { return answer == .pending ? .wait("your answer") : .ask(reasons) }
        return behind ? .update : .merge
    }
}
