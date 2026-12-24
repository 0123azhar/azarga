// Knowledge screen (semantic search, the index, owner preferences, lessons) and Guide screen (every capability, searchable).
// Data and changes come from StudioCore.Knowledge and StudioCore.Guide.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

/// Passages found by a search: title line, similarity when ranked by meaning, then the text.
struct PassageList: View {
    let hits: [JSON]
    var body: some View {
        ForEach(Array(hits.enumerated()), id: \.offset) { _, h in
            let parts = h["text"].s.components(separatedBy: "\n")
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(verbatim: (parts.first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]"))).font(.callout.weight(.medium)).foregroundStyle(Theme.text)
                    Spacer()
                    if let sim = h["similarity"].optDbl { Chip(text: String(format: "similarity %.2f", sim), color: Theme.accent) }
                    if h["stale"].truthy { Chip(text: "stale", color: Theme.warn) }
                }
                Text(verbatim: parts.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)).font(.callout).foregroundStyle(Theme.muted)
                    .lineLimit(10).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raised))
        }
    }
}

struct KnowledgePage: View {
    @EnvironmentObject var store: Store
    @State private var k: JSON = [:]
    @State private var cut = 0.6
    @State private var installing = false
    @State private var scope = Guide.scope
    @State private var query = ""
    @State private var hits: [JSON] = []
    @State private var searched = false
    @State private var prefApp = ""
    @State private var prefKey = ""
    @State private var prefValue = ""

