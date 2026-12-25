// The first card of an app's page: its work item on the way through the pipeline, live or played again. Who works on what now, the rounds and what caused
// them (`RoundsMap`), the code as it is written, the app as the studio last saw it, and what the owner asked for. Nothing here asks a model.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct TrackCard: View {
    @EnvironmentObject var store: Store
    let slug: String
    @State private var plan: Track.Plan?
    @State private var mark = ""
    /// Where on the line the owner looks; nil: at the end, which is now while somebody works.
    @State private var place: Double?
    @State private var playing = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let plan {
                let p = plan.at(place.map(plan.moment) ?? .infinity), moves = !calm && !store.still && (p.live || playing)
                Card {
                    head(plan, p)
                    CrewLine(p: p, plan: plan, past: place != nil, moves: moves)
                    RoundsMap(p: p, now: p.live && !store.still ? plan.to : nil, stations: plan.stations, moves: moves) { t in (place, playing) = (t >= plan.to ? nil : plan.share(t), false) }
                    TimeLine(plan: plan, place: $place, playing: $playing)
                    if !p.code.isEmpty || !p.shot.isEmpty { Bench(p: p) }
                    HStack(alignment: .top, spacing: 18) {
                        if !p.goals.isEmpty { Wanted(goals: p.goals).frame(maxWidth: .infinity, alignment: .leading) }
                        Feed(events: p.feed, still: store.still).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .animation(calm || store.still ? nil : .easeOut(duration: 0.35), value: p)
            }
        }
        .task(id: "\(slug) \(store.watched[slug] ?? 0)") { await watch() }
        .task(id: playing) { await play() }
    }

    private func head(_ plan: Track.Plan, _ p: Track.Picture) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if p.live { Chip(text: "● Live", color: Theme.good, filled: true) }
            else { Chip(text: place != nil || store.watched[slug] != nil ? "Looking back" : plan.live ? "Live" : plan.needsOwner || plan.needsApproval ? "Waits for you" : "Last work", color: place != nil || store.watched[slug] != nil ? Theme.accent : plan.needsOwner || plan.needsApproval ? Theme.warn : Theme.muted) }
            Text("#\(plan.work)").foregroundStyle(Theme.muted).monospacedDigit()
            Text(plan.title).font(.headline).foregroundStyle(Theme.text).lineLimit(2).textSelection(.enabled).help(plan.title)
            Spacer(minLength: 8)
            if store.watched[slug] != nil { Button("Latest work") { store.watched[slug] = nil }.buttonStyle(.borderless).help("Back to what is made now, or was made last") }
            Button { openWindow(id: "terminal", value: plan.work) } label: { Image(systemName: "text.alignleft") }
                .buttonStyle(.borderless).accessibilityLabel("Open the activity of #\(plan.work)").help("Everything the studio wrote down about this work, its files, and a shell")
        }
    }

    /// Looks for news once a second while somebody works. An app at rest is asked less often.
    private func watch() async {
        (plan, mark, place, playing) = (nil, "", nil, false)
        while !Task.isCancelled {
            if let new = await store.track(slug, since: mark), !Task.isCancelled {
                if new.plan.work != plan?.work { (place, playing) = (nil, false) }
                (plan, mark) = (new.plan, new.mark)
            }
            if store.still { place = store.trackPlace; return }
            try? await Task.sleep(for: .seconds(plan?.live == true ? 1 : 4))
        }
    }

    /// The whole work in half a minute or less.
    private func play() async {
        guard playing, let plan else { return }
        let minutes = plan.shifts.reduce(0) { $0 + $1.upperBound - $1.lowerBound } / 60, long = min(30, max(10, minutes * 2)), began = Date(), from = place ?? 0
        while !Task.isCancelled {
            let now = from + Date().timeIntervalSince(began) / long
            if now >= 1 { place = nil; playing = false; return }
            place = now
            try? await Task.sleep(for: .milliseconds(80))
        }
    }
}

