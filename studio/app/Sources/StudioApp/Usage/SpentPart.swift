// Where the tokens of the studio's own runs went: a column for each day, and below it the apps, their items and the steps of each item.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct SpentPart: View {
    @EnvironmentObject var store: Store
    let turn: Int
    @State private var days = 7
    @State private var day: Double?
    @State private var over: Double?
    @State private var d: JSON = [:]
    @State private var open: Set<String> = []
    private var apps: [JSON] { store.state["apps"].arr }

    var body: some View {
        PagePart("Where the studio's tokens went", said) {
            Card {
                HStack {
                    Picker("Days", selection: $days) { Text("7 days").tag(7); Text("30 days").tag(30) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    if let day { Button("All \(days) days") { self.day = nil }.buttonStyle(.borderless).help("Only \(Self.name(day)) is listed below") }
                    ForEach(present, id: \.self) { a in key(a) }
                }
                columns
            }
            ForEach(d["apps"].arr, id: \.["app"].s) { row($0) }
        }
        .task(id: "\(days) \(day ?? 0) \(turn)") { await load() }
        .onChange(of: days) { day = nil }
        .onAppear { if apps.contains(where: { $0["slug"].s == store.opensWith }) { open = [store.opensWith]; days = 30; store.opensWith = "" } }
    }

    private var present: [String] { Array(Set(d["days"].arr.flatMap { $0["apps"].obj.keys })).sorted { place($0) < place($1) } }
    private func place(_ slug: String) -> Int { apps.firstIndex { $0["slug"].s == slug } ?? apps.count }
    private func name(_ slug: String) -> String { slug.isEmpty ? "Studio agent" : apps.first { $0["slug"].s == slug }?["name"].s ?? slug }
    private static func name(_ day: Double) -> String { Date(timeIntervalSince1970: day).formatted(.dateTime.weekday(.wide).day().month(.wide)) }
    private var said: String {
        let n = d["runs"].int
        guard n > 0 else { return day.map { "No agent ran on \(Self.name($0))." } ?? "No agent ran in the last \(days) days." }
        return "\(day.map(Self.name) ?? "Last \(days) days"): \(fmtTokens(d["tokens"].int)) tokens in \(n) run\(n == 1 ? "" : "s")"
            + (d["cost"].dbl > 0 ? ", worth \(String(format: "$%.2f", d["cost"].dbl)) at API prices" : "") + ". What came from the cache is not counted, as in the token limits."
    }
    private func key(_ slug: String) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(Theme.app(slug, apps)).frame(width: 9, height: 9); Text(name(slug)).font(.caption).foregroundStyle(Theme.muted) }
    }

    // ------------------------------------------------------------ the days
    private var columns: some View {
        let rows = d["days"].arr, most = max(1, rows.map { $0["tokens"].dbl }.max() ?? 1)
        return HStack(alignment: .bottom, spacing: rows.count > 10 ? 4 : 10) {
            ForEach(rows, id: \.["at"].dbl) { r in
                let at = r["at"].dbl, lit = day == at || over == at, total = r["tokens"].int
                Button { day = day == at ? nil : at } label: {
                    VStack(spacing: 4) {
                        Text(total > 0 && (rows.count <= 10 || lit) ? fmtTokens(total) : " ").font(.caption2).monospacedDigit().foregroundStyle(lit ? Theme.text : Theme.muted).fixedSize()
                        VStack(spacing: 2) {
                            Spacer(minLength: 0)
                            ForEach(present.reversed().filter { r["apps"][$0].int > 0 }, id: \.self) { a in
                                RoundedRectangle(cornerRadius: 3).fill(Theme.app(a, apps)).frame(height: max(2, 96 * r["apps"][a].dbl / most))
                            }
                            if total == 0 { Capsule().fill(Theme.line).frame(height: 2) }
                        }.frame(height: 100).frame(maxWidth: 46)
                        Text(label(at, rows.count)).font(.caption2).foregroundStyle(lit ? Theme.text : Theme.muted).fixedSize()
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 8).fill(day == at ? Theme.accent.opacity(0.14) : over == at ? Theme.raised : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).onHover { over = $0 ? at : over == at ? nil : over }
                .help("\(Self.name(at)): \(total == 0 ? "nothing ran" : present.filter { r["apps"][$0].int > 0 }.map { "\(name($0)) \(fmtTokens(r["apps"][$0].int))" }.joined(separator: ", "))")
                .accessibilityLabel("\(Self.name(at)), \(total) tokens").accessibilityAddTraits(day == at ? .isSelected : [])
            }
        }
    }
    private func label(_ at: Double, _ n: Int) -> String {
        let date = Date(timeIntervalSince1970: at)
        if n <= 10 { return Calendar.current.isDateInToday(date) ? "Today" : date.formatted(.dateTime.weekday(.abbreviated)) }
        return Calendar.current.component(.day, from: date) % 5 == 0 ? date.formatted(.dateTime.day()) : " "
    }

    // ------------------------------------------------------------ the apps
    private func row(_ a: JSON) -> some View {
        let slug = a["app"].s, isOpen = open.contains(slug), most = max(1, d["apps"].arr.first?["tokens"].dbl ?? 1), items = a["items"].arr
        return VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy(duration: 0.2)) { if isOpen { open.remove(slug) } else { open.insert(slug) } } } label: {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 3).fill(Theme.app(slug, apps)).frame(width: 12, height: 12)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name(slug)).font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
                        Text(slug.isEmpty ? "answers and direct work" : "\(items.count) item\(items.count == 1 ? "" : "s")").font(.caption).foregroundStyle(Theme.muted)
                    }.frame(width: 150, alignment: .leading)
                    figures(a, most, Theme.app(slug, apps))
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).rotationEffect(.degrees(isOpen ? 90 : 0))
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint(isOpen ? "Closes the items" : "Shows its items").padding(.horizontal, 14).padding(.vertical, 10)
            if isOpen {
                Divider().overlay(Theme.line)
                VStack(alignment: .leading, spacing: 12) { ForEach(items, id: \.["work"].int) { ItemLine(i: $0, app: slug, most: max(1, items.first?["tokens"].dbl ?? 1), color: Theme.app(slug, apps)) } }.padding(14)
            }
        }
        .modifier(LinkFrame(open: isOpen, bad: false))
    }

    private func load() async {
        let n = days, at = day
        let r = await offMain { (try? Burn.spent(days: n, day: at)) ?? [:] }
        if !Task.isCancelled { d = r }
    }
}

