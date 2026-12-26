// Where everything comes from: origin colours (Studio, SwilChain, game-studio plugin, outside tools), origin tags for pages, cards
// and the sidebar, and the Components page: a lane per origin, the dependency arrows between components, and the off switches.
// The data is StudioCore's Components catalogue.
import AppKit
import StudioCore
import SwiftUI

extension Component.Origin {
    var color: Color {
        switch self {
        case .plugin: return Theme.rgb(0xF6AE6B)
        case .studio: return Theme.rgb(0x8AB4F8)
        case .swilchain: return Theme.rgb(0xC58AF9)
        case .external: return Theme.rgb(0x78D9EC)
        }
    }
    var icon: String {
        switch self {
        case .plugin: return "puzzlepiece.extension.fill"
        case .studio: return "building.columns.fill"
        case .swilchain: return "link"
        case .external: return "shippingbox.fill"
        }
    }
}

/// Opens the Components page on one component (set by ContentView).
struct OpenComponentKey: EnvironmentKey { static let defaultValue: (String) -> Void = { _ in } }
extension EnvironmentValues {
    var openComponent: (String) -> Void { get { self[OpenComponentKey.self] } set { self[OpenComponentKey.self] = newValue } }
}

/// The owner's "Show origins" switch (toolbar and Components page).
enum Origins {
    static let key = "showOrigins"
    /// Until somebody has chosen: what a page is built from is of use to those who change the studio.
    static let atFirst = false
}

/// A component's origin tag: coloured capsule with origin icon, module and type. Click opens it on the Components page.
struct ComponentTag: View {
    let id: String
    var compact = false
    @Environment(\.openComponent) private var open
    var body: some View {
        if let c = Components.get(id) {
            let on = Components.isOn(id)
            Button { open(id) } label: {
                HStack(spacing: 4) {
                    Image(systemName: c.origin.icon).font(.caption2)
                    Text(compact ? c.name : "\(c.origin == .swilchain ? c.module : c.origin.label) · \(c.name)")
                        .strikethrough(!on)
                    if c.swappable && !compact { Image(systemName: "arrow.triangle.swap").font(.caption2) }
                    if !on { Text("OFF").font(.caption2.weight(.heavy)) }
                }
                .font(.caption.weight(.semibold)).lineLimit(1)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .foregroundStyle(on ? c.origin.color : Theme.muted)
                .background(Capsule().fill(c.origin.color.opacity(on ? 0.16 : 0.06)))
                .overlay(Capsule().stroke(c.origin.color.opacity(on ? 0.7 : 0.3), lineWidth: 1))
                .fixedSize()
            }
            .buttonStyle(.plain)
            .help("\(c.origin.label): \(c.module) — \(c.impl)\(c.swappable ? "; swappable through \(c.swapPoint)" : "")\(on ? "" : " (switched off)"). Click for its dependencies.")
        }
    }
}

/// The strip at the top of each page: which origins and components the page is built from.
struct PageOrigins: View {
    let page: String
    var compact = false                                     // names only, for narrow panels
    @AppStorage(Origins.key) private var shown = Origins.atFirst
    var body: some View {
        let parts = Components.on(page: page)
        if shown, !parts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("BUILT FROM").font(.caption2.weight(.heavy)).foregroundStyle(Theme.muted)
                    OriginBar(parts: parts).frame(height: 6)
                }
                FlowLayout { ForEach(parts) { ComponentTag(id: $0.id, compact: compact) } }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }
    }
}

/// A bar split by how many of `parts` come from each origin.
struct OriginBar: View {
    let parts: [Component]
    var body: some View {
        GeometryReader { g in
            HStack(spacing: 2) {
                ForEach(Component.Origin.allCases, id: \.self) { o in
                    let n = parts.filter { $0.origin == o }.count
                    if n > 0 { Capsule().fill(o.color).frame(width: max(4, g.size.width * CGFloat(n) / CGFloat(parts.count) - 2)) }
                }
            }
        }
    }
}

