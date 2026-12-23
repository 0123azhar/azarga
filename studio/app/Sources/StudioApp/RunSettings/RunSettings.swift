// The Run settings panel: token profile, limits, reliability and local learning.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

private struct LocalLearningPanel: View {
    @EnvironmentObject var store: Store
    @State private var report: JSON?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Local learning").font(.headline)
                Spacer()
                Button("Refresh") { refresh() }
            }
            if let report {
                let needs = report["learn"]["needs"], routing = report["learn"]["routing"], shadow = report["shadow"]
                Text("Evidence model · \(needs["enabled"].truthy ? "Enabled" : "Off")").bold()
                Text("Estimates whether a criterion needs a device or human observation using \(needs["seed_examples"].int) seed examples and \(needs["learned_examples"].int) local labels.")
                Text("Routing model · \(routing["enabled"].truthy ? (routing["trained_on"].int > 0 ? "Active" : "Collecting outcomes") : "Off")").bold()
                Text("Learns from verified, rejected and failed routes. Training rows: \(routing["trained_on"].int). Minimum required: \(routing["min_samples"].int).")
                Text("Shadow estimates · \(shadow["enabled"].truthy ? "Recording" : "Off")").bold()
                Text("\(shadow["candidates"].int) candidate predictions across \(shadow["decisions"].int) recorded decisions. These estimates track verification, tokens and duration for later comparison.")
            } else {
                ProgressView()
            }
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { refresh() }
    }

    private func refresh() {
        store.fetch({ ["learn": Learn.status(), "shadow": Adaptive.status()] }) { report = $0 }
    }
}

/// Token profile, each provider's cheap, standard and deep model, and a standing choice per specialist. Per work item choices are in each app's work list.
struct RunSettings: View {
    @EnvironmentObject var store: Store
    @Binding var page: Page
    @State private var manageProviders = false
    var body: some View {
        let m = store.state["models"], providers = m["providers"].arr
        VStack(alignment: .leading, spacing: 0) {
            Text("Run settings").font(.headline).foregroundStyle(Theme.text).padding(16)
            PageOrigins(page: "settings", compact: true).padding(.horizontal, 12).padding(.bottom, 10)
            Divider().overlay(Theme.line)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("The token profile picks the model (cheap, standard or deep) and effort each specialist runs at. A specialist or a single work item can be pinned instead.")
                        .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    Button { manageProviders = true } label: {
                        Label("Manage providers", systemImage: "cpu")
                    }.buttonStyle(Pill())
                    LocalLearningPanel()
                    ProfilePicker(m: m)
                    TokenLimits(limits: m["limits"].arr)
                    DisclosureGroup("Models per provider") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(providers.enumerated()), id: \.offset) { _, p in
                                Text(p["name"].s).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                                ForEach(m["tiers"].strings, id: \.self) { tier in
                                    Setting(label: tier.capitalized) {
                                        Choice(label: "\(p["name"].s) \(tier) model", value: p["tiers"][tier].s, options: p["models"].strings) { v in
                                            store.act { AppState.change("\(p["name"].s) \(tier) model is \(v)") { try Models.setTier(p["name"].s, tier, v) } }
                                        }
                                    }
                                }
                            }
                        }.padding(.top, 8)
                    }.font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                    Divider().overlay(Theme.line)
                    Text("Specialists can be pinned to a provider, model and effort everywhere, per app, per OS, or per app on one OS.")
                        .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    Button { page = .specialists } label: { Label("Tune specialists", systemImage: "person.2.badge.gearshape") }
                        .buttonStyle(Pill())
                    Divider().overlay(Theme.line)
                    Button { page = .knowledge } label: { Label("Reliability and memory", systemImage: "brain") }
                        .buttonStyle(Pill()).help("Retries, provider failover and lessons now live on the Knowledge page")
                }
                .padding(16)
                .controlSize(.small)
            }
        }
        .sheet(isPresented: $manageProviders) { ProviderManager().environmentObject(store) }
    }
}

