// A provider's models by family and version.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

/// A provider's models across versions: columns go weakest → strongest family (the provider's list order), then oldest → newest version.
enum ModelVersions {
    /// "gpt-5.6-luna" → ("gpt-luna", [5, 6]); "claude-opus-5-5" → ("claude-opus", [5, 5]); "opus" → ("opus", []).
    static func split(_ n: String) -> (String, [Int]) {
        var fam: [String] = [], ver: [Int] = []
        for part in n.split(separator: "-") {
            let bits = part.split(separator: "."), nums = bits.compactMap { Int($0) }
            if !nums.isEmpty && nums.count == bits.count { ver += nums } else { fam.append(String(part)) }
        }
        return (fam.joined(separator: "-"), ver)
    }
    static func ordered(_ models: [String]) -> [String] {
        let fams = models.map { split($0).0 }
        func rank(_ f: String) -> Int { fams.firstIndex(of: f) ?? 0 }
        return models.enumerated().sorted { a, b in
            let (fa, va) = split(a.element), (fb, vb) = split(b.element)
            if rank(fa) != rank(fb) { return rank(fa) < rank(fb) }
            return va == vb ? a.offset < b.offset : va.lexicographicallyPrecedes(vb)
        }.map { $0.element }
    }
    /// Short family plus version, e.g. "luna 5.6", "opus 5.5"; the full name shows on hover.
    static func label(_ n: String, _ models: [String]) -> String {
        let (f, v) = split(n), fam = shortModel(f, Array(Set(models.map { split($0).0 })).sorted())
        return v.isEmpty ? fam : "\(fam) \(v.map(String.init).joined(separator: "."))"
    }
}

/// A specialist's full name as a draggable chip.
struct GraphChip: View {
    let name: String, label: String, pinned: Bool, color: Color
    var tier = ""
    var body: some View {
        Text(label).font(.caption).foregroundStyle(pinned ? Color.black : Theme.text).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(pinned ? color : Theme.bg)).overlay(Capsule().stroke(color, lineWidth: 1.5))
            .help(label + (pinned ? " (pinned here; \(tier) model otherwise)" : " (inherited; \(tier) model)")).draggable(name)
    }
}

/// One provider's graph; each cell grows to hold every specialist name placed in it. Drop a name on a cell to move it there.
struct ProviderGraph: View {
    let models: [String], efforts: [String]
    let chips: [(String, String, GraphChip)]        // model, effort, chip
    let drop: (String, String, String) -> Void      // specialist, model, effort
    let reset: (String) -> Void
    @State private var target: String?
    @State private var width: CGFloat = 600
    /// A width in points and not a flexible one: names that wrap in a flexible column are measured on one line and run into the row below.
    private var column: CGFloat { max(150, (width - 70) / CGFloat(max(1, models.count))) }
    var body: some View {
        ScrollView(.horizontal) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(efforts.reversed(), id: \.self) { e in
                    GridRow {
                        Text(e).font(.caption).foregroundStyle(Theme.muted).padding(.trailing, 6).gridColumnAlignment(.trailing)
                        ForEach(models, id: \.self) { mo in
                            let key = mo + "|" + e, here = chips.filter { $0.0 == mo && ($0.1 == e || (!efforts.contains($0.1) && e == efforts[efforts.count / 2])) }
                            FlowLayout(spacing: 4) {
                                ForEach(here, id: \.2.name) { c in c.2.contextMenu { if c.2.pinned { Button("Reset: inherit here") { reset(c.2.name) } } } }
                            }
                            .padding(6).frame(width: column, alignment: .topLeading).frame(minHeight: 40, maxHeight: .infinity, alignment: .topLeading)
                            .background(Theme.accent.opacity(target == key ? 0.25 : 0.04 + 0.18 * level(mo, e)))
                            .overlay(Rectangle().stroke(Theme.line, lineWidth: 0.5))
                            .dropDestination(for: String.self) { names, _ in names.forEach { drop($0, mo, e) }; return !names.isEmpty }
                                isTargeted: { if $0 { target = key } else if target == key { target = nil } }
                        }
                    }
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    ForEach(models, id: \.self) { n in
                        Text(ModelVersions.label(n, models)).font(.callout).foregroundStyle(Theme.text).lineLimit(2)
                            .multilineTextAlignment(.center).frame(width: column).padding(.top, 4).help(n)
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
    func level(_ mo: String, _ e: String) -> Double {
        let i = Double(models.firstIndex(of: mo) ?? 0), j = Double(efforts.firstIndex(of: e) ?? 0)
        return (i / Double(max(models.count - 1, 1)) + j / Double(max(efforts.count - 1, 1))) / 2
    }
}
