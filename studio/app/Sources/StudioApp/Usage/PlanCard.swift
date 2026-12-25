// One plan on the Usage page: the curve of its window, what used it up, where it leads, and how the numbers are read.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct PlanCard: View {
    @EnvironmentObject var store: Store
    @Environment(\.openPage) private var openPage
    let plan: JSON, account: JSON
    let changed: () -> Void
    @State private var chosen = ""
    @State private var open = false
    private var windows: [JSON] { plan["windows"].arr }
    private var window: JSON { windows.first { $0["win"].s == chosen } ?? windows.first { $0["win"] == plan["tight"] } ?? windows.first ?? .null }

    var body: some View {
        Card {
            HStack(spacing: 10) {
                Image(systemName: "cpu").foregroundStyle(Theme.accent).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(plan["name"].s).font(.headline).foregroundStyle(Theme.text)
                    Text(plan["key"].truthy ? "On your API key" : plan["plan"].s.isEmpty ? "Your plan" : "\(plan["plan"].s.capitalized) plan").font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 12)
                if windows.count > 1 {
                    Picker("Window", selection: Binding(get: { window["win"].s }, set: { chosen = $0 })) {
                        ForEach(windows, id: \.["win"].s) { Text(short($0["win"].s)).tag($0["win"].s) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                state.frame(minWidth: 110, alignment: .trailing)
            }
            if plan["key"].truthy { key }
            else if window.isNull { Text("Not read yet. Read now, above, asks for it and costs no tokens.").font(.callout).foregroundStyle(Theme.muted) }
            else {
                if window["points"].arr.isEmpty { RoomBar(used: window["used"].dbl, kept: window["kept"].dbl); Text("\(percent(window["used"])) used. The next reading says when it starts again.").font(.callout).foregroundStyle(Theme.muted) }
                else { BurnChart(w: window, apps: store.state["apps"].arr); ShareLine(w: window, apps: store.state["apps"].arr); Text(leads).font(.callout).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true) }
            }
            if !plan["key"].truthy {
                Button { withAnimation(.snappy(duration: 0.2)) { open.toggle() } } label: {
                    HStack(spacing: 6) { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).rotationEffect(.degrees(open ? 90 : 0)); Text("What is kept for you, and how it is read") }.font(.callout).foregroundStyle(Theme.muted).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if open { PlanDetails(window: window, account: account, changed: changed) }
            }
        }
        .onAppear { if store.opensWith == plan["provider"].s { open = true; store.opensWith = "" } }
    }

    @ViewBuilder private var state: some View {
        if !plan["on"].truthy { Button("Switched off") { openPage(.connections) }.buttonStyle(.borderless).help("Switch it on under Connections") }
        else if plan["can_start"].truthy { Label("\(Int(plan["room"].dbl))% free", systemImage: "circle").foregroundStyle(Theme.good).font(.callout.weight(.medium)) }
        else { Label(plan["until"].isNull ? "waits" : "waits until \(Crew.when(plan["until"]))", systemImage: "circle.fill").foregroundStyle(Theme.warn).font(.callout.weight(.medium)).help(plan["reason"].s) }
    }

    @ViewBuilder private var key: some View {
        let r = account["rows"][0]
        if !r["pct"].isNull { RoomBar(used: r["pct"].dbl, kept: 0) }
        HStack { Text(r["members"].s).font(.callout).foregroundStyle(Theme.text); Spacer(); Button("Change it") { openPage(.connections) }.buttonStyle(.borderless) }
    }

    private func short(_ win: String) -> String { ["five_hour": "5 hours", "seven_day": "Week"][win] ?? Quota.windowName(win).replacingOccurrences(of: " limit", with: "").replacingOccurrences(of: "-day", with: " days") }
    private func percent(_ j: JSON) -> String { "\(Int(j.dbl.rounded()))%" }

    /// What the curve means for the studio's work.
    private var leads: String {
        let full = 100 - window["kept"].dbl, pace = window["pace"], per = pace["per_hour"].dbl, fall = window["to"]
        if window["used"].dbl >= full {
            let since = window["points"].arr.first { $0[1].dbl >= full }.map { ", since \(Crew.when($0[0]))" } ?? ""
            return (window["kept"].dbl > 0 ? "It is in the part kept for you\(since): the studio starts no more work on it" : "It is used up\(since)") + ". It begins again \(Crew.when(fall))."
        }
        guard !pace.isNull else { return "It begins again \(Crew.when(fall)). There are too few readings yet to say how long it lasts." }
        guard per > 0 else { return "Nothing used it in the last \(fmtSpan(pace["over_h"].dbl * 3600)). It begins again \(Crew.when(fall))." }
        let speed = "In the last \(fmtSpan(pace["over_h"].dbl * 3600)) it rose \(String(format: per < 1 ? "%.1f" : "%.0f", per))% an hour. "
        if !pace["full_at"].isNull { return speed + "At that pace the studio stops \(Crew.when(pace["full_at"])), \(fmtSpan(fall.dbl - pace["full_at"].dbl)) before it begins again." }
        return speed + "At that pace it reaches \(percent(pace["end"])) and lasts until it begins again \(Crew.when(fall))."
    }
}

