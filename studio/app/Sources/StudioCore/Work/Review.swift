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

    /// The criteria that a review without a defect leaves open although nothing about them needs a device or a person. The owner was asked to run
    /// a script twice and to look at the simulator, because the reviewer had not.
    static func undone(_ report: JSON, _ w: JSON, _ acc: [String]) -> [JSON] {
        if report["findings"].arr.contains(where: { !["proof-gap", "fixed"].contains($0["kind"].s) && $0["scope"].s != "out-of-scope" }) { return [] }      // a repair and another look follow anyway
        var report = report
        report["acceptance_checks"] = Proof.named(report, acc)
        return Proof.requirements(w, acc, report).filter { it in
            it["id"].s != Proof.reportedId && !Proof.isDiscipline(it["criterion"].s) && it["needs"].strings == ["automated"] && !it["qa"]["passed"].truthy && !["real-device", "owner"].contains(it["qa"]["method"].s)
        }
    }
    static func finishPrompt(_ undone: [JSON], _ report: JSON) -> String {
        "YOUR REVIEW IS NOT FINISHED. It says: \(report["summary"].s.cut(500))\nIt leaves these criteria open, and none of them needs a real device or a person:\n"
            + undone.map { "- \($0["id"].s): \($0["criterion"].s)" + ($0["qa"]["evidence"].s.isEmpty ? "" : " [you wrote: \($0["qa"]["evidence"].s.cut(240))]") }.joined(separator: "\n")
            + "\nSettle each of them now with your tools: run it, test it, or open it and look. Do not repeat what you have already checked. Then give the report again: these criteria with their fresh evidence, and "
            + "every finding that still stands. What the code does not meet is a defect. If one really cannot be settled without a real device or a person, say why and give it the method real-device or owner.\n"
    }
    /// The report after that second turn: the new answers for what was open, and the first ones for everything else.
    static func finished(_ first: JSON, _ second: JSON, _ undone: [JSON], _ acc: [String]) -> JSON {
        var all = second
        let open = Set(undone.map { $0["criterion"].s }), old = Proof.named(first, acc).arr, new = Proof.named(second, acc).arr
        all["acceptance_checks"] = .array(acc.compactMap { c in
            let mine = { (checks: [JSON]) in checks.first { $0["criterion"].s == c } }
            return open.contains(c) ? mine(new) ?? mine(old) : mine(old) ?? mine(new)
        })
        let said = Set(second["findings"].arr.map { Verification.norm($0["title"].s) })
        all["findings"] = .array(second["findings"].arr + first["findings"].arr.filter { ($0["kind"].s == "fixed" || $0["scope"].s == "out-of-scope") && !said.contains(Verification.norm($0["title"].s)) })
        if !first["look"].arr.isEmpty { all["look"] = first["look"] }
        return all
    }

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
            + "Re-check with fresh evidence only the acceptance criteria this diff can affect, and settle those that are not passed yet and need no device or person; copy every other check from the earlier report unchanged, "
            + "its evidence prefixed 'carried from QA at \(prior["commit"].s.cut(10)):'. A simulator is not real-device evidence. Mark each new finding kind "
            + "defect or proof-gap, and explains_report when it alone could cause the reported problem."
    }
}
