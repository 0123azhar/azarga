// The live parts of the Run settings panel: what runs now, who takes the next run of each step, and how much room each plan has left.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            content
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The agents at work, each with a clock and its item's budget. When nothing runs: what would start next.
struct NowPart: View {
    @EnvironmentObject var store: Store
    let now: JSON, m: JSON
    @Binding var page: Page
    var body: some View {
        PanelSection(title: "Now") {
            ForEach(Array(now["running"].arr.enumerated()), id: \.offset) { _, r in
                Button { page = .app(r["app"].s) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Circle().fill(Theme.good).frame(width: 7, height: 7)
                            Text(Crew.step(r["step"].s)).font(.callout.weight(.medium)).foregroundStyle(Theme.text)
                            Spacer(minLength: 4)
                            if store.still { Text(clock(r, .now)) } else { TimelineView(.periodic(from: .now, by: 1)) { Text(clock(r, $0.date)) } }
                        }.font(.callout.monospacedDigit()).foregroundStyle(Theme.muted)
                        Text("#\(r["work"].int) \(r["title"].s)").font(.caption).foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.leading)
                        Text("\(Crew.model(r["provider"].s, r["model"].s, m)), \(r["effort"].s)").font(.caption).foregroundStyle(Theme.muted)
                        if r["cap"].int > 0 {
                            RoomBar(used: 100 * r["spent"].dbl / r["cap"].dbl, kept: 0)
                            Text("\(WorkTime.value(r["spent"].dbl, "tokens")) of \(WorkTime.value(r["cap"].dbl, "tokens")) tokens before this step").font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.raised)).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Watch it on the app's page")
            }
            if now["running"].arr.isEmpty {
                Text(store.state["paused_all"].truthy ? "All work is paused." : "No agent is working.").font(.callout).foregroundStyle(Theme.muted)
            }
            if !now["next"].isNull {
                Text("Next: #\(now["next"]["work"].int) \(now["next"]["title"].s)" + (now["waiting"].int > 1 ? ", and \(now["waiting"].int - 1) more" : ""))
                    .font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
            }
        }
    }
    private func clock(_ r: JSON, _ at: Date) -> String {
        let s = max(0, Int(at.timeIntervalSince1970 - r["started"].dbl))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Who takes the next run of each step here. A click opens the specialist with the reasons.
struct NextPart: View {
    @EnvironmentObject var store: Store
    let crew: [JSON], m: JSON
    @Binding var page: Page
    let place: Scope
    let open: (String) -> Void
    var body: some View {
        PanelSection(title: "Who takes the next run") {
            let waits = crew.filter { $0["serves"].truthy }.map { $0["next"]["until"] }
            if let all = waits.first, !all.isNull, waits.allSatisfy({ $0 == all }) {
                Label("No plan has room until \(Crew.when(all)).", systemImage: "hourglass").font(.caption).foregroundStyle(Theme.warn)
            }
            VStack(spacing: 2) {
                ForEach(crew.filter { $0["serves"].truthy }, id: \.["name"].s) { s in
                    let n = s["next"], none = n["provider"].s.isEmpty, t = Crew.target(n)
                    Button { open(s["name"].s) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: Crew.icon(n["step"].s)).font(.caption).foregroundStyle(none ? Theme.warn : Theme.accent).frame(width: 16)
                            Text(Crew.step(n["step"].s) + (s["only"].strings.first.map { ", \($0)" } ?? "")).foregroundStyle(Theme.muted)
                            Spacer(minLength: 4)
                            if t["provider"].s.isEmpty { Text("nobody").foregroundStyle(Theme.bad) }
                            else {
                                Text(Crew.model(t["provider"].s, t["model"].s, m)).foregroundStyle(none ? Theme.muted : Theme.text)
                                Text(t["effort"].s).foregroundStyle(Theme.muted)
                                if !n["source"].s.isEmpty { Image(systemName: n["failover"].truthy ? "arrow.triangle.swap" : "pin.fill").font(.caption2).foregroundStyle(n["failover"].truthy ? Theme.warn : Theme.accent) }
                            }
                        }
                        .font(.callout).lineLimit(1).padding(.vertical, 4).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(n["why"].s)
                }
            }
        }
    }
}

/// How much of each plan is used. The grey end is the reserve that stays for the owner: no run starts inside it.
struct RoomPart: View {
    let room: [JSON]
    private func words(_ r: JSON) -> String {
        let used = Int(r["used"].dbl.rounded()), kept = Int(r["kept"].dbl), resets = r["resets"].isNull ? "" : ", resets \(Crew.when(r["resets"]))"
        return "\(used)% used, \(kept)% kept for you\(resets) (\(r["label"].s))"
    }
    private static let windows = ["five_hour": "5 hours", "seven_day": "Week", "thirty_day": "Month", "month": "Month"]
    var body: some View {
        PanelSection(title: "Room in your plans") {
            ForEach(Array(room.enumerated()), id: \.offset) { _, p in plan(p) }
            if room.allSatisfy({ read($0).isEmpty }) { Text("No reading yet. The Usage page can ask for one.").font(.caption).foregroundStyle(Theme.muted) }
        }
    }
    private func read(_ p: JSON) -> [JSON] { p["rows"].arr.filter { !$0["used"].isNull } }
    @ViewBuilder private func plan(_ p: JSON) -> some View {
        let rows = read(p), free = p["can_start"].truthy
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(p["name"].s).foregroundStyle(Theme.text)
                    Spacer()
                    Text(free ? "\(Int(p["headroom"].dbl))% free" : "no room").foregroundStyle(free ? Theme.muted : Theme.bad)
                }.font(.callout)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in window(r) }
            }
        }
    }
    private func window(_ r: JSON) -> some View {
        HStack(spacing: 8) {
            Text(Self.windows[r["win"].s] ?? Quota.windowName(r["win"].s).replacingOccurrences(of: " limit", with: "")).frame(width: 52, alignment: .leading)
            RoomBar(used: r["used"].dbl, kept: r["kept"].dbl)
            Text("\(Int(r["used"].dbl.rounded()))%").monospacedDigit().frame(width: 34, alignment: .trailing)
        }
        .font(.caption).foregroundStyle(Theme.muted).help(words(r)).accessibilityElement(children: .combine)
    }
}

/// The work so far on the scale of a limit: how many items, or repairs, ended at which value. What lies above the limit is in another colour.
struct MarkStrip: View {
    let marks: [Int], high: Double, value: Double
    let place: (Double) -> Double                           // where a value stands on the slider, 0 to 1
    var body: some View {
        Canvas { g, size in
            var by: [Int: (n: Int, over: Bool)] = [:]
            let room = Double(size.width) - 16                  // the slider's knob is 16 points wide
            for v in marks where Double(v) <= high {
                let x = Int((8 + place(Double(v)) * room) / 3)
                by[x, default: (0, false)].n += 1; by[x]!.over = by[x]!.over || (value > 0 && Double(v) > value)
            }
            let most = Double(by.values.map(\.n).max() ?? 1)
            for (x, b) in by {
                let h: Double = max(3, Double(size.height) * Double(b.n) / most)
                g.fill(Path(CGRect(x: Double(x) * 3, y: Double(size.height) - h, width: 2, height: h)), with: .color(b.over ? Theme.warn : Theme.accent))
            }
        }
        .frame(height: 14).accessibilityHidden(true)
    }
}
