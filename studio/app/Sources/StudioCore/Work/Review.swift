// What the independent review gets to read: the whole change once, and after a correction only what is new. Whoever reviews hears what earlier
// reviews of the item have found, so that a finding ends with an answer and not with another opinion. `Workflow.qa` runs it.
@_spi(Internal) import SwilChainCore
import Foundation

extension Workflow {
    /// What a review of this item has found and nothing has answered since. The checks and the proof gate speak for themselves: they run again.
    static func doubts(_ s: JSON) -> [JSON] {
        var said = Set<String>()
        let now = s["proof_failure"].truthy || s["qa"]["passed"] != .bool(false) ? [] : s["qa"]["findings"].arr
        return (now + s["qa"]["doubts"].arr).filter { said.insert(Verification.norm($0["title"].s)).inserted }
    }

    /// What a full review reads. That of a reopened item also looks at code that its change does not touch, but not at the changes of all the items
    /// that have come after it on the same branch.
    static func whatToReview(_ s: JSON, _ open: [JSON]) -> String {
        let base = s["base"].s, again = s["reopened"].truthy, end = again ? firstNonEmpty(tip(s), "HEAD") : "HEAD"
        return (again && base.isEmpty ? "" : "Review the change, not the repo: start with `git diff \(base.isEmpty ? "HEAD~1" : base)..\(end)` (stat first, then the hunks you need)\(again ? "" : " and read only code it touches"). ")
            + (again ? "This item was reopened for a fresh check: judge the acceptance criteria against the code as it is now (locate it with rg, read only what the criteria need). " : "")
            + (open.isEmpty ? "" : "An earlier review of this item found what follows. Look at each point in the code and say whether it still holds. One that does is a finding of yours, "
                + "at its severity:\n" + lines(open) + "\n")
    }
    private static func lines(_ findings: [JSON]) -> String {
        findings.prefix(20).map { f in
            let marks = [f["kind"].s, f["explains_report"].truthy ? "explains_report" : ""].filter { !$0.isEmpty }
            return "- \(f["severity"].s) \(f["title"].s.cut(shown))" + (f["file"].s.isEmpty ? "" : " (\(f["file"].s))") + (marks.isEmpty ? "" : " [\(marks.joined(separator: ", "))]")
        }.joined(separator: "\n")
    }

    /// The files that a review is about and that are there: after a correction (`since`) only what is new. What an agent reports of its files leaves
    /// out what a repair adds.
    static func toReview(_ s: JSON, _ p: JSON, since: String?) -> [String] {
        let from = since ?? s["base"].s, end = since == nil && s["reopened"].truthy ? firstNonEmpty(tip(s), "HEAD") : "HEAD"
        if from.isEmpty { return [] }                            // a review only: it has no change of its own
        return Git.names(p["workdir"].s, "diff", "--name-only", "--no-renames", "--diff-filter=d", from, end)
    }

    /// The earlier findings that a review which fails the change leaves out: they are still open. One that answers none of them speaks of
    /// something else, and one with as many answers as there were findings has only worded a title anew.
    static func unanswered(_ findings: [JSON], _ earlier: [JSON]) -> [JSON] {
        func title(_ f: JSON) -> String { Verification.norm(f["title"].s.cut(shown)) }
        let old = Set(earlier.map(title)), answers = findings.filter { $0["kind"].s == "fixed" || old.contains(title($0)) }, named = Set(answers.map(title))
        return answers.isEmpty || answers.count >= earlier.count ? [] : earlier.filter { !named.contains(title($0)) }
    }
    /// How much of a title the reviewer gets to read, and copies.
    private static let shown = 160

    /// Lines and files changed between two commits (numstat; binary files count as one line).
    static func diffSize(_ cwd: String, _ from: String, _ to: String) -> (lines: Int, files: Int) {
        let rows = Git.run(cwd, "diff", "--numstat", "\(from)..\(to)").lines.filter { !$0.trimmed.isEmpty }
        return (rows.reduce(0) { n, l in let c = l.split(separator: "\t"); return n + (Int(c.first ?? "") ?? 1) + (c.count > 1 ? Int(c[1]) ?? 0 : 0) }, rows.count)
    }

    /// QA model choice. The first QA (or one after the owner reopened the item) is a full review at the routed tier (one up for
    /// high risk). Every later QA is a re-check: only the diff since the last report plus its open findings, at qa.recheck_tier
    /// (default standard: sonnet/medium on Claude) and never bumped for risk. Work 23 ran six full top-tier QAs (opus/high, ~45k fresh each).
    static func qaRoute(prior: JSON, diff: (lines: Int, files: Int)) -> (recheck: Bool, tier: String?, why: String) {
        guard !prior["commit"].s.isEmpty, !prior["passed"].isNull else { return (false, nil, "first review of this change") }
        guard diff.files > 0 else { return (false, nil, "full review: nothing to diff against the last report") }
        let tier = Config.get("qa")["recheck_tier"].str ?? "standard"
        return (true, tier, "re-check of \(diff.lines) lines in \(diff.files) file(s) since the last QA report, at the \(tier) tier")
    }

    /// Prompt for a re-check: the earlier report, and only the diff since it.
    static func recheckPrompt(_ prior: JSON, since: String, acc: [String]) -> String {
        let open = prior["findings"].arr + prior["doubts"].arr
        let checks = acc.enumerated().compactMap { i, text in Proof.qaCheck(prior, text).map { (Proof.id(i), text, $0) } }.prefix(12).map { id, text, c in
            "- \(id): \(text.cut(100)): \(c["passed"].truthy ? "passed" : "not passed") [\(c["method"].s)] \(c["evidence"].s.cut(160))"
        }
        return "RE-CHECK. QA already reviewed this work at \(prior["commit"].s.cut(10)) and its report stands except where the fix since then changes it. "
            + "Review only `git diff \(since.cut(12))..HEAD`; do not re-read the rest of the change.\nEarlier open findings:\n"
            + (open.isEmpty ? "- none" : lines(open)) + "\n"
            + "Earlier acceptance checks:\n" + (checks.isEmpty ? "- none\n" : checks.joined(separator: "\n") + "\n")
            + "Answer each earlier finding with a finding of the same title. Its kind: fixed when the diff fixes it; proof-gap when the repair looks right and only a device or the owner can confirm it; "
            + "otherwise kind and explains_report as before. Besides these, report only new defects the diff introduces. The studio's build and tests "
            + "already passed at this commit: do not rerun the full suite; run only a test that covers the diff when it needs fresh evidence. "
            + "Re-check with fresh evidence only the acceptance criteria this diff can affect; copy every other check from the earlier report unchanged, "
            + "its evidence prefixed 'carried from QA at \(prior["commit"].s.cut(10)):'. A simulator is not real-device evidence. Mark each new finding kind "
            + "defect or proof-gap, and explains_report when it alone could cause the reported problem."
    }
}