/// What the used part consists of, as far as the readings show: it rose while an agent of the studio ran, or while none did.
private struct ShareLine: View {
    let w: JSON, apps: [JSON]
    private var ran: [String] { Array(Set(w["runs"].arr.map { $0["app"].s })).sorted() }
    var body: some View {
        let s = w["share"], own = ran.isEmpty ? [Theme.accent] : ran.map { Theme.app($0, apps) }
        let parts = [("while the studio's agents ran", s["studio"].dbl, own), ("while they did not", s["rest"].dbl, [Theme.text.opacity(0.25)]), (s["since"].isNull ? "before the first reading" : "at once after it", s["before"].dbl, [Theme.text.opacity(0.12)])].filter { $0.1 >= 0.5 }
        if !parts.isEmpty {
            FlowLayout(spacing: 14) {
                ForEach(parts, id: \.0) { p in
                    HStack(spacing: 6) {
                        HStack(spacing: 2) { ForEach(Array(p.2.enumerated()), id: \.offset) { _, c in RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 9, height: 9) } }
                        Text("\(Int(p.1.rounded()))%").font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.text)
                        Text(p.0).font(.callout).foregroundStyle(Theme.muted)
                    }
                }
                if !s["since"].isNull { Text("The provider set the count back \(Crew.when(s["since"])); this is what came after it.").font(.callout).foregroundStyle(Theme.muted) }
            }
            .help("The provider only says how much is used, not by whom. Your own chats and sessions can have used some of it while the studio's agents ran.")
        }
    }
}

/// The part that is kept for the owner, the reading and what to do when it fails.
private struct PlanDetails: View {
    @EnvironmentObject var store: Store
    let window: JSON, account: JSON
    let changed: () -> Void
    @State private var kept: Double?

    var body: some View {
        let k = account["keychain"], p = account["provider"].s, pool = Quota.pool(window["pool"].s) ?? .null
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
            if !window.isNull {
                LinkFact("Kept for you", "") {
                    Stepper(value: Binding(get: { kept ?? window["kept"].dbl }, set: { kept = $0 }), in: 0...50, step: 1) { Text("\(Int(kept ?? window["kept"].dbl))%").monospacedDigit().foregroundStyle(Theme.text) }
                        .fixedSize().accessibilityLabel("Part kept for you, in percent")
                    Text((Quota.length(window["win"].s) ?? 0) < 86400 ? "of every limit shorter than a day, for all plans" : "of every weekly or longer limit, for all plans").foregroundStyle(Theme.muted)
                }
                LinkFact("Last reading", window["read_at"].dbl > 0 ? "\(Crew.when(window["read_at"])), \(["provider-reported": "from the provider", "estimated": "since then estimated from the studio's own runs", "manual": "typed in", "stale": "too old to rely on"][window["label"].s] ?? window["label"].s)" : "none")
                LinkFact("Counts toward it", pool["members"].s)
                LinkFact("Where to compare", pool["check"].s)
            }
            LinkFact("Sign-in", Self.signIn(k, p))
            LinkFact("If that fails", "") {
                Picker("If the reading fails", selection: Binding(get: { account["fallback"].s }, set: { c in store.act { try Quota.answerFallback(p, c) } })) {
                    Text("Ask me").tag("ask"); Text("Read it another way").tag("always"); Text("Do without").tag("never")
                }.labelsHidden().fixedSize()
                Text(p == "claude" ? "The other way is a tiny run of Claude, about 1.5k tokens." : "The other way is Codex itself on this Mac. It costs no tokens.").foregroundStyle(Theme.muted)
            }
        }
        .padding(.leading, 18)
        .task(id: kept) {        // the last of several clicks counts
            guard let v = kept, v != window["kept"].dbl else { return }
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            let win = window["win"].s
            store.act(key: "reserve", {
                let n = try Quota.setReserve(win, v)
                if n > 0 { _ = try AppState.start() }
                return ["ok": true, "message": J("\(Int(v))% is kept for you now." + (n > 0 ? " \(n) waiting item\(n == 1 ? " looks" : "s look") for room again." : ""))]
            }) { _ in changed() }
        }
        .onChange(of: window["win"].s) { kept = nil }
    }

