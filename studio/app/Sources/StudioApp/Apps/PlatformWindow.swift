// One platform of an app: its tile, and its window with the interactive flow chart.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct PlatformRef: Codable, Hashable { var slug: String, family: String }

/// A platform on the app page: icon, progress, summary. Click opens that OS's window.
struct PlatformTile: View {
    let p: JSON
    let open: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: osIcon(p["family"].s)).font(.title2).foregroundStyle(Theme.accent)
                    Text(p["name"].s).font(.headline).foregroundStyle(Theme.text)
                    Spacer()
                    Image(systemName: "arrow.up.forward.app").foregroundStyle(hover ? Theme.accent : Theme.muted)
                }
                ProgressView(value: Double(p["pct"].int), total: 100).tint(Color.result(p["state"].s))
                    .accessibilityHidden(true)                       // VoiceOver would announce the whole button as a progress bar
                Text("Checks: " + p["summary"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.leading)
                Text("Work: " + p["work"].s).font(.caption).foregroundStyle(p["open"].int > 0 ? Theme.text : Theme.muted).lineLimit(2).multilineTextAlignment(.leading)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14).fill(hover ? Theme.raised : Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(hover ? Theme.accent.opacity(0.5) : Theme.line))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Open the \(p["name"].s) window")
    }
}

/// One node in the flow chart.
struct FlowNode: Identifiable, Equatable {
    let id: String, lane: Int, title: String, state: String, detail: String, when: String
    var code: JSON = .null
    var work = 0
    var key = ""
    var loop = false        // the Fix step: drawn under the row with arrows back into it
    var word = ""
}

