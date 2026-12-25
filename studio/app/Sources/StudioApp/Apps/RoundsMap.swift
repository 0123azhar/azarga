// The pipeline of a work item as a map: a column for each station, a row for each round. Every cell holds what really went through it: the changed lines, a
// dot for each test, a slot for each criterion. A red line leads from what did not hold back to the repair, with the cause beside it.
import StudioCore
import SwiftUI

struct RoundsMap: View {
    let p: Track.Picture
    /// When this was read, while somebody works: from then on the clock of the running step goes on by itself.
    let now: Double?
    let stations: [Track.Station], moves: Bool
    /// Only the last round, for one item of many. Its cells have no moment to go to.
    var brief = false
    /// Where the owner wants to look: the end of a step.
    let show: (Double) -> Void
    @State private var all = false
    static let gap: CGFloat = 14

    var body: some View {
        // The last two rounds are large, the ones before are a line each, and the oldest are folded.
        let rounds = p.rounds, hidden = all ? 0 : brief ? max(0, rounds.count - 1) : rounds.count <= 6 ? 0 : rounds.count - 5
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Self.gap) {
                ForEach(stations, id: \.self) { s in
                    let now = rounds.last?.cells.last.map { $0.station == s && $0.state != .good } ?? false
                    HStack(spacing: 5) { Image(systemName: s.icon).accessibilityHidden(true); Text(s.name).lineLimit(1).minimumScaleFactor(0.8) }
                        .font(.caption.weight(.semibold)).foregroundStyle(now ? Theme.text : Theme.muted).frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 6)
            if hidden > 0 {
                Button("\(hidden) earlier round\(hidden == 1 ? "" : "s")") { all = true }.buttonStyle(.borderless).font(.caption).padding(.bottom, 4).help("Show every round of this work")
            }
            if rounds.isEmpty { RoundRow(round: .empty, stations: stations, small: false, open: true, moves: false, now: nil, show: brief ? nil : show) }
            ForEach(rounds.dropFirst(hidden)) { r in
                let small = r.id <= rounds.count - 2, last = r.id == rounds.count, before = r.id > 1 ? rounds[r.id - 2] : nil
                if r.id > hidden + 1 || !r.cause.isEmpty { Way(round: r, before: before, stations: stations, small: small, moves: moves && last) }
                if r.id == 1, !small, let c = r[.build], !c.told.isEmpty { Text("Build: \(c.told)").font(.callout).foregroundStyle(Theme.muted).lineLimit(2).padding(.bottom, 8).help(c.told).textSelection(.enabled) }
                RoundRow(round: r, stations: stations, small: small, open: last && r.cells.last?.state != .good, moves: moves && last, now: now, show: brief ? nil : show)
            }
        }
    }
}

/// From what did not hold down to the repair: the line, the cause, and what the repair did.
private struct Way: View {
    let round: Track.Round, before: Track.Round?, stations: [Track.Station], small: Bool, moves: Bool
    var body: some View {
        let to = round.cells.first.flatMap { stations.firstIndex(of: $0.station) } ?? 0, from = round.from.flatMap { stations.firstIndex(of: $0) }
        ZStack(alignment: .topLeading) {
            if let from { Flow(shape: BackLine(from: from, to: to, of: stations.count, gap: RoundsMap.gap), color: Theme.bad, moves: moves && round.cells.count == 1) }
            else { Flow(shape: BackLine(from: to, to: to, of: stations.count, gap: RoundsMap.gap), color: Theme.muted, moves: false) }
            Beside(column: to, of: stations.count, gap: RoundsMap.gap) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(cause).font(.callout).foregroundStyle(round.from == nil ? Theme.muted : Theme.bad).lineLimit(small ? 1 : 2)
                    if !small, let did { Text(did).font(.callout).foregroundStyle(Theme.muted).lineLimit(2) }
                }
                .padding(.top, 14).padding(.bottom, small ? 5 : 8)
                .help([cause, did].compactMap { $0 }.joined(separator: "\n\n")).textSelection(.enabled)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine).accessibilityLabel("Round \(round.id). \(cause). \(did ?? "")")
    }
    private var cause: String { round.from.map { "\($0.name): \(round.cause)" } ?? "Looked at again" }
    private var did: String? { round[.build].flatMap { $0.told.isEmpty ? nil : "Repair: \($0.told)" } }
}

