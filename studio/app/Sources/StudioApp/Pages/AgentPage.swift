// The Studio agent's conversation.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

/// The studio agent: ask anything about the studio or have it act. It uses only the studio's owner tools (no shell or files),
/// so it can do exactly what the studio can; release approvals stay on their decision cards. Runs as `studio agent ask`.
struct AgentPage: View {
    @EnvironmentObject var store: Store
    @State private var info: JSON = [:]
    @SceneStorage("studioAgentDraft") private var draft = ""
    @State private var confirmNewConversation = false
    @State private var transcriptAtBottom = true
    @State private var showAbout = false
    @AppStorage(Origins.key) private var originsShown = Origins.atFirst
    static let can = ["Explain the studio and its live state: apps, work, phases, models, usage, quotas",
                      "Queue, pause, resume, retry or cancel work; start or pause the studio",
                      "Change models, the token profile, specialists, platforms and quota reserves",
                      "Create restore points and sync apps; every action is audited"]
    static let cannot = ["No shell, files or web: only the studio's own tools",
                         "Cannot approve releases, signing, uploads or submissions (use their cards)"]
    static let examples = ["What needs me?", "What is each app doing?", "How much usage is left?", "Which models are in use?", "What failed recently?"]
    var body: some View {
        let working = !store.agentAsked.isEmpty
        let empty = info["history"].arr.isEmpty && !working && store.agentFailed == nil
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles").font(.system(size: 18)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background(Circle().fill(Theme.accent))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Studio agent").font(.title2.weight(.semibold))
                    Text("Acts only through the studio's own tools. Claude or Codex is just its engine.")
                        .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button { showAbout.toggle() } label: { Label("What it can do", systemImage: "info.circle") }.buttonStyle(Pill())
                    .popover(isPresented: $showAbout, arrowEdge: .bottom) { abilities.padding(16).frame(width: 440) }
                Button {
                    if info["history"].arr.isEmpty { resetConversation() } else { confirmNewConversation = true }
                } label: { Label("New conversation", systemImage: "square.and.pencil") }
                    .buttonStyle(Pill()).disabled(working || empty)
                    .confirmationDialog("Start a new conversation?", isPresented: $confirmNewConversation, titleVisibility: .visible) {
                        Button("Start new conversation", role: .destructive) { resetConversation() }
                        Button("Cancel", role: .cancel) { }
                    } message: { Text("The current conversation is cleared.") }
            }
            Card(component: "studio_agent") {
                // The transcript takes the window's free height, so the message box stays in view like a chat.
                Group { if empty { emptyState } else { transcript } }
                    .containerRelativeFrame(.vertical) { height, _ in max(240, height - (originsShown ? 350 : 250)) }
                Divider().overlay(Theme.line)
                HStack(alignment: .bottom, spacing: 8) {
                    PromptField(prompt: "Ask the studio agent…", text: $draft)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.raised))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                        .onSubmit(send).disabled(working)
                        .onKeyPress(keys: [.return], phases: .down) { press in      // Return sends (onSubmit); Shift+Return adds a line
                            guard press.modifiers.contains(.shift) else { return .ignored }
                            draft += "\n"
                            return .handled
                        }
                        .accessibilityLabel("Message for Studio agent")
                    if !working {
                        Button(action: send) { Label("Send", systemImage: "arrow.up") }.buttonStyle(Pill(primary: true))
                            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                        Button { store.stopAgent() } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(Pill()).accessibilityLabel("Stop agent request")
                    }
                }
                HStack(spacing: 8) {
                    Picker("Engine", selection: Binding(get: { info["provider"].str ?? "auto" }, set: { p in
                        info["provider"] = J(p)
                        store.shell([Store.studioBin, "agent", "provider", p], "Studio agent answers with \(p)")
                    })) {
                        Text("Automatic").tag("auto")
                        if needsModelID(info["provider"].str ?? "") {
                            Text("Select a model ID…").tag(info["provider"].s)
                        }
                        ForEach(store.state["models"]["providers"].arr, id: \.description) { provider in
                            let name = provider["name"].s
                            let models = ModelVersions.ordered(provider["models"].strings)
                            Section(name == "codex" ? "ChatGPT / Codex" : name.capitalized) {
                                ForEach(models, id: \.self) { model in
                                    Text(name == "claude" && ["haiku", "sonnet", "opus"].contains(model) ? "\(model) (latest alias)" : model)
                                        .tag("\(name):\(model)")
                                }
                            }
                        }
                    }.frame(width: 300).controlSize(.small)
                        .help("Choose the model ID passed directly to Claude or Codex.")
                    Picker("Effort", selection: Binding(get: { info["effort"].str ?? "" }, set: { e in
                        info["effort"] = J(e)
                        store.shell([Store.studioBin, "agent", "effort", e.isEmpty ? "default" : e], "Studio agent effort set")
                    })) {
                        Text("Default").tag("")
                        ForEach(agentEfforts, id: \.self) { Text($0.capitalized).tag($0) }
                    }.frame(width: 130).controlSize(.small).help("Choose the provider's reasoning effort.")
                    Toggle("Work directly", isOn: Binding(get: { info["direct"].truthy }, set: { on in
                        info["direct"] = .bool(on)
                        store.shell([Store.studioBin, "agent", "direct", on ? "on" : "off"], on ? "Studio agent works directly" : "Studio agent queues work items")
                    })).toggleStyle(.switch).controlSize(.small)
                        .help("On: the agent does the work itself in an app's repository with the studio's file, terminal and web tools. Off: it creates work items for specialists.")
                    Text(engineDescription(info["provider"].str ?? "auto")).font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
                    Spacer()
                    Text("Return sends · Shift+Return adds a line").font(.caption2).foregroundStyle(Theme.muted)
                }
            }
        }
        .onAppear { load(); if let q = store.agentDraft { draft = draft.isEmpty ? q : draft + "\n" + q; store.agentDraft = nil } }
        .onChange(of: store.agentAsked) { _, now in if now.isEmpty { load() } }
    }

    var abilities: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Self.can, id: \.self) { t in Label(t, systemImage: "checkmark.circle").foregroundStyle(Theme.good) }
            if info["direct"].truthy {
                Label("Work directly is on: edits files, runs commands and searches the web inside an app's repository", systemImage: "checkmark.circle").foregroundStyle(Theme.good)
            }
            ForEach(info["direct"].truthy ? Array(Self.cannot.dropFirst()) : Self.cannot, id: \.self) { t in Label(t, systemImage: "xmark.circle").foregroundStyle(Theme.muted) }
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    var emptyState: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Image(systemName: "sparkles").font(.system(size: 30)).foregroundStyle(Theme.accent)
            Text("What can I help with?").font(.title3.weight(.semibold))
            Text("Ask about live studio state, or have it queue work, change models, or create restore points.")
                .foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            VStack(spacing: 8) {
                HStack(spacing: 8) { ForEach(Self.examples.prefix(3), id: \.self) { example($0) } }
                HStack(spacing: 8) { ForEach(Self.examples.dropFirst(3), id: \.self) { example($0) } }
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity)
    }

    var transcript: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(info["history"].arr.enumerated()), id: \.offset) { index, h in
                            if h["role"].s == "tool" { toolRow(h["text"].s).id(index) }
                            else { bubble(h["role"].s == "owner", h["text"].s, h["provider"].s).id(index) }
                        }
                        if !store.agentAsked.isEmpty {
                            if !told(store.agentAsked) { bubble(true, store.agentAsked, "") }
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Thinking…").foregroundStyle(Theme.muted) }.id(Tail.thinking)
                        }
                        if let failed = store.agentFailed {
                            if !told(failed.question) { bubble(true, failed.question, "") }
                            HStack {
                                Label(failed.why, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.bad).textSelection(.enabled)
                                Spacer()
                                Button("Retry") { store.askAgent(failed.question) }.accessibilityLabel("Retry failed request")
                            }.id(Tail.failed)
                        }
                    }
                    .padding(.trailing, 10)
                    .background(GeometryReader { content in Color.clear.preference(key: TranscriptBottomKey.self, value: content.frame(in: .named("transcript")).maxY) })
                }.coordinateSpace(name: "transcript")
                .onPreferenceChange(TranscriptBottomKey.self) { bottom in transcriptAtBottom = bottom <= viewport.size.height + 24 }
            }
            .onAppear { if let last = info["history"].arr.indices.last { proxy.scrollTo(last, anchor: .bottom) } }
            .onChange(of: info["history"].arr.count) { _, _ in
                if transcriptAtBottom, let last = info["history"].arr.indices.last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
            }
            .onChange(of: store.agentAsked) { _, now in if !now.isEmpty { withAnimation { proxy.scrollTo(Tail.thinking, anchor: .bottom) } } }
            .onChange(of: store.agentFailed?.why) { _, now in if now != nil { withAnimation { proxy.scrollTo(Tail.failed, anchor: .bottom) } } }
        }
    }

    func bubble(_ mine: Bool, _ text: String, _ provider: String) -> some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
            Group { if mine { Text(text) } else { MarkdownText(text: text) } }
                .textSelection(.enabled).padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 14).fill(mine ? Theme.accent.opacity(0.18) : Theme.raised))
                .frame(maxWidth: 640, alignment: mine ? .trailing : .leading)
            HStack(spacing: 6) {
                if !mine { Label(provider.isEmpty ? "Studio agent" : "Studio agent · \(provider) engine", systemImage: "sparkles") }
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help("Copy message").accessibilityLabel("Copy message")
            }.font(.caption2).foregroundStyle(Theme.muted)
        }.frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }

    /// Whether the conversation as it was read ends with this question already. The agent stores it before it answers.
    func told(_ question: String) -> Bool { info["history"].arr.last.map { $0["role"].s == "owner" && $0["text"].s == question } ?? false }

    /// One name per row: with the same one for both, the list went on showing "Thinking…" after a failure.
    private enum Tail { case thinking, failed }

    func example(_ text: String) -> some View { Button(text) { store.askAgent(text) }.buttonStyle(Pill()).accessibilityLabel("Send example prompt: \(text)") }
    func toolRow(_ text: String) -> some View { DisclosureGroup { Text(text).font(.caption).textSelection(.enabled) } label: { Label(text.isEmpty ? "Studio tool" : text, systemImage: "wrench.and.screwdriver").lineLimit(1) }.font(.caption).foregroundStyle(Theme.muted) }

    func load() { store.fetch({ StudioAgent.status() }) { info = $0 } }
    func resetConversation() { store.fetch({ StudioAgent.reset(); return StudioAgent.status() }) { info = $0 }; store.forgetAgentFailure() }

    func needsModelID(_ engine: String) -> Bool {
        let (_, model) = StudioAgent.split(engine)
        return engine != "auto" && model == nil
    }

    func engineDescription(_ engine: String) -> String {
        if engine == "auto" { return "Automatic: Studio chooses the provider; its standard model may change." }
        let (provider, selected) = StudioAgent.split(engine)
        let info = store.state["models"]["providers"].arr.first { $0["name"].s == provider }
        let model = selected ?? info?["tiers"]["standard"].s ?? ""
        if provider == "claude" && ["haiku", "sonnet", "opus"].contains(model) {
            return "Pinned latest-model alias: \(model). Choose a full model ID to pin an exact version."
        }
        return selected == nil ? "\(provider) currently uses its standard model, \(model)." : "Pinned model ID: \(model)."
    }

    var agentEfforts: [String] {
        let provider = StudioAgent.split(info["provider"].str ?? "auto").0
        return store.state["models"]["providers"].arr.first { provider == "auto" || $0["name"].s == provider }?["efforts"].strings ?? []
    }

    func send() {
        let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, store.agentAsked.isEmpty else { return }
        draft = ""
        store.askAgent(q)
    }
}

private struct TranscriptBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
