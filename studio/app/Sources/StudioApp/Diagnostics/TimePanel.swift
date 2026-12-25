// Where the time goes: this period against the one before, every stage with what it catches, and each item's minutes and waits.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct TimePanel: View {
    @EnvironmentObject var store: Store
    let openWork: (Int) -> Void
    @State private var days = 7
    @State private var d: JSON? = nil

    var body: some View {
        let r = d ?? [:], stages = r["stages"].arr.filter { $0["minutes"].dbl >= 0.1 }, items = r["items"].arr
        HStack(alignment: .firstTextBaseline) {
            Text(d == nil ? "Reading the records…" : headline(stages, items)).font(.title2.weight(.semibold)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            PeriodPicker(days: $days)
        }
        if !r["error"].s.isEmpty { Text(verbatim: r["error"].s).foregroundStyle(Theme.bad) }
        if !items.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 10)], spacing: 10) {
                ForEach(r["trend"].arr, id: \.self["id"].s) { TrendTile(m: $0) }
            }
            if let m = r["trend"].arr.first, m["few"].truthy {
                Text(m["n_before"].int == 0 ? "No work ran in the \(days) days before, so there is nothing to compare with yet."
                                            : "Fewer than five items on one side: one unusual item decides, so better or worse is not said.").font(.caption).foregroundStyle(Theme.muted)
            }
            Card(title: "By stage", component: "tracer") {
                Text("A check earns its time by what it catches. One that never does is what a simpler studio leaves out.").font(.caption).foregroundStyle(Theme.muted)
                ViewThatFits(in: .horizontal) { stageTable(stages, wide: true); stageTable(stages, wide: false) }
            }
            Card(title: "By work item") {
                HStack(spacing: 14) {
                    ForEach(Array(Self.parts.enumerated()), id: \.offset) { _, p in
                        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(p.2).frame(width: 10, height: 10); Text(p.0).font(.caption).foregroundStyle(Theme.muted) }
                    }
                }
                ViewThatFits(in: .horizontal) { itemTable(items, wide: true); itemTable(items, wide: false) }
            }
        } else if d != nil { Card { Text("No work ran in \(days) days.").foregroundStyle(Theme.muted) } }
        Color.clear.frame(height: 0).onAppear(perform: load).onChange(of: days) { load() }
    }

    static let parts: [(String, String, Color)] = [("Agents", "agents", Theme.series[0]), ("Tests and builds", "tests", Theme.series[1]), ("Studio", "studio", Theme.series[2])]
    static let names = ["qa": "Review", "verify": "Tests by the studio", "device": "Device run", "acceptance_gate": "Acceptance", "debug": "Repair", "build": "Build", "plan": "Plan", "quick_fix": "Small fix",
                        "audit": "Evidence audit", "package": "Package"]

    private func headline(_ stages: [JSON], _ items: [JSON]) -> String {
        guard let top = stages.first else { return "Nothing ran" }
        let wait = items.reduce(0) { $0 + $1["owner"].dbl }, work = items.reduce(0) { $0 + total($1) }
        return "\(Self.names[top["step"].s] ?? top["step"].s) takes \(WorkTime.value(top["share"].dbl, "%")) of the work" + (wait > 2 * work ? "; most of the waiting is for you" : "")
    }

    private func total(_ i: JSON) -> Double { Self.parts.reduce(0) { $0 + i[$1.1].dbl } }
    private func head(_ s: String, _ side: HorizontalAlignment = .leading) -> some View { Text(s).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).gridColumnAlignment(side) }
    private func number(_ s: String) -> some View { Text(verbatim: s).font(.callout.monospacedDigit()).foregroundStyle(Theme.text) }

    private func stageTable(_ stages: [JSON], wide: Bool) -> some View {
        let most = max(0.1, stages.map { $0["minutes"].dbl }.max() ?? 1)
        return Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
            GridRow { head("Stage"); head(""); head("Time", .trailing); head("Share", .trailing); if wide { head("Runs", .trailing); head("Tokens", .trailing) }; head("What it caught") }
            ForEach(stages, id: \.self["step"].s) { s in
                GridRow {
                    Text(verbatim: Self.names[s["step"].s] ?? s["step"].s).foregroundStyle(Theme.text).help(s["step"].s)
                    bar([(s["minutes"].dbl, Theme.series[0], "")], most)
                    number(WorkTime.spoken(s["minutes"].dbl)); number(WorkTime.value(s["share"].dbl, "%"))
                    if wide { number("\(s["runs"].int)"); number(s["tokens"].int > 0 ? WorkTime.value(s["tokens"].dbl, "tokens") : "–") }
                    Text(verbatim: WorkTime.verdict(s)).font(.callout).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
                }
            }
        }
    }

    private func itemTable(_ items: [JSON], wide: Bool) -> some View {
        let most = max(0.1, items.map(total).max() ?? 1)
        return Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
            GridRow { head("Item"); head("At work"); head("Time", .trailing); head("Repairs", .trailing); head("Waited for you", .trailing); if wide { head("Other waits", .trailing) } }
            ForEach(items, id: \.self["id"].int) { i in
                GridRow {
                    Button { openWork(i["id"].int) } label: { Text(verbatim: "#\(i["id"].int) \(i["title"].s)").lineLimit(1).frame(minWidth: 110, idealWidth: 200, maxWidth: 420, alignment: .leading) }
                        .buttonStyle(.plain).foregroundStyle(Theme.accent).help(i["title"].s)
                    bar(Self.parts.map { (i[$0.1].dbl, $0.2, "\($0.0): \(WorkTime.spoken(i[$0.1].dbl))") }, most)
                    number(WorkTime.spoken(total(i))); number("\(i["repairs"].int)")
                    number(i["owner"].dbl > 0 ? WorkTime.spoken(i["owner"].dbl) : "–")
                    if wide { number(waits(i).first ?? "–").help(waits(i).joined(separator: ", ")) }
                }
            }
        }
    }

    /// Quota, queue and pauses, the longest first.
    private func waits(_ i: JSON) -> [String] {
        [("quota", "quota"), ("queue", "queued"), ("paused", "paused")].map { ($0.0, i[$0.1].dbl) }.filter { $0.1 >= 1 }.sorted { $0.1 > $1.1 }.map { "\($0.0) \(WorkTime.spoken($0.1))" }
    }

    /// Parts side by side on one scale, 2 points apart.
    private func bar(_ parts: [(Double, Color, String)], _ most: Double) -> some View {
        GeometryReader { g in
            HStack(spacing: 2) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                    if p.0 > 0 { RoundedRectangle(cornerRadius: 2).fill(p.1).frame(width: max(2, (g.size.width - 4) * p.0 / most), height: 12).help(p.2) }
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(minWidth: 60, idealWidth: 110, maxWidth: 220).frame(height: 16)
        .accessibilityElement(children: .ignore).accessibilityLabel(parts.map(\.2).filter { !$0.isEmpty }.joined(separator: ", "))
    }

    func load() {
        let n = Double(days)
        store.fetch({ ["trend": .array(try WorkTime.trend(days: n)), "stages": .array(try WorkTime.stages(days: n)), "items": .array(try WorkTime.items(days: n))] }) { r in
            if n == Double(days) { d = r }
        }
    }
}

/// One number, and how it was before. Better or worse is only said when enough items stand on both sides.
struct TrendTile: View {
    let m: JSON
    var body: some View {
        let u = m["unit"].s, now = m["now"].dbl, before = m["before"].dbl, few = m["few"].truthy, none = m["n_before"].int == 0
        let change = before > 0 ? (now - before) / before : 0, better = (change < 0) == m["less_is_better"].truthy
        VStack(alignment: .leading, spacing: 4) {
            Text(m["label"].s).font(.caption).foregroundStyle(Theme.muted)
            Text(verbatim: WorkTime.value(now, u)).font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.text)
            HStack(spacing: 4) {
                if !few, abs(change) >= 0.1 {
                    Image(systemName: change < 0 ? "arrow.down.right" : "arrow.up.right").foregroundStyle(better ? Theme.good : Theme.bad).accessibilityLabel(better ? "Better" : "Worse")
                }
                if !none { Text(verbatim: "before \(WorkTime.value(before, u))").foregroundStyle(Theme.muted) }
            }
            .font(.caption)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface.opacity(0.82)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line))
        .accessibilityElement(children: .combine)
        .help("\(m["n"].int) item(s) now, \(m["n_before"].int) before")
    }
}