private struct RoundRow: View {
    let round: Track.Round, stations: [Track.Station], small: Bool, open: Bool, moves: Bool, now: Double?
    let show: ((Double) -> Void)?
    var body: some View {
        let first = round.cells.first.flatMap { stations.firstIndex(of: $0.station) } ?? 0, end = round.cells.last.flatMap { stations.firstIndex(of: $0.station) } ?? -1
        HStack(spacing: 0) {
            ForEach(Array(stations.enumerated()), id: \.element) { i, s in
                if i > 0 { Pipe(state: i <= end && i > first ? .passed : open && i > first && i > end ? .ahead : .none, moves: moves && i == end).frame(width: RoundsMap.gap) }
                Group {
                    if let c = round[s] { StationCell(cell: c, small: small, moves: moves && c.state == .works, now: c.state == .works ? now : nil, show: show) }
                    else if i > first, i < end { Pipe(state: .passed, moves: false) }                                               // this round did not need it
                    else if open, i > end { Socket() }
                    else { Color.clear }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: small ? 10 : 92)
    }
}

/// A place on the way that the work has not reached.
struct Socket: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.muted.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 4])).accessibilityHidden(true)
    }
}

private struct StationCell: View {
    let cell: Track.Cell, small: Bool, moves: Bool, now: Double?
    let show: ((Double) -> Void)?
    @State private var told = false
    @State private var over = false
    var body: some View {
        Button { told = true } label: {
            if small { Capsule().fill(color.opacity(cell.state == .bad ? 0.9 : 0.45)).contentShape(Rectangle()) }
            else {
                VStack(spacing: 3) {
                    contents.frame(maxWidth: .infinity).frame(height: 42)
                    Text(caption).font(.caption.weight(.medium)).foregroundStyle(cell.state == .good ? Theme.text : color).lineLimit(1).minimumScaleFactor(0.75).monospacedDigit().contentTransition(.numericText())
                    clock.font(.caption).foregroundStyle(Theme.muted).lineLimit(1).monospacedDigit()
                }
                .padding(.horizontal, 7).padding(.vertical, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(cell.state == .good ? Color.black.opacity(over ? 0.45 : 0.28) : color.opacity(over ? 0.2 : 0.12)))
                .overlay { Edge(color: color, state: cell.state, moves: moves) }
                .contentShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .buttonStyle(.plain).onHover { over = $0 }
        .help("\(cell.station.name): \(caption)\(cell.why.isEmpty || cell.state != .bad ? "" : "\n" + cell.why)")
        .accessibilityLabel("\(cell.station.name): \(caption)").accessibilityHint("Shows what was done there")
        .popover(isPresented: $told, arrowEdge: .bottom) { CellStory(cell: cell, caption: caption, go: show.map { show in { told = false; show(cell.to ?? .infinity) } }) }
    }

    @ViewBuilder private var clock: some View {
        if let now { TimelineView(.periodic(from: .now, by: 1)) { t in Text(Self.time(cell.seconds + max(0, t.date.timeIntervalSince1970 - now))) } }
        else { Text(cell.state == .waits ? " " : Self.time(cell.seconds)) }
    }
    private var color: Color { switch cell.state { case .works, .waits: return Theme.warn; case .good: return Theme.good; case .bad: return Theme.bad } }

    @ViewBuilder private var contents: some View {
        switch cell.station {
        case .build where !cell.lines.isEmpty: CodeMap(lines: cell.lines, plain: false, scan: false)
        case .review where !cell.lines.isEmpty: CodeMap(lines: cell.lines, plain: true, scan: moves)
        case .test where cell.passed != nil || cell.total > 0, .device where cell.passed != nil: TestDots(passed: cell.passed ?? 0, failed: cell.failed, total: cell.total)
        case .proof where !cell.goals.isEmpty: Slots(goals: cell.goals)
        default: Image(systemName: cell.station.icon).font(.title2).foregroundStyle(color.opacity(0.85)).symbolEffect(.pulse, isActive: moves).frame(maxHeight: .infinity)
        }
    }

    private var caption: String {
        let works = cell.state == .works, bad = cell.state == .bad
        switch cell.station {
        case .plan: return works ? "drawing it" : "ready"
        case .build:
            if cell.added + cell.deleted > 0 { return "+\(cell.added) −\(cell.deleted)" }
            return cell.files > 0 ? "\(cell.files) file\(cell.files == 1 ? "" : "s")" : works ? "at work" : "no change"
        case .test, .device:
            if cell.failed > 0 { return "\(cell.failed) fail\(cell.failed == 1 ? "s" : "")" }
            if let n = cell.passed { return works ? "\(n) so far" : bad ? "does not run" : "\(n) pass" }
            return works ? "starting" : bad ? "does not run" : "runs"
        case .review: return works ? "reading" : bad ? "sent back" : "passes"
        case .you: return cell.state == .waits ? "your turn" : bad ? "still fails" : "you said yes"
        case .proof: return cell.goals.isEmpty ? (bad ? "not yet" : "proven") : "\(cell.goals.filter { $0 }.count) of \(cell.goals.count)"
        case .release: return cell.state == .waits ? "your approval" : works ? "publishing" : bad ? "not out" : "ready"
        }
    }
    static func time(_ s: Double) -> String { s < 1 ? " " : s < 60 ? "\(Int(s)) s" : s < 3600 ? "\(Int(s / 60)) min \(Int(s) % 60) s" : "\(Int(s / 3600)) h \(Int(s / 60) % 60) min" }
}

/// What was done at a station, in the words of who did it.
private struct CellStory: View {
    let cell: Track.Cell, caption: String, go: (() -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Label("\(cell.station.name): \(caption)", systemImage: cell.station.icon).font(.headline); Spacer(minLength: 20); Text(cell.model).font(.caption).foregroundStyle(Theme.muted) }
            if cell.state == .bad, !cell.why.isEmpty { Text(cell.why.prefix(1).uppercased() + cell.why.dropFirst()).foregroundStyle(Theme.bad) }
            if !cell.told.isEmpty { Text(cell.told) }
            ForEach(cell.runs, id: \.self) { Text($0).font(.callout).foregroundStyle(Theme.muted) }
            if let go { Button("Show this moment", action: go).help("The code, the app and the log below as they were at the end of this step") }
        }
        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(16).frame(width: 420, alignment: .leading)
    }
}