    /// The permission of the macOS Keychain and what the last reading through it gave.
    private static func signIn(_ k: JSON, _ provider: String) -> String {
        let kc = k["keychain"].s, item = firstNonEmpty(k["item"].s, DirectUsage.items[provider] ?? "")
        let perm = ["allowed": "allowed", "not found": "no saved sign-in found", "denied": "access denied", "no answer": "the question for permission was not answered", "error": "error", "": "not asked yet"][kc] ?? kc
        let fix = kc == "denied" || kc == "no answer" ? ". Press Read now and choose Always Allow, or allow it in Keychain Access › \(item) › Access Control" : ""
        return "\(item) in the Keychain: \(perm)" + (k["ts"].dbl > 0 ? ", \(Crew.when(k["ts"]))" : "") + (k["read"].s == "ok" ? ", read from \(k["source"].s)" : k["read"].s.isEmpty ? "" : ", \(k["read"].s)") + fix
    }
}

/// The used part of a window over its whole time. Under the curve stand the runs of the studio in the colours of their apps, above it the part
/// that is kept for the owner, and a dashed line shows where the present pace leads. The pointer reads the curve; a click on a run opens its item.
private struct BurnChart: View {
    @EnvironmentObject var store: Store
    @Environment(\.openPage) private var openPage
    let w: JSON, apps: [JSON]
    @State private var x: CGFloat?
    private static let left: CGFloat = 38, right: CGFloat = 44, top: CGFloat = 8, plot: CGFloat = 150, height: CGFloat = 194

    private var from: Double { w["from"].dbl }
    private var to: Double { w["to"].dbl }
    private var at: Double { w["at"].dbl }
    private var full: Double { 100 - w["kept"].dbl }

    var body: some View {
        GeometryReader { g in
            let wide = max(1, g.size.width - Self.left - Self.right)
            Canvas { c, size in draw(c, wide) }
                .overlay(alignment: .topLeading) { if let x { hint(x, wide) } }
                .contentShape(Rectangle())
                .onContinuousHover { phase in if case .active(let p) = phase, p.x >= Self.left, p.x <= Self.left + wide { x = p.x } else { x = nil } }
                .onTapGesture { p in if let r = run(time(p.x, wide), slack: (to - from) / wide * 4), r["work"].int > 0 { store.watched[r["app"].s] = r["work"].int; openPage(.app(r["app"].s)) } }
        }
        .frame(height: Self.height)
        .accessibilityElement().accessibilityLabel("\(w["name"].s): \(Int(w["used"].dbl.rounded()))% used, \(Int(w["kept"].dbl))% kept for you, begins again \(Crew.when(w["to"]))")
    }

    private func px(_ t: Double, _ wide: CGFloat) -> CGFloat { Self.left + CGFloat((t - from) / (to - from)) * wide }
    private func py(_ used: Double) -> CGFloat { Self.top + Self.plot * CGFloat(1 - min(100, max(0, used)) / 100) }
    private func time(_ x: CGFloat, _ wide: CGFloat) -> Double { from + Double((x - Self.left) / wide) * (to - from) }
    private func run(_ t: Double, slack: Double) -> JSON? { w["runs"].arr.filter { $0["from"].dbl - slack <= t && t <= $0["to"].dbl + slack }.min { abs($0["from"].dbl - t) < abs($1["from"].dbl - t) } }

