// The way of an item as a picture: its stations with how many items passed each and which stand there now, and the way back for a repair.
// Below it, what the studio does at the chosen station and what the owner does. The manuals are here, too.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct GuidePath: View {
    @EnvironmentObject var store: Store
    @Environment(\.openPage) private var openPage
    let path: JSON
    let more: (String) -> Void
    @State private var chosen = ""
    private var stations: [JSON] { path["stations"].arr }
    private var station: JSON { stations.first { $0["id"].s == chosen } ?? stations.first { $0["id"].s == "you" && !$0["now"].arr.isEmpty } ?? stations.first ?? .null }
    private static let ring: CGFloat = 40

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 0) { ForEach(stations, id: \.["id"].s) { stop($0) } }
                .background(alignment: .top) { Canvas { c, size in draw(c, size) }.frame(height: 122).accessibilityHidden(true) }
                .padding(.bottom, 38)
            Divider().overlay(Theme.line)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                LinkFact("The studio", station["studio"].s)
                LinkFact("You", station["you"].s)
                if !station["now"].arr.isEmpty {
                    LinkFact("Here now", "") {
                        FlowLayout(spacing: 6) {
                            ForEach(Array(station["now"].arr.prefix(8).enumerated()), id: \.offset) { _, w in
                                Button { store.watched[w["app"].s] = w["work"].int; openPage(.app(w["app"].s)) } label: {
                                    Text("\(w["app"].s) #\(String(w["work"].int))").font(.caption).foregroundStyle(Theme.text).padding(.horizontal, 8).padding(.vertical, 4).background(Capsule().fill(Theme.raised))
                                }.buttonStyle(.plain).help(w["title"].s)
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button { more(station["more"].s) } label: { Label("Show me where", systemImage: "arrow.right") }.buttonStyle(Pill())
        }
    }

    private func color(_ s: JSON) -> Color { s["now"].arr.isEmpty ? s["n"].int > 0 ? Theme.good : Theme.muted : s["id"].s == "you" ? Theme.warn : Theme.accent }

    private func stop(_ s: JSON) -> some View {
        let on = s["id"] == station["id"], here = s["now"].arr.count, n = s["n"].int
        return Button { withAnimation(.snappy(duration: 0.2)) { chosen = s["id"].s } } label: {
            VStack(spacing: 5) {
                Image(systemName: s["icon"].s).font(.system(size: 16)).foregroundStyle(on ? Theme.text : color(s)).frame(width: Self.ring, height: Self.ring)
                    .background(Circle().fill(on ? Theme.prominent.opacity(0.45) : Theme.surface)).overlay(Circle().stroke(on ? Theme.accent : color(s).opacity(0.7), lineWidth: on ? 2 : 1.5))
                    .overlay(alignment: .topTrailing) {
                        if here > 0 { Text(verbatim: "\(here)").font(.caption2.weight(.bold)).monospacedDigit().foregroundStyle(Theme.bg).padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(color(s))).offset(x: 7, y: -5) }
                    }
                Text(s["name"].s).font(.callout.weight(on ? .semibold : .regular)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8)
                Text(n == 0 ? "none yet" : "\(n) item\(n == 1 ? "" : "s")").font(.caption).monospacedDigit().foregroundStyle(Theme.muted).lineLimit(1)
            }.frame(maxWidth: .infinity).padding(.top, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(here > 0 ? "\(here) \(here == 1 ? "stands" : "stand") here now" : s["studio"].s)
        .accessibilityLabel("\(s["name"].s): \(n) items passed, \(here) here now").accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The line between the stations, as wide as many items went on, and below it the way back from the review to the engineer.
    private func draw(_ c: GraphicsContext, _ size: CGSize) {
        let n = stations.count
        guard n > 1 else { return }
        let step = size.width / CGFloat(n), y = 6 + Self.ring / 2, most = max(1, stations.map { $0["n"].dbl }.max() ?? 1)
        func x(_ i: Int) -> CGFloat { step * (CGFloat(i) + 0.5) }
        for i in 0..<(n - 1) {
            let line = Path { $0.move(to: CGPoint(x: x(i) + Self.ring / 2 + 4, y: y)); $0.addLine(to: CGPoint(x: x(i + 1) - Self.ring / 2 - 4, y: y)) }, on = stations[i + 1]["n"].dbl
            c.stroke(line, with: .color(on > 0 ? Theme.good.opacity(0.6) : Theme.line), style: StrokeStyle(lineWidth: on > 0 ? 1.5 + 4 * on / most : 1.5, lineCap: .round))
        }
        guard path["back"].int > 0, let a = stations.firstIndex(where: { $0["id"].s == "review" }), let b = stations.firstIndex(where: { $0["id"].s == "build" }) else { return }
        let low: CGFloat = 92, deep: CGFloat = 106
        let back = Path { $0.move(to: CGPoint(x: x(a), y: low)); $0.addCurve(to: CGPoint(x: x(b), y: low), control1: CGPoint(x: x(a), y: deep + 6), control2: CGPoint(x: x(b), y: deep + 6)) }
        c.stroke(back, with: .color(Theme.warn.opacity(0.8)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        c.stroke(Path { $0.move(to: CGPoint(x: x(b) - 4, y: low + 6)); $0.addLine(to: CGPoint(x: x(b), y: low)); $0.addLine(to: CGPoint(x: x(b) + 5, y: low + 5)) }, with: .color(Theme.warn.opacity(0.8)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        c.draw(Text("sent back for a repair \(path["back"].int) times").font(.caption).foregroundStyle(Theme.muted), at: CGPoint(x: (x(a) + x(b)) / 2, y: deep + 10))
    }
}

/// One manual: its parts, each of which opens in place.
struct ManualRow: View {
    let book: JSON
    @State private var open = false
    @State private var shown: Set<String> = []
    var body: some View {
        let parts = book["parts"].arr
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 12) {
                    Image(systemName: "book.closed").foregroundStyle(Theme.accent).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(book["title"].s).font(.callout.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                        Text("\(book["file"].s), \(parts.count) part\(parts.count == 1 ? "" : "s")").font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).rotationEffect(.degrees(open ? 90 : 0))
                }.padding(.horizontal, 14).padding(.vertical, 9).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                Divider().overlay(Theme.line)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                        let key = "\(i)"
                        DisclosureGroup(isExpanded: Binding(get: { shown.contains(key) }, set: { if $0 { shown.insert(key) } else { shown.remove(key) } })) {
                            ManualText(text: p["text"].s).padding(.vertical, 6)
                        } label: { MarkdownText(text: p["title"].s).font(.callout.weight(.medium)).foregroundStyle(Theme.text) }
                    }
                }.padding(16)
            }
        }.modifier(LinkFrame(open: open, bad: false))
    }
}

/// A part of a manual: running text, and what is code or a table in letters of one width, which can be scrolled sideways.
private struct ManualText: View {
    let blocks: [(code: Bool, text: String)]
    init(text: String) {
        var out: [(Bool, [String])] = [], fenced = false
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { fenced.toggle(); if fenced { out.append((true, [])) }; continue }
            let code = fenced || line.hasPrefix("|")
            if !code, line.isEmpty { out.append((false, [])); continue }
            if out.last?.0 == code { out[out.count - 1].1.append(line) } else { out.append((code, [line])) }
        }
        blocks = out.filter { !$0.1.isEmpty }.map { ($0.0, $0.1.joined(separator: "\n")) }
    }
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 9) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                if b.code {
                    ScrollView(.horizontal, showsIndicators: false) { Text(verbatim: b.text).font(.caption.monospaced()).foregroundStyle(Theme.text).textSelection(.enabled).padding(10) }
                        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bg))
                } else if b.text.hasPrefix("#") { MarkdownText(text: b.text.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)).font(.callout.weight(.semibold)).foregroundStyle(Theme.text) }
                else { MarkdownText(text: b.text.replacingOccurrences(of: "\n- ", with: "\n• ").replacingOccurrences(of: "^- ", with: "• ", options: .regularExpression)).font(.callout).foregroundStyle(Theme.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
