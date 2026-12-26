// Security posture: owner-only data files, the checkup shown on the app's Privacy & Security page and by `studio security`,
// and the recent security events from the audit chain.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Security {
    /// Make the studio's data folder and its sensitive files readable by the owner only (0700 / 0600).
    public static func hardenHome() {
        let fm = FileManager.default, home = Config.home()
        guard Files.isDir(home) else { return }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home)
        for f in ["studio.db", "studio.db-wal", "studio.db-shm", "config.json"] {
            let p = Files.join(home, f)
            if Files.exists(p) { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p) }
        }
    }

    static func mode(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber)?.intValue ?? 0 }

    /// One row per control: {id, title, state: ok | warn | bad, detail}. `verifyAudit` recomputes the whole audit chain (slower).
    public static func checkup(verifyAudit: Bool = false) -> [JSON] {
        func row(_ id: String, _ title: String, _ state: String, _ detail: String) -> JSON {
            ["id": J(id), "title": J(title), "state": J(state), "detail": J(detail)]
        }
        var rows: [JSON] = []
        let loose = [Config.home(), Config.dbPath(), Files.join(Config.home(), "config.json")].filter { Files.exists($0) && mode($0) & 0o077 != 0 }
        rows.append(loose.isEmpty ? row("files", "Studio data is private", "ok", "Only your macOS account can read the studio database, settings and logs.")
            : row("files", "Studio data is readable by other accounts", "bad", "Too-open permissions on: " + loose.joined(separator: ", ")))
        let fixed = Managed.rows(), unknown = Managed.unknown()
        if let why = Managed.policy().trouble { rows.append(row("managed", "Your organisation's settings cannot be followed", "bad", why)) }
        else if !fixed.isEmpty {
            let list = fixed.map { "\($0.name): \($0.value.dump())" }.joined(separator: ", ")
            rows.append(unknown.isEmpty
                ? row("managed", "Your organisation manages \(fixed.count) \(fixed.count == 1 ? "setting" : "settings")", "ok", "They cannot be changed on this Mac. " + list)
                : row("managed", "Your organisation's profile has names that Azarga does not know", "warn", "Not known: \(unknown.joined(separator: ", ")). In effect: " + list))
        }
        if let f = AuditLog.check() { rows.append(row("audit_file", f.state == "bad" ? "The audit log cannot be written to its file" : "The audit log goes to a file", f.state, f.detail)) }
        if verifyAudit {
            if let v = try? DB.auditVerify() {
                rows.append(v.ok ? row("audit", "Audit log is intact", "ok", "\(v.rows) entries verified; each one is chained to the one before it.")
                    : row("audit", "Audit log was altered", "bad", "The chain breaks at entry \(v.bad ?? 0). Entries from there on cannot be trusted."))
            } else { rows.append(row("audit", "Audit log could not be read", "bad", "The studio database did not answer.")) }
        }
        if let r = try? Remote.status() {
            let apps = r["clients"].arr.filter { $0["signed_in"].truthy }.count
            let appsText = apps == 1 ? "1 app is signed in" : "\(apps) apps are signed in"
            rows.append(Remote.barred() != nil ? row("remote", "Remote access is not allowed", "ok", "Nothing outside this Mac can reach the studio (security.remote.allowed).")
                : !r["running"].truthy ? row("remote", "Remote access is off", "ok", "Nothing outside this Mac can reach the studio. \(appsText).")
                : row("remote", "Remote access is on", "warn", "\(appsText). Signed-in apps can control the studio over the internet."))
        } else { rows.append(row("remote", "Remote access could not be checked", "bad", "The studio database did not answer, so it may be on.")) }
        rows.append(Config.get("security.remote.approvals").truthy
            ? row("remote_approvals", "Remote apps can approve releases", "warn", "A signed-in remote app can approve release, signing and upload steps.")
            : row("remote_approvals", "Release approvals stay on this Mac", "ok", "Remote apps cannot approve release, signing or upload steps."))
        rows.append(Config.get("security.remote.diagnostics").truthy
            ? row("remote_diagnostics", "Remote apps can query the studio database", "warn", "A signed-in remote app can run read-only SQL on every table and read the logs (secrets redacted).")
            : row("remote_diagnostics", "Database queries and logs stay on this Mac", "ok", "Remote apps get the diagnostics triage and traces, not the raw database or logs."))
        let until = Privacy.desktopExpires().map { " It turns itself off at \(fmtTime($0, "HH:mm"))." } ?? " It has no time limit."
        rows.append(Privacy.desktopEnabled()
            ? row("desktop", "Agents can control this Mac", "warn", "Engineer and QA agents can see the screen and use the mouse and keyboard in every app." + until)
            : row("desktop", "Whole-desktop control is off", "ok", "Agents can only drive the apps they build."))
        let keep = Config.get("privacy.desktop_screenshot_keep_days").int, guarded = Config.get("privacy.protected_apps").arr.count
        rows.append(row("screen", "Screen use is always visible", guarded == 0 ? "warn" : "ok",
                        "A frame and a Stop button show on every display while an agent uses the screen. "
                        + (guarded == 0 ? "No protected apps are set, so nothing blocks screen access." : "\(guarded) protected apps block screen access while open.")
                        + " Desktop screenshots are " + (keep <= 0 ? "deleted after use." : "kept \(keep) \(keep == 1 ? "day" : "days").")))
        let keyed = Providers.names().filter { Accounts.mode($0) == .key }
        rows.append(!keyed.isEmpty
            ? row("paid_api", "Runs on your API key: \(keyed.map(\.capitalized).joined(separator: ", "))", "ok", "The key is in the macOS Keychain, and only the runs of that provider get it. Its limit is set under Connections.")
            : Config.get("paid_api.authorized").truthy
            ? row("paid_api", "Paid API keys are allowed", "warn", "Agents may use separately billed API keys from your environment.")
            : row("paid_api", "Paid API keys are withheld", "ok", "API keys are removed from every agent's environment."))
        let custom = Config.get("security.provider_install") != Config.defaults().at("security.provider_install")
        rows.append(custom ? row("install", "Provider install policy is customised", "warn", "Installs trust the packages and checksums you entered, not the audited defaults.")
            : row("install", "Provider installs use audited defaults", "ok", "Only the pinned package versions with matching checksums are installed."))
        return rows
    }

    /// Latest security-relevant audit entries, newest first: {ts, actor, event, detail}.
    public static func events(limit: Int = 12) -> [JSON] {
        let rows = (try? DB.q("SELECT ts, actor, event, ref, data FROM audit WHERE event LIKE 'remote.%' OR event LIKE 'security.%' OR event LIKE 'privacy.%' "
                              + "OR event LIKE 'approval.%' ORDER BY seq DESC LIMIT ?", limit)) ?? []
        return rows.map { r in
            let d = JSON.parse(r["data"].str) ?? [:]
            let detail = [r["ref"].s, d["key"].s, d["client"].s, d["state"].s].filter { !$0.isEmpty }.joined(separator: " · ")
            return ["ts": r["ts"], "actor": r["actor"], "event": r["event"], "detail": J(detail)]
        }
    }
}