/// Small origin dots for a sidebar row.
struct RailOrigins: View {
    let page: String
    @AppStorage(Origins.key) private var shown = Origins.atFirst
    var body: some View {
        if shown {
            let origins = Set(Components.on(page: page).map(\.origin))
            HStack(spacing: 3) {
                ForEach(Component.Origin.allCases.filter(origins.contains), id: \.self) { Circle().fill($0.color).frame(width: 6, height: 6) }
            }
        }
    }
}

/// Sidebar row: label, origin dots, optional badge.
struct RailRow: View {
    let title: String, icon: String, page: String
    var body: some View {
        HStack { Label(title, systemImage: icon); Spacer(minLength: 4); RailOrigins(page: page) }
    }
}

/// The sidebar's colour key for the origin dots.
struct OriginLegend: View {
    @AppStorage(Origins.key) private var shown = Origins.atFirst
    var body: some View {
        if shown {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Component.Origin.allCases, id: \.self) { o in
                    HStack(spacing: 6) {
                        Circle().fill(o.color).frame(width: 7, height: 7)
                        Text(o.label).font(.caption).foregroundStyle(o.color)
                    }
                }
            }
            .selectionDisabled()
        }
    }
}

// MARK: - Components page

struct NodeFrames: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

struct ComponentsPage: View {
    @EnvironmentObject var store: Store
    @Binding var focus: String?
    @State private var hover: String?
    @State private var confirm: Component?
    @State private var tick = 0
    @AppStorage(Origins.key) private var shown = Origins.atFirst
    static let nodeWidth: CGFloat = 172, laneGap: CGFloat = 44

    var body: some View {
        let _ = tick
        VStack(alignment: .leading, spacing: 16) {
            legend
            if let id = focus, let c = Components.get(id) { detail(c) }
            Card(title: "Dependency map") {
                Text("Arrows point from a component to what it uses. Click a component to light up everything it depends on (solid) and everything "
                     + "that depends on it (dashed); everything else fades. Hover to preview.")
                    .font(.callout).foregroundStyle(Theme.muted)
                ScrollView(.horizontal) { graph.padding(.vertical, 8).padding(.trailing, 24) }
            }
        }
        .confirmationDialog(confirm.map { "Turn off \($0.name)?" } ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("Turn off", role: .destructive) { if let c = confirm { set(c, false) } }
        } message: { Text(confirm?.offEffect ?? "") }
    }

