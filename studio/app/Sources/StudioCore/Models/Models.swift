// Owner choice of provider, model and effort.
//
// Defaults come from the tier a specialist runs at: `providers.<p>.models.{cheap,standard,deep}` and `effort.{tier}`.
// Overrides, most specific first, each field (provider, model, effort) resolved on its own: the work item (`payload.*`), then
// the specialist for this app on this OS, for this app, for this OS (`routing.scoped.<scope>.<name>.*`, scope = `app:<slug>|os:<os>`,
// `app:<slug>`, `os:<os>`), then everywhere (`routing.specialists.<name>.*`). A run's OS is `payload.platform`, else the
// project's only Apple OS when it targets just one. A chosen provider narrows routing to that provider (quota and the
// project's provider allowlist still apply; the step policy `routing.provider_nodes` does not). A model named without a provider
// selects the provider that lists it. An effort a provider does not accept is lowered to the nearest level it does.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Models {
    public static let tiers = ["cheap", "standard", "deep"]
    /// Every effort name any provider uses, lowest first (for lowering an unsupported choice).
    static let order = ["minimal", "low", "medium", "high", "xhigh", "max"]

    public struct Choice {
        public var provider: String?, model: String?, effort: String?
        public var source = ""                              // "this work item" | "specialist setting"
    }

    public static func efforts(_ provider: String) -> [String] { Config.get("providers.\(provider).efforts").strings }
    public static func loweredEffort(_ effort: String, for provider: String) -> String {
        let ok = efforts(provider)
        guard !ok.isEmpty, !ok.contains(effort), let i = order.firstIndex(of: effort) else { return effort }
        return order[...i].reversed().first { ok.contains($0) } ?? ok.first ?? effort
    }

    /// The effort to keep when a specialist gets another provider or model ("" when none is set): `validated` refuses one that the new one lacks.
    public static func fitting(_ effort: String, provider: String, model: String) -> String {
        let of = provider.isEmpty ? owner(of: model) : provider
        return effort.isEmpty ? "" : of.map { loweredEffort(effort, for: $0) } ?? effort
    }

    /// Models the pickers offer for a provider: its list plus whatever the tiers use.
    public static func known(_ provider: String) -> [String] {
        var out = Config.get("providers.\(provider).model_list").strings
        // Older installations may persist the model list. Keep newly shipped IDs visible without discarding user additions.
        for m in Config.defaults().at("providers.\(provider).model_list").strings where !out.contains(m) { out.append(m) }
        for t in tiers { if let m = Config.get("providers.\(provider).models")[t].str, !out.contains(m) { out.append(m) } }
        return out
    }

    static func owner(of model: String) -> String? { Providers.names().first { known($0).contains(model) } }

    public static let oses = ["ios", "ipados", "macos"]

    /// Scope key for a specialist setting: "" = everywhere, `app:<slug>`, `os:<os>`, or `app:<slug>|os:<os>`.
    public static func scope(app: String?, os: String?) -> String {
        [app.flatMap { $0.isEmpty ? nil : "app:\($0)" }, os.flatMap { $0.isEmpty ? nil : "os:\($0)" }].compactMap { $0 }.joined(separator: "|")
    }

    /// The OS one run is for: the work item's platform, else the project's only Apple OS.
    static func os(_ work: JSON, _ project: JSON?) -> String? {
        if let pl = work["payload"]["platform"].str, !pl.isEmpty { return Projects.family(pl) }
        let fams = Set((project?["platforms"].strings ?? []).map(Projects.family)).intersection(oses)
        return fams.count == 1 ? fams.first : nil
    }

    /// Specialist layers for an app and OS, most specific first, with a human name for each.
    public static func layers(_ specialist: String, app: String?, os: String?) -> [(String, JSON)] {
        let scoped = Config.get("routing.scoped")
        var out: [(String, JSON)] = []
        if let a = app, !a.isEmpty, let o = os, !o.isEmpty { out.append(("this app on \(o)", scoped[scope(app: a, os: o)][specialist])) }
        if let a = app, !a.isEmpty { out.append(("this app", scoped[scope(app: a, os: nil)][specialist])) }
        if let o = os, !o.isEmpty { out.append(("all apps on \(o)", scoped[scope(app: nil, os: o)][specialist])) }
        out.append(("everywhere", Config.get("routing.specialists")[specialist]))
        return out
    }

    /// The owner's choice for one run: work item first, then the specialist's settings from most to least specific.
    public static func choice(_ work: JSON, _ specialist: String, project: JSON? = nil) -> Choice {
        let all = [("this work item", work["payload"])] + layers(specialist, app: project?["slug"].str ?? work["project"].str, os: os(work, project))
        var used: [String] = []
        func pick(_ k: String) -> String? {
            for (name, l) in all { if let v = l[k].str, !v.isEmpty { if !used.contains(name) { used.append(name) }; return v } }
            return nil
        }
        var c = Choice(provider: pick("provider"), model: pick("model"), effort: pick("effort"))
        if c.provider == nil, let m = c.model { c.provider = owner(of: m) }
        if let pr = c.provider, !Providers.names().contains(pr) { c.provider = nil }
        c.source = used.first == "this work item" ? "this work item" : used.isEmpty ? "" : used == ["everywhere"] ? "specialist setting" : "specialist setting for \(used.joined(separator: ", "))"
        return c
    }

    /// Model for a run on `provider`: the chosen one when it belongs to that provider, else the tier's.
    public static func model(_ provider: String, _ tier: String, _ c: Choice) -> String {
        if let m = c.model {                                // a model another provider lists never crosses over
            let own = owner(of: m)
            if own == provider || (own == nil && c.provider == provider), !refused(provider, m) { return m }
        }
        let models = Config.get("providers.\(provider).models"), mine = models[tier].str ?? tier
        guard refused(provider, mine) else { return mine }
        let at = tiers.firstIndex(of: tier) ?? 1             // the nearest weaker one first, it costs the owner less
        let others = tiers[..<at].reversed() + tiers[at...]
        return others.compactMap { models[$0].str }.first { !refused(provider, $0) } ?? mine
    }

    // A plan can lack a model that the provider lists. The run failed, was tried once more with the same model, and the work stood still.
    static func isRefusal(_ error: String) -> Bool {
        Rx("\\bmodel\\b[^\\n:;]{0,60}\\b(is not supported|is not available|does not exist|may not exist)\\b|unsupported model|\\bmodel[ _]not[ _]found\\b"
            + "|selected model\\b[^\\n]{0,80}may not (exist|have access)", ci: true).test(error)
    }
    /// For a week: plans change, and so do the models in them.
    static func refused(_ provider: String, _ model: String) -> Bool {
        ((try? DB.kvGet("models_refused")) ?? .null)["\(provider)/\(model)"].dbl > now() - 7 * 86400
    }
    static func refuse(_ provider: String, _ model: String) throws { try DB.kvChange("models_refused") { $0["\(provider)/\(model)"] = .double(now()) } }

    /// Effort for a run on `provider` and whether the owner chose it. An unsupported level is lowered to the nearest accepted one.
    public static func effort(_ provider: String, _ tier: String, _ c: Choice) -> (String, Bool) {
        let def = Config.get("effort")[tier].str ?? "medium"
        guard let want = c.effort else { return (def, false) }
        let ok = efforts(provider)
        if ok.isEmpty || ok.contains(want) { return (want, true) }
        guard order.contains(want) else { return (def, false) }
        let lower = loweredEffort(want, for: provider)
        return (lower, true)
    }

    // ---------------------------------------------------------------- settings (CLI and app)
    static func check(provider: String) throws {
        guard Providers.names().contains(provider) else { throw StudioError.value("unknown provider \(provider) (have: \(Providers.names().joined(separator: ", ")))") }
    }

    static func check(effort: String, provider: String? = nil) throws {
        let ok = provider.map(efforts) ?? order
        guard ok.contains(effort) else {
            throw StudioError.value("effort must be one of \(ok.joined(separator: ", "))" + (provider.map { " for \($0)" } ?? ""))
        }
    }

    /// Validate a provider/model/effort choice; returns it as stored (empty values dropped).
    public static func validated(provider: String?, model: String?, effort: String?) throws -> [String: String] {
        var out: [String: String] = [:]
        let p = provider.flatMap { $0.isEmpty ? nil : $0 }, m = model.flatMap { $0.isEmpty ? nil : $0 }, e = effort.flatMap { $0.isEmpty ? nil : $0 }
        if let p = p {
            try check(provider: p)
            out["provider"] = p
        }
        if let m = m {
            if let p { try check(model: m, of: p) }
            else if owner(of: m) == nil { throw StudioError.value("no provider lists model \(m); add it with `studio models add PROVIDER MODEL`") }
            out["model"] = m
        }
        if let e = e {
            try check(effort: e, provider: p ?? m.flatMap(owner))
            out["effort"] = e
        }
        return out
    }

    static func check(tier: String) throws {
        guard tiers.contains(tier) else { throw StudioError.value("tier must be one of \(tiers.joined(separator: ", "))") }
    }

    /// The model must be one the provider lists: a misspelled one would fail every run that it was chosen for.
    private static func check(model: String, of provider: String) throws {
        guard known(provider).contains(model) else {
            throw StudioError.value("\(provider) does not list model \(model) (have: \(known(provider).joined(separator: ", "))); add it with `studio models add \(provider) MODEL`")
        }
    }

    public static func setTier(_ provider: String, _ tier: String, _ model: String) throws {
        try check(provider: provider)
        try check(tier: tier)
        try check(model: model, of: provider)
        try Config.set("providers.\(provider).models.\(tier)", J(model))
        try DB.audit("models.tier", ["provider": J(provider), "tier": J(tier), "model": J(model)])
    }

    /// The models that can be chosen for a provider: those in its list, and those that its API key may use.
    static func choices(_ provider: String) -> [String] {
        let list = Config.get("providers.\(provider).model_list").strings
        return list + (Accounts.mode(provider) == .key ? Accounts.info(provider)["models"].strings.filter { !list.contains($0) } : [])
    }
    /// Sets the model of a tier; one that the API key may use joins the provider's list.
    public static func choose(_ provider: String, _ tier: String, _ model: String) throws {
        if Accounts.mode(provider) == .key, Accounts.info(provider)["models"].strings.contains(model), !Config.get("providers.\(provider).model_list").strings.contains(model) { try add(provider, model) }
        try setTier(provider, tier, model)
    }

    public static func setTierEffort(_ tier: String, _ effort: String) throws {
        try check(tier: tier)
        try check(effort: effort)
        try Config.set("effort.\(tier)", J(effort))
        try DB.audit("models.effort", ["tier": J(tier), "effort": J(effort)])
    }

    /// Token-use profiles: one choice sets each built-in specialist's tier, every tier's effort, the debug rounds and the lessons added to
    /// each prompt. Tier models and provider choices stay as chosen. "balanced" is what ships (Specialist.tier and the config defaults).
    public static let profiles = ["efficiency", "balanced", "performance"]
    /// Tier per specialist role (Specialist.mcp) in each profile. Custom specialists are not listed and keep their tier.
    static let profileTiers: [String: [String: String]] = [
        "efficiency": ["research": "cheap", "planning": "cheap", "engineer": "standard", "qa": "cheap", "release": "cheap"],
        "balanced": ["research": "cheap", "planning": "standard", "engineer": "standard", "qa": "standard", "release": "cheap"],
        "performance": ["research": "standard", "planning": "deep", "engineer": "deep", "qa": "standard", "release": "standard"]]
    static let profileValues: [String: (efforts: [String], debugRounds: Int, lessons: Int)] = [
        "efficiency": (["low", "low", "medium"], 2, 1),
        "balanced": (["low", "medium", "high"], 3, 3),
        "performance": (["medium", "high", "xhigh"], 4, 5)]

    /// The profile the current settings match, or "" once any of them was tuned by hand: a tier, an effort, or a model or effort
    /// pinned on a specialist everywhere. Provider pins and per-app or per-OS settings are exceptions on top and do not count.
    public static func profile() -> String {
        let e = Config.get("effort"), now = tiers.map { e[$0].s }, tierOver = Config.get("routing.tiers")
        if Config.get("routing.specialists").obj.values.contains(where: { !$0["model"].s.isEmpty || !$0["effort"].s.isEmpty }) { return "" }
        return profiles.first { name in let v = profileValues[name]!
            return v.efforts == now && v.debugRounds == Config.get("debug_rounds").int && v.lessons == Config.get("lessons.k").int
                && Experts.builtInSpecialists.allSatisfy { (tierOver[$0.name].str ?? $0.tier) == profileTiers[name]![$0.mcp] } } ?? ""
    }

    public static func setProfile(_ name: String) throws {
        guard let v = profileValues[name] else { throw StudioError.value("profile must be one of \(profiles.joined(separator: ", "))") }
        for (t, e) in zip(tiers, v.efforts) { try Config.set("effort.\(t)", J(e)) }
        try Config.set("debug_rounds", .int(v.debugRounds))
        try Config.set("lessons.k", .int(v.lessons))
        var t = Config.get("routing.tiers").obj
        for s in Experts.builtInSpecialists { t[s.name] = J(profileTiers[name]![s.mcp] ?? s.tier) }
        try Config.set("routing.tiers", .object(t))
        var pins = Config.get("routing.specialists").obj         // model and effort now come from the profile; the provider choice stays
        for (n, p) in pins { if p["provider"].s.isEmpty { pins.removeValue(forKey: n) } else { pins[n] = ["provider": p["provider"]] } }
        try Config.set("routing.specialists", .object(pins))
        try DB.audit("models.profile", ["profile": J(name)])
    }

    public static func add(_ provider: String, _ model: String) throws {
        try check(provider: provider)
        guard !model.isEmpty else { throw StudioError.value("model name is empty") }
        try Config.set("providers.\(provider).model_list", J(known(provider) + (known(provider).contains(model) ? [] : [model])))
    }

    /// Enable a built-in adapter after confirming its local desktop/CLI installation. No credential enters Studio.
    @discardableResult public static func onboard(_ provider: String) throws -> JSON {
        if let why = Providers.barred(provider) { throw StudioError.value(why) }
        guard Providers.catalog.contains(provider) || Config.get("providers").obj[provider] != nil else { throw StudioError.value("unknown provider \(provider)") }
        if provider == "gemini", Config.get("providers.gemini.models").isNull {
            let account = Accounts.info("gemini")                       // its API key may be there already, and pays then
            defer { if !account.isNull { try? Config.set("providers.gemini.account", account) } }
            try Config.set("providers.gemini", ["enabled": false, "adapter": "gemini", "bin": "", "pool": "gemini_local", "billing": "subscription",
                "models": ["cheap": "gemini-3.1-flash-lite", "standard": "gemini-3.5-flash", "deep": "auto"],
                "model_list": ["gemini-3.1-flash-lite", "gemini-3.5-flash", "auto"], "efforts": ["low", "medium", "high"]])
        }
        var status = Providers.localStatus(provider)
        guard status["available"].truthy else { throw StudioError.value(status["message"].s) }
        let auth = Providers.authenticationStatus(provider)
        guard auth["authenticated"].truthy else { throw StudioError.value(auth["message"].s) }
        status["authenticated"] = true
        status["message"] = auth["message"]
        try Config.set("providers.\(provider).deleted", false)
        try Config.set("providers.\(provider).enabled", true)
        try DB.audit("provider.onboarded", ["provider": J(provider), "auth": status["auth"]])
        return status
    }

    /// Onboard inference and connect the matching app/CLI to Studio's owner MCP server as one rollback-safe flow.
    @discardableResult public static func onboardAndConnect(_ provider: String, studio: String = Config.studioBin(), home: String = Connections.home) throws -> JSON {
        let status = try onboard(provider)
        let ids = provider == "claude" ? ["claude-desktop", "claude-code"] : provider == "codex" ? ["codex"] : provider == "gemini" ? ["gemini"] : []
        var connected: [String] = []
        for id in ids {
            let result = id == "gemini" && Connections.get(id) == nil
                ? Connections.addClient(preset: id, studio: studio, home: home)
                : Connections.setActive(id, true, studio: studio, home: home)
            if result.hasPrefix("FAIL") {
                for done in connected { _ = Connections.setActive(done, false, studio: studio, home: home) }
                try? Config.set("providers.\(provider).enabled", false)
                throw StudioError.value(result)
            }
            connected.append(id)
        }
        return status
    }

    /// Register a locally installed CLI that follows one of Studio's supported streaming/MCP contracts.
    @discardableResult public static func addProvider(_ name: String, adapter: String, bin: String, models: [String]) throws -> JSON {
        if let why = Providers.barred(name) { throw StudioError.value(why) }
        guard Rx("^[a-z][a-z0-9_-]{1,31}$").test(name), !Providers.catalog.contains(name) else {
            throw StudioError.value("provider name must be a new 2–32 character lowercase slug")
        }
        guard Providers.adapters.contains(adapter) else { throw StudioError.value("adapter must be claude, codex or gemini") }
        guard bin.hasPrefix("/"), Files.executable(bin) else { throw StudioError.value("choose an absolute executable CLI path") }
        guard models.count == 3, models.allSatisfy({ !$0.trimmed.isEmpty }) else {
            throw StudioError.value("give cheap, standard and deep model names")
        }
        let efforts = adapter == "claude" ? ["low", "medium", "high", "xhigh", "max"]
            : adapter == "gemini" ? ["low", "medium", "high"] : ["minimal", "low", "medium", "high", "xhigh"]
        try Config.set("providers.\(name)", ["enabled": false, "adapter": J(adapter), "bin": J(bin), "pool": J("\(name)_local"),
            "billing": "subscription", "models": ["cheap": J(models[0]), "standard": J(models[1]), "deep": J(models[2])],
            "model_list": J(models), "efforts": J(efforts)])
        let auth = Providers.authenticationStatus(name)
        guard auth["authenticated"].truthy else {
            try? Config.unset("providers.\(name)")
            throw StudioError.value(auth["message"].s)
        }
        try Config.set("providers.\(name).enabled", true)
        try DB.audit("provider.onboarded", ["provider": J(name), "adapter": J(adapter), "auth": "desktop-or-cli-session"])
        var status = Providers.localStatus(name)
        status["authenticated"] = true
        status["message"] = auth["message"]
        return status
    }

    /// Reversibly disable an adapter. Its local provider login and historical runs are untouched.
    public static func removeProvider(_ provider: String) throws {
        try check(provider: provider)
        guard Providers.names().count > 1 else { throw StudioError.value("cannot remove the last provider") }
        try Config.set("providers.\(provider).enabled", false)
        try DB.audit("provider.removed", ["provider": J(provider), "credentials_removed": false])
    }

    public static func removeProviderAndDisconnect(_ provider: String, studio: String = Config.studioBin(), home: String = Connections.home) throws {
        let ids = provider == "claude" ? ["claude-desktop", "claude-code"] : provider == "codex" ? ["codex"] : provider == "gemini" ? ["gemini"] : []
        for id in ids where Connections.get(id) != nil {
            let result = Connections.setActive(id, false, studio: studio, home: home)
            if result.hasPrefix("FAIL") { throw StudioError.value(result) }
        }
        try removeProvider(provider)
    }

    /// Sign out of the provider's own command line, then give it no more work. Its app keeps the studio's tools: that is another connection.
    public static func signOutProvider(_ provider: String) throws {
        guard Providers.allNames().contains(provider) else { throw StudioError.value("unknown provider \(provider)") }
        let active = Providers.names().contains(provider)
        if active, Providers.names().count <= 1 { throw StudioError.value("cannot sign out of the last provider") }
        try Providers.signOut(provider)
        if active { try removeProvider(provider) }
        try DB.audit("provider.signed_out", ["provider": J(provider)])
    }

    /// Permanently forget a provider from Studio while leaving its separately owned app, CLI and credentials untouched.
    public static func deleteProviderAndDisconnect(_ provider: String, studio: String = Config.studioBin(), home: String = Connections.home) throws {
        guard Providers.allNames().contains(provider) else { throw StudioError.value("unknown provider \(provider)") }
        guard !Providers.names().contains(provider) || Providers.names().count > 1 else { throw StudioError.value("cannot delete the last provider") }
        let ids = provider == "claude" ? ["claude-desktop", "claude-code"] : provider == "codex" ? ["codex"] : provider == "gemini" ? ["gemini"] : []
        for id in ids where Connections.get(id) != nil {
            let result = Connections.setActive(id, false, studio: studio, home: home)
            if result.hasPrefix("FAIL") { throw StudioError.value(result) }
        }
        func withoutProvider(_ json: JSON) -> JSON {
            var result = json.obj
            for (key, value) in result where value["provider"].s == provider { result.removeValue(forKey: key) }
            return .object(result)
        }
        try Config.set("routing.specialists", withoutProvider(Config.get("routing.specialists")))
        var scoped = Config.get("routing.scoped").obj
        for (scope, value) in scoped { scoped[scope] = withoutProvider(value) }
        try Config.set("routing.scoped", .object(scoped))
        if Providers.catalog.contains(provider) {
            try Config.set("providers.\(provider).enabled", false)
            try Config.set("providers.\(provider).deleted", true)
        } else {
            try Config.unset("providers.\(provider)")
        }
        try DB.audit("provider.deleted", ["provider": J(provider), "credentials_removed": false])
    }

    /// Set (or with all three empty, clear) the standing choice for one specialist, everywhere or for one app and/or OS.
    public static func setSpecialist(_ name: String, provider: String?, model: String?, effort: String?, app: String? = nil, os: String? = nil) throws {
        guard Experts.specialist(name) != nil else {
            throw StudioError.value("unknown specialist \(name) (have: \(Experts.specialists.map { $0.name }.joined(separator: ", ")))")
        }
        if let o = os, !o.isEmpty, !oses.contains(o) { throw StudioError.value("os must be one of \(oses.joined(separator: ", "))") }
        if let a = app, !a.isEmpty, try DB.project(a) == nil { throw StudioError.value("unknown app \(a)") }
        let v = try validated(provider: provider, model: model, effort: effort)
        let sc = scope(app: app, os: os)
        if sc.isEmpty {
            var all = Config.get("routing.specialists").obj
            if v.isEmpty { all.removeValue(forKey: name) } else { all[name] = J(v) }
            try Config.set("routing.specialists", .object(all))
        } else {
            var scoped = Config.get("routing.scoped").obj, here = scoped[sc]?.obj ?? [:]
            if v.isEmpty { here.removeValue(forKey: name) } else { here[name] = J(v) }
            if here.isEmpty { scoped.removeValue(forKey: sc) } else { scoped[sc] = .object(here) }
            try Config.set("routing.scoped", .object(scoped))
        }
        try DB.audit("models.specialist", project: app, ["specialist": J(name), "scope": J(sc.isEmpty ? "everywhere" : sc), "choice": J(v)])
        try Quota.releaseWaits()                                 // the new choice may have room
    }

    /// Set or clear the choice for one work item that has not finished.
    public static func setWork(_ workId: Int, provider: String?, model: String?, effort: String?) throws {
        guard let w = try DB.work(workId) else { throw StudioError.value("unknown work \(workId)") }
        let v = try validated(provider: provider, model: model, effort: effort)
        var payload = w["payload"].obj
        for k in ["provider", "model", "effort"] { payload[k] = v[k].map { .string($0) } }
        try DB.workSet(workId, ["payload": JSON.object(payload).dump()])
        try DB.audit("models.work", project: w["project"].str, work: workId, ["choice": J(v)])
        try Quota.releaseWaits()
    }

    /// Token limits the owner tunes by hand (Run settings sliders, owner tool set_token_limit, `studio models limit`): config keys with
    /// slider ranges. The token profile also sets debug_rounds and lessons.k; work_token_budget can be overridden per work item.
    public struct Limit { public let key, label, unit: String; public let min, max, step: Int }
    public static let limits: [Limit] = [
        .init(key: "work_token_budget", label: "Token budget per work item", unit: "fresh tokens, 0 = no cap", min: 0, max: 10_000_000, step: 250_000),
        .init(key: "node_token_budget.qa", label: "QA token budget per work item", unit: "fresh tokens, 0 = no cap", min: 0, max: 5_000_000, step: 100_000),
        .init(key: "debug_rounds", label: "Debug rounds per work item", unit: "rounds", min: 0, max: 8, step: 1),
        .init(key: "lessons.k", label: "Lessons per prompt", unit: "lessons, 0 = off", min: 0, max: 8, step: 1),
        .init(key: "lessons.max_chars", label: "Lesson text per prompt", unit: "characters", min: 0, max: 4000, step: 100)]

    public static func limitState() -> JSON {
        .array(limits.map { ["key": J($0.key), "label": J($0.label), "unit": J($0.unit), "min": .int($0.min), "max": .int($0.max),
                             "step": .int($0.step), "value": .int(Config.get($0.key).int)] })
    }

    /// The numeric Reliability options (set_reliability; lessons.k is in `limits`), with the choices the Reliability page offers.
    static let reliabilityLimits: [Limit] = [
        .init(key: "call_retry.attempts", label: "Retries per call", unit: "retries", min: 0, max: 5, step: 1),
        .init(key: "research_parallel", label: "Research topics at once", unit: "topics", min: 1, max: 4, step: 1)]

    /// Throws unless `key` is in `table` and `value` within its range (set_token_limit and set_reliability).
    static func checkLimit(_ key: String, _ value: Int, in table: [Limit] = limits + reliabilityLimits) throws {
        guard let l = table.first(where: { $0.key == key }) else {
            throw StudioError.value("token limit must be one of \(table.map { $0.key }.joined(separator: ", "))")
        }
        guard (l.min...l.max).contains(value) else { throw StudioError.value("\(key) must be \(l.min)...\(l.max)") }
    }

    public static func setLimit(_ key: String, _ value: Int) throws {
        try checkLimit(key, value, in: limits)
        try Config.set(key, .int(value))
        try DB.audit("models.limit", ["key": J(key), "value": .int(value)])
    }

    /// One unfinished work item's token budget in fresh tokens (0 = no cap; nil = back to work_token_budget). A budget-blocked
    /// item continues once resumed.
    public static func setWorkBudget(_ workId: Int, _ tokens: Int?) throws {
        guard let w = try DB.work(workId) else { throw StudioError.value("unknown work \(workId)") }
        guard !["done", "cancelled", "failed"].contains(w["state"].s) else { throw StudioError.value("work #\(workId) is finished") }
        if let t = tokens, t < 0 { throw StudioError.value("budget must be 0 (no cap) or more") }
        var payload = w["payload"].obj
        payload["token_budget"] = tokens.map { .int($0) }
        try DB.workSet(workId, ["payload": JSON.object(payload).dump()])
        try DB.audit("models.work_budget", project: w["project"].str, work: workId, ["tokens": tokens.map { .int($0) } ?? .null])
    }

    /// Everything the `studio models` listing and the app pickers show.
    public static func state() -> JSON {
        let over = Config.get("routing.specialists"), tierOver = Config.get("routing.tiers")
        return ["providers": .array(Providers.names().map { p in
                    ["name": J(p), "tiers": Config.get("providers.\(p).models"), "models": J(known(p)), "efforts": J(efforts(p))]
                }),
                "effort": Config.get("effort"), "profile": J(profile()), "profiles": J(profiles), "tiers": J(tiers), "oses": J(oses), "scoped": Config.get("routing.scoped"),
                "tools": MCPServer.assignmentState(), "limits": limitState(),
                "specialists": .array(Experts.specialists.map { s in
                    ["name": J(s.name), "tier": J(tierOver[s.name].str ?? s.tier), "provider": J(over[s.name]["provider"].s),
                     "model": J(over[s.name]["model"].s), "effort": J(over[s.name]["effort"].s)]
                })]
    }
}
