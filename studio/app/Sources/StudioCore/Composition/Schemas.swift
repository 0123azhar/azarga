// Typed outputs for agents. Every agent answer is validated against one of these models (OutputModel, SwilChainCore).
import Foundation

public enum Schemas {
    static let strs = FieldType.list(.str)

    public static let source = Model("Source", [Field("url", .str), Field("title", .str), Field("accessed", .str, "ISO date the page was read"),
        Field("primary", .bool, "true when this is the vendor's or store's own page, not a third-party summary")])
    public static let claim = Model("Claim", [Field("text", .str), Field("basis", .lit(["evidence", "inference"])),
        Field("sources", strs, "URLs from the sources list that support this claim; empty for inference"), Field("impact", .lit(["high", "normal"]))])
    public static let competitor = Model("Competitor", [Field("name", .str), Field("positioning", .str), Field("price", .str),
        Field("monetization", .str), Field("source_url", .str)])
    public static let reviewTheme = Model("ReviewTheme", [Field("theme", .str), Field("sentiment", .lit(["positive", "negative", "mixed"])),
        Field("evidence", .str), Field("source_url", .str)])
    public static let marketReport = Model("MarketReport", [Field("summary", .str), Field("audience", .str), Field("differentiator", .str),
        Field("competitors", .list(.model(competitor))), Field("review_themes", .list(.model(reviewTheme))), Field("claims", .list(.model(claim))),
        Field("unknowns", strs), Field("mvp_scope", strs), Field("recommendation", .lit(["build", "narrow", "defer", "stop"])),
        Field("rationale", .str), Field("sources", .list(.model(source)))])
    public static let opinion = Model("Opinion", [Field("agrees", .bool),
        Field("recommendation", .lit(["build", "narrow", "defer", "stop", "accept", "reject"])), Field("reasons", strs), Field("risks", strs)],
        doc: "Second expert's independent view of a consequential decision.")
    public static let decisionRecord = Model("DecisionRecord", [Field("title", .str), Field("kind", .lit(["product", "technical", "release"])),
        Field("decision", .str), Field("evidence", strs), Field("alternatives", strs), Field("tradeoffs", strs), Field("assumptions", strs),
        Field("revisit_when", strs)])
    public static let qualityGate = Model("QualityGate", [
        Field("area", .lit(["accessibility", "screen-sizes", "input", "performance", "persistence", "other"])), Field("criterion", .str),
        Field("check", .str, "how it is verified: a named automated test, or a manual step")])
    public static let productPlan = Model("ProductPlan", [Field("summary", .str), Field("mvp_features", strs), Field("out_of_scope", strs),
        Field("acceptance", strs), Field("quality_gates", .list(.model(qualityGate))), Field("deployment_target", .str), Field("engine", .str),
        Field("decisions", .list(.model(decisionRecord))), Field("open_questions", strs)])
    public static let note = Model("Note", [Field("kind", .lit(["map", "ruled-out"])), Field("file", .str, "repository-relative path"),
        Field("lines", .str, "line range such as 40-88, or empty"), Field("text", .str, "one sentence")])
    /// Handed to later agents through `Board`; free to produce because the agent answers anyway.
    static let notes = Field("notes", .list(.model(note)), "up to 8 notes for the agents after you, [] if none: map = a file region that mattered "
        + "and what it does; ruled-out = a cause you checked and excluded, with the evidence. Only what you verified in the code", fallback: [])
    /// Lessons hands it to every app once this work is proven on real hardware or by the owner.
    static let platformFact = Field("platform_fact", .str, "one sentence about how Apple's platform itself behaves that you established here, that names Apple's "
        + "API and that any other app can rely on; empty if none. Never a name, file, text, device or person of this app: agents of other apps read it", fallback: "")
    public static let buildResult = Model("BuildResult", [Field("status", .lit(["done", "blocked"])), Field("summary", .str),
        Field("files_changed", strs), Field("tests_added", strs), Field("blocked_reason", .str), notes])
    public static let fixResult = Model("FixResult", [Field("status", .lit(["done", "blocked"])), Field("summary", .str),
        Field("files_changed", strs), Field("tests_added", strs), Field("blocked_reason", .str),
        Field("diagnosis", .lit(["reproduced", "evidence-backed", "not-established"]), "how the root cause was established before editing"),
        Field("root_cause", .str), Field("behavior_evidence", .str, "evidence the requested behavior works, or the exact device/manual check still required"), notes, platformFact])
    public static let finding = Model("Finding", [Field("severity", .lit(["P0", "P1", "P2", "P3"])), Field("title", .str), Field("detail", .str),
        Field("file", .str),
        Field("kind", .lit(["defect", "proof-gap", "fixed"]), "defect: the code is wrong or incomplete and a code change would fix it; proof-gap: the code "
              + "looks right and only evidence a real device or the owner can give is missing; fixed: an earlier finding that is gone now", fallback: "defect"),
        Field("explains_report", .bool, "true when this defect alone could cause the problem the owner reported", fallback: false),
        Field("scope", .lit(["in-scope", "out-of-scope"]), "in-scope: caused by this change, or it blocks an acceptance criterion or the reported "
              + "problem; out-of-scope: anything else (pre-existing or unrelated code, improvements). Out-of-scope findings become follow-up work "
              + "and never fail this item", fallback: "in-scope")])
    public static let acceptanceCheck = Model("AcceptanceCheck", [Field("criterion", .str, "copy the acceptance criterion exactly"),
        Field("method", .lit(["automated", "artifact", "simulator", "real-device", "owner"])), Field("passed", .bool),
        Field("evidence", .str, "fresh result and provenance; say what remains when not passed")])
    public static let lookScore = Model("LookScore", [Field("mark", .lit(Look.marks.map(\.id))), Field("score", .lit(["1", "2", "3", "4", "5"])),
        Field("seen", .str, "the screen, and what on it earns this score"),
        Field("missed", .str, "the screens and modes that you could not see for this mark, and why; else empty", fallback: "")])
    public static let qaReport = Model("QAReport", [Field("verdict", .lit(["pass", "fail"])), Field("summary", .str),
        Field("findings", .list(.model(finding))), Field("tests_added", strs), Field("gates_checked", strs),
        Field("acceptance_checks", .list(.model(acceptanceCheck))),
        Field("look", .list(.model(lookScore)), "only when you were asked to judge the look, else []", fallback: []), notes])
    public static let debugResult = Model("DebugResult", [Field("root_cause", .str), Field("fix_summary", .str), Field("files_changed", strs),
        Field("confidence", .lit(["low", "medium", "high"])), notes, platformFact])
    public static let proofItem = Model("ProofItem", [Field("id", .str, "criterion id, e.g. AC2"), Field("proven", .bool),
        Field("next", .lit(["none", "owner-check", "better-evidence"]), "if not proven: owner-check when only a person can observe it, better-evidence when a test or probe could prove it"),
        Field("reason", .str)])
    public static let proofAudit = Model("ProofAudit", [Field("verdict", .lit(["proven", "not-proven"])), Field("summary", .str),
        Field("items", .list(.model(proofItem)))])
    public static let listing = Model("Listing", [Field("name", .str), Field("subtitle", .str), Field("promotional_text", .str),
        Field("description", .str), Field("keywords", .str), Field("whats_new", .str), Field("category", .str)])
    public static let releasePackage = Model("ReleasePackage", [Field("listing", .model(listing)), Field("privacy_data_collected", strs),
        Field("privacy_tracking", .bool), Field("age_rating_notes", .str), Field("review_notes", .str), Field("screenshot_plan", strs),
        Field("attestations_needed", strs, "facts only the owner can confirm, e.g. export compliance, content rights")])
    public static let answer = Model("Answer", [Field("answer", .str), Field("citations", strs)])

    /// Every model, for tests and listings.
    public static let all: [Model] = [proofItem, proofAudit, source, claim, competitor, reviewTheme, marketReport, opinion, decisionRecord, qualityGate, productPlan,
        note, buildResult, fixResult, finding, acceptanceCheck, lookScore, qaReport, debugResult, listing, releasePackage, answer]
}