/// The window for one OS of one app: a Work items tab and a Checks tab, each a clickable flow chart, plus an inspector and actions.
struct PlatformWindow: View {
    @EnvironmentObject var store: Store
    let ref: PlatformRef
    @State private var selected: String?
    @State private var zoom = 1.0
    @State private var pinched: Double?                     // the zoom that a pinch started from
    @State private var hover: String?
    @State private var tab = "work"
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let app = store.state["apps"].arr.first { $0["slug"].s == ref.slug } ?? .null
        let p = app["platforms"].arr.first { $0["family"].s == ref.family } ?? .null
        let nodes = flow(app, p)
        let sel = nodes.first { $0.id == selected }
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: osIcon(ref.family)).font(.system(size: 28)).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(app["name"].s) · \(p["name"].str ?? ref.family)").font(.title2.weight(.medium)).foregroundStyle(Theme.text)
                    Text(p["summary"].s).font(.callout).foregroundStyle(Theme.muted)
                }
                Spacer()
                Picker("Show", selection: $tab) {
                    Text("Work items").tag("work")
                    Text("Checks").tag("checks")
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .onChange(of: tab) { selected = nil }
                Spacer()
                Gauge(value: Double(p["pct"].int), in: 0...100) { EmptyView() } currentValueLabel: { Text("\(p["pct"].int)%") }
                    .gaugeStyle(.accessoryCircularCapacity).tint(Color.result(p["state"].s))
                HStack(spacing: 4) {
                    Button { magnify(zoom - 0.15) } label: { Image(systemName: "minus.magnifyingglass") }.help("Zoom out").accessibilityLabel("Zoom out")
                    Button { zoom = 1 } label: { Text("\(Int((zoom * 100).rounded()))%").monospacedDigit().frame(width: 40) }.help("Back to 100%")
                    Button { magnify(zoom + 0.15) } label: { Image(systemName: "plus.magnifyingglass") }.help("Zoom in").accessibilityLabel("Zoom in")
                }
                .buttonStyle(.plain).foregroundStyle(Theme.muted)
            }
            .padding(18)
            Divider().overlay(Theme.line)
            NoticeBar()

            if store.state["apps"].isNull {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if app.isNull || p.isNull {
                Text("This OS is no longer built for this app.").foregroundStyle(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    Group {
                        if tab == "work" { workLanes(app, nodes) } else { lane("Checks on \(p["name"].s)", nodes.filter { $0.lane == 1 }) }
                    }
                    .padding(24)
                    .scaleEffect(zoom, anchor: .topLeading)
                    .frame(minWidth: 0, alignment: .topLeading)
                }
                .id(tab)                                    // each tab opens at its beginning
                .background(dots)
                .gesture(MagnifyGesture().onChanged { pinch in
                    let from = pinched ?? zoom
                    pinched = from
                    magnify(from * pinch.magnification)
                }.onEnded { _ in pinched = nil })
                Divider().overlay(Theme.line)
                inspector(sel, app: app, p: p).frame(height: 150)
            }
        }
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .frame(minWidth: 760, minHeight: 460)
        .navigationTitle("\(app["name"].s) · \(p["name"].str ?? ref.family)")
    }

    func magnify(_ to: Double) { zoom = min(1.8, max(0.6, to)) }

    static let closed = ["done", "cancelled"]

    /// Work items for this OS, one lane each: the current one, then waiting ones in the order they start, then the last 3 finished.
    func lanes(_ app: JSON) -> [JSON] {
        let all = app["work"].arr.filter { $0["os"].s.isEmpty || $0["os"].s == ref.family }
        let open = all.filter { !Self.closed.contains($0["state"].s) }.sorted { a, b in
            if a["current"].truthy != b["current"].truthy { return a["current"].truthy }
            return a["priority"].int != b["priority"].int ? a["priority"].int > b["priority"].int : a["id"].int < b["id"].int
        }
        return open + all.filter { Self.closed.contains($0["state"].s) }.prefix(3)
    }

    /// Workflow steps of each work item (its own lane, so one item never looks like another restarting), then this OS's checks.
    func flow(_ app: JSON, _ p: JSON) -> [FlowNode] {
        let stages = lanes(app).flatMap { w -> [FlowNode] in
            let id = w["id"].int, head = "#\(id) \(w["title"].s.cut(120))"
            let fix = w["loop"], fixing = ["cur", "cur stuck", "cancelled"].contains(fix["state"].s)
            let loop = fix.isNull || (fix["state"].s == "none" && Self.closed.contains(w["state"].s)) ? [] :     // a finished item that never needed a fix has no cycle to show
                [FlowNode(id: "w\(id)-fix", lane: 0, title: fix["label"].s, state: fix["state"].s,
                          detail: [head, fix["note"].s, fix["state"].s == "cur stuck" ? w["blocker"].s : ""].filter { !$0.isEmpty }.joined(separator: "\n"),
                          when: fix["ran"].s, code: fix["code"], work: id, key: "debug", loop: true, word: fix["word"].s)]
            return loop + w["pipeline"].arr.enumerated().compactMap { i, s in
                var st = s["state"].s, word = s["word"].s
                if st == "skip" && !w["current"].truthy { return nil }           // skipped steps only clutter the other lanes
                if fixing && !["done", "skip"].contains(st) { st = "todo"; word = st }      // the item is in Fix; this step runs again after it
                let extra = st == "cur stuck" ? w["blocker"].s : st == "cur" && !w["wait"].s.isEmpty ? "Waiting for quota \(w["wait"].s)" : ""
                return FlowNode(id: "w\(id)-\(i)", lane: 0, title: s["label"].s, state: st,
                                detail: [head, s["note"].s, extra].filter { !$0.isEmpty }.joined(separator: "\n"), when: s["ran"].s, code: s["code"], work: id, key: s["code"]["key"].s, word: word)
            }
        }
        let checks = p["steps"].arr.enumerated().map { i, s in
            FlowNode(id: "c\(i)", lane: 1, title: s["label"].s, state: s["result"].s, detail: s["note"].s, when: s["when"].s, code: s["code"],
                     word: s["result"].s == "none" ? "not run" : s["result"].s)
        }
        return stages + checks
    }

    var dots: some View {
        Canvas { ctx, size in
            for x in stride(from: 0.0, to: size.width, by: 22) {
                for y in stride(from: 0.0, to: size.height, by: 22) {
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color(.white.opacity(0.07)))
                }
            }
        }
    }

    func lane(_ title: String, _ nodes: [FlowNode]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).kerning(1).foregroundStyle(Theme.muted)
            if nodes.isEmpty { Text("Nothing yet").foregroundStyle(Theme.muted) }
            row(nodes)
        }
    }

    static let nodeW = 150.0, nodeH = 98.0, gap = 34.0

    /// The steps left to right; the Fix step sits under Build and test with arrows into and out of it (the graph has a cycle).
    func row(_ all: [FlowNode]) -> some View {
        let nodes = all.filter { !$0.loop }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(nodes.enumerated()), id: \.element.id) { i, n in
                    if i > 0 { connector(from: nodes[i - 1], to: n) }
                    node(n)
                }
            }
            if let fix = all.first(where: { $0.loop }), let v = nodes.firstIndex(where: { $0.key == "verify" }) {
                fixLoop(fix, x: Double(v) * (Self.nodeW + Self.gap), qa: v + 1 < nodes.count && nodes[v + 1].key == "qa")
            }
        }
    }

    /// Fix under the row: Build and test → Fix when checks fail, Independent QA → Fix on findings, Fix → Build and test again.
    func fixLoop(_ fix: FlowNode, x: Double, qa: Bool) -> some View {
        let used = fix.state != "none", c = used ? Color.result(fix.state).opacity(0.8) : Theme.muted.opacity(0.6)
        let top = 30.0, left = x + 92, mid = top + Self.nodeH / 2, qx = x + Self.nodeW + Self.gap + 75
        return ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                var p = Path()
                func arrow(_ pts: [CGPoint]) {
                    p.addLines(pts)
                    let e = pts[pts.count - 1], f = pts[pts.count - 2], dx = (e.x - f.x).sign == .minus ? -1.0 : e.x == f.x ? 0 : 1, dy = (e.y - f.y).sign == .minus ? -1.0 : e.y == f.y ? 0 : 1
                    p.addLines([CGPoint(x: e.x - 6 * dx - 4 * dy, y: e.y - 6 * dy - 4 * dx), e, CGPoint(x: e.x - 6 * dx + 4 * dy, y: e.y - 6 * dy + 4 * dx)])
                }
                func label(_ t: String, _ at: CGPoint) { ctx.draw(Text(t).font(.caption2).foregroundStyle(Theme.muted), at: at, anchor: .leading) }
                arrow([CGPoint(x: x + 30, y: 0), CGPoint(x: x + 30, y: mid), CGPoint(x: left, y: mid)]); label("fails", CGPoint(x: x + 36, y: mid - 10))
                arrow([CGPoint(x: x + 120, y: top), CGPoint(x: x + 120, y: 1)]); label("test again", CGPoint(x: x + 128, y: top / 2))
                if qa {
                    arrow([CGPoint(x: qx, y: 0), CGPoint(x: qx, y: mid), CGPoint(x: left + Self.nodeW, y: mid)]); label("findings", CGPoint(x: qx + 6, y: mid - 10))
                }
                ctx.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: 2, lineJoin: .round, dash: used ? [] : [4, 4]))
            }
            node(fix).padding(.leading, left).padding(.top, top)
        }
        .frame(width: qx + 70, height: top + Self.nodeH, alignment: .topLeading)
    }

    /// One lane per work item: number, kind, title and state, then its own workflow steps. Finished items are dimmed.
    func workLanes(_ app: JSON, _ nodes: [FlowNode]) -> some View {
        let items = lanes(app)
        return VStack(alignment: .leading, spacing: 16) {
            Text("WORK ITEMS").font(.caption.weight(.semibold)).kerning(1).foregroundStyle(Theme.muted)
            ForEach(items.map { ($0["id"].int, $0) }, id: \.0) { id, w in
                let st = w["state"].s
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("#\(id)").monospacedDigit().foregroundStyle(Theme.muted)
                        Chip(text: w["kind"].s)
                        Text(w["title"].s).font(.callout.weight(.medium)).foregroundStyle(Theme.text).lineLimit(1)
                            .frame(maxWidth: 560, alignment: .leading).help(w["title"].s)
                        Chip(text: st.replacingOccurrences(of: "_", with: " "), color: Color.result(st == "running" ? "cur" : st))
                        if !w["when"].s.isEmpty { Text(w["when"].s).font(.caption2).foregroundStyle(Theme.muted) }
                    }
                    row(nodes.filter { $0.work == id })
                }
                .opacity(Self.closed.contains(st) ? 0.8 : 1)
            }
            // nudge when nothing is open: an empty next task, prefilled with the obvious one
            if !items.contains(where: { !Self.closed.contains($0["state"].s) }) { NextTaskCard(slug: ref.slug, family: ref.family) }
        }
    }

    func connector(from a: FlowNode, to b: FlowNode) -> some View {
        let done = ["done", "pass"].contains(a.state)
        return ZStack {
            Rectangle().fill(done ? Theme.good.opacity(0.6) : Theme.line).frame(width: Self.gap, height: 2)
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(done ? Theme.good : Theme.muted).offset(x: 12)
        }
        .frame(width: Self.gap, height: Self.nodeH)
    }

    func icon(_ st: String) -> String {
        switch st {
        case "done", "pass": return "checkmark.circle.fill"
        case "fail", "cur stuck": return "exclamationmark.triangle.fill"
        case "cur", "partial": return "circle.dotted.circle"
        case "cancelled": return "xmark.circle"
        case "skip": return "minus.circle"
        default: return "circle"
        }
    }

    func node(_ n: FlowNode) -> some View {
        let on = selected == n.id, hv = hover == n.id, c = Color.result(n.state)
        return Button { selected = on ? nil : n.id } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: icon(n.state)).foregroundStyle(c)
                        .symbolEffect(.pulse, isActive: n.word == "now")
                    Text(n.word)
                        .font(.caption2.weight(.semibold)).foregroundStyle(c)
                }
                Text(n.title).font(.callout.weight(.medium)).foregroundStyle(n.state == "skip" ? Theme.muted : Theme.text)
                    .lineLimit(2).multilineTextAlignment(.leading).frame(width: 130, alignment: .leading)
                if !n.when.isEmpty { Text(n.when).font(.caption2).foregroundStyle(Theme.muted) }
            }
            .padding(10)
            .frame(width: Self.nodeW, height: Self.nodeH, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(on ? c.opacity(0.18) : hv ? Theme.raised : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? c : hv ? c.opacity(0.6) : Theme.line, lineWidth: on ? 2 : 1))
            .scaleEffect(hv && !on ? 1.03 : 1)
            .animation(.easeOut(duration: 0.12), value: hv)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 ? n.id : (hover == n.id ? nil : hover) }
    }

    @ViewBuilder
    func inspector(_ n: FlowNode?, app: JSON, p: JSON) -> some View {
        let os = p["name"].s
        HStack(alignment: .top, spacing: 16) {
            if let n = n {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: icon(n.state)).foregroundStyle(Color.result(n.state))
                        Text(n.title).font(.headline).foregroundStyle(Theme.text)
                        Chip(text: n.lane == 0 ? "workflow" : "check", color: Theme.accent)
                    }
                    Text(n.detail.isEmpty ? "No details recorded yet." : n.detail).font(.callout).foregroundStyle(Theme.muted)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    if !n.code.isNull, n.state != "skip", n.state != "none", n.state != "todo" {
                        Button { openWindow(id: "code", value: CodeRef(slug: ref.slug, title: "\(app["name"].s) · \(n.title)", ref: n.code.dump())) }
                            label: { Label("View code", systemImage: "chevron.left.forwardslash.chevron.right") }.buttonStyle(Pill())
                    }
                    if n.lane == 1 {
                        if n.state == "fail" {
                            queue("fix", "Fix on \(os): \(n.title) failing — \(n.detail.prefix(140))", "Queue a fix", "wrench.and.screwdriver", primary: true, app)
                        }
                        queue("qa", "Re-check on \(os): \(n.title)", n.state == "none" ? "Run this check" : "Re-run check", "arrow.clockwise", primary: n.state == "none", app)
                    } else if n.state == "skip", let wid = n.code["work"].optInt, !n.code["key"].s.isEmpty {
                        let key = "step-\(wid)-\(n.code["key"].s)"
                        Button { store.act(key: key) { AppState.runStep(wid, n.code["key"].s) } } label: { Label("Run this step", systemImage: "play.fill") }
                            .buttonStyle(Pill(primary: true)).disabled(store.busy.contains(key) || store.held.waits(wid))
                            .help("Runs \(n.title) and the steps after it again on work #\(wid), which keeps its history")
                    } else if n.state == "cur stuck" {
                        if Question.about(work: n.work, in: store.state) == nil {      // such as an app that is deactivated
                            Text("Needs your decision: see its app's page in the main window.").font(.caption).foregroundStyle(Theme.warn)
                        }
                        AnswerButton(work: n.work)
                    }
                }
            } else {
                Label("Click a step in the chart to see its details and actions. Pinch or use the zoom buttons; scroll to pan.", systemImage: "hand.tap")
                    .foregroundStyle(Theme.muted)
                Spacer()
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.rail)
    }

    /// The button that queues work for a check. Once queued, the work item takes its place until it is finished or removed: a second click
    /// would run the same agents again.
    @ViewBuilder
    func queue(_ kind: String, _ title: String, _ label: String, _ icon: String, primary: Bool, _ app: JSON) -> some View {
        let slug = app["slug"].s, os = ref.family, title = title.trimmed, key = "queue-\(slug)-\(title)"
        if let w = app["work"].arr.first(where: { $0["title"].s == title && !Self.closed.contains($0["state"].s) }) {
            Label("#\(w["id"].int) does this (\(w["state"].s.replacingOccurrences(of: "_", with: " ")))", systemImage: "clock")
                .font(.callout).foregroundStyle(Theme.muted).help(title)
        } else {
            Button { store.act(key: key) { AppState.enqueue(slug, kind, title, os: os) } } label: { Label(label, systemImage: icon) }
                .buttonStyle(Pill(primary: primary)).disabled(store.busy.contains(key))
        }
    }
}