/// Who works, at what, for how long: the one line to read from across the room.
struct CrewLine: View {
    let p: Track.Picture, plan: Track.Plan, past: Bool, moves: Bool
    var body: some View {
        let busy = p.live || past
        HStack(spacing: 12) {
            Image(systemName: busy ? p.icon : plan.needsOwner || plan.needsApproval ? "person.fill.checkmark" : "moon.zzz.fill").font(.title2).foregroundStyle(busy ? Theme.warn : Theme.muted)
                .frame(width: 44, height: 44).background(Circle().fill((busy ? Theme.warn : Theme.muted).opacity(0.13)))
                .symbolEffect(.pulse, isActive: moves).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(headline).font(.title3.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(numbers).font(.callout).foregroundStyle(Theme.muted).monospacedDigit().lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
    /// The same in one line, for an item in a list.
    static func told(_ p: Track.Picture, _ plan: Track.Plan) -> String {
        let c = CrewLine(p: p, plan: plan, past: false, moves: false)
        return p.rounds.isEmpty ? "Not started yet" : [c.headline, c.numbers].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }
    private var headline: String {
        if p.live || past { return "\(p.crew) \(p.doing)" }
        let all = p.goals.count, open = p.goals.filter { $0.state == .yours }.count
        if plan.needsOwner { return open > 0 ? "Built. \(open == 1 ? "One check is" : "\(open) checks are") left for you" : "Built, and ready for you to try" }
        if plan.needsApproval { return "Ready. It goes on when you approve" }
        if plan.done { return all > 0 && p.proven == all ? "Finished: everything you asked for is proven" : "Finished. Nobody is at work now" }
        return plan.stopped ? "Stopped before it was finished" : "Nobody is at work now"
    }
    private var numbers: String {
        var out: [String] = []
        if !p.goals.isEmpty { out.append("\(p.proven) of \(p.goals.count) proven") }
        if p.rounds.count > 1 { out.append(p.live || past ? "round \(p.rounds.count)" : "\(p.rounds.count) rounds") }
        if !p.files.isEmpty {
            let (add, del) = p.files.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.deleted) }
            out.append("\(p.files.count) file\(p.files.count == 1 ? "" : "s")" + (add + del > 0 ? " +\(add) −\(del)" : ""))
        }
        if let n = p.passed { out.append("\(n) tests pass" + (p.failed > 0 ? ", \(p.failed) fail" : "")) }
        if p.minutes >= 1 { out.append("\(Int(p.minutes)) min") }
        if p.live, !p.model.isEmpty { out.append(p.model) }
        if !p.live, !past { out.append("ended \(plan.to.formattedDay)") }
        return out.joined(separator: "  ·  ")
    }
}

extension Double {
    /// "10:26", or with its day when that is not today.
    var formattedDay: String {
        let d = Date(timeIntervalSince1970: self)
        return Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened) : d.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}

/// What the owner asked for, and what proves it.
private struct Wanted: View {
    let goals: [Track.Goal]
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("What you asked for").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).accessibilityAddTraits(.isHeader)
            ForEach(Array(goals.enumerated()), id: \.element.id) { i, g in
                let n = note(g)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: n.1).font(.callout).foregroundStyle(n.2).frame(width: 16).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(i + 1). \(g.text)").font(.callout).foregroundStyle(g.state == .proven ? Theme.text : Theme.muted).lineLimit(goals.count > 7 ? 1 : 2)
                        Text(n.0).font(.caption).foregroundStyle(n.2).lineLimit(1)
                    }
                }
                .help(g.text + (g.by.isEmpty ? "" : "\n" + g.by))
                .accessibilityElement(children: .ignore).accessibilityLabel("\(i + 1). \(g.text): \(n.0)")
            }
        }
    }
    private func note(_ g: Track.Goal) -> (String, String, Color) {
        switch g.state {
        case .proven: return (g.by.isEmpty ? "proven" : g.by, "checkmark.square.fill", Theme.good)
        case .failed: return (g.by.isEmpty ? "does not hold" : g.by, "xmark.square", Theme.bad)
        case .yours: return ("only you can see this one", "person.crop.square", Theme.warn)
        case .open: return ("no proof yet", "square", Theme.muted)
        case .closed: return ("closed without a proof of its own", "minus.square", Theme.muted)
        }
    }
}

/// What happened, the newest first.
private struct Feed: View {
    let events: [Track.Event], still: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("What happens").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).accessibilityAddTraits(.isHeader)
            ForEach(Array(events.filter { $0.kind != .begin && $0.kind != .end }.suffix(7).reversed().enumerated()), id: \.element.id) { i, e in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: Self.icon(e)).font(.caption).foregroundStyle(Self.color(e)).frame(width: 16).accessibilityHidden(true)
                    Text(e.kind == .say ? "“\(e.text)”" : e.text.prefix(1).uppercased() + e.text.dropFirst() + (e.count > 1 && e.kind != .read ? " ×\(e.count)" : ""))
                        .font(.callout).italic(e.kind == .say).foregroundStyle(i == 0 ? Theme.text : Theme.muted).lineLimit(e.kind == .say ? 3 : 2).textSelection(.enabled).help(e.text)
                    Spacer(minLength: 4)
                    Text(e.ts.formattedClock).font(.caption).monospacedDigit().foregroundStyle(Theme.muted)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }
    static func icon(_ e: Track.Event) -> String {
        switch e.kind {
        case .begin, .end: return "flag"
        case .read: return "book"
        case .change: return "pencil"
        case .test: return e.ok == false ? "xmark.circle.fill" : e.ok == true ? "checkmark.circle.fill" : "hammer"
        case .look: return "hand.tap"
        case .device: return "iphone"
        case .say: return "quote.bubble"
        case .review: return "eye"
        case .note: return "note.text"
        case .warn: return "exclamationmark.triangle"
        }
    }
    static func color(_ e: Track.Event) -> Color {
        switch e.kind {
        case .change: return Theme.warn
        case .test: return e.ok == false ? Theme.bad : e.ok == true ? Theme.good : Theme.muted
        case .warn: return Theme.bad
        case .say, .review, .look: return Theme.accent
        default: return Theme.muted
        }
    }
}