// MARK: What is drawn in a cell

/// One dot for each test: lit when it passed, red when it failed, dark while it has not run.
struct TestDots: View {
    let passed: Int, failed: Int, total: Int
    var body: some View {
        Canvas { c, size in
            let n = max(1, total, passed + failed)
            var step: CGFloat = 7
            while step > 1, (n + max(1, Int(size.width / step)) - 1) / max(1, Int(size.width / step)) > Int(size.height / step) { step -= 0.1 }       // as large as all of them fit
            let row = max(1, Int(size.width / step)), rows = (n + row - 1) / row
            let left = (size.width - CGFloat(min(n, row)) * step) / 2, top = max(0, (size.height - CGFloat(rows) * step) / 2), d = step * 0.72
            var lit = Path(), red = Path(), dark = Path()
            for i in 0..<n {
                let dot = CGRect(x: left + CGFloat(i % row) * step, y: top + CGFloat(i / row) * step, width: d, height: d)
                if i < passed { lit.addEllipse(in: dot) } else if i < passed + failed { red.addEllipse(in: dot.insetBy(dx: -step * 0.3, dy: -step * 0.3)) } else { dark.addEllipse(in: dot) }
            }
            c.fill(dark, with: .color(Theme.muted.opacity(0.28))); c.fill(lit, with: .color(Theme.good)); c.fill(red, with: .color(Theme.bad))
        }
        .accessibilityHidden(true)
    }
}

