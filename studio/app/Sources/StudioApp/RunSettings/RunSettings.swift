// The Run settings panel: what runs, who is next and with how much room, then token profile, limits, reliability and local learning.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

private struct LocalLearningPanel: View {
    @EnvironmentObject var store: Store
    @State private var report: JSON?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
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

/// Beside every page, about what that page is about: an app's own next runs beside the app, everybody's beside the others. First what happens,
/// then what the owner can turn, and what is seldom needed is folded. Per work item choices are in each app's work list.
struct RunSettings: View {
    @EnvironmentObject var store: Store
    @Binding var page: Page
    @Binding var scope: Scope                                    // of the Specialists page
    let place: Scope
    var body: some View {
        let m = store.state["models"], providers = m["providers"].arr, r = store.crew
        VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: 2) {
            Text("Run settings").font(.headline).foregroundStyle(Theme.text)
            Text(about).font(.caption).foregroundStyle(Theme.muted)
        }.padding(16)
        Divider().overlay(Theme.line)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !r["error"].s.isEmpty {
                    Text("What runs and who is next could not be read: \(r["error"].s)").font(.caption).foregroundStyle(Theme.bad).fixedSize(horizontal: false, vertical: true)
                }
                if !r["crew"].arr.isEmpty {
                    NowPart(now: r["now"], m: m, page: $page)
                    NextPart(crew: r["crew"].arr, m: m, page: $page, place: place) { open($0) }
                }
                if !r["room"].isNull { RoomPart(room: r["room"].arr) }
                Divider().overlay(Theme.line)
                if page != .specialists { ProfilePicker(m: m) }
                TokenLimits(limits: m["limits"].arr, marks: r["marks"])
                Divider().overlay(Theme.line)
                DisclosureGroup("Models per provider") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(providers.enumerated()), id: \.offset) { _, p in
                            Text(p["name"].s.capitalized).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                            ForEach(m["tiers"].strings, id: \.self) { tier in
                                Setting(label: tier.capitalized) {
                                    Choice(label: "\(p["name"].s) \(tier) model", value: p["tiers"][tier].s, options: p["models"].strings) { v in
                                        store.act { AppState.change("\(p["name"].s) \(tier) model is \(v)") { try Models.setTier(p["name"].s, tier, v) } }
                                    }
                                }
                            }
                        }
                        Button { page = .connections } label: { Label("Agents and accounts", systemImage: "point.3.connected.trianglepath.dotted") }.buttonStyle(Pill())
                    }.padding(.top, 8)
                }.font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                DisclosureGroup("Local learning") { LocalLearningPanel().padding(.top, 8) }.font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                Button { page = .knowledge } label: { Label("Reliability and memory", systemImage: "brain") }
                    .buttonStyle(Pill()).help("Retries, provider failover and lessons are on the Knowledge page")
                PageOrigins(page: "settings", compact: true)
            }
            .padding(16)
            .controlSize(.small)
        }
        }
    }
    private var about: String {
        let app = store.state["apps"].arr.first { $0["slug"].s == place.app }?["name"].s ?? place.app, os = osNames[place.os] ?? place.os
        return place.app.isEmpty ? (os.isEmpty ? "For all your apps" : "For all apps on \(os)") : os.isEmpty ? "For \(app)" : "For \(app) on \(os)"
    }
    /// The Specialists page for the same place.
    private func open(_ name: String) { store.specialist = name; scope = place; page = .specialists; store.reveal = name }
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
            })).labelsHidden().toggleStyle(.switch).managed(key)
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
    let limits: [JSON], marks: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Token limits").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            Text("The marks are your work so far. An item stops before a step that would pass its budget; cached reads are not counted.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(limits, id: \.["key"].s) { LimitSlider(limit: $0, marks: marks) }
        }
    }
}

struct LimitSlider: View {
    @EnvironmentObject var store: Store
    let limit: JSON, marks: JSON
    @State private var value: Double?                            // set while dragging
    var body: some View {
        let key = limit["key"].s, now = value ?? Double(limit["value"].int), low = Double(limit["min"].int), high = Double(limit["max"].int), step = Double(max(1, limit["step"].int))
        let mine = marks[key].arr.map(\.int), said = Roster.meaning(key, Int(now), marks)
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(limit["label"].s).font(.callout).foregroundStyle(Theme.muted)
                Spacer()
                Text(limitText(key, Int(now))).font(.callout.monospacedDigit()).foregroundStyle(Theme.text)
            }
            // Most items need a small part of the largest budget: on the scale of its square root they are apart, and one can aim at them.
            let root = key.contains("budget")
            let place = { (v: Double) -> Double in let p = high > low ? (v - low) / (high - low) : 0; return root ? p.squareRoot() : p }
            if !mine.isEmpty { MarkStrip(marks: mine, high: high, value: now, place: place) }
            // Rounded here and not by the slider, which would draw a tick for each of 40 steps over the marks.
            Slider(value: Binding(get: { place(now) }, set: { at in value = min(high, max(low, ((root ? at * at : at) * (high - low) / step).rounded() * step + low)) }), in: 0...1) { editing in if !editing { save() } }
                .help(limit["unit"].s).accessibilityLabel(limit["label"].s).accessibilityValue(limitText(key, Int(now)) + ". " + said)
                .accessibilityAdjustableAction { way in value = min(high, max(low, now + (way == .increment ? step : -step))); save() }
            if !said.isEmpty { Text(said).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
        }
    }
    private func save() {
        guard let v = value else { return }
        let n = Int(v), key = limit["key"].s, label = limit["label"].s
        value = nil
        if n != limit["value"].int { store.act { AppState.change("\(label): \(limitText(key, n))") { try Models.setLimit(key, n) } } }
    }
}

func limitText(_ key: String, _ n: Int) -> String {
    ["work_token_budget", "node_token_budget.qa"].contains(key) ? (n == 0 ? "no cap" : WorkTime.value(Double(n), "tokens")) : key == "lessons.max_chars" ? "\(n) chars" : n == 0 && key == "lessons.k" ? "off" : "\(n)"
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

extension View {
    /// Locked, with the reason, where a profile of the organisation fixed this setting (Managed).
    @ViewBuilder func managed(_ key: String?) -> some View {
        if let key, Managed.holds(key) { disabled(true).help("Your organisation manages this setting.") } else { self }
    }
}
