// The read-only SQL console and the logs.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct SQLPanel: View {
    @EnvironmentObject var store: Store
    @Binding var query: String
    let runs: Int
    @State private var cols: [String] = []
    @State private var rows: [[String]] = []
    @State private var more = false
    @State private var offset = 0
    @State private var error = ""
    @State private var tables: [JSON] = []
    @State private var busy = false
    static let page = 100
    static let examples: [(String, String)] = [
        ("Failures in 7 days by step and provider", "SELECT kind, name, provider, COUNT(*) AS n FROM spans WHERE ok=0 AND ended IS NOT NULL AND started>=unixepoch('now','-7 days') GROUP BY 1, 2, 3 ORDER BY n DESC"),
        ("Open failure records", "SELECT id, datetime(ts,'unixepoch','localtime') AS at, work_id, check_name, symptoms, next_action FROM failures WHERE state='open' ORDER BY id DESC"),
        ("Latest audit events", "SELECT seq, datetime(ts,'unixepoch','localtime') AS at, actor, event, work_id, data FROM audit ORDER BY seq DESC LIMIT 200"),
        ("Step runs", "SELECT id, work_id, node, role, provider, model, state, datetime(started,'unixepoch','localtime') AS at, ROUND(ended-started) AS secs FROM steps ORDER BY id DESC LIMIT 100"),
        ("Routing decisions", "SELECT work_id, node, specialist, provider, model, reason, outcome FROM routing ORDER BY id DESC LIMIT 100"),
        ("Tokens and cost per day", "SELECT date(started,'unixepoch','localtime') AS day, SUM(input) AS input, SUM(cached) AS cached, SUM(output) AS output, ROUND(SUM(cost_usd),2) AS cost FROM spans WHERE kind='agent' GROUP BY 1 ORDER BY 1 DESC LIMIT 30"),
        ("Spans still open", "SELECT id, work_id, kind, name, datetime(started,'unixepoch','localtime') AS since FROM spans WHERE ended IS NULL ORDER BY id DESC"),
    ]

    var body: some View {
        Card {
            HStack {
                Text("Read-only SQL").font(.headline).foregroundStyle(Theme.text)
                Spacer()
                Menu("Tables") {
                    ForEach(Array(tables.enumerated()), id: \.offset) { _, t in
                        Button("\(t["name"].s) (\(t["rows"].int))") { query = "SELECT * FROM \"\(t["name"].s)\" ORDER BY rowid DESC LIMIT 100"; run(0) }
                    }
                }
                .fixedSize()
                Menu("Examples") { ForEach(Self.examples, id: \.0) { e in Button(e.0) { query = e.1; run(0) } } }.fixedSize()
            }
            Text("One SELECT, WITH or read-only PRAGMA on a separate read-only connection: writes, settings and ATTACH are refused, it stops after 5 s, and secrets show as <redacted>. Times are Unix seconds: datetime(ts,'unixepoch','localtime').")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $query)
                .font(.callout.monospaced()).scrollContentBackground(.hidden).frame(minHeight: 64, maxHeight: 140)
                .padding(6).background(RoundedRectangle(cornerRadius: 10).fill(Theme.raised))
            HStack {
                Button { run(0) } label: { Label("Run", systemImage: "play.fill") }.buttonStyle(Pill(primary: true)).keyboardShortcut(.return, modifiers: .command)
                    .disabled(query.trimmed.isEmpty || busy).help("Run (⌘↩)")
                if busy { ProgressView().controlSize(.small) }
                if !rows.isEmpty { Text(verbatim: "rows \(offset + 1)–\(offset + rows.count)\(more ? "+" : "")").font(.callout).foregroundStyle(Theme.muted) }
                Spacer()
                if offset > 0 { Button("Previous") { run(max(0, offset - Self.page)) }.buttonStyle(Pill()) }
                if more { Button("Next \(Self.page)") { run(offset + rows.count) }.buttonStyle(Pill()) }
                Button { copyText(([cols] + rows).map { $0.joined(separator: "\t") }.joined(separator: "\n")) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(Pill()).disabled(rows.isEmpty).help("Copy the rows as tab-separated text")
            }
            if !error.isEmpty { Text(verbatim: error).foregroundStyle(Theme.bad).textSelection(.enabled) }
            if !cols.isEmpty { result }
        }
        .onAppear {
            store.fetch({ .array(try Diag.tables().map { ["name": J($0.name), "rows": J($0.rows)] }) }) { tables = $0.arr }
            run(0)
        }
        .onChange(of: runs) { run(0) }
    }

    var result: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow { ForEach(Array(cols.enumerated()), id: \.offset) { _, c in Text(verbatim: c).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted) } }
                Divider().overlay(Theme.line)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    GridRow {
                        ForEach(Array(r.enumerated()), id: \.offset) { _, v in
                            Text(verbatim: v).font(.caption.monospaced()).foregroundStyle(v == "NULL" ? Theme.muted : Theme.text)
                                .lineLimit(2).frame(maxWidth: 360, alignment: .leading).textSelection(.enabled).help(v.count > 60 ? v : "")
                        }
                    }
                }
            }
            .padding(.bottom, 6)
        }
    }

    func run(_ from: Int) {
        let q = query
        guard !q.trimmed.isEmpty else { return }
        busy = true
        store.fetch({
            let t = try Diag.table(q, offset: from, limit: Self.page, width: 2000)
            return ["cols": J(t.cols), "rows": .array(t.rows.map { J($0) }), "more": .bool(t.more)]
        }) { r in
            busy = false
            error = r["error"].s
            cols = r["cols"].strings; rows = r["rows"].arr.map(\.strings); more = r["more"].truthy; offset = from      // none after an error: the old ones answered another question
        }
    }
}

