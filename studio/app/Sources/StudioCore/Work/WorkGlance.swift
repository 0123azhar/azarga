// What the window of one work item shows around its terminal, read in one go and off the main thread: a second program that writes to the
// database can hold a reader up for half a minute.
@_spi(Internal) import SwilChainCore
import Foundation

public struct WorkGlance: Equatable {
    public var title = "", state = "", why = "", progress = "", timeline: [String] = []
    public init() {}

    /// Nil for an item that is not there (any more).
    public static func read(_ id: Int) throws -> WorkGlance? {
        guard var w = try DB.work(id) else { return nil }
        if w["state"].s == "running", !Scheduler.isRunning() { w["state"] = "queued" }          // cut off: the next start takes it up (AppState.apps)
        var g = WorkGlance()
        g.title = w["title"].s
        g.state = w["state"].s
        g.why = try why(w)
        g.progress = AppState.progress(w)
        g.timeline = try Spans.tree(id)
        return g
    }

    /// What it waits for, "" when nothing is in its way.
    private static func why(_ w: JSON) throws -> String {
        switch w["state"].s {
        case "blocked" where Workflow.needsCheck(w): return Question.ask(w["next_action"].s)
        case "blocked", "failed":
            let reason = firstNonEmpty(w["blocker"].s, w["last_result"].s, "no reason was recorded").cut(300)
            return w["next_action"].truthy ? reason + (reason.hasSuffix(".") ? "" : ".") + " What it needs: \(w["next_action"].s.cut(300))" : reason
        case "waiting_approval": return "Waits for your approval."
        case "waiting_quota": return "Waits for quota, \(Quota.waitText(w))"
        case "queued":
            if try DB.project(w["project"].str)?["state"].s == "paused" { return "Starts after you reactivate its app." }
            if try DB.kvGet("paused_all").truthy { return "Starts after Resume everything." }
            return Config.damage().map { "No work starts: \($0)" } ?? ""
        default: return ""
        }
    }
}
