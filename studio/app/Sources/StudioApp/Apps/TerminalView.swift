// The app's own terminal (as in VS Code): TermSession runs a child on a pty (StudioCore.Pty) and keeps its screen
// (StudioCore.TermScreen); TermNSView draws it and turns keys, paste, selection and scrolling into terminal input.
// WorkTerminalWindow is the window a work item opens: its live activity, then a shell in the app's folder.
@_spi(Internal) import SwilChainTools
import AppKit
import Combine
import StudioCore
import SwiftUI

/// One terminal: the child process and its screen. Starts once the view knows its size, so output is laid out for it.
final class TermSession: ObservableObject {
    let screen = TermScreen()
    @Published var exit: Int32?
    var onChange: (() -> Void)?
    private var pty: Pty?
    private var args: [String] = [], cwd = "", sized = false

    /// Set what to run. No-op while it is already running.
    func configure(_ args: [String], cwd: String) {
        guard pty == nil else { return }
        self.args = args; self.cwd = cwd
        if sized { start() }
    }

    func resize(cols: Int, rows: Int) {
        screen.resize(cols: cols, rows: rows)
        pty?.resize(cols: screen.cols, rows: screen.rows)
        sized = true
        if pty == nil, exit == nil, !args.isEmpty { start() }
        onChange?()
    }

    func restart() { stop(); if sized, !args.isEmpty { start() } }

    private func start() {
        exit = nil
        screen.feed("\u{1B}c\u{1B}[3J")
        guard let p = Pty(args, cwd: cwd, env: WorkTerminal.environment(), cols: screen.cols, rows: screen.rows) else {
            screen.feed("Cannot start \(args.first ?? "the shell").\r\n"); exit = 127; onChange?(); return
        }
        p.onData = { [weak self] d in self?.screen.feed(d); self?.onChange?() }
        p.onExit = { [weak self, weak p] code in
            guard let self, let p, self.pty === p else { return }
            self.pty = nil
            self.screen.feed("\r\n\u{1B}[0;2m[Ended\(code == 0 ? "" : " with code \(code)"). Press Return to start again.]\u{1B}[0m")
            self.exit = code; self.onChange?()
        }
        screen.onReply = { [weak p] in p?.write($0) }
        pty = p
        onChange?()
    }

    func stop() { pty?.close(); pty = nil }
    func send(_ s: String) { pty?.write(s) }
    deinit { pty?.close() }
}