/// Retries, provider failover, lessons and research parallelism (config keys call_retry, failover, lessons, research_parallel).
struct ReliabilitySettings: View {
    @EnvironmentObject var store: Store
    @State private var tick = 0                                  // re-read config after a change
    var body: some View {
        let _ = tick
        VStack(alignment: .leading, spacing: 8) {
            Text("Reliability and memory").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            Text("Brief glitches retry the same call; a limited or failing provider hands the call to another provider's matching model.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            flag("Switch provider when limited", "failover.enabled")
            flag("Also switch when a call fails", "failover.on_failure")
            number("Retries per call", "call_retry.attempts", ["0", "1", "2", "3", "5"])
            number("Research topics at once", "research_parallel", ["1", "2", "3", "4"])
            number("Lessons per prompt (0 = off)", "lessons.k", ["0", "1", "2", "3", "5"])
        }
    }
    func flag(_ label: String, _ key: String) -> some View {
        Setting(label: label) {
            Toggle(label, isOn: Binding(get: { Config.get(key).truthy }, set: { v in
                store.act { AppState.change("\(label): \(v ? "on" : "off")") { try Config.set(key, .bool(v)) } }; tick += 1
            })).labelsHidden().toggleStyle(.switch)
        }
    }
    func number(_ label: String, _ key: String, _ opts: [String]) -> some View {
        Setting(label: label) {
            Choice(label: label, value: String(Config.get(key).int), options: opts) { v in
                store.act { AppState.change("\(label): \(v)") { try Config.set(key, .int(Int(v) ?? 0)) } }; tick += 1
            }
        }
    }
}

/// Token profile choice (Run settings and the Specialists page): sets each specialist's model strength and effort, debug rounds and lessons at once.
struct ProfilePicker: View {
    @EnvironmentObject var store: Store
    let m: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Token profile").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            Picker("Token profile", selection: Binding(get: { m["profile"].s }, set: { v in
                if !v.isEmpty, v != m["profile"].s { store.act { AppState.change("Token profile: \(v)") { try Models.setProfile(v) } } }
            })) {
                ForEach(m["profiles"].strings, id: \.self) { Text($0.capitalized).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            Text(["efficiency": "Fewest tokens: research, planning, QA and release on the cheap model, engineering on standard; lower effort, 2 debug rounds, 1 lesson per prompt.",
                  "balanced": "Default: research and release on the cheap model, planning, engineering and QA on standard; 3 debug rounds, 3 lessons per prompt.",
                  "performance": "Best results: planning and engineering on the deep model, research, QA and release on standard; higher effort, 4 debug rounds, 5 lessons per prompt."][m["profile"].s]
                 ?? "Custom: an effort, a specialist's model or effort, the debug rounds or the lessons per prompt were set by hand. Picking a profile resets those; provider choices and per-app or per-OS settings are kept.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Token limits as sliders (config keys from Models.limits): the default budget per work item, debug rounds and lessons per prompt.
/// A value is saved when the slider is released.
struct TokenLimits: View {
    let limits: [JSON]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Token limits").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            Text("A work item stops as blocked before a step that would pass its budget (fresh tokens, cached reads not counted). Each item can get its own budget from its gauge button.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(limits, id: \.["key"].s) { LimitSlider(limit: $0) }
        }
    }
}

struct LimitSlider: View {
    @EnvironmentObject var store: Store
    let limit: JSON
    @State private var value: Double?                            // set while dragging
    var body: some View {
        let key = limit["key"].s, now = value ?? Double(limit["value"].int)
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(limit["label"].s).font(.callout).foregroundStyle(Theme.muted)
                Spacer()
                Text(limitText(key, Int(now))).font(.callout.monospacedDigit()).foregroundStyle(Theme.text)
            }
            Slider(value: Binding(get: { now }, set: { value = $0 }),
                   in: Double(limit["min"].int)...Double(limit["max"].int), step: Double(limit["step"].int)) { editing in
                guard !editing, let v = value else { return }
                let n = Int(v)
                if n != limit["value"].int { store.act { AppState.change("\(limit["label"].s): \(limitText(key, n))") { try Models.setLimit(key, n) } } }
                value = nil
            }
            .help(limit["unit"].s).accessibilityLabel(limit["label"].s).accessibilityValue(limitText(key, Int(now)))
        }
    }
}

func limitText(_ key: String, _ n: Int) -> String {
    key == "work_token_budget" ? (n == 0 ? "no cap" : fmtTokens(n)) : key == "lessons.max_chars" ? "\(n) chars" : n == 0 && key == "lessons.k" ? "off" : "\(n)"
}

/// One work item's token budget: a slider over the same range as the default, or back to the default.
struct WorkBudget: View {
    @EnvironmentObject var store: Store
    let id: Int, own: Int?, fresh: Int, limit: JSON
    @State private var shown = false
    @State private var value = 0.0
    var body: some View {
        let def = limit["value"].int, cap = own ?? def
        Button { value = Double(cap); shown = true } label: {
            Image(systemName: own == nil ? "gauge.with.dots.needle.33percent" : "gauge.with.dots.needle.67percent")
        }
        .accessibilityLabel("Token budget of #\(id)")
        .buttonStyle(.borderless).foregroundStyle(own == nil ? Theme.muted : Theme.accent)
        .help("Token budget: \(fmtTokens(fresh)) of \(cap == 0 ? "no cap" : fmtTokens(cap)) fresh tokens spent" + (own == nil ? " (default)" : " (set for this item)"))
        .popover(isPresented: $shown) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Budget for #\(id)").font(.headline)
                    Spacer()
                    Text(limitText("work_token_budget", Int(value))).monospacedDigit()
                }
                Slider(value: $value, in: Double(limit["min"].int)...Double(max(limit["max"].int, cap)), step: Double(limit["step"].int))
                    .accessibilityLabel("Budget for #\(id)").accessibilityValue(limitText("work_token_budget", Int(value)))
                Text("Spent \(fmtTokens(fresh)) fresh tokens. Default for all work: \(limitText("work_token_budget", def)). A budget-blocked item continues when resumed.")
                    .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Use default") { save(nil) }.disabled(own == nil)
                    Spacer()
                    Button("Save") { save(Int(value)) }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(14).frame(width: 300)
        }
    }
    func save(_ v: Int?) {
        shown = false
        store.act { AppState.change("Work #\(id) budget: \(v.map { limitText("work_token_budget", $0) } ?? "default")") { try Models.setWorkBudget(id, v) } }
    }
}
