// What the Specialists page and the Run settings panel share: names of steps and models, the bar of a record, one bar of plan usage.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

enum Crew {
    static let steps = ["research": "Research", "plan": "Plan", "build": "Build", "debug": "Repair", "quick_fix": "Quick fix", "qa": "Review", "audit": "Audit", "decide": "Decide", "package": "Release"]
    static func step(_ node: String) -> String { let s = String(node.split(separator: ":").first ?? ""); return steps[s] ?? s.capitalized }
    static func name(_ n: String, _ m: JSON) -> String {
        m["tools"]["custom_agents"].arr.first { $0["id"].s == n }?["name"].s ?? (n == "qa_debug" ? "QA and Debug" : n.replacingOccurrences(of: "_", with: " ").capitalized)
    }
    static func model(_ provider: String, _ model: String, _ m: JSON) -> String { ModelVersions.label(model, m["providers"].arr.first { $0["name"].s == provider }?["models"].strings ?? []) }
    static func icon(_ step: String) -> String {
        ["research": "magnifyingglass", "plan": "list.bullet.clipboard", "build": "hammer", "qa": "checkmark.seal", "package": "shippingbox"][step] ?? "person"
    }
    /// 7:00 PM today, Sun 7 PM within a week, 23 Jan after that: short enough for the panel.
    static func when(_ t: JSON) -> String {
        guard let t = t.optDbl, t > 0 else { return "" }
        let d = Date(timeIntervalSince1970: t)
        if Calendar.current.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        return d.timeIntervalSinceNow < 6 * 86400 ? d.formatted(.dateTime.weekday(.abbreviated)) + " " + d.formatted(date: .omitted, time: .shortened) : d.formatted(.dateTime.day().month(.abbreviated))
    }
    /// Who would take it: now, or as soon as a plan has room again.
    static func target(_ next: JSON) -> JSON { next["provider"].s.isEmpty ? next["then"] : next }
}

/// How runs ended, as one bar. For the reviewer: how many reviews let the work pass, and how many sent it back; both are good work.
struct RecordBar: View {
    let record: [JSON]
    private func sum(_ k: String) -> Int { record.reduce(0) { $0 + $1[k].int } }
    var body: some View {
        let reviews = sum("reviews"), parts = reviews > 0 ? [(reviews - sum("found"), Theme.good), (sum("found"), Theme.accent)] : [(sum("held"), Theme.good), (sum("back"), Theme.warn), (sum("failed"), Theme.bad)]
        let all = max(1, parts.reduce(0) { $0 + $1.0 })
        GeometryReader { g in
            HStack(spacing: 1) { ForEach(Array(parts.enumerated()), id: \.offset) { _, p in if p.0 > 0 { Rectangle().fill(p.1).frame(width: max(2, g.size.width * CGFloat(p.0) / CGFloat(all) - 1)) } } }
        }
        .frame(height: 6).background(Theme.raised).clipShape(Capsule())
        .help(sum("reviews") > 0 ? "Green: the review let the work pass. Blue: it found something and sent the work back." : "Green: the work passed the checks. Yellow: it was sent back. Red: the run failed.")
        .accessibilityElement().accessibilityLabel(words)
    }
    var words: String {
        let reviews = sum("reviews"), n = sum("decided")
        if n == 0 { return "no runs yet" }
        return reviews > 0 ? "sent back \(sum("found")) of \(reviews)" : "held \(sum("held")) of \(n)"
    }
}

/// Plan usage of one window: what is used, and at the end the part that is kept for the owner.
struct RoomBar: View {
    let used: Double, kept: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.raised)
                Rectangle().fill(Theme.muted.opacity(0.35)).frame(width: g.size.width * kept / 100).frame(maxWidth: .infinity, alignment: .trailing)
                Rectangle().fill(used >= 100 - kept ? Theme.bad : used >= 85 - kept ? Theme.warn : Theme.good).frame(width: g.size.width * min(100, used) / 100)
            }
        }
        .frame(height: 6).clipShape(Capsule())
    }
}
