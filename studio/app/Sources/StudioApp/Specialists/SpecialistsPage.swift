// Specialists: provider, model, effort and tools for each, everywhere or for one app or system.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

/// Which settings a Specialists page edits: everywhere (both empty), one app, one OS, or one app on one OS.
struct Scope: Equatable {
    var app = "", os = ""
    var key: String { Models.scope(app: app, os: os) }
}

/// Specialists page: pick where the settings apply (app, OS), then set provider, model and effort per specialist.
/// Every field left on "inherit" falls through to the next, broader level, and the page says what that resolves to.
struct SpecialistsPage: View {
    @EnvironmentObject var store: Store
    @Binding var scope: Scope
    var body: some View {
        let m = store.state["models"], apps = store.state["apps"].arr
        let appName = apps.first { $0["slug"].s == scope.app }?["name"].s ?? scope.app
        let osList = scope.app.isEmpty ? m["oses"].strings
            : (apps.first { $0["slug"].s == scope.app }?["choices"].arr.filter { $0["on"].truthy }.map { $0["family"].s } ?? m["oses"].strings)
        VStack(alignment: .leading, spacing: 16) {
            Text("Specialists").font(.system(size: 26, weight: .medium))
            Text("Choose where your settings apply, then pin a provider, model or effort per specialist. The most specific setting wins: work item › app on an OS › app › OS › everywhere › token profile. A model or effort pinned everywhere makes the profile Custom.")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)

            Card { ProfilePicker(m: m) }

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
            }

            SpecialistTuner(m: m, scope: scope)
            CustomAgentBuilder(tools: m["tools"])
            ToolAssignments(tools: m["tools"])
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

/// Role-scoped Studio tool permissions.  Drag a tool onto a specialist to make
/// it available in that specialist's next MCP session; drop it on the pool to
/// remove it.  The server still caps every role to its built-in safe toolset.
struct ToolAssignments: View {
    @EnvironmentObject var store: Store
    let tools: JSON
    @State private var poolTarget = false

    var body: some View {
        let catalog = tools["catalog"].strings, roles = tools["roles"].arr
        Card(title: "Agent tools", component: "roles") {
            Text("Drag a Studio tool to a specialist to enable it. Drag an enabled tool back here to remove it. Changes apply to future agent runs.")
                .font(.caption).foregroundStyle(Theme.muted)
            FlowLayout(spacing: 6) {
                ForEach(catalog, id: \.self) { tool in
                    ToolChip(tool: tool, enabled: false, description: tools["descriptions"][tool].s)
                }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(poolTarget ? Theme.accent.opacity(0.18) : Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
            .dropDestination(for: String.self) { values, _ in
                for value in values { disable(value) }
                return !values.isEmpty
            } isTargeted: { poolTarget = $0 }

            ForEach(Array(roles.enumerated()), id: \.offset) { _, role in
                let available = Set(role["available"].strings), enabled = role["tools"].strings
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(label(role["specialist"].s)).font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
                        Text(role["role"].s).font(.caption).foregroundStyle(Theme.muted)
                    }
                    FlowLayout(spacing: 6) {
                        ForEach(enabled, id: \.self) { ToolChip(tool: $0, enabled: true, sourceRole: role["role"].s,
                                                               description: tools["descriptions"][$0].s) }
                    }
                    .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raised.opacity(0.55)))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                    .dropDestination(for: String.self) { values, _ in
                        let accepted = values.map(toolName).filter { available.contains($0) }
                        accepted.forEach { set(role["role"].s, $0, true) }
                        return !accepted.isEmpty
                    }
                }
            }
        }
    }

    func set(_ role: String, _ tool: String, _ enabled: Bool) {
        store.act { AppState.change("\(enabled ? "Enabled" : "Removed") \(tool) for \(role)") { try MCPServer.setTool(role, tool, enabled: enabled) } }
    }
    func toolName(_ value: String) -> String { value.split(separator: "|", maxSplits: 1).last.map(String.init) ?? value }
    func disable(_ value: String) {
        let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
        if parts.count == 2 { set(parts[0], parts[1], false) }
    }
    func label(_ value: String) -> String { value.replacingOccurrences(of: "_", with: " ").capitalized }
}

struct ToolChip: View {
    let tool: String, enabled: Bool
    var sourceRole: String? = nil
    var description = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(tool).font(.caption.monospaced().weight(.semibold)).foregroundStyle(enabled ? Theme.text : Theme.muted)
            Text(description.isEmpty ? "No description available." : description)
                .font(.caption2).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
            .padding(8).frame(width: 220, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(enabled ? Theme.accent.opacity(0.20) : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(enabled ? Theme.accent.opacity(0.7) : Theme.line))
            .draggable(sourceRole.map { "\($0)|\(tool)" } ?? tool)
            .help(description.isEmpty ? tool : description)
    }
}