    var apps: [JSON] { store.state["apps"].arr }
    func scopeName(_ s: String) -> String {
        if s == "shared" { return "Shared sources" }
        if s == Guide.scope { return "Studio guide" }
        let slug = String(s.dropFirst("project:".count))
        return apps.first { $0["slug"].s == slug }?["name"].s ?? slug
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Knowledge").font(.system(size: 26, weight: .medium)).foregroundStyle(Theme.text)
            Text("What the specialists can look up and what they are always told: indexed project knowledge, your standing preferences and lessons from fixed failures.")
                .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            semantic
            index
            trySearch
            preferences
            Card { ReliabilitySettings() }
            LessonsCard()
        }
        .onAppear(perform: load)
    }

    var semantic: some View {
        Card(component: "embedder") {
            let installed = k["installed"].truthy, on = k["enabled"].truthy
            HStack {
                Text("Semantic search").font(.headline).foregroundStyle(Theme.text)
                Spacer()
                Chip(text: !installed ? "Keyword only · no model" : on ? "On · \(k["model"].s)" : "Off · keyword only", color: installed && on ? Theme.good : Theme.warn)
            }
            Text("Keyword search always runs. With the embedding model, passages are also ranked by meaning and the two rankings are fused, so a question finds text that uses different words.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Setting(label: "Rank by meaning") {
                Toggle("Rank by meaning", isOn: Binding(get: { on }, set: { v in
                    store.act({ AppState.change("Semantic search switched \(v ? "on" : "off")") { try Knowledge.setSemantic(v) } }) { _ in load() }
                })).labelsHidden().toggleStyle(.switch).disabled(!installed)
            }
            Setting(label: "Similarity cut-off") {
                Slider(value: $cut, in: 0.3...0.9, step: 0.01).frame(width: 220)
                    .accessibilityLabel("Similarity cut-off").accessibilityValue(String(format: "%.2f", cut))
                Text(verbatim: String(format: "%.2f", cut)).font(.callout.monospacedDigit()).foregroundStyle(Theme.text).frame(width: 36)
                Button("Save") {
                    let v = cut
                    store.act({ AppState.change("Similarity cut-off set to \(String(format: "%.2f", v))") { try Knowledge.setMinSimilarity(v) } }) { _ in load() }
                }
                .disabled(abs(cut - k["min_similarity"].dbl) < 0.005)
            }
            Text("Passages less similar to the question than this are ignored. With the bundled model, unrelated questions score about 0.51–0.57 and related ones 0.64 or more.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                if !installed {
                    Button(installing ? "Installing…" : "Install model") { install() }.disabled(installing)
                        .help("Downloads bge-small-en-v1.5 (MIT) and converts it to Core ML in \(k["install_dir"].s). About 64 MB; takes a few minutes.")
                }
                Button("Re-index now") {
                    store.act({
                        let r = try Rag.refresh(), left = r.obj.filter { $0.value["skipped"].truthy }.sorted { $0.key < $1.key }
                        return ["ok": .bool(left.isEmpty), "message": J("Index refreshed" + (r["semantic"]["embedded"].int > 0 ? ", \(r["semantic"]["embedded"].int) passages embedded." : ".")
                            + left.map { " \(scopeName($0.key)) keeps the index it has: \($0.value["skipped"].s)" }.joined())]
                    }) { _ in load() }
                }
                .help("Re-read every app's files and the guide now, and embed passages that have no vector yet. An app is also indexed whenever work on it starts")
                Spacer()
                if installed { Text(verbatim: k["dir"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
            }
        }
    }

    var index: some View {
        Card(title: "Index", component: "rag") {
            if k["index"].arr.isEmpty { Text("Nothing indexed yet. An app is indexed when work on it starts.").font(.callout).foregroundStyle(Theme.muted) }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    ForEach(["Scope", "Documents", "Passages", "With vector"], id: \.self) { Text($0).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted) }
                }
                ForEach(Array(k["index"].arr.enumerated()), id: \.offset) { _, r in
                    GridRow {
                        Text(verbatim: scopeName(r["scope"].s)).foregroundStyle(Theme.text)
                        Text(verbatim: "\(r["docs"].int)" + (r["stale"].int > 0 ? " (\(r["stale"].int) stale)" : ""))
                        Text(verbatim: "\(r["passages"].int)")
                        Text(verbatim: "\(r["vectors"].int)").foregroundStyle(r["vectors"].int < r["passages"].int && k["model"].s != "" ? Theme.warn : Theme.muted)
                    }
                    .font(.callout.monospacedDigit()).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    var trySearch: some View {
        Card(title: "Try a search", component: "rag") {
            HStack {
                Picker("Search in", selection: $scope) {
                    Text("Studio guide").tag(Guide.scope)
                    Text("Shared sources").tag("shared")
                    ForEach(Array(apps.enumerated()), id: \.offset) { _, a in Text(a["name"].s).tag("project:" + a["slug"].s) }
                }
                .labelsHidden().fixedSize()
                TextField("Ask what a specialist would ask", text: $query).textFieldStyle(.roundedBorder).onSubmit(search)
                Button("Search", action: search).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if searched, hits.isEmpty { Text("Nothing in this scope answers that.").font(.callout).foregroundStyle(Theme.muted) }
            PassageList(hits: hits)
        }
    }

    var preferences: some View {
        Card(component: "knowledge") {
            HStack {
                Text("Owner preferences").font(.headline).foregroundStyle(Theme.text)
                Spacer()
                Text(verbatim: "\(k["prefs"].arr.count) saved").font(.callout).foregroundStyle(Theme.muted)
            }
            Text("Standing choices added to every specialist prompt. An app's own value for a key wins over the one for every app.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(k["prefs"].arr.enumerated()), id: \.offset) { _, p in
                HStack(alignment: .top) {
                    Chip(text: p["project"].s.isEmpty ? "Every app" : scopeName("project:" + p["project"].s), color: p["project"].s.isEmpty ? Theme.muted : Theme.accent)
                    Text(verbatim: p["key"].s).font(.callout.weight(.medium)).foregroundStyle(Theme.text)
                    Text(verbatim: p["value"].s).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Spacer()
                    Button("Edit") { prefApp = p["project"].s; prefKey = p["key"].s; prefValue = p["value"].s }
                    Button("Remove") { savePref(p["project"].s, p["key"].s, "") }
                }
            }
            HStack {
                Picker("Preference for", selection: $prefApp) {
                    Text("Every app").tag("")
                    ForEach(Array(apps.enumerated()), id: \.offset) { _, a in Text(a["name"].s).tag(a["slug"].s) }
                }
                .labelsHidden().fixedSize()
                TextField("Name, e.g. code style", text: $prefKey).textFieldStyle(.roundedBorder).frame(width: 190)
                TextField("What you want, in one sentence", text: $prefValue).textFieldStyle(.roundedBorder).onSubmit { savePref(prefApp, prefKey, prefValue) }
                Button("Save") { savePref(prefApp, prefKey, prefValue) }
                    .disabled(prefKey.trimmingCharacters(in: .whitespaces).isEmpty || prefValue.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    func load() {
        DispatchQueue.global(qos: .userInitiated).async {
            let s = Knowledge.state()
            DispatchQueue.main.async { k = s; cut = s["min_similarity"].dbl }
        }
    }

    func search() {
        let q = query.trimmingCharacters(in: .whitespaces), sc = scope
        guard !q.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let r = (try? sc == Guide.scope ? Guide.search(q, k: 5) : Rag.search(sc, q, k: 5, includeShared: false)) ?? []
            DispatchQueue.main.async { hits = r; searched = true }
        }
    }

    func savePref(_ app: String, _ key: String, _ value: String) {
        store.act({ AppState.change(value.isEmpty ? "Preference \(key) removed" : "Preference \(key) saved") { try Prefs.set(app, key, value) } }) { r in
            if r["ok"].truthy, !value.isEmpty { prefKey = ""; prefValue = "" }
            load()
        }
    }

    /// Run embed_model.sh from the toolkit repo, then embed what is already indexed.
    func install() {
        installing = true
        DispatchQueue.global(qos: .utility).async {
            let repo = ((Config.toolkit() as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            let r = Sh.run(["/bin/bash", Files.join(repo, "studio", "app", "embed_model.sh")], timeout: 3600)
            if r.code == 0 { _ = try? Rag.refresh() }
            let last = (r.out + r.err).split(separator: "\n").last.map(String.init) ?? ""
            DispatchQueue.main.async {
                installing = false
                store.say(r.code == 0 ? "Embedding model installed and the index embedded." : "Could not install the embedding model: \(last)", failed: r.code != 0)
                load()
            }
        }
    }
}

struct GuidePage: View {
    @EnvironmentObject var store: Store
    let open: (String) -> Void
    @State private var g: JSON = [:]
    @State private var query = ""
    @State private var hits: [JSON] = []
    @State private var searched = false
    @State private var expanded: Set<String> = []

    var body: some View {
        let caps = g["capabilities"].arr, sync = g["sync"]
        var areas: [String] = []
        for c in caps where !areas.contains(c["area"].s) { areas.append(c["area"].s) }
        return VStack(alignment: .leading, spacing: 14) {
            Text("Guide").font(.system(size: 26, weight: .medium)).foregroundStyle(Theme.text)
            Text("Everything the studio can do, where to find it, and the command or owner tool behind it. The Studio agent and remote clients read the same guide.")
                .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Card {
                HStack {
                    TextField("Ask how to do something", text: $query).textFieldStyle(.roundedBorder).onSubmit(search)
                    Button("Search", action: search).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                    if searched { Button("Clear") { query = ""; hits = []; searched = false } }
                }
                if searched, hits.isEmpty { Text("Nothing in the guide answers that.").font(.callout).foregroundStyle(Theme.muted) }
                PassageList(hits: hits)
                HStack(spacing: 8) {
                    let drift = g["missing"].arr.count + g["unknown"].arr.count
                    Chip(text: g.obj.isEmpty ? "Checking…" : drift == 0 ? "In sync with this version" : "\(drift) not in the guide", color: drift == 0 ? Theme.good : Theme.warn)
                    Text(verbatim: "\(caps.count) capabilities · \(g["manuals"].arr.count) manuals · \(sync["passages"].int) passages indexed"
                        + (sync["at"].dbl > 0 ? " · indexed \(fmtTime(sync["at"].optDbl, "d MMM HH:mm"))" : ""))
                        .font(.caption).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Re-index") {
                        store.act({
                            let r = try Guide.sync(force: true)
                            return ["ok": true, "message": J("Guide re-indexed: \(r["documents"].int) documents, \(r["passages"].int) passages.")]
                        }) { _ in load() }
                    }
                    .help("The guide is checked and re-indexed by itself whenever it changes; this forces it")
                }
                if !g["missing"].arr.isEmpty {
                    Text(verbatim: "Not described yet: " + g["missing"].strings.joined(separator: ", ")).font(.caption).foregroundStyle(Theme.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(areas, id: \.self) { area in
                Text(area).font(.headline).foregroundStyle(Theme.muted).padding(.top, 4)
                ForEach(Array(caps.filter { $0["area"].s == area }.enumerated()), id: \.offset) { _, c in capability(c) }
            }
        }
        .onAppear(perform: load)
    }

    func capability(_ c: JSON) -> some View {
        let id = c["id"].s, isOpen = expanded.contains(id)
        let count = c["commands"].arr.count + c["tools"].arr.count + c["bridges"].arr.reduce(0) { $0 + $1["tools"].arr.count }
        return Card {
            HStack {
                Text(verbatim: c["title"].s).font(.headline).foregroundStyle(Theme.text)
                if !c["status"].s.isEmpty { Chip(text: c["status"].s, color: Theme.accent) }
                Spacer()
                Button(isOpen ? "Hide" : "\(count) commands and tools") { if isOpen { expanded.remove(id) } else { expanded.insert(id) } }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent)
                if c["page"].s != "guide" {
                    Button("Open") { open(c["page"].s) }.help("Go to \(Guide.pages[c["page"].s] ?? "Home")")
                }
            }
            Text(verbatim: c["what"].s).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            if isOpen {
                ForEach(Array(c["commands"].arr.enumerated()), id: \.offset) { _, cmd in
                    entry(code: cmd["line"].s, help: cmd["help"].s, copy: cmd["line"].s)
                }
                ForEach(Array(c["tools"].arr.enumerated()), id: \.offset) { _, t in
                    entry(code: "\(t["name"].s)(\(t["params"].s))", help: t["help"].s, copy: t["name"].s, tool: true)
                }
                ForEach(Array(c["bridges"].arr.enumerated()), id: \.offset) { _, b in
                    Text(verbatim: "\(b["name"].s) tools, as far as its server has them: " + b["tools"].strings.joined(separator: ", ")).font(.caption).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
    }

    func entry(code: String, help: String, copy: String, tool: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Chip(text: tool ? "tool" : "command", color: tool ? Theme.good : Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: code).font(.system(.callout, design: .monospaced)).foregroundStyle(Theme.text).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: help).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button { copyText(copy) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).foregroundStyle(Theme.muted).help("Copy")
        }
        .padding(.vertical, 2)
    }

    func load() {
        DispatchQueue.global(qos: .userInitiated).async {
            let s = Guide.state()
            DispatchQueue.main.async { g = s }
        }
    }

    func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let r = (try? Guide.search(q, k: 5)) ?? []
            DispatchQueue.main.async { hits = r; searched = true }
        }
    }
}