    var legend: some View {
        Card(title: "What the studio is built from") {
            Text("Every part of this app comes from one of four places, each with its own colour everywhere in the window: the tags at the top "
                 + "of each page, the coloured cards and the dots in the sidebar. ⇄ marks a swappable part (used through a SwilChain protocol, "
                 + "so another implementation can replace it); a switch means you can turn it off.")
                .font(.callout).foregroundStyle(Theme.muted)
            HStack(alignment: .top, spacing: 10) {
                ForEach(Component.Origin.allCases, id: \.self) { o in
                    let parts = Components.all.filter { $0.origin == o }
                    VStack(alignment: .leading, spacing: 4) {
                        Label(o.label, systemImage: o.icon).font(.callout.weight(.semibold)).foregroundStyle(o.color)
                        Text(o.location).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        Text("\(parts.count) parts · \(parts.filter(\.swappable).count) swappable · \(parts.filter { $0.toggle != nil }.count) switchable")
                            .font(.caption2).foregroundStyle(Theme.muted)
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(o.color.opacity(0.10)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(o.color.opacity(0.6), lineWidth: 1.5))
                }
            }
            let off = Components.all.filter { $0.toggle != nil && !Components.isOn($0.id) }
            HStack {
                Toggle("Show origins across the app", isOn: $shown).toggleStyle(.switch)
                Spacer()
                if !off.isEmpty {
                    Text("Off now:").font(.caption).foregroundStyle(Theme.muted)
                    ForEach(off) { ComponentTag(id: $0.id, compact: true) }
                }
            }
        }
    }

    func detail(_ c: Component) -> some View {
        let on = Components.isOn(c.id), missing = Components.missing(c.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: c.origin.icon).foregroundStyle(c.origin.color)
                Text(c.name).font(.title3.weight(.semibold)).strikethrough(!on)
                Chip(text: c.origin.label.uppercased(), color: c.origin.color, filled: true)
                Spacer()
                Button { focus = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help("Close")
            }
            Text(c.summary).foregroundStyle(Theme.text)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                row("Comes from", "\(c.module)  —  \(c.origin.location)")
                row("Implementation", c.impl)
                row("Swap point", c.swappable ? "\(c.swapPoint) protocol: any conformer can replace \(c.impl)" : "fixed (used directly, no protocol)")
            }
            chips("Uses", c.uses)
            chips("Used by", Components.users(of: c.id).map(\.id))
            if !c.pages.isEmpty {
                HStack(spacing: 6) {
                    Text("Shown on").font(.callout).foregroundStyle(Theme.muted).frame(width: 110, alignment: .leading)
                    ForEach(c.pages, id: \.self) { Chip(text: $0) }
                }
            }
            if !missing.isEmpty {
                Label("Running without: \(missing.compactMap { Components.get($0)?.name }.joined(separator: ", ")) (switched off)",
                      systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn).font(.callout)
            }
            Divider()
            if c.toggle != nil {
                HStack {
                    Toggle(on ? "On" : "Off", isOn: Binding(get: { on }, set: { v in
                        if !v && c.risky { confirm = c } else { set(c, v) }
                    })).toggleStyle(.switch).managed(Components.setting(c.id))
                    Text(on ? "Off would mean: \(c.offEffect)" : c.offEffect).font(.callout).foregroundStyle(on ? Theme.muted : Theme.warn)
                    if c.risky { Chip(text: "lowers safety", color: Theme.bad) }
                }
                let hit = Components.dependents(of: c.id)
                if !hit.isEmpty {
                    Text("Turning it off affects \(hit.count) part\(hit.count == 1 ? "" : "s") that depend on it (dashed in the map).")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
            } else {
                Label("Always on: the studio needs it\(c.swappable ? "; replace it in code through \(c.swapPoint) instead" : "").", systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(Theme.muted)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(c.origin.color.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(c.origin.color, lineWidth: 2))
    }

    func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).font(.callout).foregroundStyle(Theme.muted)
            Text(v).font(.callout.monospaced()).textSelection(.enabled)
        }
    }

