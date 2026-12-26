// Free usage readings: the owner's own Claude Code and Codex logins, read from the macOS Keychain (Codex also from its
// auth.json), sent to the endpoints `/usage` (Claude Code) and `/status` (Codex) use. No model tokens are spent.
// The endpoints are undocumented, so a failure goes to the owner's fallback choice in `Quota.refresh`.
// Tokens are only held in memory for the request; they are never logged, stored or shown.
// Keychain permission is tracked per provider in kv `keychain` and audited when it changes.
// The component switch `usage_sign_in` turns all of it off: then no sign-in is opened and nothing is sent.
@_spi(Internal) import SwilChainCore
import Foundation

public enum DirectUsage {
    public static let items = ["claude": "Claude Code-credentials", "codex": "Codex Auth"]
    static let claudeURL = "https://api.anthropic.com/api/oauth/usage"
    static let codexURL = "https://chatgpt.com/backend-api/wham/usage"

    /// Test hook: Keychain read by service name. status: allowed | not found | denied | no answer | error.
    static var keychain: (String) -> (status: String, secret: String?, detail: String) = readKeychain
    /// Test hook: GET with headers.
    static var http: (String, [String: String]) throws -> (status: Int, data: Data) = { try Http.request($0, headers: $1, timeout: 20) }
    /// Test hook: Codex's auth.json (its file credential store).
    static var codexFile: () -> String? = {
        Files.read(Files.join(firstNonEmpty(env("CODEX_HOME") ?? "", Files.join(NSHomeDirectory(), ".codex")), "auth.json"))
    }

    /// Through /usr/bin/security: the item Claude Code writes already trusts it, so no prompt; other items ask once
    /// and "Always Allow" survives studio rebuilds. An unanswered prompt is cancelled after 90 s.
    static func readKeychain(_ service: String) -> (status: String, secret: String?, detail: String) {
        let r = Sh.run(["/usr/bin/security", "find-generic-password", "-s", service, "-w"], timeout: 90)
        let e = r.err.trimmed
        if r.code == 0 { return ("allowed", r.out.trimmed, "") }
        if r.code == 124 { return ("no answer", nil, "the macOS Keychain prompt was not answered within 90 s") }
        if r.code == 44 || e.contains("could not be found") { return ("not found", nil, "no Keychain item named '\(service)'") }
        if e.range(of: "cancel|not correct|not allowed|denied|-128|-25293|-25308", options: [.regularExpression, .caseInsensitive]) != nil {
            return ("denied", nil, e.cut(160))
        }
        return ("error", nil, firstNonEmpty(e, "exit \(r.code)").cut(160))
    }

    /// Keychain permission and last read result per provider, for the Usage page and owner tools.
    public static func status() -> JSON { (try? DB.kvGet("keychain")) ?? [:] }

    /// `kc`: what the Keychain said (see `keychain`), or off while the owner's switch is off.
    static func note(_ provider: String, keychain kc: String, detail: String = "", source: String = "", read: String) {
        let stored: String? = try? DB.kvChange("keychain") { k in
            let prev = k[provider]["keychain"].s
            k[provider] = ["keychain": J(kc), "item": J(items[provider] ?? ""), "detail": J(detail), "source": J(source), "read": J(read),
                           "ts": .double(now()), "since": prev == kc ? k[provider]["since"] : .double(now())]
            return prev
        }
        if let prev = stored, prev != kc { _ = try? DB.audit("keychain.status", ["provider": J(provider), "status": J(kc), "was": J(prev)]) }
    }

    /// Ask the Keychain unless an automatic read would only re-raise a prompt the owner refused or ignored.
    static func ask(_ provider: String, auto: Bool) -> (status: String, secret: String?, detail: String) {
        let last = status()[provider]["keychain"].s
        if auto, ["denied", "no answer"].contains(last) { return (last, nil, "not asked again automatically; press Refresh to ask") }
        return keychain(items[provider]!)
    }

    /// Read and record one provider. Returns nil on success, otherwise why it failed. Codex also returns a run snapshot.
    public static func read(_ provider: String, auto: Bool) -> (why: String?, snap: JSON?) {
        guard Components.isOn("usage_sign_in") else {
            let why = "reading it with your sign-in is switched off"
            note(provider, keychain: "off", read: why)
            return (why, nil)
        }
        do { return provider == "claude" ? (try claude(auto: auto), nil) : try codex(auto: auto) }
        catch { note(provider, keychain: status()[provider]["keychain"].s, read: "\(error)".cut(160)); return ("\(error)".cut(160), nil) }
    }

