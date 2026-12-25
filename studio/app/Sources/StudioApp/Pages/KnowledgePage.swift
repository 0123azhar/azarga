// Knowledge screen: semantic search, the index, owner preferences, lessons. Data and changes come from StudioCore.Knowledge.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

/// Passages found by a search: title line, similarity when ranked by meaning, then the text.
struct PassageList: View {
    let hits: [JSON]
    /// For reading, not for judging the search: no similarity, no passage that is only a heading.
    var plain = false
    private func text(_ h: JSON) -> String {
        h["text"].s.components(separatedBy: "\n").dropFirst().filter { !plain || !$0.hasPrefix("#") }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var body: some View {
        ForEach(Array(hits.filter { !plain || !text($0).isEmpty }.enumerated()), id: \.offset) { _, h in
            let parts = h["text"].s.components(separatedBy: "\n")
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(verbatim: (parts.first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]"))).font(.callout.weight(.medium)).foregroundStyle(Theme.text)
                    Spacer()
                    if !plain, let sim = h["similarity"].optDbl { Chip(text: String(format: "similarity %.2f", sim), color: Theme.accent) }
                    if h["stale"].truthy { Chip(text: "stale", color: Theme.warn) }
                }
                MarkdownText(text: text(h)).font(.callout).foregroundStyle(Theme.muted)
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

/// Lessons the studio learned from fixed failures; they are added (within a small budget) to later build, debug and QA prompts.
struct LessonsCard: View {
    @EnvironmentObject var store: Store
    @State private var items: [JSON] = []
    @State private var open = false
    var body: some View {
        Card(component: "lessons") {
            HStack {
                Text("Lessons learned").font(.headline).foregroundStyle(Theme.text)
                Spacer()
                Text(verbatim: "\(items.count) active").font(.callout).foregroundStyle(Theme.muted)
                if !items.isEmpty { Button(open ? "Hide" : "Show") { open.toggle() }.buttonStyle(.plain).foregroundStyle(Theme.accent) }
            }
            Text("Saved when a check failed and a debug round then fixed it. The most relevant go into later plan, build, debug and QA prompts. Every first-try check result scores the lessons that were used: proven ones rank first, live longer and are shared with every app; ones that never help are retired.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            if open {
                ForEach(Array(items.enumerated()), id: \.offset) { _, l in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "\(l["project"].s) · \(fmtTime(l["saved"].optDbl, "d MMM"))\(l["expires"].optDbl.map { " · expires " + fmtTime($0, "d MMM") } ?? "")\(l["used"].int > 0 ? " · helped \(l["helped"].int) of \(l["used"].int) uses" : "")")
                                .font(.caption).foregroundStyle(Theme.muted)
                            Text(verbatim: l["text"].s).font(.callout).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                        Spacer()
                        Button("Forget") { let id = l["id"].int; store.act({ AppState.change("lesson \(id) forgotten") { try Lessons.forget(id) } }) { _ in load() } }
                            .help("Stop adding this lesson to prompts")
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .onAppear(perform: load)
    }
    func load() { items = (try? Lessons.list()) ?? [] }
}
