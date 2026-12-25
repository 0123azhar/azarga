// The connections as a picture: the apps on the left ask the studio, and the studio gives work to the agents and tools on the right.
// A line is as thick as it was used in the last week, and it moves while something is connected.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct ConnectionsMap: View {
    @EnvironmentObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var calm
    let apps: [JSON], agents: [JSON], tools: [JSON], use: JSON
    @State private var width: CGFloat = 900
    private let high: CGFloat = 34, gap: CGFloat = 8, hub = CGSize(width: 124, height: 84)
    /// How wide a column is: the lines between keep some room in a narrow window too.
    private var side: CGFloat { min(250, max(150, (width - hub.width - 150) / 2)) }

    private struct Node { let r: JSON, word: String, note: String, weight: Double }
    private func node(_ r: JSON) -> Node {
        let agent = r["kind"].s == "agent", n = agent ? r["runs"]["n"].int : use[r["id"].s]["calls"].int
        return Node(r: r, word: Connections.word(r), note: n == 0 ? "" : Links.count(n, agent ? "run" : "call"), weight: Double(n))
    }

    var body: some View {
        let left = apps.map(node), right = agents.map(node) + tools.map(node), rows = max(left.count, right.count, 2)
        let moves = !calm && !store.still && (left + right).contains { $0.word == "live" }
        Card {
            HStack { caption("Ask the studio"); Spacer(); caption("Work for it") }
            ZStack {
                TimelineView(.animation(minimumInterval: 1 / 12, paused: !moves)) { t in
                    Canvas { g, size in lines(g, size, left, right, moves ? t.date.timeIntervalSinceReferenceDate : 0) }
                }.accessibilityHidden(true)
                HStack {
                    column(left, empty: "No app is connected")
                    Spacer(minLength: hub.width)
                    column(right, empty: "No agent is on")
                }
                studio
            }
            .frame(height: CGFloat(rows) * (high + gap) - gap)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }

    private func caption(_ t: String) -> some View { Text(t).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).frame(width: side, alignment: .leading) }

    @ViewBuilder private func column(_ nodes: [Node], empty: String) -> some View {
        VStack(spacing: gap) {
            if nodes.isEmpty { Text(empty).font(.callout).foregroundStyle(Theme.muted).frame(width: side, height: high) }
            ForEach(Array(nodes.enumerated()), id: \.offset) { _, n in
                Button { store.connection = Links.key(n.r); store.reveal = store.connection } label: {
                    HStack(spacing: 8) {
                        LinkIcon(r: n.r, size: 18)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { title(n); Spacer(minLength: 4); Text(n.note).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted).fixedSize() }
                            HStack(spacing: 0) { title(n); Spacer(minLength: 0) }
                        }
                        Circle().fill(n.word == "ready" ? .clear : Links.color(n.word)).overlay(Circle().stroke(Links.color(n.word), lineWidth: 2)).frame(width: 8, height: 8)
                    }
                    .padding(.horizontal, 10).frame(width: side, height: high)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.raised)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(Connections.line(n.r)).accessibilityLabel("\(n.r["name"].s), \(n.word), \(n.note)")
            }
        }
    }

    private func title(_ n: Node) -> some View { Text(n.r["name"].s).font(.callout.weight(.medium)).foregroundStyle(Theme.text).lineLimit(1) }

    private var studio: some View {
        VStack(spacing: 4) {
            Image(systemName: "gamecontroller.fill").font(.title2).foregroundStyle(Theme.accent)
            Text("Game Studio").font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
            Text(store.state["running"].truthy ? "at work" : "ready").font(.caption).foregroundStyle(Theme.muted)
        }
        .frame(width: hub.width, height: hub.height)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.rail))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.accent.opacity(0.7), lineWidth: 1.5))
        .accessibilityElement(children: .combine)
    }

    private func lines(_ g: GraphicsContext, _ size: CGSize, _ left: [Node], _ right: [Node], _ time: Double) {
        let middle = size.height / 2, mostly = max(1, (left + right).map(\.weight).max() ?? 1)
        func draw(_ nodes: [Node], from x: CGFloat, to hubX: CGFloat, inward: Bool) {
            let all = CGFloat(nodes.count) * (high + gap) - gap, reach = min(hub.height - 28, CGFloat(nodes.count - 1) * 12)
            for (i, n) in nodes.enumerated() {
                let y = middle - all / 2 + CGFloat(i) * (high + gap) + high / 2
                let end = middle + (nodes.count < 2 ? 0 : reach * (CGFloat(i) / CGFloat(nodes.count - 1) - 0.5)), bend = (hubX - x) * 0.55
                var p = Path()
                p.move(to: CGPoint(x: x, y: y))
                p.addCurve(to: CGPoint(x: hubX, y: end), control1: CGPoint(x: x + bend, y: y), control2: CGPoint(x: hubX - bend, y: end))
                let width = 1.5 + 3.5 * (n.weight / mostly).squareRoot(), color = Links.color(n.word)
                g.stroke(p, with: .color(color.opacity(n.word == "live" ? 0.35 : 0.55)), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: n.word == "needs you" ? [2, 7] : []))
                if n.word == "live" {
                    let way = (inward ? -1.0 : 1.0) * time.truncatingRemainder(dividingBy: 16) * 28
                    g.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: [3, 25], dashPhase: CGFloat(way)))
                }
            }
        }
        draw(left, from: side + 4, to: size.width / 2 - hub.width / 2 - 4, inward: true)
        draw(right, from: size.width - side - 4, to: size.width / 2 + hub.width / 2 + 4, inward: false)
    }
}