    /// The curve at a time: read until now, after that as the pace leads on. Nil before the first reading.
    private func used(_ t: Double) -> Double? {
        let p = w["points"].arr
        if t > at { return w["pace"].isNull ? nil : min(100, w["used"].dbl + w["pace"]["per_hour"].dbl * (t - at) / 3600) }
        guard let after = p.firstIndex(where: { $0[0].dbl >= t }) else { return p.last?[1].dbl }
        if after == 0 { return p[0][0].dbl == t ? p[0][1].dbl : nil }
        let a = p[after - 1], b = p[after], part = (t - a[0].dbl) / max(1, b[0].dbl - a[0].dbl)
        return a[1].dbl + (b[1].dbl - a[1].dbl) * part
    }

    private func draw(_ c: GraphicsContext, _ wide: CGFloat) {
        let base = py(0), end = Self.left + wide
        func line(_ a: CGPoint, _ b: CGPoint) -> Path { Path { $0.move(to: a); $0.addLine(to: b) } }
        func say(_ t: String, _ p: CGPoint, _ anchor: UnitPoint, _ color: Color = Theme.muted) { c.draw(Text(t).font(.caption2).monospacedDigit().foregroundStyle(color), at: p, anchor: anchor) }
        // the part kept for the owner
        if w["kept"].dbl > 0 {
            c.fill(Path(CGRect(x: Self.left, y: py(100), width: wide, height: py(full) - py(100))), with: .color(Theme.warn.opacity(0.10)))
            c.stroke(line(CGPoint(x: Self.left, y: py(full)), CGPoint(x: end, y: py(full))), with: .color(Theme.warn.opacity(0.55)), lineWidth: 1)
            // At the side where the curve is not.
            let early = px(w["points"].arr.first { $0[1].dbl >= full - 4 }?[0].dbl ?? to, wide) < Self.left + 120
            if py(full) - py(100) >= 13 { say("kept for you", CGPoint(x: early ? end - 6 : Self.left + 6, y: (py(full) + py(100)) / 2 + 1), early ? .trailing : .leading, Theme.warn.opacity(0.85)) }
        }
        for v in [0.0, 50] { c.stroke(line(CGPoint(x: Self.left, y: py(v)), CGPoint(x: end, y: py(v))), with: .color(Theme.line), lineWidth: 1); say("\(Int(v))%", CGPoint(x: Self.left - 6, y: py(v)), .trailing) }
        say("100%", CGPoint(x: Self.left - 6, y: py(100) + 2), .trailing)
        for t in ticks { let x = px(t.0, wide); c.stroke(line(CGPoint(x: x, y: base), CGPoint(x: x, y: base + 4)), with: .color(Theme.muted.opacity(0.5)), lineWidth: 1); if x < end - 12 { say(t.1, CGPoint(x: x + 3, y: base + 24), .leading) } }

        let points = w["points"].arr.map { CGPoint(x: px($0[0].dbl, wide), y: py($0[1].dbl)) }
        guard let first = points.first, let last = points.last else { return }
        var curve = Path(); curve.addLines(points)
        var area = curve; area.addLine(to: CGPoint(x: last.x, y: base)); area.addLine(to: CGPoint(x: first.x, y: base)); area.closeSubpath()
        c.fill(area, with: .color(Theme.text.opacity(0.06)))
        for r in w["runs"].arr {
            let a = px(r["from"].dbl, wide), b = max(a + 2, px(r["to"].dbl, wide)), color = Theme.app(r["app"].s, apps)
            var under = c; under.clip(to: area); under.fill(Path(CGRect(x: a, y: Self.top, width: b - a, height: Self.plot)), with: .color(color.opacity(0.42)))
            c.fill(Path(roundedRect: CGRect(x: a, y: base + 7, width: b - a, height: 7), cornerRadius: min(2, (b - a) / 2)), with: .color(color))
        }
        if first.x > Self.left + 3 { c.stroke(line(CGPoint(x: Self.left, y: base), first), with: .color(Theme.muted.opacity(0.6)), style: StrokeStyle(lineWidth: 1.5, dash: [1.5, 4])) }
        if !w["pace"].isNull {
            let fullAt = w["pace"]["per_hour"].dbl > 0 ? at + (100 - w["used"].dbl) / w["pace"]["per_hour"].dbl * 3600 : .infinity
            var lead = line(last, CGPoint(x: px(min(to, fullAt), wide), y: py(w["pace"]["end"].dbl)))
            if fullAt < to { lead.addLine(to: CGPoint(x: end, y: py(100))) }
            c.stroke(lead, with: .color(Theme.muted), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
        }
        c.stroke(curve, with: .color(Theme.text), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        c.fill(Path(ellipseIn: CGRect(x: last.x - 6, y: last.y - 6, width: 12, height: 12)), with: .color(Theme.surface))
        c.fill(Path(ellipseIn: CGRect(x: last.x - 4, y: last.y - 4, width: 8, height: 8)), with: .color(w["used"].dbl >= full ? Theme.warn : Theme.text))
        let room = last.x + 46 < end + Self.right
        c.draw(Text("\(Int(w["used"].dbl.rounded()))%").font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.text), at: CGPoint(x: room ? last.x + 10 : last.x - 10, y: last.y < Self.top + 12 ? last.y + 12 : last.y - 9), anchor: room ? .leading : .trailing)
        if let x { c.stroke(line(CGPoint(x: x, y: Self.top), CGPoint(x: x, y: base + 14)), with: .color(Theme.muted), lineWidth: 1); if let u = used(time(x, wide)) { c.fill(Path(ellipseIn: CGRect(x: x - 4, y: py(u) - 4, width: 8, height: 8)), with: .color(Theme.accent)) } }
    }

    /// Days for a window of days, hours for one of hours.
    private var ticks: [(Double, String)] {
        let cal = Calendar.current, days = (to - from) / 86400
        let (unit, step): (Calendar.Component, Int) = days < 1 ? (.hour, 1) : (.day, days > 10 ? 5 : 1)
        guard var d = cal.dateInterval(of: unit, for: Date(timeIntervalSince1970: from))?.end else { return [] }
        var out: [(Double, String)] = []
        while d.timeIntervalSince1970 < to, out.count < 40 {
            out.append((d.timeIntervalSince1970, unit == .hour ? d.formatted(date: .omitted, time: .shortened) : days > 10 ? d.formatted(.dateTime.day().month(.abbreviated)) : d.formatted(.dateTime.weekday(.abbreviated))))
            guard let n = cal.date(byAdding: unit, value: step, to: d) else { break }
            d = n
        }
        return out
    }

    private func hint(_ x: CGFloat, _ wide: CGFloat) -> some View {
        let t = time(x, wide), r = run(t, slack: (to - from) / wide * 4), u = used(t)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(Date(timeIntervalSince1970: t).formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())).foregroundStyle(Theme.muted)
                Text(u.map { "\(Int($0.rounded()))%" } ?? "not read").font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
                if t > at { Text("at this pace").foregroundStyle(Theme.muted) }
            }
            if let r {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.app(r["app"].s, apps)).frame(width: 8, height: 8)
                    Text(r["work"].int == 0 ? "Studio agent" : "\(r["app"].s) #\(String(r["work"].int)) \(r["title"].s)").lineLimit(1).foregroundStyle(Theme.text)
                }
                Text("\(r["n"].int) run\(r["n"].int == 1 ? "" : "s") in \(fmtSpan(r["to"].dbl - r["from"].dbl))" + (r["work"].int > 0 ? ", click to open" : "")).foregroundStyle(Theme.muted)
            }
        }
        .font(.caption).monospacedDigit().padding(8).frame(width: 250, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.raised)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
        .offset(x: x + 262 > Self.left + wide + Self.right ? x - 262 : x + 12, y: Self.top + 34).allowsHitTesting(false)
    }
}
