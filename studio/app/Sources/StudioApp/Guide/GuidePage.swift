// Guide: a question that is answered while it is typed, the way of an item through the studio, everything it can do, and the manuals.
// The content is from StudioCore.Guide; the Studio agent and remote apps read the same.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct GuidePage: View {
    @EnvironmentObject var store: Store
    let open: (String) -> Void
    @State private var g: JSON = [:]
    @State private var query = ""
    @State private var hits: [JSON] = []
    @State private var asked = ""
    @State private var expanded: Set<String> = []
    @FocusState private var typing: Bool
    private var caps: [JSON] { g["capabilities"].arr }
    private var question: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static let examples = ["When does my limit reset?", "Put an app on my iPhone", "Undo a change", "Something keeps failing", "Turn an issue into a pull request", "Get a push on my phone"]

    var body: some View {
        var areas: [String] = []
        for c in caps where !areas.contains(c["area"].s) { areas.append(c["area"].s) }
        return VStack(alignment: .leading, spacing: 24) {
            PageHeader(title: "Guide", about: "How the studio works, what it can do, and where to find it.") { EmptyView() }
            ask
            if question.isEmpty {
                if g.obj.isEmpty { ProgressView().frame(maxWidth: .infinity) } else {
                    PagePart("From an idea to a finished app", "The way of every item, with the numbers of your own work. Choose a step to see what the studio does there, and what you do.") {
                        GuidePath(path: g["path"]) { id in if let c = caps.first(where: { $0["id"].s == id }) { open(c["page"].s) } }
                    }
                    ForEach(areas, id: \.self) { area in PagePart(area, "") { ForEach(caps.filter { $0["area"].s == area }, id: \.["id"].s) { row($0) } } }
                    PagePart("Manuals", "The longer texts, for looking things up.") { ForEach(g["books"].arr, id: \.["file"].s) { ManualRow(book: $0) } }
                    state
                }
            } else { answers }
        }
        .onAppear { load(); if !store.opensWith.isEmpty { query = store.opensWith; store.opensWith = "" } }
        .task(id: question) { await search() }
    }

    // ------------------------------------------------------------ the question
    private var ask: some View {
        Card {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                TextField("What do you want to do?", text: $query).textFieldStyle(.plain).font(.title3).foregroundStyle(Theme.text).focused($typing).onExitCommand { query = "" }
                if !query.isEmpty { Button { query = ""; typing = true } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(Theme.muted).help("Clear").accessibilityLabel("Clear the question") }
            }.padding(.vertical, 2)
            if question.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(Self.examples, id: \.self) { e in
                        Button { query = e } label: { Text(e).font(.callout).foregroundStyle(Theme.muted).padding(.horizontal, 10).padding(.vertical, 5).background(Capsule().fill(Theme.raised)).contentShape(Capsule()) }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder private var answers: some View {
        let found = Guide.find(question), waiting = asked != question
        if !found.isEmpty { PagePart("Where to do it", "") { ForEach(found, id: \.self) { id in if let c = caps.first(where: { $0["id"].s == id }) { row(c) } } } }
        PagePart("What the guide and the manuals say", "") {
            if waiting && hits.isEmpty { ProgressView().controlSize(.small) }
            else if hits.isEmpty { Text("Nothing in them answers that.").font(.callout).foregroundStyle(Theme.muted) }
            PassageList(hits: hits, plain: true)
        }
        HStack(spacing: 10) {
            Text("Not what you need?").font(.callout).foregroundStyle(Theme.muted)
            Button { store.agentDraft = question; open("agent") } label: { Label("Take the question to the Studio agent", systemImage: "sparkles") }.buttonStyle(Pill()).help("Puts it into the agent's field. Nothing is sent before you press Return there")
        }
    }

    /// The passages come a moment after the last key: they need the index.
    private func search() async {
        let q = question
        guard q.count > 1 else { hits = []; asked = q; return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        let r = await offMain { (try? Guide.search(q, k: 4)) ?? [] }
        if !Task.isCancelled { hits = r; asked = q }
    }

    // ------------------------------------------------------------ what it can do
    private func row(_ c: JSON) -> some View {
        let id = c["id"].s, isOpen = expanded.contains(id), page = c["page"].s
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { withAnimation(.snappy(duration: 0.2)) { if isOpen { expanded.remove(id) } else { expanded.insert(id) } } } label: {
                    HStack(spacing: 12) {
                        Image(systemName: c["icon"].s).foregroundStyle(Theme.accent).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c["title"].s).font(.callout.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                            Text(c["line"].s).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if !c["status"].s.isEmpty { Text(c["status"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).frame(maxWidth: 200, alignment: .trailing) }
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).rotationEffect(.degrees(isOpen ? 90 : 0))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint(isOpen ? "Closes the details" : "Shows more about it, its commands and tools")
                Button("Open") { open(page) }.buttonStyle(Pill()).help("Go to \(Guide.pages[page] ?? "Home")").opacity(page == "guide" ? 0 : 1).disabled(page == "guide").accessibilityHidden(page == "guide")
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            if isOpen {
                Divider().overlay(Theme.line)
                VStack(alignment: .leading, spacing: 14) {
                    MarkdownText(text: c["what"].s).font(.callout).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    list("In a terminal", c["commands"].arr.map { ($0["line"].s, $0["help"].s, $0["line"].s) })
                    list("Tools of the Studio agent and of remote apps", c["tools"].arr.map { ("\($0["name"].s)(\($0["params"].s))", $0["help"].s, $0["name"].s) })
                    ForEach(c["bridges"].arr, id: \.["name"].s) { b in
                        Text(verbatim: "\(b["name"].s) tools, as far as its server has them: " + b["tools"].strings.joined(separator: ", ")).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }.padding(16)
            }
        }
        .modifier(LinkFrame(open: isOpen, bad: false))
    }

    @ViewBuilder private func list(_ title: String, _ entries: [(code: String, help: String, copy: String)]) -> some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                ForEach(entries, id: \.code) { e in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: e.code).font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.accent).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Text(verbatim: e.help).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button { copyText(e.copy) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).foregroundStyle(Theme.muted).help("Copy \(e.copy)").accessibilityLabel("Copy \(e.copy)")
                    }
                }
            }
        }
    }

    // ------------------------------------------------------------ its own state
    private var state: some View {
        let sync = g["sync"], drift = g["missing"].strings + g["unknown"].strings
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: drift.isEmpty ? "checkmark.circle" : "exclamationmark.triangle").foregroundStyle(drift.isEmpty ? Theme.good : Theme.warn)
            Text(drift.isEmpty ? "The guide fits this version of the studio. \(sync["passages"].int) passages can be searched\(sync["at"].dbl > 0 ? ", since \(Crew.when(sync["at"]))" : "")."
                : "The guide does not fit this version: \(drift.joined(separator: ", ")).").foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Read it in again") {
                store.act({
                    let r = try Guide.sync(force: true)
                    return ["ok": true, "message": J("The guide was read in again: \(r["documents"].int) documents, \(r["passages"].int) passages.")]
                }) { _ in load() }
            }.buttonStyle(.borderless).help("It is read in by itself whenever it changes; this does it now")
        }.font(.caption)
    }

    private func load() {
        DispatchQueue.global(qos: .userInitiated).async {
            let s = Guide.state()
            DispatchQueue.main.async { g = s }
        }
    }
}
