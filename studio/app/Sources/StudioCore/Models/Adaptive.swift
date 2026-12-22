// Shadow-only adaptive decision system. It records a redacted, reproducible feature vector for every eligible route and
// estimates verified outcome, token and wall-time distributions without overriding policy, owner pins, proof or budgets.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Adaptive {
    static let schema = "adaptive-v1", policy = "shadow-v1"

    static var enabled: Bool { Config.get("adaptive.enabled") != .bool(false) }

    /// Every configuration knob participates by name. Strings are digested so neither paths, endpoints nor credentials enter
    /// training data; numeric and boolean controls remain inspectable and reproducible.
    static func knobs(_ value: JSON, _ path: String = "", _ out: inout [String: JSON]) {
        switch value {
        case .object(let o): for (k, v) in o { knobs(v, path.isEmpty ? k : path + "." + k, &out) }
        case .array(let a):
            out["knob." + path + ".count"] = .int(a.count)
            out["knob." + path + ".digest"] = .string(sha256Hex(DB.redact(.array(a)).dump()).cut(16))
        case .string(let s): out["knob." + path] = .string(sha256Hex(DB.redact(s)).cut(16))
        case .bool, .int, .double: out["knob." + path] = value
        case .null: break
        }
    }

    /// A route feature vector intentionally has no prompt, source code, criterion text or secret. Request information is
    /// represented by stable, low-cardinality measurements, while lessons/proof/memory influence the existing workflow first.
    static func features(_ w: JSON, _ p: JSON, node: String, kind: String, risk: String, need: Set<String>, states: JSON) -> JSON {
        var f: [String: JSON] = [:]
        knobs(Config.load(), "", &f)
        let text = Verification.text(w), words = Learn.grams(text)
        f["schema"] = J(schema); f["node"] = J(node); f["kind"] = J(kind); f["risk"] = J(risk)
        f["project_kind"] = p["kind"]; f["platforms"] = J(p["platforms"].strings.sorted())
        f["needs"] = J(need.sorted()); f["request_chars"] = .int(text.count); f["request_terms"] = .int(words.count)
        f["needs_device_rule"] = .bool(Verification.inferredMethods(text).contains("real-device"))
        f["needs_owner_rule"] = .bool(Verification.inferredMethods(text).contains("owner"))
        f["work_attempts"] = w["attempts"]; f["provider_count"] = .int(states.obj.count)
        f["prior_routes"] = .int((try? DB.one("SELECT COUNT(*) n FROM routing WHERE work_id=?", w["id"]))?["n"].int ?? 0)
        f["open_failures"] = .int((try? DB.one("SELECT COUNT(*) n FROM failures WHERE work_id=? AND state='open'", w["id"]))?["n"].int ?? 0)
        f["has_lesson"] = .bool(!Lessons.forPrompt(p["slug"].s, "", work: w["id"].int, track: false).isEmpty)
        return DB.redact(.object(f))
    }

    static func percentile(_ values: [Double], _ q: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let a = values.sorted(), i = Int((Double(a.count - 1) * q).rounded())
        return a[max(0, min(a.count - 1, i))]
    }

    static func estimates(_ provider: String, _ model: String, _ specialist: String, _ node: String, ownerLikely: Bool) -> JSON {
        let base = String(node.split(separator: ":").first ?? "")
        let routes = (try? DB.q("SELECT outcome FROM routing WHERE provider=? AND model=? AND specialist=? AND (node=? OR instr(node, ? || ':')=1) AND outcome IN ('verified','rejected','failed') ORDER BY id DESC LIMIT 200", provider, model, specialist, base, base)) ?? []
        let success = Double(routes.filter { $0["outcome"].s == "verified" }.count + 1) / Double(routes.count + 2)
        let runs = (try? DB.q("SELECT tokens, started, ended FROM steps WHERE provider=? AND model=? AND role=? AND (node=? OR instr(node, ? || ':')=1) AND state='done' ORDER BY id DESC LIMIT 200",
                              provider, model, specialist, base, base)) ?? []
        let tokens = runs.map { (JSON.parse($0["tokens"].s) ?? [:])["input"].dbl + (JSON.parse($0["tokens"].s) ?? [:])["output"].dbl }.filter { $0 > 0 }
        let wall = runs.map { max(0, $0["ended"].dbl - $0["started"].dbl) }.filter { $0 > 0 }
        let confidence = min(1, Double(routes.count) / Double(max(1, Config.get("adaptive.min_samples").int)))
        return ["p_verified": .double(success), "token_p50": J(percentile(tokens, 0.5)), "token_p90": J(percentile(tokens, 0.9)),
                "wall_p50": J(percentile(wall, 0.5)), "wall_p90": J(percentile(wall, 0.9)),
                "p_owner": .double(ownerLikely ? 0.5 : 0.05), "confidence": .double(confidence), "samples": .int(routes.count)]
    }

    /// Persist candidate predictions for a route. `selected` denotes the deterministic route that actually ran; `shadow` means
    /// no adaptive value was allowed to alter that choice. This enables replay without hidden intervention.
    static func recordRoute(work: JSON, project: JSON, node: String, kind: String, risk: String, need: Set<String>, states: JSON,
                            candidates: [JSON], selected: JSON?, routeID: Int) throws {
        guard enabled else { return }
        let vector = features(work, project, node: node, kind: kind, risk: risk, need: need, states: states)
        let fid = try DB.x("INSERT INTO decision_features(ts,work_id,project,stage,schema_version,policy_version,features) VALUES(?,?,?,?,?,?,?)",
                           now(), work["id"], project["slug"], "S3.route", schema, policy, vector.dump()).lastRowId
        let ownerLikely = vector["needs_owner_rule"].truthy
        for c in candidates.prefix(20) {
            let e = estimates(c["provider"].s, c["model"].s, c["specialist"].s, node, ownerLikely: ownerLikely)
            let token = e["token_p50"].optDbl ?? 0, wall = e["wall_p50"].optDbl ?? 0
            let utility = e["p_verified"].dbl - Config.get("adaptive.lambda_tokens").dbl * token - Config.get("adaptive.lambda_wall").dbl * wall
                - Config.get("adaptive.lambda_owner").dbl * e["p_owner"].dbl
            let action: JSON = ["provider": c["provider"], "model": c["model"], "tier": c["tier"], "effort": c["effort"], "score": c["score"]]
            try DB.x("INSERT INTO decision_predictions(feature_id,route_id,action,p_verified,token_p50,token_p90,wall_p50,wall_p90,p_owner,utility,confidence,selected,shadow,policy_version) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                     fid, routeID, action.dump(), e["p_verified"], e["token_p50"], e["token_p90"], e["wall_p50"], e["wall_p90"], e["p_owner"], utility,
                     e["confidence"], selected?["provider"].s == c["provider"].s && selected?["model"].s == c["model"].s, true, policy)
        }
        try trim()
    }

    static func outcome(_ routeID: Int?, _ outcome: String) throws {
        if let routeID, routeID != 0 { try DB.x("UPDATE decision_predictions SET outcome=? WHERE route_id=? AND selected=1", outcome, routeID) }
    }

    /// Commit-bound, criterion-level labels are append-only observations, never agent self-reports.
    static func recordLedger(_ ledger: JSON, work: JSON, project: JSON) throws {
        guard enabled else { return }
        for item in ledger["items"].arr {
            let proof = item["proof"]
            let evidence: JSON = ["why": item["why"], "missing": item["missing"]]
            try DB.x("INSERT INTO criterion_outcomes(ts,work_id,project,commit_sha,criterion_id,criterion_hash,state,automated,device,owner,evidence,policy_version) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                     now(), work["id"], project["slug"], ledger["candidate"], item["id"], sha256Hex(item["criterion"].s).cut(16), item["status"],
                     proof["automated"].truthy, proof["real-device"].truthy, proof["owner"].truthy, DB.redact(evidence).dump(), policy)
        }
        try trim()
    }

    static func trim() throws {
        let cap = max(100, Config.get("adaptive.max_rows").int)
        let old = try DB.q("SELECT id FROM decision_features ORDER BY id DESC LIMIT -1 OFFSET ?", cap).map { $0["id"].int }
        if !old.isEmpty {
            let qs = Array(repeating: "?", count: old.count).joined(separator: ",")
            try DB.x("DELETE FROM decision_predictions WHERE feature_id IN (\(qs))", args: old)
            try DB.x("DELETE FROM decision_features WHERE id IN (\(qs))", args: old)
        }
        try DB.x("DELETE FROM criterion_outcomes WHERE id IN (SELECT id FROM criterion_outcomes ORDER BY id DESC LIMIT -1 OFFSET ?)", cap)
    }

    public static func status() -> JSON {
        let f = (try? DB.one("SELECT COUNT(*) n, MAX(ts) last FROM decision_features")) ?? [:]
        let p = (try? DB.one("SELECT COUNT(*) n, SUM(selected) selected FROM decision_predictions")) ?? [:]
        let c = (try? DB.one("SELECT COUNT(*) n FROM criterion_outcomes")) ?? [:]
        return ["enabled": .bool(enabled), "mode": J("shadow"), "schema": J(schema), "policy": J(policy), "decisions": f["n"], "last": f["last"],
                "candidates": p["n"], "selected": p["selected"], "criterion_outcomes": c["n"], "max_rows": J(Config.get("adaptive.max_rows"))]
    }
}