/// The changed lines as in the margin of an editor: each stroke is one line of code, as long as it is.
private struct CodeMap: View {
    let lines: [Track.CodeLine], plain: Bool, scan: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !scan)) { t in
            Canvas { c, size in
                let pitch = min(6, max(2.6, size.height / CGFloat(max(1, lines.count)))), rows = max(1, Int(size.height / pitch + 0.01)), columns = min(4, max(1, (lines.count + rows - 1) / rows)), fit = min(lines.count, rows * columns)
                let w = size.width / CGFloat(max(2, columns)), left = (size.width - w * CGFloat(columns)) / 2, top = max(0, (size.height - CGFloat(min(rows, fit)) * pitch) / 2)
                for i in 0..<fit {
                    let l = lines[i * lines.count / fit], text = l.text.drop { $0 == " " }, deep = CGFloat(min(24, l.text.count - text.count)), long = CGFloat(min(80, text.count))
                    let x = left + CGFloat(i / rows) * w + deep / 80 * w, r = CGRect(x: x, y: top + CGFloat(i % rows) * pitch, width: max(1.5, min(w - 4 - deep / 80 * w, long / 80 * w)), height: pitch * 0.58)
                    c.fill(Path(r), with: .color(plain ? Theme.accent.opacity(0.65) : l.mark == "-" ? Theme.bad.opacity(0.75) : Theme.good.opacity(0.8)))
                }
                if scan {
                    let y = size.height * (0.5 + 0.5 * sin(t.date.timeIntervalSinceReferenceDate * 1.6))
                    c.fill(Path(CGRect(x: 0, y: y - 1, width: size.width, height: 2)), with: .color(Theme.warn))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// A slot for each criterion, filled once it is proven.
private struct Slots: View {
    let goals: [Bool]
    var body: some View {
        Canvas { c, size in
            let n = goals.count, row = n <= 4 ? n : (n + 1) / 2, rows = (n + row - 1) / row, step = min(20, size.width / CGFloat(row), size.height / CGFloat(rows)), side = step * 0.8
            let left = (size.width - step * CGFloat(row)) / 2, top = (size.height - step * CGFloat(rows)) / 2
            for (i, ok) in goals.enumerated() {
                let r = CGRect(x: left + CGFloat(i % row) * step + (step - side) / 2, y: top + CGFloat(i / row) * step + (step - side) / 2, width: side, height: side), box = Path(roundedRect: r, cornerRadius: side * 0.25)
                guard ok else { c.stroke(box, with: .color(Theme.muted.opacity(0.7)), lineWidth: 1.2); continue }
                c.fill(box, with: .color(Theme.good))
                var tick = Path()
                tick.move(to: CGPoint(x: r.minX + side * 0.25, y: r.midY)); tick.addLine(to: CGPoint(x: r.minX + side * 0.43, y: r.minY + side * 0.68)); tick.addLine(to: CGPoint(x: r.minX + side * 0.76, y: r.minY + side * 0.32))
                c.stroke(tick, with: .color(.black.opacity(0.75)), style: StrokeStyle(lineWidth: max(1.2, side * 0.12), lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: Lines

struct Edge: View {
    let color: Color, state: Track.Cell.State, moves: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !moves)) { t in
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(color.opacity(state == .good ? 0.35 : 0.95), style: StrokeStyle(lineWidth: state == .good ? 1 : 1.5, dash: state == .works ? [9, 5] : [], dashPhase: moves ? -t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 14) * 14 : 0))
        }
        .accessibilityHidden(true)
    }
}

/// Between two stations.
struct Pipe: View {
    enum State { case none, passed, ahead }
    let state: State, moves: Bool
    var body: some View {
        switch state {
        case .none: Color.clear
        case .passed: Flow(shape: Straight(), color: Theme.good, moves: moves)
        case .ahead: Straight().stroke(Theme.muted.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 4])).accessibilityHidden(true)
        }
    }
}
private struct Straight: Shape {
    func path(in r: CGRect) -> Path { Path { $0.move(to: CGPoint(x: r.minX, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) } }
}
/// Out of the bottom of one column, back to another, and down into it.
private struct BackLine: Shape {
    let from: Int, to: Int, of: Int, gap: CGFloat
    static func middle(_ i: Int, _ of: Int, _ gap: CGFloat, _ width: CGFloat) -> CGFloat { let w = (width - gap * CGFloat(of - 1)) / CGFloat(max(1, of)); return (w + gap) * CGFloat(i) + w / 2 }
    func path(in r: CGRect) -> Path {
        let a = Self.middle(from, of, gap, r.width), b = Self.middle(to, of, gap, r.width), y: CGFloat = 8
        return Path { p in
            p.move(to: CGPoint(x: a, y: 0))
            if a != b {
                p.addArc(tangent1End: CGPoint(x: a, y: y), tangent2End: CGPoint(x: b, y: y), radius: 6)
                p.addArc(tangent1End: CGPoint(x: b, y: y), tangent2End: CGPoint(x: b, y: r.maxY), radius: 6)
            }
            p.addLine(to: CGPoint(x: b, y: r.maxY))
        }
    }
}
/// A line, and on it what is under way.
private struct Flow<S: Shape>: View {
    let shape: S, color: Color, moves: Bool
    var body: some View {
        ZStack {
            shape.stroke(color.opacity(0.75), lineWidth: 1.5)
            if moves {
                TimelineView(.animation(minimumInterval: 1 / 30)) { t in
                    shape.stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [0.1, 16], dashPhase: -(t.date.timeIntervalSinceReferenceDate * 40).truncatingRemainder(dividingBy: 16.1)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
/// Puts its content right of the middle of a column.
private struct Beside: Layout {
    let column: Int, of: Int, gap: CGFloat
    private func start(_ width: CGFloat) -> CGFloat { BackLine.middle(column, of, gap, width) + 12 }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 600
        return CGSize(width: w, height: subviews.first?.sizeThatFits(ProposedViewSize(width: max(0, w - start(w)), height: nil)).height ?? 0)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: b.minX + start(b.width), y: b.minY), proposal: ProposedViewSize(width: max(0, b.width - start(b.width)), height: b.height))
    }
}