final class TermNSView: NSView {
    private let session: TermSession
    private let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private let bold = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)
    private var cell = CGSize(width: 8, height: 16), kern: CGFloat = 0
    private let pad: CGFloat = 8
    private var scroll = 0, wheel: CGFloat = 0                       // rows scrolled back from the newest line
    private var anchor: (row: Int, col: Int)?, head: (row: Int, col: Int)?

    private static func hex(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
    private static let back = hex(0x131314), fore = hex(0xE3E3E3), selection = hex(0x264F78)
    private static let ansi: [NSColor] = [0x000000, 0xCD3131, 0x0DBC79, 0xE5E510, 0x2472C8, 0xBC3FBC, 0x11A8CD, 0xE5E5E5,
                                          0x666666, 0xF14C4C, 0x23D18B, 0xF5F543, 0x3B8EEA, 0xD670D6, 0x29B8DB, 0xFFFFFF].map(hex)
    private static func colour(_ c: UInt32) -> NSColor? {
        switch c >> 24 {
        case 1:
            let n = Int(c & 0xFF)
            if n < 16 { return ansi[n] }
            if n >= 232 { let g = UInt32(8 + (n - 232) * 10); return hex(g << 16 | g << 8 | g) }
            let i = n - 16, lv: [UInt32] = [0, 95, 135, 175, 215, 255]
            return hex(lv[i / 36] << 16 | lv[i / 6 % 6] << 8 | lv[i % 6])
        case 2: return hex(c & 0xFFFFFF)
        default: return nil
        }
    }

    init(session: TermSession) {
        self.session = session
        super.init(frame: .zero)
        let adv = ("W" as NSString).size(withAttributes: [.font: font]).width
        cell = CGSize(width: ceil(adv * 2) / 2, height: ceil(font.ascender - font.descender + font.leading))
        kern = cell.width - adv
        session.onChange = { [weak self] in self?.needsDisplay = true }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        guard s.width > 120, s.height > 60 else { return }
        session.resize(cols: Int((s.width - 2 * pad) / cell.width), rows: Int((s.height - 2 * pad) / cell.height))
    }

    // MARK: Drawing

    private var firstRow: Int { session.screen.totalRows - session.screen.rows - scroll }
    private var selected: (a: (row: Int, col: Int), b: (row: Int, col: Int))? {
        guard let a = anchor, let b = head else { return nil }
        return (a.row, a.col) <= (b.row, b.col) ? (a, b) : (b, a)
    }

    override func draw(_ dirty: NSRect) {
        Self.back.setFill(); bounds.fill()
        let s = session.screen, first = firstRow, sel = selected
        scroll = min(scroll, s.scrollback.count)
        func isSel(_ r: Int, _ c: Int) -> Bool {
            guard let sel else { return false }
            return (r, c) >= (sel.a.row, sel.a.col) && (r, c) <= (sel.b.row, sel.b.col)
        }
        for r in 0..<s.rows {
            let yy = pad + CGFloat(r) * cell.height
            guard yy < dirty.maxY, yy + cell.height > dirty.minY else { continue }
            let line = s.row(first + r)
            var c = 0
            while c < line.count {
                let a = line[c]
                if a.flags & TermCell.wideTail != 0 { c += 1; continue }
                let picked = isSel(first + r, c)
                var e = c + 1
                if e < line.count, line[e].flags & TermCell.wideTail != 0 { e += 1 }
                else if a.ch.isASCII {                              // one run per stretch of plain text in one style
                    while e < line.count, line[e].ch.isASCII, line[e].fg == a.fg, line[e].bg == a.bg, line[e].flags == a.flags,
                          isSel(first + r, e) == picked { e += 1 }
                }
                var fg = Self.colour(a.fg) ?? Self.fore, bg = Self.colour(a.bg)
                if a.flags & TermCell.inverse != 0 { (fg, bg) = (bg ?? Self.back, fg) }
                if picked { bg = Self.selection }
                if a.flags & TermCell.dim != 0 { fg = fg.withAlphaComponent(0.6) }
                let at = NSPoint(x: pad + CGFloat(c) * cell.width, y: yy)
                if let bg { bg.setFill(); NSRect(x: at.x, y: yy, width: CGFloat(e - c) * cell.width, height: cell.height).fill() }
                let decorated = a.flags & (TermCell.underline | TermCell.strike) != 0
                let str = String(line[c..<e].filter { $0.flags & TermCell.wideTail == 0 }.map(\.ch))
                if decorated || str.contains(where: { $0 != " " }) {
                    var f = a.flags & TermCell.bold != 0 ? bold : font
                    if a.flags & TermCell.italic != 0 { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
                    var attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: fg, .kern: kern]
                    if a.flags & TermCell.underline != 0 { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                    if a.flags & TermCell.strike != 0 { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                    NSAttributedString(string: str, attributes: attrs).draw(at: at)
                }
                c = e
            }
        }
        if s.cursorVisible, scroll == 0, session.exit == nil {
            let r = NSRect(x: pad + CGFloat(s.x) * cell.width, y: pad + CGFloat(s.y) * cell.height, width: cell.width, height: cell.height)
            if window?.firstResponder === self, window?.isKeyWindow == true { Self.fore.withAlphaComponent(0.55).setFill(); r.fill() }
            else { Self.fore.withAlphaComponent(0.55).setStroke(); NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5)).stroke() }
        }
    }

    // MARK: Keyboard

    override func keyDown(with e: NSEvent) {
        let m = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if m.contains(.command) { super.keyDown(with: e); return }
        if session.exit != nil { if [36, 76].contains(e.keyCode) { scroll = 0; anchor = nil; head = nil; session.restart() }; return }
        let shift = m.contains(.shift), opt = m.contains(.option), ctrl = m.contains(.control)
        let mod = 1 + (shift ? 1 : 0) + (opt ? 2 : 0) + (ctrl ? 4 : 0)
        let ss3 = session.screen.appCursorKeys ? "\u{1B}O" : "\u{1B}["
        func arrow(_ k: String) -> String { mod == 1 ? ss3 + k : "\u{1B}[1;\(mod)\(k)" }
        let out: String?
        switch e.keyCode {
        case 126: out = arrow("A")
        case 125: out = arrow("B")
        case 124: out = opt && mod == 3 ? "\u{1B}f" : arrow("C")           // Option-arrow: move by word
        case 123: out = opt && mod == 3 ? "\u{1B}b" : arrow("D")
        case 115: out = arrow("H")
        case 119: out = arrow("F")
        case 116, 121:
            if shift { page(e.keyCode == 116 ? 1 : -1); return }
            out = e.keyCode == 116 ? "\u{1B}[5~" : "\u{1B}[6~"
        case 36, 76: out = "\r"
        case 48: out = shift ? "\u{1B}[Z" : "\t"
        case 51: out = opt ? "\u{1B}\u{7F}" : "\u{7F}"                     // Option-Delete: delete a word
        case 117: out = "\u{1B}[3~"
        case 53: out = "\u{1B}"
        case 122: out = "\u{1B}OP"
        case 120: out = "\u{1B}OQ"
        case 99: out = "\u{1B}OR"
        case 118: out = "\u{1B}OS"
        default: out = e.characters
        }
        guard let out, !out.isEmpty else { return }
        scroll = 0; anchor = nil; head = nil
        session.send(out)
        needsDisplay = true
    }

    private func page(_ dir: Int) {
        scroll = min(max(0, scroll + dir * max(1, session.screen.rows - 1)), session.screen.scrollback.count)
        needsDisplay = true
    }

    @objc func copy(_ sender: Any?) {
        guard let sel = selected else { return }
        let s = session.screen
        let text = (sel.a.row...sel.b.row).map { r in
            s.text(row: r, from: r == sel.a.row ? sel.a.col : 0, to: r == sel.b.row ? sel.b.col + 1 : .max)
        }.joined(separator: "\n")
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        guard session.exit == nil, let t = NSPasteboard.general.string(forType: .string), !t.isEmpty else { return }
        let body = t.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        scroll = 0
        session.send(session.screen.bracketedPaste ? "\u{1B}[200~" + body.replacingOccurrences(of: "\u{1B}", with: "") + "\u{1B}[201~" : body)
    }

    override func selectAll(_ sender: Any?) {
        anchor = (0, 0); head = (session.screen.totalRows - 1, session.screen.cols - 1); needsDisplay = true
    }

    // MARK: Mouse

    private func cellAt(_ e: NSEvent) -> (row: Int, col: Int) {
        let p = convert(e.locationInWindow, from: nil), s = session.screen
        return (firstRow + min(max(0, Int((p.y - pad) / cell.height)), s.rows - 1), min(max(0, Int((p.x - pad) / cell.width)), s.cols - 1))
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let at = cellAt(e), line = session.screen.row(at.row)
        switch e.clickCount {
        case 2:                                                    // word
            func word(_ i: Int) -> Bool { i >= 0 && i < line.count && !" \t\"'()[]{}<>|;".contains(line[i].ch) }
            var a = at.col, b = at.col
            if word(a) { while word(a - 1) { a -= 1 }; while word(b + 1) { b += 1 } }
            anchor = (at.row, a); head = (at.row, b)
        case 3: anchor = (at.row, 0); head = (at.row, max(0, line.count - 1))
        default: anchor = at; head = nil
        }
        needsDisplay = true
    }
    override func mouseDragged(with e: NSEvent) { head = cellAt(e); needsDisplay = true }

    override func scrollWheel(with e: NSEvent) {
        wheel += e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * cell.height
        let n = Int(wheel / cell.height)
        guard n != 0 else { return }
        wheel -= CGFloat(n) * cell.height
        let s = session.screen
        if s.altScreen {                                           // full-screen programs scroll themselves: send arrows
            session.send(String(repeating: (s.appCursorKeys ? "\u{1B}O" : "\u{1B}[") + (n > 0 ? "A" : "B"), count: min(abs(n), 20)))
        } else {
            scroll = min(max(0, scroll + n), s.scrollback.count); needsDisplay = true
        }
    }
}

