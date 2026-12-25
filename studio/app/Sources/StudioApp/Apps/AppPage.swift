// One app: its platforms, repository, work items and the composer that queues new work.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

struct RepoRow: View {
    let r: JSON
    var slug = ""
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: r["locked"].truthy ? "lock" : "folder").foregroundStyle(Theme.accent)
                Text(r["label"].s).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                if r["git"].truthy {
                    Chip(text: r["branch"].s)
                    if !r["changes"].isNull { Chip(text: r["changes"].int == 0 ? "no uncommitted changes" : "\(r["changes"].int) uncommitted", color: r["changes"].int == 0 ? Theme.good : Theme.warn) }
                    if r["ahead"].int > 0 { Chip(text: "\(r["ahead"].int) not pushed", color: Theme.warn).help("\(r["ahead"].int) local commits are not on \(r["upstream"].s) yet; run git push to upload them.") }
                    if r["behind"].int > 0 { Chip(text: "\(r["behind"].int) to pull", color: Theme.warn).help("\(r["behind"].int) commits on \(r["upstream"].s) are not here yet; run git pull to get them.") }
                } else { Chip(text: r["exists"].truthy ? "not a git repo" : "missing", color: Theme.warn) }
                Spacer()
                if !r["locked"].truthy && !slug.isEmpty {
                    Button {
                        let slug = slug
                        store.act {
                            let (_, cmd) = try Projects.workspace(slug)
                            let x = Sh.run(cmd, timeout: 30)
                            return ["ok": .bool(x.code == 0), "message": J(x.code == 0 ? "Opened this folder in VS Code, with the studio's MCP tools in the workspace." : "VS Code: \(x.text.cut(200))")]
                        }
                    } label: { Label("Open in VS Code", systemImage: "chevron.left.forwardslash.chevron.right") }
                        .buttonStyle(Pill(primary: true)).disabled(!r["exists"].truthy)
                        .help("Opens this folder in VS Code. Edit and commit here; the studio's tools are available in the workspace.")
                }
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r["path"].s)]) } label: { Label("Show in Finder", systemImage: "folder") }
                    .buttonStyle(Pill()).disabled(!r["exists"].truthy)
            }
            if !r["note"].s.isEmpty { Text(r["note"].s).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
            Text(r["path"].s).font(.system(.callout, design: .monospaced)).foregroundStyle(Theme.muted).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            if !r["head"].s.isEmpty { Text("Last commit: " + r["head"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
            if !r["upstream"].s.isEmpty { Text("Remote branch: " + r["upstream"].s + (r["ahead"].int + r["behind"].int == 0 ? " · in step" : r["ahead"].int > 0 && r["behind"].int == 0 ? " · git push uploads your \(r["ahead"].int) commits" : r["behind"].int > 0 && r["ahead"].int == 0 ? " · git pull fetches \(r["behind"].int) new commits" : " · git pull, then git push")).font(.caption).foregroundStyle(Theme.muted) }
            if r["git"].truthy && !r["remotes"].isNull && r["remotes"].arr.isEmpty { Text("No remote").font(.caption).foregroundStyle(Theme.warn) }
            ForEach(Array(r["remotes"].arr.enumerated()), id: \.offset) { _, m in
                HStack(spacing: 8) {
                    Image(systemName: m["github"].s.isEmpty ? "network" : "globe").foregroundStyle(Theme.muted)
                    Text(m["name"].s).font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
                    Text(m["github"].s.isEmpty ? m["url"].s : "GitHub · " + m["github"].s).font(.system(.caption, design: .monospaced))
                        .foregroundStyle(Theme.muted).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let u = URL(string: m["web"].s), !m["web"].s.isEmpty {
                        Button { NSWorkspace.shared.open(u) } label: { Label("Open", systemImage: "arrow.up.right.square") }.buttonStyle(Pill())
                    }
                }
            }
        }
    }
}

struct AppPage: View {
    @EnvironmentObject var store: Store
    let app: JSON
    var tune: () -> Void = {}
    @Environment(\.openWindow) private var openWindow
    @State private var showGit = false
    @State private var confirmDelete = false
    @State private var workOS = ""
    @State private var showEnded = false
    @State private var opened: Set<String> = []

    private func rows(_ all: [JSON], _ models: JSON) -> some View {
        ForEach(Array(all.enumerated()), id: \.element["id"].int) { i, w in
            if i > 0 { Divider().overlay(Theme.line) }
            WorkRow(slug: app["slug"].s, w: w, models: models)
        }
    }

    var body: some View {
        let slug = app["slug"].s, models = store.state["models"], trouble = app["trouble"]
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Chip(text: app["kind"].s)
                if app["state"].s != "active" { Chip(text: app["state"].s, color: Theme.warn) }
                Spacer()
                let rebuilding = store.rebuilding.contains(slug)
                Button { store.rebuild(slug) } label: { Label(rebuilding ? "Rebuilding…" : "Rebuild & relaunch", systemImage: rebuilding ? "hourglass" : "arrow.clockwise.circle") }
                    .buttonStyle(Pill(primary: true)).disabled(rebuilding || !trouble.isNull)
                    .help("Close the running preview, build the latest code, and launch it again.")
                Button(action: tune) { Label("Tune specialists", systemImage: "person.2.badge.gearshape") }.buttonStyle(Pill())
                if app["state"].s == "paused" {
                    Button { store.act { try AppState.setApp(slug, active: true) } }
                        label: { Label("Reactivate", systemImage: "play.circle") }.buttonStyle(Pill())
                    Button { confirmDelete = true } label: { Label("Delete…", systemImage: "trash") }.buttonStyle(Pill())
                } else {
                    Button { store.act { try AppState.setApp(slug, active: false) } }
                        label: { Label("Deactivate", systemImage: "pause.circle") }.buttonStyle(Pill())
                }
            }
            let built = app["sync"]["build"]
            if !built.isNull {
                Label(built["current"].truthy ? "This app is built from your folder's current code (\(built["built"].s))."
                      : "This app was built from \(built["built"].s); your folder is now at \(built["folder"].s). Click Rebuild & relaunch.",
                      systemImage: built["current"].truthy ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(built["current"].truthy ? Theme.good : Theme.warn).textSelection(.enabled)
            }
            if !trouble.isNull { FolderTroubleCard(slug: slug, trouble: trouble) }
            // Why it does not go on: while an item runs, the card below says what happens.
            else if !app["work"].arr.contains(where: { $0["state"].s == "running" }), !app["now"].s.hasPrefix("Last: ") {
                Text(app["now"].s).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            let asked = Question.about(slug, in: store.state)
            TrackCard(slug: slug).id("track").onChange(of: asked.first?.key, initial: true) { if let k = asked.first?.key { opened.insert(k) } }
            if !asked.isEmpty {
                Text("Needs your decision (\(asked.count))").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                ForEach(Array(asked.enumerated()), id: \.element.id) { i, q in                    // what was open stays open when another question comes first
                    if i == 0 || opened.contains(q.key) || store.held.about(q.key) != nil { QuestionCard(q: q) }
                    else {
                        Button { opened.insert(q.key) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.muted)
                                Text("#\(q.work)").foregroundStyle(Theme.muted).monospacedDigit()
                                Text(app["work"].arr.first { $0["id"].int == q.work }?["title"].s ?? q.text).foregroundStyle(Theme.text).lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 16).padding(.vertical, 11).contentShape(Rectangle())
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface.opacity(0.82)))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line))
                        }
                        .buttonStyle(.plain).accessibilityHint("Shows what to check and the answers")
                    }
                }
            }

            Card(title: "Platforms", component: "apple") {
                if !app["choices"].arr.isEmpty {
                    HStack(spacing: 14) {
                        Text("Build for").foregroundStyle(Theme.muted)
                        ForEach(app["choices"].arr.map { $0 }, id: \.self.description) { c in
                            Toggle(c["name"].s, isOn: Binding(get: { c["on"].truthy }, set: { on in
                                store.act { AppState.setPlatform(slug, c["family"].s, on) }
                            }))
                            .toggleStyle(.switch).controlSize(.mini)
                        }
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                    ForEach(Array(app["platforms"].arr.enumerated()), id: \.offset) { _, p in
                        PlatformTile(p: p) { openWindow(id: "platform", value: PlatformRef(slug: slug, family: p["family"].s)) }
                    }
                }
                if app["platforms"].arr.isEmpty && app["choices"].arr.isEmpty { Text("No platforms yet.").foregroundStyle(Theme.muted) }
            }

            let on = app["choices"].arr.filter { $0["on"].truthy }.map { $0["family"].s }
            let shown = app["work"].arr.filter { workOS.isEmpty || !on.contains(workOS) || $0["os"].s.isEmpty || $0["os"].s == workOS }
            Card(title: "Work (\(shown.count))") {
                if on.count > 1 {
                    Picker("Show work for", selection: $workOS) {
                        Text("All OSes").tag("")
                        ForEach(on, id: \.self) { Label(osNames[$0] ?? $0, systemImage: osIcon($0)).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                    .help("Show the work for one OS (work queued for all OSes is always shown)")
                }
                if shown.isEmpty { Text("Nothing queued. Describe what should be done below.").foregroundStyle(Theme.muted) }
                let open = shown.filter { !WorkRow.ended($0) }, ended = shown.filter(WorkRow.ended)
                if open.isEmpty, !ended.isEmpty { Text("Nothing is open. Describe what should be done next below.").foregroundStyle(Theme.muted) }
                rows(open, models)
                if !ended.isEmpty {
                    if !open.isEmpty { Divider().overlay(Theme.line) }
                    DisclosureGroup(isExpanded: $showEnded) { VStack(alignment: .leading, spacing: 10) { rows(ended, models) }.padding(.top, 8) }
                        label: { Text("Finished (\(ended.count))").font(.callout.weight(.medium)).foregroundStyle(Theme.muted) }
                }
            }

            if trouble.isNull { FactoryCard(slug: slug, f: app["factory"]) }

            let factory = app["factory"]["mode"].s != "off"
            if trouble.isNull { Card {
                DisclosureGroup(isExpanded: $showGit) {
                    VStack(alignment: .leading, spacing: 14) {
                    Card(title: app["sync"]["adopted"].truthy ? "Where to work" : "App folder") {
                        let next = nextStep(app["sync"])
                        Label(next.0, systemImage: next.1).font(.callout).foregroundStyle(next.2)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        HStack(spacing: 8) {
                            Text(app["git_checked"].s.isEmpty ? "Reading git status…" : "Checked \(app["git_checked"].s) · rechecks every minute")
                                .font(.caption).foregroundStyle(Theme.muted)
                            Spacer()
                            Button { store.act { AppState.refreshGit() } } label: { Label("Check now", systemImage: "arrow.clockwise") }
                                .buttonStyle(Pill()).help("Re-reads branch, changes, remotes and studio-vs-base commits for both folders.")
                        }
                        ForEach(Array(app["repos"].arr.enumerated()), id: \.offset) { i, r in
                            if i > 0 { Divider().overlay(Theme.line) }
                            RepoRow(r: r, slug: slug)
                        }
                    }
                    if !factory {                                                       // with it, pull requests are the way between the two
                    if app["sync"]["adopted"].truthy { SyncCard(slug: slug, s: app["sync"]) }
                    FolderModeCard(slug: slug, separate: app["sync"]["adopted"].truthy, s: app["sync"])
                    }
                    }.padding(.top, 8)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.badge.gearshape").foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Folders & sync").font(.headline).foregroundStyle(Theme.text)
                            Text(factory ? "Open your code" : "Open your code · see what to do before new work · combine with the studio").font(.caption).foregroundStyle(Theme.muted)
                        }
                        let sy = app["sync"]
                        if sy["adopted"].truthy, !factory {
                            if sy["dirty"].truthy { Chip(text: "studio copy has uncommitted files", color: Theme.warn) }
                            if sy["mine"].int > 0 { Chip(text: "\(sy["mine"].int) of your files uncommitted", color: Theme.warn) }
                            if sy["behind"].int > 0 { Chip(text: "\(sy["behind"].int) of your commits not in studio", color: Theme.warn) }
                            if sy["ahead"].int > 0 { Chip(text: "\(sy["ahead"].int) studio commits not in \(sy["base"].s)", color: Theme.warn) }
                            if !sy["dirty"].truthy && sy["mine"].int == 0 && sy["behind"].int == 0 && sy["ahead"].int == 0 { Chip(text: "ready for new work", color: Theme.good) }
                        }
                    }
                }
            } }
        }
        .alert("Delete \(app["name"].s) from the studio?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete from Studio", role: .destructive) { store.act { try Projects.delete(slug) } }
        } message: {
            Text("The app disappears from the studio. Its repository and studio history stay on disk; no source files or GitHub repository are deleted.")
        }
    }
}