    static func claude(auto: Bool) throws -> String? {
        let kc = ask("claude", auto: auto)
        guard let sec = kc.secret else {
            let why = "Keychain: \(kc.status)\(kc.detail.isEmpty ? "" : " (\(kc.detail))")"
            note("claude", keychain: kc.status, detail: kc.detail, read: why)
            return why
        }
        let cred = JSON.parse(sec)?["claudeAiOauth"] ?? .null
        let fail = { (why: String) -> String in note("claude", keychain: kc.status, source: "Keychain", read: why); return why }
        guard let tok = cred["accessToken"].str, !tok.isEmpty else { return fail("the Keychain item holds no Claude login") }
        if cred["expiresAt"].dbl > 0, cred["expiresAt"].dbl / 1000 < now() {
            return fail("the Claude Code login has expired; Claude Code renews it on its next run")
        }
        let r = try http(claudeURL, ["Authorization": "Bearer \(tok)", "anthropic-beta": "oauth-2025-04-20", "Accept": "application/json"])
        guard r.status == 200, let d = JSON.parse(String(decoding: r.data, as: UTF8.self)) else {
            return fail(r.status == 401 ? "the Claude Code login was refused (HTTP 401)" : "usage endpoint answered HTTP \(r.status)")
        }
        var named: [String] = [], full: [Double] = []
        for win in ["five_hour", "seven_day"] {
            let w = d[win]
            guard w.truthy, !w["utilization"].isNull else { continue }
            let pct = round1(w["utilization"].dbl), reset = isoTime(w["resets_at"].s)
            try Quota.record("claude_sub", win, pct, reset, "provider-reported", "Keychain login > /api/oauth/usage", plan: cred["subscriptionType"].s,
                             detail: ["opus": d["seven_day_opus"]["utilization"], "sonnet": d["seven_day_sonnet"]["utilization"],
                                      "extra_usage": d["extra_usage"]["is_enabled"]])
            if pct >= 100 { full.append(reset ?? 0) }
            named.append(win)
        }
        guard !named.isEmpty else { return fail("usage endpoint returned no windows") }
        try Quota.reported("claude_sub", named)
        if !full.isEmpty { try Quota.markThrottled("claude", full.max(), "/api/oauth/usage: window at 100%", plan: true) }
        note("claude", keychain: kc.status, source: "Keychain", read: "ok")
        return nil
    }

    static func codex(auto: Bool) throws -> (why: String?, snap: JSON?) {
        let kc = ask("codex", auto: auto)
        var cands: [(String, JSON)] = []                    // Keychain first, then Codex's file store; first accepted login wins
        if let s = kc.secret, let j = JSON.parse(s), j["tokens"]["access_token"].str != nil { cands.append(("Keychain", j)) }
        if let s = codexFile(), let j = JSON.parse(s), j["tokens"]["access_token"].str != nil { cands.append(("~/.codex/auth.json", j)) }
        var why = kc.secret == nil ? "Keychain: \(kc.status)\(kc.detail.isEmpty ? "" : " (\(kc.detail))"); no ~/.codex/auth.json login"
                                   : "no ChatGPT login in the Keychain item or ~/.codex/auth.json"
        for (src, j) in cands {
            let t = j["tokens"]
            var h = ["Authorization": "Bearer \(t["access_token"].s)", "Accept": "application/json"]
            if let a = t["account_id"].str, !a.isEmpty { h["ChatGPT-Account-Id"] = a }
            let r = try http(codexURL, h)
            guard r.status == 200, let d = JSON.parse(String(decoding: r.data, as: UTF8.self)), d["rate_limit"].truthy else {
                why = "\(src) login: usage endpoint answered HTTP \(r.status)"
                continue
            }
            let snap = try ingestCodex(d)
            note("codex", keychain: kc.status, detail: kc.detail, source: src, read: "ok")
            return (nil, snap)
        }
        note("codex", keychain: kc.status, detail: kc.detail, read: why)
        return (why, nil)
    }

    /// Record a /wham/usage answer; the snapshot matches `Quota.readCodex` (primary.resetsAt, throttled_until).
    static func ingestCodex(_ d: JSON) throws -> JSON {
        let rl = d["rate_limit"]
        var snap: JSON = [:], ends: [(Double, Double)] = [], named: [String] = []
        for (key, name) in [("primary_window", "primary"), ("secondary_window", "secondary")] {
            let w = rl[key]
            guard w.truthy else { continue }
            let mins = w["limit_window_seconds"].int / 60
            let reset = w["reset_at"].optDbl ?? w["reset_after_seconds"].optDbl.map { now() + $0 }
            named.append(Quota.windows[mins] ?? "\(mins)m")
            try Quota.record("codex_sub", named.last!, w["used_percent"].dbl, reset, "provider-reported",
                             "Codex login > /backend-api/wham/usage", plan: d["plan_type"].s,
                             detail: ["reached": rl["limit_reached"], "credits": d["credits"]["has_credits"]])
            snap[name] = ["usedPercent": w["used_percent"], "resetsAt": J(reset)]
            ends.append((w["used_percent"].dbl, reset ?? 0))
        }
        try Quota.reported("codex_sub", named)
        if rl["limit_reached"].truthy || rl["allowed"] == .bool(false) {
            let full = ends.filter { $0.0 >= 100 }
            let until = (full.isEmpty ? ends : full).map { $0.1 }.max() ?? 0
            try Quota.markThrottled("codex", until == 0 ? nil : until, "/wham/usage: limit reached", plan: true)
            snap["throttled_until"] = .double(until == 0 ? now() + 900 : until)
        }
        return snap
    }

    static func isoTime(_ s: String) -> Double? {
        guard !s.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d.timeIntervalSince1970 }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)?.timeIntervalSince1970
    }
}