/// One provider at a time (dropdown): x = model (weakest → strongest), y = effort. Drag a specialist's name onto a cell to pin it there;
/// solid chip = pinned here, outlined = inherited. Right-click a chip to reset it.
struct SpecialistTuner: View {
    @EnvironmentObject var store: Store
    let m: JSON, scope: Scope
    @State private var prov = ""
    @State private var newModel = ""
    struct Spot { let name: String, provider: String, model: String, effort: String, pinned: Bool }

    var body: some View {
        let specs = m["specialists"].arr.map { $0["name"].s }, spots = specs.map(spot)
        let providers = m["providers"].arr, cur = prov.isEmpty ? (providers.first?["name"].s ?? "") : prov
        let p = providers.first { $0["name"].s == cur } ?? [:]
        let chip = { (i: Int) -> GraphChip in let sp = spots[i]
            return GraphChip(name: sp.name, label: label(sp.name), pinned: sp.pinned, color: dotColor(i), tier: m["specialists"].arr[i]["tier"].s) }
        Card {
            HStack {
                Picker("Provider", selection: Binding(get: { cur }, set: { prov = $0 })) {
                    ForEach(providers.map { $0["name"].s }, id: \.self) { Text($0.capitalized).tag($0) }
                }.fixedSize()
                Spacer()
                Text("Drag a name onto a cell: right = stronger model, up = more effort. Solid = pinned here; right-click to reset.")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            ProviderGraph(models: ModelVersions.ordered(p["models"].strings), efforts: p["efforts"].strings,
                          chips: spots.indices.filter { spots[$0].provider == cur }.map { (spots[$0].model, spots[$0].effort, chip($0)) },
                          drop: { n, mo, e in set(n, cur, mo, e) }, reset: { set($0, "", "", "") })
            HStack {
                TextField("Add a model version for \(cur.capitalized), e.g. a newer release", text: $newModel).textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                Button("Add") { let mo = newModel.trimmingCharacters(in: .whitespaces); guard !mo.isEmpty else { return }; newModel = ""
                    store.act { AppState.change("\(cur) model \(mo) added") { try Models.add(cur, mo) } } }.disabled(newModel.isEmpty)
            }
            let others = spots.indices.filter { spots[$0].provider != cur }
            if !others.isEmpty {
                Text("On other providers (drag in to move)").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                FlowRow(others.map { i in AnyView(chip(i).contextMenu { if spots[i].pinned { Button("Reset: inherit here") { set(spots[i].name, "", "", "") } } }
                    .help("\(spots[i].provider) · \(short(spots[i].model, spots[i].provider)) · \(spots[i].effort)")) })
            }
        }
    }

    func dotColor(_ i: Int) -> Color { Color(hue: (Double(i) * 0.618033).truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.85) }

    /// Where a specialist effectively runs at this scope, and whether that is pinned here.
    func spot(_ name: String) -> Spot {
        let s = m["specialists"].arr.first { $0["name"].s == name } ?? [:], tier = s["tier"].s
        let here = scope.key.isEmpty ? s : m["scoped"][scope.key][name]
        func pick(_ k: String) -> String { let v = here[k].s; return v.isEmpty ? (inherited(name, k) ?? "") : v }
        let providers = m["providers"].arr
        var prov = pick("provider")
        if prov.isEmpty { prov = providers.first?["name"].s ?? "" }
        let info = providers.first { $0["name"].s == prov }
        var model = pick("model")
        if model.isEmpty || !(info?["models"].strings.contains(model) ?? false) { model = info?["tiers"][tier].s ?? "" }
        var effort = pick("effort")
        if effort.isEmpty { effort = m["effort"][tier].s }
        let pinned = !(here["provider"].s.isEmpty && here["model"].s.isEmpty && here["effort"].s.isEmpty)
        return Spot(name: name, provider: prov, model: model, effort: effort, pinned: pinned)
    }

    func set(_ name: String, _ p: String, _ mo: String, _ e: String) {
        let sc = scope, what = p.isEmpty ? "reset" : "set to \(p) \(mo) at \(e) effort"
        store.act { AppState.change("\(label(name)) \(what)") { try Models.setSpecialist(name, provider: p, model: mo, effort: e, app: sc.app, os: sc.os) } }
    }

    func inherited(_ name: String, _ k: String) -> String? {
        let sc = m["scoped"], global = m["specialists"].arr.first { $0["name"].s == name } ?? [:]
        var levels: [JSON] = []
        if !scope.app.isEmpty && !scope.os.isEmpty {
            levels += [sc[Models.scope(app: scope.app, os: nil)][name], sc[Models.scope(app: nil, os: scope.os)][name]]
        }
        if !scope.key.isEmpty { levels.append(global) }
        return levels.lazy.compactMap { $0[k].str }.first { !$0.isEmpty }
    }

    func label(_ n: String) -> String { n.replacingOccurrences(of: "_", with: " ").capitalized }
    func short(_ model: String, _ prov: String) -> String {
        shortModel(model, m["providers"].arr.first { $0["name"].s == prov }?["models"].strings ?? [])
    }
}