extension AppPage {
    /// The one thing the owner should do next in Folders & sync: (text, SF symbol, colour).
    func nextStep(_ sy: JSON) -> (String, String, Color) {
        let base = sy["base"].s, mine = sy["mine"].int, behind = sy["behind"].int, ahead = sy["ahead"].int
        let ready = "Ready. To edit yourself, press Open in VS Code. To give the studio new work, type it in the Describe new work box at the bottom of this page."
        guard sy["adopted"].truthy else { return (ready + " You and the studio share this folder, so don't edit while work runs. What you leave uncommitted gets a commit of its own first.", "checkmark.circle.fill", Theme.good) }
        if app["factory"]["mode"].s != "off" { return ("The factory is on: the studio's work reaches \(base) on GitHub through pull requests. Pull \(base) to get it here, and push your own commits so that new work starts from them.", "arrow.triangle.pull", Theme.accent) }
        if sy["dirty"].truthy { return ("Before new work: the studio's copy has uncommitted files. Choose Keep changes or Discard changes below.", "exclamationmark.triangle.fill", Theme.warn) }
        if sy["busy"].truthy { return ("The studio is working. Keep editing in your checkout (Open in VS Code); combine when it finishes.", "hammer.fill", Theme.accent) }
        if mine > 0 { return ("You have \(mine) uncommitted file\(mine == 1 ? "" : "s") in your checkout. Press Combine & relaunch (or commit them yourself) so new studio work starts from them.", "exclamationmark.triangle.fill", Theme.warn) }
        if ahead > 0 && !sy["in_progress"].truthy { return ("The studio has \(ahead) finished commit\(ahead == 1 ? "" : "s") that \(base) doesn't have. Press Combine & relaunch to get them into your checkout.", "exclamationmark.triangle.fill", Theme.warn) }
        if behind > 0 { return ("Your \(behind) new commit\(behind == 1 ? "" : "s") on \(base) reach the studio automatically when its next work starts. You can queue work now.", "checkmark.circle.fill", Theme.good) }
        return (ready + " The studio builds it on \(sy["branch"].s).", "checkmark.circle.fill", Theme.good)
    }
}