extension Double {
    var formattedClock: String { Date(timeIntervalSince1970: self).formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute()) }
}

/// The app as the studio last saw it, beside the code of the last change.
private struct Bench: View {
    let p: Track.Picture
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if !p.shot.isEmpty {
                VStack(spacing: 5) {
                    Shot(path: p.shot)
                    Text("the app at \(p.shotAt.formattedClock)").font(.caption).foregroundStyle(Theme.muted)
                }
            }
            if !p.code.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right").font(.caption2).accessibilityHidden(true)
                        Text(p.codeFile).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(p.codeFrom.isEmpty ? "being written" : "in commit \(p.codeFrom)").foregroundStyle(p.codeFrom.isEmpty ? Theme.warn : Theme.muted)
                    }
                    .font(.caption).foregroundStyle(Theme.muted)
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(p.code.prefix(p.shot.isEmpty ? 9 : 14).enumerated()), id: \.offset) { _, l in
                            Text(verbatim: "\(l.mark) \(l.text)").font(.caption.monospaced()).lineLimit(1)
                                .foregroundStyle(l.mark == "+" ? Theme.good : l.mark == "-" ? Theme.bad.opacity(0.8) : Theme.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(l.mark == "+" ? Theme.good.opacity(0.07) : l.mark == "-" ? Theme.bad.opacity(0.06) : .clear)
                        }
                        if p.code.count > 14 { Text(p.code.count == 15 ? "… 1 more line" : "… \(p.code.count - 14) more lines").font(.caption).foregroundStyle(Theme.muted) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.28)))
    }
}

private struct Shot: View {
    let path: String
    @State private var image: NSImage?
    @State private var large = false
    var body: some View {
        Group {
            if let image {
                Button { large = true } label: {
                    Image(nsImage: image).resizable().frame(width: fit(image).width, height: fit(image).height).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
                }
                .buttonStyle(.plain).accessibilityLabel("The app on its last picture").accessibilityHint("Shows it larger")
                .popover(isPresented: $large) { Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 900, maxHeight: 760).padding(12) }
            } else { Color.clear.frame(width: 97, height: 210) }
        }
        .onChange(of: path, initial: true) { image = NSImage(contentsOfFile: path) }
    }
    private func fit(_ i: NSImage) -> CGSize {
        let k = min(240 / max(1, i.size.width), 210 / max(1, i.size.height))
        return CGSize(width: i.size.width * k, height: i.size.height * k)
    }
}

/// The work from its beginning to now, in the colours of who worked. Drag to look back, or play it.
private struct TimeLine: View {
    let plan: Track.Plan
    @Binding var place: Double?
    @Binding var playing: Bool
    static let groups: [(name: String, nodes: Set<String>, color: Color)] = [
        ("Building and repairs", ["research", "decide", "plan", "build", "quick_fix", "debug"], Theme.series[0]),
        ("Tests", ["verify", "device"], Theme.series[1]), ("Review", ["qa", "audit", "acceptance_gate", "package", "release"], Theme.series[2])]

    var body: some View {
        let at = place ?? 1
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button { if playing { playing = false } else { if place == nil { place = 0 }; playing = true } } label: { Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 14) }
                    .buttonStyle(.borderless).accessibilityLabel(playing ? "Stop" : "Play this work again")
                    .help(playing ? "Stop here" : "Watch this work again in half a minute: how it was built, checked and repaired")
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.raised)
                        ForEach(Array(plan.pieces.enumerated()), id: \.offset) { _, p in
                            let color = Self.groups.first { $0.nodes.contains(p.node) }?.color ?? Theme.muted
                            Rectangle().fill(color.opacity(p.from <= at ? 0.95 : 0.35)).frame(width: max(1.5, g.size.width * (p.to - p.from))).offset(x: g.size.width * p.from)
                        }
                        Capsule().fill(Theme.text).frame(width: 3, height: 18).offset(x: min(g.size.width - 3, max(0, g.size.width * at - 1.5)))
                    }
                    .clipShape(Rectangle().inset(by: -5))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        playing = false
                        let x = v.location.x / max(1, g.size.width)
                        place = x >= 0.995 ? nil : max(0, x)
                    })
                }
                .frame(height: 10)
                .accessibilityElement().accessibilityLabel("Time line of this work").accessibilityValue("\(Int(at * 100)) percent")
                .accessibilityAdjustableAction { d in playing = false; let n = at + (d == .increment ? 0.05 : -0.05); place = n >= 1 ? nil : max(0, n) }
                Button(plan.live ? "Now" : "End") { (place, playing) = (nil, false) }.buttonStyle(.borderless).disabled(place == nil).help(plan.live ? "Back to what happens now" : "Back to how it stands")
            }
            HStack(spacing: 14) {
                ForEach(Self.groups, id: \.name) { g in
                    HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(g.color).frame(width: 9, height: 9); Text(g.name) }
                }
                Spacer()
                Text(place.map { plan.moment($0).formattedDay } ?? "").monospacedDigit()
            }
            .font(.caption).foregroundStyle(Theme.muted)
        }
    }
}
