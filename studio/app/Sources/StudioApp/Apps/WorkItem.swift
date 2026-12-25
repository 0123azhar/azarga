// A work item in the list of an app: what it is, what the owner can do with it, and while it is open its way through the pipeline (`RoundsMap`).
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct WorkRow: View {
    @EnvironmentObject var store: Store
    let slug: String, w: JSON, models: JSON
    @Environment(\.openWindow) private var openWindow
    @State private var confirmCancel = false
    @State private var confirmRemove = false
    @State private var tuning = false
    @State private var spent = false
    static func ended(_ w: JSON) -> Bool { ["done", "cancelled", "failed"].contains(w["state"].s) }
    static let whatCancelDoes = "The agent stops and the item ends. Its commits stay. Changes it had not finished are undone, and kept in a commit that its activity log names."
    var body: some View {
        let id = w["id"].int, st = w["state"].s, open = !Self.ended(w), key = "work-\(id)"
        let answerFirst = st == "blocked" && Question.about(work: id, in: store.state)?.canRetry == false      // it would come back with the same question
        let prov = w["provider"].s, providers = models["providers"].arr
        let provInfo = providers.first { $0["name"].s == prov }
        let yours = st == "blocked" && Question.about(work: id, in: store.state) != nil
        let state = Chip(text: yours ? "waits for you" : st.replacingOccurrences(of: "_", with: " "), color: yours ? Theme.warn : Color.result(st == "running" ? "cur" : st), filled: st == "running")
        let title = Button(action: openTerminal) { Text(w["title"].s).font(open ? .headline : .callout).foregroundStyle(open ? Theme.text : Theme.muted).lineLimit(open ? 2 : 1).multilineTextAlignment(.leading) }
            .buttonStyle(.plain).help(w["title"].s + "\nClick to open this work item's terminal: its live activity, then a shell in the app's folder")
            .contextMenu { Button("Copy") { copyText(w["title"].s) } }
        VStack(alignment: .leading, spacing: 8) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if open { state }
            else { Image(systemName: st == "done" ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(st == "done" ? Theme.good : Theme.muted).accessibilityLabel(st) }
            Text("#\(id)").monospacedDigit().foregroundStyle(Theme.muted)
            title
            Spacer(minLength: 8)
            if !open { Text(w["when"].s).font(.caption).foregroundStyle(Theme.muted).monospacedDigit(); actions(id, st, key, answerFirst, prov, providers, provInfo).fixedSize() }
        }
        if open {
            actions(id, st, key, answerFirst, prov, providers, provInfo)
            WorkMap(id: id, state: st)
        }
        if open, w["progress"].s.contains("last round") {
            Label("This is the last round. The item stops at its limit.", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Theme.bad)
        }
        if !w["wait"].s.isEmpty {
            Text("Waiting for quota \(w["wait"].s)").font(.caption).foregroundStyle(Theme.muted).lineLimit(2).textSelection(.enabled)
        }
        }
        .font(.callout)
        .controlSize(.small)
        .contentShape(Rectangle())
        .onTapGesture(perform: openTerminal)
    }

    /// What the owner can do with it.
    private func actions(_ id: Int, _ st: String, _ key: String, _ answerFirst: Bool, _ prov: String, _ providers: [JSON], _ provInfo: JSON?) -> some View {
        let open = !Self.ended(w)
        return FlowLayout(spacing: 8) {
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
            if open, w["tokens"].int > 0 {
                Button { spent = true } label: { Label("\(fmtTokens(w["tokens"].int)) tokens", systemImage: "gauge.with.dots.needle.33percent").font(.caption) }
                    .buttonStyle(.borderless).accessibilityLabel("What #\(id) used: \(fmtTokens(w["tokens"].int)) tokens").help("Who worked on it last, and what it used so far")
                    .popover(isPresented: $spent, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("What #\(id) used").font(.headline)
                            let parts = [w["run_role"].s.replacingOccurrences(of: "_", with: " "), w["run_provider"].s, w["run_model"].s, w["run_effort"].s.isEmpty ? "" : "effort \(w["run_effort"].s)"].filter { !$0.isEmpty }
                            Text("Last run: " + parts.joined(separator: " · "))
                            Text("\(fmtTokens(w["tokens"].int)) tokens over \(w["steps"].int) step\(w["steps"].int == 1 ? "" : "s")" + (w["headroom"].isNull ? "" : " · \(Int(w["headroom"].dbl))% of the \(w["run_provider"].s) plan is left"))
                            if !w["progress"].s.isEmpty { Text(w["progress"].s).foregroundStyle(Theme.muted) }
                        }
                        .font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(16).frame(width: 420, alignment: .leading)
                    }
            }
            if w["confirmed"].truthy {
                Button { store.act(key: key) { AppState.updateWork(id, action: "ask-again") } } label: { Label("Ask me again", systemImage: "arrow.uturn.backward") }
                    .accessibilityLabel("Ask me again about #\(id)")
                    .buttonStyle(.borderless).disabled(store.busy.contains(key))
                    .help("You answered that it works. If that was a mistake, take it back here: the answer counts no longer, and the studio asks you again")
            }
        }
    }

    func openTerminal() { openWindow(id: "terminal", value: w["id"].int) }
}

/// The round that an open item is in, as the first card of the page draws it, with the cause that sent it back. Earlier rounds are a click away.
private struct WorkMap: View {
    @EnvironmentObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var calm
    let id: Int, state: String
    @State private var plan: Track.Plan?
    @State private var mark = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let plan {
                let p = plan.at(.infinity)
                Text(CrewLine.told(p, plan)).font(.callout).foregroundStyle(Theme.muted).monospacedDigit().lineLimit(2).textSelection(.enabled)
                RoundsMap(p: p, now: p.live && !store.still ? plan.to : nil, stations: plan.stations, moves: !calm && !store.still && p.live, brief: true) { _ in }
            }
        }
        .task(id: "\(id) \(state)") {
            while !Task.isCancelled {
                if let new = await store.track(work: id, since: mark), !Task.isCancelled { (plan, mark) = (new.plan, new.mark) }
                if store.still { return }
                try? await Task.sleep(for: .seconds(plan?.live == true ? 2 : 15))
            }
        }
    }
}