struct WorkRow: View {
    @EnvironmentObject var store: Store
    let slug: String, w: JSON, models: JSON
    @Environment(\.openWindow) private var openWindow
    @State private var confirmCancel = false
    @State private var confirmRemove = false
    @State private var tuning = false
    static func ended(_ w: JSON) -> Bool { ["done", "cancelled", "failed"].contains(w["state"].s) }
    static let whatCancelDoes = "The agent stops and the item ends. Its commits stay. Changes it had not finished are undone, and kept in a commit that its activity log names."
    var body: some View {
        let id = w["id"].int, st = w["state"].s, open = !Self.ended(w), key = "work-\(id)"
        let answerFirst = st == "blocked" && Question.about(work: id, in: store.state)?.canRetry == false      // it would come back with the same question
        let prov = w["provider"].s, providers = models["providers"].arr
        let provInfo = providers.first { $0["name"].s == prov }
        VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {                      // the title has a line of its own, so it can be read at any width
            Text("#\(id)").monospacedDigit().foregroundStyle(Theme.muted).frame(width: 40, alignment: .leading)
            Button(action: openTerminal) { Text(w["title"].s).foregroundStyle(Theme.text).lineLimit(2).multilineTextAlignment(.leading) }.buttonStyle(.plain)
                .help(w["title"].s + "\nClick to open this work item's terminal: its live activity, then a shell in the app's folder")
                .contextMenu { Button("Copy") { copyText(w["title"].s) } }
            Spacer(minLength: 8)
            let yours = st == "blocked" && Question.about(work: id, in: store.state) != nil
            Chip(text: yours ? "waits for you" : st.replacingOccurrences(of: "_", with: " "), color: yours ? Theme.warn : Color.result(st == "running" ? "cur" : st))
        }
        FlowLayout(spacing: 8) {
            Chip(text: w["kind"].s)
            if w["attempts"].int > 0 || !open {
                Button { store.watched[slug] = id } label: { Label("Watch", systemImage: "play.rectangle").font(.caption) }
                    .buttonStyle(.borderless).accessibilityLabel("Watch #\(id)").help("Show at the top how this work went through the pipeline, and play it again")
            }
            Label(osNames[w["os"].s] ?? "All OSes", systemImage: osNames[w["os"].s] == nil ? "square.stack.3d.up" : osIcon(w["os"].s))
                .font(.caption).foregroundStyle(osNames[w["os"].s] == nil ? Theme.muted : Theme.accent).fixedSize()
                .help(osNames[w["os"].s].map { "Queued for \($0): shown in its platform window and run with its specialist settings" } ?? "For every OS this app builds for")
            if open {
                let own = [prov, w["model"].s, w["effort"].s].filter { !$0.isEmpty }
                Button { tuning = true } label: { Label(own.isEmpty ? "Run settings" : own.joined(separator: " · "), systemImage: "slider.horizontal.3").font(.caption) }
                    .buttonStyle(.borderless).accessibilityLabel("Run settings of #\(id)").help("Which provider, model and effort work on this item, and how many tokens it may use")
                    .popover(isPresented: $tuning, arrowEdge: .bottom) { VStack(alignment: .leading, spacing: 10) {
                Choice(label: "Provider of #\(id)", value: prov, options: [""] + providers.map { $0["name"].s }, none: "any provider") { v in
                    store.act { AppState.change("Work #\(id) provider set") { try Models.setWork(id, provider: v, model: nil, effort: w["effort"].s) } }
                }
                Choice(label: "Model of #\(id)", value: w["model"].s, options: [""] + (provInfo?["models"].strings ?? providers.flatMap { $0["models"].strings }),
                       none: "profile model") { v in
                    store.act { AppState.change("Work #\(id) model set") { try Models.setWork(id, provider: prov, model: v, effort: w["effort"].s) } }
                }
                Choice(label: "Effort of #\(id)", value: w["effort"].s, options: [""] + (provInfo?["efforts"].strings ?? ["low", "medium", "high"]), none: "profile effort") { v in
                    store.act { AppState.change("Work #\(id) effort set") { try Models.setWork(id, provider: prov, model: w["model"].s, effort: v) } }
                }
                    if let lim = models["limits"].arr.first(where: { $0["key"].s == "work_token_budget" }) {
                        HStack { Text("Token budget").font(.callout).foregroundStyle(Theme.muted); WorkBudget(id: id, own: w["budget"].optInt, fresh: w["fresh"].int, limit: lim) }
                    }
                    }.padding(16) }
                HStack(spacing: 8) {                                             // the icons stay together when the row wraps
                    if ["paused", "blocked", "waiting_quota"].contains(st), !answerFirst {
                        Button { store.act(key: key) { AppState.resumeWork(id) } } label: { Image(systemName: st == "waiting_quota" ? "arrow.clockwise" : "play.fill") }
                            .accessibilityLabel(st == "waiting_quota" ? "Retry #\(id) now" : "Resume #\(id)")
                            .buttonStyle(.borderless).help(st == "waiting_quota" ? "Retry now (e.g. after changing its provider)" : "Resume: continues where it stopped and starts the studio")
                    }
                    if ["running", "queued"].contains(st) {
                        Button { store.act(key: key) { AppState.updateWork(id, action: "pause") } } label: { Image(systemName: "pause.fill") }
                            .accessibilityLabel("Pause #\(id)")
                            .buttonStyle(.borderless).help("Pause: an agent at work ends its step first, then the work waits. Resume goes on from there")
                    }
                    Button { confirmCancel = true } label: { Image(systemName: "xmark.circle") }
                        .accessibilityLabel("Cancel #\(id)")
                        .buttonStyle(.borderless).help("Cancel this work item")
                        .confirmationDialog("Cancel #\(id)?", isPresented: $confirmCancel) {
                            Button("Cancel work item", role: .destructive) { store.act(key: key) { AppState.updateWork(id, action: "cancel") } }
                        } message: { Text(Self.whatCancelDoes) }
                    if w["by"].s == "owner", ["queued", "waiting_quota", "paused"].contains(st), w["attempts"].int == 0 {
                        Button { confirmRemove = true } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Remove #\(id)")
                            .buttonStyle(.borderless).help("Remove: not started yet")
                            .confirmationDialog("Remove #\(id)?", isPresented: $confirmRemove) {
                                Button("Remove work item", role: .destructive) { store.act(key: key) { AppState.updateWork(id, action: "remove") } }
                            } message: { Text("What you wrote for it is deleted: “\(w["title"].s.cut(200))”") }
                    }
                }
                .disabled(store.busy.contains(key) || store.held.waits(id))
            }
            if w["confirmed"].truthy {
                Button { store.act(key: key) { AppState.updateWork(id, action: "ask-again") } } label: { Label("Ask me again", systemImage: "arrow.uturn.backward") }
                    .accessibilityLabel("Ask me again about #\(id)")
                    .buttonStyle(.borderless).disabled(store.busy.contains(key))
                    .help("You answered that it works. If that was a mistake, take it back here: the answer counts no longer, and the studio asks you again")
            }
        }
        .padding(.leading, 48)
        if !w["run_provider"].s.isEmpty {
            let parts = [w["run_role"].s, w["run_provider"].s, w["run_model"].s, w["run_effort"].s.isEmpty ? "" : "effort \(w["run_effort"].s)",
                         w["tokens"].int > 0 ? "\(fmtTokens(w["tokens"].int)) tokens over \(w["steps"].int) step(s)" : "",
                         w["headroom"].isNull ? "" : "\(Int(w["headroom"].dbl))% \(w["run_provider"].s) quota left"].filter { !$0.isEmpty }
            Text(parts.joined(separator: "  ·  ")).font(.caption).foregroundStyle(Theme.muted).padding(.leading, 48).lineLimit(1).textSelection(.enabled)
        }
        if !w["progress"].s.isEmpty, open {
            Label(w["progress"].s, systemImage: "arrow.triangle.2.circlepath").font(.caption)
                .foregroundStyle(w["progress"].s.contains("last round") ? Theme.bad : Theme.muted).padding(.leading, 48).lineLimit(2).textSelection(.enabled)
                .help("Time worked, how often each step ran, and the fix round against its limit. The run ends by itself at the limit.")
        }
        if !w["wait"].s.isEmpty {
            Text("Waiting for quota \(w["wait"].s)").font(.caption).foregroundStyle(Theme.muted).padding(.leading, 48).lineLimit(2).textSelection(.enabled)
        }
        }
        .font(.callout)
        .controlSize(.small)
        .contentShape(Rectangle())
        .onTapGesture(perform: openTerminal)
    }

    func openTerminal() { openWindow(id: "terminal", value: w["id"].int) }
}

