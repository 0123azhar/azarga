// Guide screen.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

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
