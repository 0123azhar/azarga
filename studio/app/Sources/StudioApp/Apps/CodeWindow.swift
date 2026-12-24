// The code behind a step of the flow chart.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

struct CodeRef: Codable, Hashable { var slug: String, title: String, ref: String }

/// Commits, changed files and a coloured diff for one chart step, plus its log and what the agent reported.
struct CodeWindow: View {
    @EnvironmentObject var store: Store
    let ref: CodeRef
    @Environment(\.controlActiveState) private var window
    @State private var data: JSON = .null
    @State private var reading = false
    @State private var tab = "Diff"
    @State private var commit: String?                 // short sha filter
    @State private var file: String?                   // path filter

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.left.forwardslash.chevron.right").foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ref.title).font(.title3.weight(.medium)).foregroundStyle(Theme.text)
                    if !data["commits"].isNull { Text("\(data["title"].s)  ·  \(data["commits"].arr.count) commit(s), \(data["files"].arr.count) file(s)").font(.caption).foregroundStyle(Theme.muted) }
                }
                Spacer()
                Picker("Show", selection: $tab) { ForEach(["Diff", "Log", "Agent"], id: \.self) { Text($0) } }.pickerStyle(.segmented).frame(width: 220).labelsHidden()
                Button(action: load) { Image(systemName: "arrow.clockwise") }.buttonStyle(Pill()).disabled(reading)
                    .accessibilityLabel("Read it again").help("Read the commits, the log and the agent's report again")
                Button { open("Xcode", file) } label: { Label("Xcode", systemImage: "hammer") }.buttonStyle(Pill())
                Button { open("Visual Studio Code", file) } label: { Label("VS Code", systemImage: "curlybraces") }.buttonStyle(Pill())
            }
            .padding(14)
            Divider().overlay(Theme.line)
            NoticeBar()
            if data.isNull {
                ProgressView("Reading the repository…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !data["error"].s.isEmpty {
                Text(data["error"].s).foregroundStyle(Theme.bad).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    sidebar.frame(width: 270)
                    Divider().overlay(Theme.line)
                    switch tab {
                    case "Log": textPane(data["log"].s.isEmpty ? "No log was kept for this step." : data["log"].s)
                    case "Agent": textPane(data["agent"].s.isEmpty ? "Nothing reported." : data["agent"].s)
                    default: diffPane
                    }
                }
            }
        }
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .frame(minWidth: 900, minHeight: 520)
        .navigationTitle(ref.title)
        .onAppear(perform: load)
        // "View code" brings back the window that is open for this step, and the step may have made more commits since
        .onChange(of: window) { if window == .key, !data.isNull { load() } }
    }

    func load() {
        guard !reading else { return }
        reading = true
        WindowReader.read({ [ref] in try AppState.code(ref.slug, JSON.parse(ref.ref) ?? [:]) }) { r in
            reading = false
            switch r {
            case .success(let now): if now != data { data = now }
            case .failure(let e): if data["commits"].isNull { data = ["error": J("\(e)")] } else { store.say("Not read again: \(e)", failed: true) }
            }
        }
    }

    func open(_ appName: String, _ path: String?) {
        let target = path.map { Files.join(data["repo"].s, $0) } ?? data["repo"].s
        start(["open", "-a", appName, target], appName)
    }

    var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("COMMITS").font(.caption.weight(.semibold)).kerning(1).foregroundStyle(Theme.muted).padding(.bottom, 2)
                if data["commits"].arr.isEmpty { Text("No commits recorded for this step.").font(.callout).foregroundStyle(Theme.muted) }
                ForEach(Array(data["commits"].arr.enumerated()), id: \.offset) { _, c in
                    row(selected: commit == c["short"].s) { commit = commit == c["short"].s ? nil : c["short"].s; file = nil } content: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack { Text(c["short"].s).font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.accent); Text(c["when"].s).font(.caption2).foregroundStyle(Theme.muted) }
                            Text(c["subject"].s).font(.callout).foregroundStyle(Theme.text).lineLimit(2)
                        }
                    }
                }
                Text("FILES").font(.caption.weight(.semibold)).kerning(1).foregroundStyle(Theme.muted).padding(.top, 12).padding(.bottom, 2)
                ForEach(Array(data["files"].arr.enumerated()), id: \.offset) { _, f in
                    row(selected: file == f["path"].s) { file = file == f["path"].s ? nil : f["path"].s } content: {
                        HStack {
                            Text((f["path"].s as NSString).lastPathComponent).font(.callout).foregroundStyle(Theme.text).lineLimit(1).help(f["path"].s)
                            Spacer()
                            Text("+\(f["add"].int)").font(.caption.monospacedDigit()).foregroundStyle(Theme.good)
                            Text("−\(f["del"].int)").font(.caption.monospacedDigit()).foregroundStyle(Theme.bad)
                        }
                    }
                }
            }
            .padding(12)
        }
        .background(Theme.rail)
    }

    func row<C: View>(selected: Bool, tap: @escaping () -> Void, @ViewBuilder content: () -> C) -> some View {
        Button(action: tap) {
            content().padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Theme.accent.opacity(0.16) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The diff, narrowed to the chosen commit and/or file.
    var lines: [String] {
        var out: [String] = [], inCommit = commit == nil, inFile = file == nil
        for l in data["diff"].s.components(separatedBy: "\n") {
            if l.hasPrefix("commit ") { inCommit = commit == nil || l.hasPrefix("commit \(commit!)"); inFile = file == nil }
            if l.hasPrefix("diff --git ") { inFile = file == nil || l.hasSuffix(" b/\(file!)") }
            if inCommit && inFile { out.append(l) }
        }
        return out
    }

    var diffPane: some View {
        let ls = lines
        return ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                if ls.allSatisfy({ $0.isEmpty }) { Text("No code changes for this step.").foregroundStyle(Theme.muted).padding() }
                let locs = locations(ls)
                ForEach(Array(ls.enumerated()), id: \.offset) { i, l in
                    HStack(spacing: 10) {
                        Text("\(i + 1)").foregroundStyle(Theme.muted).frame(width: 44, alignment: .trailing)
                        Text(l.isEmpty ? " " : l).foregroundStyle(color(l)).fontWeight(l.hasPrefix("commit ") || l.hasPrefix("diff --git") ? .bold : .regular)
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)       // one line per diff line, scroll sideways
                            .textSelection(.enabled)
                    }
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.vertical, 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(bg(l))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { if let at = locs[i] { openAt(at.0, at.1) } }
                    .help(locs[i].map { "Double-click to open \($0.0):\($0.1) in VS Code" } ?? "")
                }
            }
            .padding(.vertical, 8)
        }
    }

    /// File and new-file line number of each diff line (nil for headers and removed lines).
    func locations(_ ls: [String]) -> [(String, Int)?] {
        var path = "", n = 0
        return ls.map { l in
            if l.hasPrefix("+++ ") { path = l.hasPrefix("+++ b/") ? String(l.dropFirst(6)) : ""; return nil }
            if l.hasPrefix("@@"), let r = l.range(of: #"\+(\d+)"#, options: .regularExpression) { n = Int(l[r].dropFirst()) ?? 1; return path.isEmpty ? nil : (path, n) }
            if path.isEmpty || l.hasPrefix("diff --git") || l.hasPrefix("commit ") || l.hasPrefix("---") || l.hasPrefix("index ") { if l.hasPrefix("diff --git") || l.hasPrefix("commit ") { path = "" }; return nil }
            if l.hasPrefix("-") { return (path, max(n, 1)) }
            defer { n += 1 }
            return (path, n)
        }
    }

    /// Open a repo file at a line in VS Code (`code --goto`, else the vscode:// URL).
    func openAt(_ path: String, _ line: Int) {
        let full = Files.join(data["repo"].s, path)
        if Sh.which("code") != nil { start(["code", "--goto", "\(full):\(line)"], "Visual Studio Code") }
        else if let u = URL(string: "vscode://file\(full.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? full):\(line)") { NSWorkspace.shared.open(u) }
    }

    /// Off the main thread; only a failure has something to say, because otherwise the other app is in front.
    private func start(_ command: [String], _ appName: String) {
        store.background({
            let r = Sh.run(command, timeout: 20)
            return ["error": J(r.ok ? "" : "\(appName) could not be opened: \(r.text.trimmed.cut(200))")]
        }) { if !$0["error"].s.isEmpty { store.say($0["error"].s, failed: true) } }
    }

    func color(_ l: String) -> Color {
        if l.hasPrefix("+++") || l.hasPrefix("---") || l.hasPrefix("diff --git") || l.hasPrefix("index ") { return Theme.muted }
        if l.hasPrefix("+") { return Theme.good }
        if l.hasPrefix("-") { return Theme.bad }
        if l.hasPrefix("@@") || l.hasPrefix("commit ") { return Theme.accent }
        return Theme.text
    }

    func bg(_ l: String) -> Color {
        if l.hasPrefix("+"), !l.hasPrefix("+++") { return Theme.good.opacity(0.08) }
        if l.hasPrefix("-"), !l.hasPrefix("---") { return Theme.bad.opacity(0.08) }
        if l.hasPrefix("commit ") { return Theme.accent.opacity(0.1) }
        return .clear
    }

    func textPane(_ t: String) -> some View {
        ScrollView([.vertical, .horizontal]) {
            Text(t).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.text).textSelection(.enabled)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