    func chips(_ label: String, _ ids: [String]) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label).font(.callout).foregroundStyle(Theme.muted).frame(width: 110, alignment: .leading)
            if ids.isEmpty { Text("nothing").font(.callout).foregroundStyle(Theme.muted) }
            else { FlowLayout { ForEach(ids, id: \.self) { ComponentTag(id: $0) } } }
        }
    }

    func set(_ c: Component, _ on: Bool) {
        store.act({
            try Components.set(c.id, on: on)
            return ["ok": true, "message": J("\(c.name) turned \(on ? "on" : "off")\(on ? "" : ": \(c.offEffect)")")]
        }, done: { _ in tick += 1 })
    }

    // MARK: graph

    var active: String? { hover ?? focus }

    var graph: some View {
        let a = active, uses = a.map { Components.dependencies(of: $0) } ?? [], usedBy = a.map { Components.dependents(of: $0) } ?? []
        return HStack(alignment: .top, spacing: Self.laneGap) {
            ForEach(Component.Origin.allCases, id: \.self) { o in
                VStack(alignment: .leading, spacing: 8) {
                    Label(o.label.uppercased(), systemImage: o.icon).font(.caption.weight(.heavy)).foregroundStyle(o.color)
                        .padding(.bottom, 2)
                    ForEach(Components.all.filter { $0.origin == o }) { c in
                        node(c, related: a == nil || a == c.id || uses.contains(c.id) || usedBy.contains(c.id), selected: a == c.id)
                            .anchorPreference(key: NodeFrames.self, value: .bounds) { [c.id: $0] }
                    }
                }
                .frame(width: Self.nodeWidth)
                .padding(8)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(o.color.opacity(0.05)))
            }
        }
        .overlayPreferenceValue(NodeFrames.self) { anchors in
            GeometryReader { g in
                Canvas { ctx, _ in
                    let rects = anchors.mapValues { g[$0] }
                    for c in Components.all {
                        for d in c.uses {
                            guard let from = rects[c.id], let to = rects[d], let dc = Components.get(d) else { continue }
                            let down = a != nil && (c.id == a || uses.contains(c.id)) && uses.contains(d)
                            let up = a != nil && usedBy.contains(c.id) && (d == a || usedBy.contains(d))
                            edge(ctx, from, to, color: down ? dc.origin.color : up ? Theme.text : Theme.muted,
                                 opacity: down || up ? 0.95 : a == nil ? 0.22 : 0.05, dashed: up, width: down || up ? 2 : 1)
                        }
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }

    func edge(_ ctx: GraphicsContext, _ from: CGRect, _ to: CGRect, color: Color, opacity: Double, dashed: Bool, width: CGFloat) {
        var p = Path(), start: CGPoint, end: CGPoint, c1: CGPoint, c2: CGPoint
        if abs(from.midX - to.midX) < 1 {                      // same lane: bow out to the right
            start = CGPoint(x: from.maxX, y: from.midY); end = CGPoint(x: to.maxX, y: to.midY)
            let bow = min(Self.laneGap * 0.8, 14 + abs(end.y - start.y) * 0.08)
            c1 = CGPoint(x: start.x + bow, y: start.y); c2 = CGPoint(x: end.x + bow, y: end.y)
        } else if to.midX > from.midX {
            start = CGPoint(x: from.maxX, y: from.midY); end = CGPoint(x: to.minX, y: to.midY)
            c1 = CGPoint(x: start.x + Self.laneGap, y: start.y); c2 = CGPoint(x: end.x - Self.laneGap, y: end.y)
        } else {
            start = CGPoint(x: from.minX, y: from.midY); end = CGPoint(x: to.maxX, y: to.midY)
            c1 = CGPoint(x: start.x - Self.laneGap, y: start.y); c2 = CGPoint(x: end.x + Self.laneGap, y: end.y)
        }
        p.move(to: start); p.addCurve(to: end, control1: c1, control2: c2)
        let style = StrokeStyle(lineWidth: width, lineCap: .round, dash: dashed ? [5, 4] : [])
        ctx.stroke(p, with: .color(color.opacity(opacity)), style: style)
        // arrowhead at the used component
        let angle = atan2(end.y - c2.y, end.x - c2.x), len: CGFloat = 7
        var head = Path()
        head.move(to: end)
        head.addLine(to: CGPoint(x: end.x - len * cos(angle - .pi / 7), y: end.y - len * sin(angle - .pi / 7)))
        head.addLine(to: CGPoint(x: end.x - len * cos(angle + .pi / 7), y: end.y - len * sin(angle + .pi / 7)))
        head.closeSubpath()
        ctx.fill(head, with: .color(color.opacity(opacity)))
    }

    func node(_ c: Component, related: Bool, selected: Bool) -> some View {
        let on = Components.isOn(c.id), degraded = on && !Components.missing(c.id).isEmpty
        return Button { focus = focus == c.id ? nil : c.id } label: {
            HStack(spacing: 0) {
                Rectangle().fill(c.origin.color).frame(width: 4)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(c.name).font(.callout.weight(.semibold)).lineLimit(1).strikethrough(!on)
                        Spacer(minLength: 0)
                        if c.swappable { Image(systemName: "arrow.triangle.swap").help("Swappable through \(c.swapPoint)") }
                        if c.toggle != nil { Image(systemName: on ? "switch.2" : "power").foregroundStyle(on ? Theme.muted : Theme.bad) }
                        if degraded { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn) }
                    }
                    Text(c.origin == .swilchain ? "\(c.module) · \(c.impl)" : c.impl).font(.caption2).foregroundStyle(Theme.muted).lineLimit(1)
                }
                .font(.caption2)
                .padding(.horizontal, 8).padding(.vertical, 6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)                 // the colour stripe must not stretch the node
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? c.origin.color.opacity(selected ? 0.30 : 0.12) : Theme.raised.opacity(0.4)))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(c.origin.color.opacity(selected ? 1 : on ? 0.45 : 0.2), style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: on ? [] : [3, 3])))
            .opacity(related ? (on ? 1 : 0.55) : 0.18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 ? c.id : (hover == c.id ? nil : hover) }
        .help("\(c.summary)\(on ? "" : " — switched off")\(degraded ? " — running without a switched-off part" : "")")
    }
}
