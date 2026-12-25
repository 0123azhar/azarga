// Why a work item is or is not running, for the Studio agent (`diagnose_work`): one verdict from the facts the scheduler acts on
// (work state and wait, master pause, app state, scheduler process, provider eligibility, repo lease) plus the audit trail.
@_spi(Internal) import SwilChainCore
import Foundation

extension AppState {
    public static func diagnose(_ id: Int) throws -> JSON {
        guard let w = try DB.work(id) else { throw StudioError.value("no work #\(id)") }
        let t = now(), st = w["state"].s, nb = w["not_before"].dbl, slug = w["project"].s
        let appState = try DB.project(slug)?["state"].s ?? "missing"
        let sched = Scheduler.isRunning(), paused = try DB.kvGet("paused_all").truthy
        var providers: JSON = [:]
        let free = try Quota.room().lifts                        // only those: another one with room could not take this work
        for p in Providers.names() {
            let s = try Quota.providerState(p)
            providers[p] = ["eligible": s["eligible"], "reason": s["reason"], "until": J(AppState.when(s["until"].optDbl))]
        }
        let lease = try DB.one("SELECT holder, expires FROM leases WHERE resource=? AND expires>?", "repo:\(slug)", t)
        let lastExit = try DB.one("SELECT ts, data FROM audit WHERE event='scheduler.exit' ORDER BY seq DESC LIMIT 1")
        let exitText = lastExit.map { "last stopped \(AppState.when($0["ts"].dbl)): \(Diag.why($0["data"].s))" } ?? "no recorded stop"
        let at = { (x: Double) in AppState.when(x) }

        var v: [String] = []
        let damage = Config.damage()
        if let damage { v.append("No work starts: \(damage)") }
        if paused { v.append("Everything is paused (pause_all): nothing starts until it is resumed.") }
        if appState != "active" { v.append("The app is \(appState): its work is not picked.") }
        let due = (st == "queued" || st == "waiting_quota") && nb <= t
        switch st {
        case "running":
            v.append(sched ? "Running now." : "Marked running but no scheduler is running: the run died; start_studio requeues it from its checkpoint.")
        case "waiting_quota" where !due:
            v.append("Waiting for quota until \(at(nb)): \(firstNonEmpty(w["blocker"].s, "no reason recorded").cut(200)).")
            if !free.isEmpty {
                v.append("But \(free.joined(separator: " and ")) can start now: the wait is stale. A running studio lifts it at its next usage "
                    + "refresh (every \(Int(Config.get("usage_refresh_s").dbl / 60)) min); refresh_usage then start_studio lifts it now.")
            }
            if !sched { v.append("STALL: the studio is not running, so nothing re-checks this wait (\(exitText)); start_studio fixes it.") }
        case "queued" where !due:
            v.append("Retry backoff until \(at(nb)) after: \(w["last_result"].s.cut(160)).")
            if !sched { v.append("The studio is not running (\(exitText)); start_studio before then or it will not run.") }
        case "queued", "waiting_quota": break
        case "blocked", "failed", "waiting_approval":
            v.append("Needs the owner (\(st)): \(firstNonEmpty(w["blocker"].s, w["last_result"].s).cut(200)). Answer with decide.")
        case "paused": v.append("Paused by the owner: update_work resume.")
        default: v.append("Finished (\(st)).")
        }
        if due && !paused && appState == "active" && damage == nil {
            if !sched {
                v.append("STALL: runnable now but the studio is not running (\(exitText)); start_studio starts it.")
            } else if let l = lease, l["holder"].s != "work:\(id)" {
                v.append("Runnable, waiting for the app's repo lease held by \(l["holder"].s) until \(at(l["expires"].dbl)) (one writer per app).")
            } else {
                v.append("Runnable: the next scheduling round (≤\(Int(Config.get("tick_s").dbl))s) picks it"
                    + (st == "waiting_quota" ? " and re-checks quota; if no provider has room it waits again." : "."))
            }
        }

        let trail = try DB.q("SELECT ts, actor, event, work_id, data FROM audit WHERE work_id=? OR (work_id IS NULL AND "
            + "(event LIKE 'scheduler.%' OR event LIKE 'quota.%')) ORDER BY seq DESC LIMIT 15", id).reversed().map { r in
                J("\(fmtTime(r["ts"].dbl, "EEE HH:mm:ss")) \(r["event"].s)\(r["work_id"].isNull ? "" : " #\(r["work_id"].int)") "
                  + "\(r["actor"].s == "studio" ? "" : "by \(r["actor"].s) ")\(r["data"].s == "{}" ? "" : r["data"].s.cut(160))")
            }
        return ["work": .int(id), "app": J(slug), "app_state": J(appState), "state": J(st), "verdict": J(v),
                "wait": J(Quota.waitText(w)), "not_before": J(nb > 0 ? at(nb) : "-"), "attempts": w["attempts"],
                "last_result": J(w["last_result"].s.cut(200)), "scheduler": J(sched ? "running" : "not running; \(exitText)"),
                "paused_all": .bool(paused), "providers": providers, "reserve": Config.get("reserve"),
                "repo_lease": lease.map { J("\($0["holder"].s) until \(at($0["expires"].dbl))") } ?? "free", "trail": .array(Array(trail))]
    }
}