/// A bar for the tokens, and beside it the numbers.
@ViewBuilder private func figures(_ r: JSON, _ most: Double, _ color: Color) -> some View {
    GeometryReader { g in Capsule().fill(color).frame(width: max(3, g.size.width * r["tokens"].dbl / most)) }.frame(height: 6)
        .accessibilityHidden(true)
    Text(fmtTokens(r["tokens"].int)).font(.callout).monospacedDigit().foregroundStyle(Theme.text).frame(width: 58, alignment: .trailing)
    VStack(alignment: .leading, spacing: 2) {
        Text("\(r["runs"].int) run\(r["runs"].int == 1 ? "" : "s"), \(fmtSpan(r["secs"].dbl))").font(.caption).foregroundStyle(Theme.muted)
        Text(r["cost"].dbl > 0 ? String(format: "$%.2f", r["cost"].dbl) : "no price given").font(.caption).foregroundStyle(Theme.muted)
    }.monospacedDigit().lineLimit(1).frame(width: 118, alignment: .leading)
}

/// One work item: what it took, step by step. Its name opens it.
private struct ItemLine: View {
    @EnvironmentObject var store: Store
    @Environment(\.openPage) private var openPage
    let i: JSON, app: String, most: Double, color: Color
    var body: some View {
        let id = i["work"].int, steps = i["steps"].arr
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                Button { store.watched[app] = id; openPage(.app(app)) } label: {
                    Text(id == 0 ? "Without an item" : "#\(String(id)) \(i["title"].s)").font(.callout).foregroundStyle(id == 0 ? Theme.muted : Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(id == 0 || app.isEmpty).help(id == 0 ? "Runs that belong to no work item" : "Opens it on the app's page: \(i["title"].s)").frame(width: 250)
                figures(i, most, color)
            }
            Text(steps.map { "\(Crew.step($0["step"].s)) \(fmtTokens($0["tokens"].int))" }.joined(separator: " · ") + (i["failed"].int > 0 ? " · \(i["failed"].int) failed" : ""))
                .font(.caption).monospacedDigit().foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
}
