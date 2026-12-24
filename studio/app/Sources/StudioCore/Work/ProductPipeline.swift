// The product pipeline as a SwilChain graph: one checkpointed run per work item (state and next step in table `wf`, saved after
// every step). The steps are in Workflow.swift; this file is the graph definition: entry, step table and routes (the edges).
//
// research (topics in parallel, each saved when done) -> decide (second expert, other provider) -> plan -> build -> verify <-> debug (bounded)
// -> qa (independent of the builder) -> acceptance_gate (per-criterion proof; may run `device` on real hardware, `audit` agent-made
// proof, or ask the owner quick checks; failed proof goes back to debug) -> package -> gate (owner's approval) -> release (dry-run unless approved).
//
// Entry depends on the work kind: product -> research, feature -> plan, fix -> build, release -> package, qa -> qa.
// A small fix (see `smallFixRule`) runs `quick_fix` instead: one agent, no plan, QA only for explicit acceptance criteria; its
// second failed check escalates to build.
// Every step's next step is checked against `routes`; a step that names any other step stops the run.
// Agents only produce typed results; every check, commit, record and release call happens here.
import Foundation

extension Workflow {
    /// Allowed next steps per step ("" = finish). A step that names any other step stops the run instead of taking a wrong path.
    /// The owner can start a run at any step: one that lacks what an earlier step makes goes back to that step.
    public static var routes: [String: Set<String>] = [
        "research": ["decide"], "decide": ["plan", "", "research"], "plan": ["build"], "quick_fix": ["quick_fix", "build", "qa", ""], "build": ["verify"], "verify": ["qa", "debug", "give_up", ""],
        "debug": ["verify", "qa_unresolved", "give_up"], "give_up": [""], "qa": ["acceptance_gate", "debug", "qa_unresolved"],
        "acceptance_gate": ["package", "", "device", "audit", "debug", "qa_unresolved"], "device": ["acceptance_gate", "debug", "qa_unresolved"],
        "audit": ["acceptance_gate", "debug", "qa_unresolved"], "qa_unresolved": ["package", "", "acceptance_gate"],
        "package": ["gate"], "gate": ["release", "", "package"], "release": ["", "package"],
    ]

    /// The step table. A test may replace a step to inject a fault.
    public static var nodes: [String: Node] = [
        "research": { try research(&$0) }, "decide": { try decide(&$0) }, "plan": { try plan(&$0) }, "quick_fix": { try quickFix(&$0) },
        "build": { try build(&$0) }, "verify": { try verify(&$0) }, "debug": { try debug(&$0) }, "give_up": { try giveUp(&$0) },
        "qa": { try qa(&$0) }, "acceptance_gate": { try acceptanceGate(&$0) }, "device": { try deviceStep(&$0) }, "audit": { try audit(&$0) },
        "qa_unresolved": { try qaUnresolved(&$0) }, "package": { try package(&$0) }, "gate": { try gate(&$0) }, "release": { try releaseNode(&$0) },
    ]

    /// The step a new run starts at.
    static func entry(_ w: JSON) -> String {
        let pl = w["payload"].str.flatMap(JSON.parse) ?? w["payload"]
        if let s = pl["start"].str, nodes[s] != nil { return s }      // owner asked to run from this step (e.g. a skipped one)
        if smallFix(w).ok { return "quick_fix" }
        return ["product": "research", "feature": pl["plan"].truthy ? "plan" : "build", "fix": "build", "release": "package", "qa": "qa"][w["kind"].s] ?? "plan"
    }

    /// The run ended at the decision: the research spoke against building the idea. nil when it was built, also later at the owner's wish.
    static func advisedAgainst(_ workId: Int) throws -> String? {
        guard let st = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", workId)?["state"].str),
              st["decision"]["status"].s == "stopped", st["build"].isNull else { return nil }
        return "not built, because the review of its research advised against it (\(st["decision"]["path"].s))"
    }

    /// The pipeline over the current step table and routes (a test may have replaced either), checkpointed in `wf` and traced
    /// in `spans`.
    static func pipeline() -> StateGraph {
        StateGraph(nodes: nodes, routes: routes, checkpointer: Wiring.checkpointer, tracer: Wiring.tracer)
    }
}
