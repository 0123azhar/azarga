// Specialists: who does the work, where their next run goes and why, how their runs held up; everywhere or for one app or system.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

/// Which settings a Specialists page edits: everywhere (both empty), one app, one OS, or one app on one OS.
struct Scope: Equatable {
    var app = "", os = ""
    var key: String { Models.scope(app: app, os: os) }
}

/// Specialists page: pick where the settings apply (app, OS), then see and set each specialist. What the page says about the next run is the
/// router's own answer (Roster), not a guess from the settings.
struct SpecialistsPage: View {
    @EnvironmentObject var store: Store
    @Binding var scope: Scope
    @State private var building = false
    var body: some View {
        let m = store.state["models"], apps = store.state["apps"].arr, crew = store.crew["crew"].arr
        let appName = apps.first { $0["slug"].s == scope.app }?["name"].s ?? scope.app
        let osList = scope.app.isEmpty ? m["oses"].strings
            : (apps.first { $0["slug"].s == scope.app }?["choices"].arr.filter { $0["on"].truthy }.map { $0["family"].s } ?? m["oses"].strings)
        VStack(alignment: .leading, spacing: 16) {
            Text("Specialists").font(.system(size: 26, weight: .medium))
            Text("Who does the work, where their next run goes and why, and how their runs have held up. Open one to change it.")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)

            Card {
                HStack(spacing: 14) {
                    Text("Applies to").foregroundStyle(Theme.muted)
                    Choice(label: "Settings for app", value: scope.app, options: [""] + apps.map { $0["slug"].s }, none: "All apps",
                           names: Dictionary(apps.map { ($0["slug"].s, $0["name"].s) }) { a, _ in a }) { scope.app = $0 }
                    Text("on").foregroundStyle(Theme.muted)
                    Choice(label: "Settings for OS", value: scope.os, options: [""] + osList, none: "All OSes", names: osNames) { scope.os = $0 }
                    Spacer()
                    Chip(text: scopeTitle(appName), color: Theme.accent, filled: true)
                }
                .onChange(of: scope.app) { if !scope.os.isEmpty && !osList.contains(scope.os) { scope.os = "" } }
                let custom = m["scoped"].obj.keys.sorted()
                if !custom.isEmpty {
                    HStack(spacing: 6) {
                        Text("Customised:").font(.caption).foregroundStyle(Theme.muted)
                        ForEach(custom, id: \.self) { k in
                            let sc = parse(k)
                            Button { scope = sc } label: {
                                Chip(text: scopeTitle(apps.first { $0["slug"].s == sc.app }?["name"].s ?? sc.app, sc) + " (\(m["scoped"][k].obj.count))",
                                     color: sc == scope ? Theme.accent : Theme.muted, filled: sc == scope)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Text("The most specific setting wins: work item › app on an OS › app › OS › everywhere › token profile.").font(.caption).foregroundStyle(Theme.muted)
                Divider().overlay(Theme.line)
                ProfilePicker(m: m)
            }

            if !store.crew["error"].s.isEmpty { Text("The specialists could not be read: \(store.crew["error"].s)").foregroundStyle(Theme.bad) }
            else if crew.isEmpty { ProgressView().frame(maxWidth: .infinity) }
            let serving = crew.filter { $0["serves"].truthy || $0["custom"].truthy }, others = crew.filter { !$0["serves"].truthy && !$0["custom"].truthy }
            VStack(spacing: 8) { ForEach(serving, id: \.["name"].s) { CrewRow(s: $0, m: m, scope: scope) } }
            if !others.isEmpty {
                Text(scope.app.isEmpty ? "None of your apps needs these now" : "\(appName) does not need these").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                VStack(spacing: 8) { ForEach(others, id: \.["name"].s) { CrewRow(s: $0, m: m, scope: scope) } }
            }
            if !crew.isEmpty { SpecialistTuner(m: m, scope: scope, crew: serving) }
            Card {
                DisclosureGroup("Create a role or an agent of your own", isExpanded: $building) { CustomAgentBuilder(tools: m["tools"]).padding(.top, 10) }
                    .font(.headline).foregroundStyle(Theme.text)
            }
        }
    }

    func scopeTitle(_ appName: String, _ sc: Scope? = nil) -> String {
        let sc = sc ?? scope, os = osNames[sc.os] ?? sc.os
        switch (sc.app.isEmpty, sc.os.isEmpty) {
        case (true, true): return "Everywhere"
        case (true, false): return "All apps on \(os)"
        case (false, true): return appName
        default: return "\(appName) on \(os)"
        }
    }

    func parse(_ key: String) -> Scope {
        var sc = Scope()
        for part in key.split(separator: "|") {
            if part.hasPrefix("app:") { sc.app = String(part.dropFirst(4)) } else if part.hasPrefix("os:") { sc.os = String(part.dropFirst(3)) }
        }
        return sc
    }
}

/// All of them at once, one provider at a time: right = stronger model, up = more effort. A chip stands where the router would send the next run;
/// drag it onto a cell to pin it there. Solid = pinned for this place, outlined = inherited; right-click resets it.
struct SpecialistTuner: View {
    @EnvironmentObject var store: Store
    let m: JSON, scope: Scope, crew: [JSON]
    @State private var prov = ""
    @State private var every = false
    @State private var newModel = ""

    var body: some View {
        let providers = m["providers"].arr, cur = prov.isEmpty ? (crew.map { at($0)["provider"].s }.first { !$0.isEmpty } ?? providers.first?["name"].s ?? "") : prov
        let p = providers.first { $0["name"].s == cur } ?? [:]
        let here = crew.filter { at($0)["provider"].s == cur }, others = crew.filter { at($0)["provider"].s != cur }
        let all = ModelVersions.ordered(p["models"].strings), wanted = Set(p["tiers"].obj.values.map(\.s) + here.map { at($0)["model"].s }), shown = every ? all : all.filter(wanted.contains)
        Card(title: "Models and effort") {
            HStack {
                Picker("Provider", selection: Binding(get: { cur }, set: { prov = $0 })) {
                    ForEach(providers.map { $0["name"].s }, id: \.self) { Text($0.capitalized).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if all.count > shown.count || every { Toggle("Every version (\(all.count))", isOn: $every).toggleStyle(.checkbox).font(.caption) }
            }
            Text("Drag a name: right is a stronger model, up is more effort. Solid is pinned here; right-click to reset.").font(.caption).foregroundStyle(Theme.muted)
            ProviderGraph(models: shown, efforts: p["efforts"].strings, chips: here.map { (at($0)["model"].s, at($0)["effort"].s, chip($0)) },
                          drop: { n, mo, e in set(n, cur, mo, e) }, reset: { set($0, "", "", "") })
            if !others.isEmpty {
                Text("On other providers (drag in to move)").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                FlowRow(others.map { o in AnyView(chip(o).contextMenu { if pinned(o) { Button("Reset: inherit here") { set(o["name"].s, "", "", "") } } }) })
            }
            if shown.count == all.count {                                   // also when none is left out, and there is no "Every version" to tick
                HStack {
                    TextField("Add a model version for \(cur.capitalized), e.g. a newer release", text: $newModel).textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                    Button("Add") { let mo = newModel.trimmingCharacters(in: .whitespaces); guard !mo.isEmpty else { return }; newModel = ""
                        store.act { AppState.change("\(cur) model \(mo) added") { try Models.add(cur, mo) } } }.disabled(newModel.isEmpty)
                }
            }
        }
    }

    private func at(_ s: JSON) -> JSON { Crew.target(s["next"]) }
    private func pinned(_ s: JSON) -> Bool {
        let here = scope.key.isEmpty ? m["specialists"].arr.first { $0["name"].s == s["name"].s } ?? [:] : m["scoped"][scope.key][s["name"].s]
        return !(here["provider"].s.isEmpty && here["model"].s.isEmpty && here["effort"].s.isEmpty)
    }
    private func chip(_ s: JSON) -> GraphChip {
        let i = crew.firstIndex { $0["name"].s == s["name"].s } ?? 0
        return GraphChip(name: s["name"].s, label: Crew.name(s["name"].s, m), pinned: pinned(s), color: Color(hue: (Double(i) * 0.618033).truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.85), tier: s["next"]["tier"].s)
    }
    private func set(_ name: String, _ p: String, _ mo: String, _ e: String) { store.pin(name, Crew.name(name, m), p, mo, e, scope) }
}