struct TerminalView: NSViewRepresentable {
    let session: TermSession
    func makeNSView(context: Context) -> TermNSView { TermNSView(session: session) }
    func updateNSView(_ v: TermNSView, context: Context) {}
}

/// A work item's own window: a real terminal that follows its live activity (Ctrl-C gives a shell in the app's folder),
/// the step timeline and the app's files (FilesView.swift). Closing the window ends the terminal.
struct WorkTerminalWindow: View {
    @EnvironmentObject var store: Store
    let id: Int
    @StateObject private var term = TermSession()
    @State private var seen: WorkGlance?
    @State private var gone = false
    @State private var tab = 0
    @State private var root = ""

    var body: some View {
        let g = seen ?? WorkGlance(), running = g.state == "running"
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("#\(id)  \(g.title)").font(.headline).foregroundStyle(Theme.text).lineLimit(1).textSelection(.enabled).help(g.title)
                if !g.state.isEmpty { Chip(text: g.state.replacingOccurrences(of: "_", with: " "), color: Color.result(running ? "cur" : g.state)) }
                Spacer()
                Picker("Show", selection: $tab) { Text("Terminal").tag(0); Text("Timeline").tag(1); Text("Files").tag(2) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Button { tab = 0; term.restart() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Start the terminal again")
                    .buttonStyle(.borderless).help("Start the terminal again: live activity first, Ctrl-C for a shell")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            if gone { Text("This work item is not in the studio any more.").font(.callout).foregroundStyle(Theme.warn).padding(.horizontal, 12).padding(.bottom, 6) }
            if !g.why.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Label(g.why, systemImage: "hourglass").font(.callout).foregroundStyle(Theme.warn).lineLimit(3).textSelection(.enabled).help(g.why)
                    Spacer(minLength: 0)
                    AnswerButton(work: id)
                }
                .padding(.horizontal, 12).padding(.bottom, 6)
            }
            if !g.progress.isEmpty {
                Text(g.progress).font(.caption).foregroundStyle(Theme.muted).lineLimit(2).textSelection(.enabled).padding(.horizontal, 12).padding(.bottom, 6)
            }
            Divider().overlay(Theme.line)
            NoticeBar()
            ZStack {
                TerminalView(session: term).opacity(tab == 0 ? 1 : 0)      // kept alive behind the timeline
                if tab == 1 {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            if g.timeline.isEmpty { Text("No timeline yet. Steps, agent calls and tool calls appear here as the run progresses.").foregroundStyle(Theme.muted) }
                            ForEach(Array(g.timeline.enumerated()), id: \.offset) { _, l in
                                Text(verbatim: l).foregroundStyle(l.contains(" ✗ ") ? Theme.bad : l.hasSuffix(" running") ? Theme.accent : Theme.text)
                            }
                        }
                        .font(.system(size: 12, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                    .background(Theme.bg)
                }
                if tab == 2, !root.isEmpty { FilesPane(editor: store.editor(root), live: running) }
            }
        }
        .background(Theme.bg)
        .frame(minWidth: 560, minHeight: 320)
        .navigationTitle("#\(id) \(g.title)")
        .preferredColorScheme(.dark)
        .onAppear {
            WindowReader.read({ [id] in WorkTerminal.command(id) }) { if let c = try? $0.get() { root = c.cwd; term.configure(c.args, cwd: c.cwd) } }
        }
        .onDisappear { term.stop() }
        .onChange(of: store.message) { load() }                             // an action has just changed something, maybe this item
        .task(id: running) {                                                // ends with the window
            while !Task.isCancelled {
                load()
                try? await Task.sleep(for: .seconds(running ? 2 : 10))
            }
        }
    }

    /// What it shows stays when the database cannot be read for a moment.
    private func load() {
        WindowReader.read(named: "work \(id)", { [id] in try WorkGlance.read(id) }) { r in
            guard case .success(let now) = r else { return }
            gone = now == nil
            if let now, now != seen { seen = now }
        }
    }
}