/// The prompt box at the bottom of an app page: describe new work, pick its kind, queue it (⌘↩).
struct Composer: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var drafts = Drafts.shared
    let slug: String
    var oses: [String] = []
    var body: some View {
        let draft = $drafts.all[slug], os = draft.wrappedValue.os(among: oses)
        VStack(alignment: .leading, spacing: 10) {
            PromptField(prompt: "Describe new work: what should be done?", text: draft.title)
            HStack {
                Picker("Kind of work", selection: draft.kind) { ForEach(["product", "feature", "fix", "qa", "release"], id: \.self) { Text($0) } }
                    .labelsHidden().fixedSize().controlSize(.small)
                if !oses.isEmpty {
                    Picker("For which OS", selection: Binding(get: { os }, set: { draft.wrappedValue.os = $0 })) {
                        Text("All OSes").tag("")
                        ForEach(oses, id: \.self) { Text("for \(osNames[$0] ?? $0)").tag($0) }
                    }
                    .labelsHidden().fixedSize().controlSize(.small).help("Marks the work as for one OS, so that OS's specialist settings apply")
                }
                Spacer()
                Button {
                    let slug = slug, sent = drafts.all.take(slug)
                    store.act({ AppState.enqueue(slug, sent.kind, sent.title, os: os) }, done: { if !$0["ok"].truthy { Drafts.shared.all.putBack(slug, sent) } })
                } label: { Label("Queue", systemImage: "arrow.up") }
                    .buttonStyle(Pill(primary: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.wrappedValue.isEmpty)
                    .help("Queue this work (⌘↩)")
            }
        }
        .padding(14)
        .glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}