struct LogPanel: View {
    @EnvironmentObject var store: Store
    @Binding var file: String
    @State private var logs: [JSON] = []
    @State private var filter = ""
    @State private var lines: [JSON] = []
    @State private var info = ""
    @State private var error = ""

    var body: some View {
        Card {
            HStack {
                Picker("Log", selection: $file) {
                    if file.isEmpty { Text("Choose a log").tag("") }
                    if !file.isEmpty, !logs.contains(where: { $0["name"].s == file }) { Text(file).tag(file) }
                    ForEach(Array(logs.enumerated()), id: \.offset) { _, l in Text(verbatim: "\(l["name"].s) · \(l["kb"].int) KB · \(l["at"].s)").tag(l["name"].s) }
                }
                .fixedSize()
                Spacer()
                Button { load() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(Pill()).help("Reload").disabled(file.isEmpty)
                Button { if let p = try? Diag.logFile(file) { reveal(p) } } label: { Image(systemName: "folder") }
                    .buttonStyle(Pill()).help("Show the file in Finder (the file itself is not redacted)").disabled(file.isEmpty)
            }
            HStack {
                TextField("Filter: a regular expression, e.g. error|fail", text: $filter).textFieldStyle(.roundedBorder).onSubmit(load)
                Button("Errors") { filter = "error|fail|fatal|panic|exception|⚠"; load() }.buttonStyle(Pill())
                if !filter.isEmpty { Button("Clear") { filter = ""; load() }.buttonStyle(Pill()) }
            }
            if !error.isEmpty { Text(verbatim: error).foregroundStyle(Theme.bad) }
            if !info.isEmpty { Text(verbatim: info).font(.caption).foregroundStyle(Theme.muted) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                            HStack(alignment: .top, spacing: 10) {
                                Text(verbatim: "\(l["n"].int)").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 52, alignment: .trailing)
                                Text(verbatim: l["text"].s).font(.caption.monospaced()).foregroundStyle(Self.bad(l["text"].s) ? Theme.bad : Theme.text)
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .id(i)
                        }
                    }
                    .padding(8)
                }
                .frame(height: 440)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.bg.opacity(0.6)))
                .onChange(of: lines.count) { if let last = lines.indices.last { proxy.scrollTo(last, anchor: .bottom) } }
            }
        }
        .onAppear {
            store.fetch({ .array(Diag.logNames().map { ["name": J($0.name), "kb": J($0.bytes >> 10), "at": J(fmtTime($0.at, "MM-dd HH:mm"))] }) }) { logs = $0.arr }
            load()
        }
        .onChange(of: file) { load() }
    }

    static func bad(_ s: String) -> Bool {
        let l = s.lowercased()
        return l.contains("error") || l.contains("fail") || l.contains("fatal") || l.contains("⚠") || l.contains("✗")
    }

    func load() {
        let f = file, q = filter
        guard !f.isEmpty else { lines = []; info = ""; return }
        store.fetch({
            let r = try Diag.logLines(f, filter: q, last: 1000)
            return ["lines": .array(r.lines.map { ["n": J($0.n), "text": J($0.text)] }), "total": J(r.total), "matched": J(r.matched), "partial": .bool(r.partial)]
        }) { r in
            error = r["error"].s
            lines = r["lines"].arr
            let shown = lines.count, total = r["total"].int
            info = error.isEmpty ? (q.trimmed.isEmpty ? "the last \(shown) of \(total) lines" : "\(r["matched"].int) of \(total) lines match; the last \(shown) shown")
                + (r["partial"].truthy ? " (the log's last 8 MB)" : "") + "; secrets redacted" : ""
        }
    }
}
