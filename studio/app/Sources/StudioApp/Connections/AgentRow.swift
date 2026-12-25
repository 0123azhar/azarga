// One agent of the studio: who pays for its runs, how much room is left and what it did; opened, the account, the limits and the models.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct AgentRow: View {
    @EnvironmentObject var store: Store
    let a: JSON, only: Bool                     // only: no other agent is on, so this one stays on
    @State private var asking = false           // the form for a key is open
    @State private var key = ""
    @State private var url = ""
    @State private var limit = ""
    @State private var gateway = false
    @State private var signingOut = false
    @State private var forgetting = false
    @State private var deleting = false
    private var id: String { a["id"].s }
    private var name: String { a["name"].s }
    private var open: Bool { store.connection == Links.key(a) }
    private var keyed: Bool { a["account"]["mode"].s == "key" }
    private var kept: Bool { !a["account"]["hint"].s.isEmpty }
    private var busy: Bool { store.busy.contains("account-\(id)") }
    private var signedIn: Bool { a["look"]["ok"].truthy && !keyed }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { withAnimation(.snappy(duration: 0.2)) { store.connection = open ? "" : Links.key(a) } } label: { line.contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityHint(open ? "Closes the details" : "Shows who pays, the room, the models and the record")
                Toggle("Let the studio run \(name)", isOn: Binding(get: { a["active"].truthy }, set: turn)).toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .disabled(only).help(only ? "The studio needs at least one agent" : a["active"].truthy ? "Stop giving it work" : "Give it work")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            if open {
                Divider().overlay(Theme.line)
                VStack(alignment: .leading, spacing: 20) {
                    if !a["trouble"].isNull { LinkTroubles(wrong: [trouble]) }
                    account
                    room
                    if a["installed"].truthy, !a["models"].isNull { models }
                    facts
                }.padding(16)
            }
        }
        .modifier(LinkFrame(open: open, bad: !a["trouble"].isNull)).id(Links.key(a))
        .confirmationDialog("Sign out of \(name)?", isPresented: $signingOut) {
            Button("Sign out", role: .destructive) { store.act({ AppState.change("\(name) signed out") { try Models.signOutProvider(id) } }) { _ in store.lookAtAgents(after: 0) } }
        } message: { Text("Its command line forgets the sign-in, for you as well as for the studio, and the studio stops using it.") }
        .confirmationDialog("Remove the API key of \(name)?", isPresented: $forgetting) {
            Button("Remove the key", role: .destructive) { pay("\(name) runs on the plan again") { try Accounts.forget(id) } }
        } message: { Text("It is deleted from the Keychain. The key itself stays valid until you delete it at \(a["maker"].s).") }
        .confirmationDialog("Remove \(name)?", isPresented: $deleting) {
            Button("Remove", role: .destructive) { store.act { AppState.change("\(name) removed") { try Models.deleteProviderAndDisconnect(id) } } }
        } message: { Text("The studio forgets it. Its command line and sign-in stay as they are.") }
    }

    // ------------------------------------------------------------ the line
    private var line: some View {
        HStack(spacing: 12) {
            LinkIcon(r: a)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
                Text([a["maker"].s, a["look"]["version"].s].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }.frame(minWidth: 110, maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(payer).font(.callout.weight(.medium)).foregroundStyle(a["active"].truthy ? Theme.text : Theme.muted).lineLimit(1)
                if a["active"].truthy { roomLine }
            }.frame(width: 215, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                let n = a["runs"]["n"].int
                Text(n == 0 ? "no runs" : Links.count(n, "run")).font(.callout).foregroundStyle(n == 0 ? Theme.muted : Theme.text)
                Text(n == 0 ? "in 7 days" : "\(100 * a["runs"]["ok"].int / max(1, n))% done, 7 days").font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }.frame(width: 105, alignment: .leading)
            LinkState(word: Connections.word(a)).frame(width: 82, alignment: .leading)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted).rotationEffect(.degrees(open ? 90 : 0))
        }
    }
    private var payer: String {
        if !a["installed"].truthy { return "Not installed" }
        if keyed { return "API key " + a["account"]["hint"].s }
        return a["look"].isNull ? "Plan" : a["look"]["ok"].truthy ? a["look"]["login"].s : "Not signed in"
    }
    /// The window with the least room, in words and as a bar.
    @ViewBuilder private var roomLine: some View {
        let worst = a["windows"].arr.max { $0["used"].dbl + $0["kept"].dbl < $1["used"].dbl + $1["kept"].dbl }
        if keyed {
            if a["account"]["limit"].dbl > 0 { RoomBar(used: a["used_pct"].dbl, kept: 0) }
            Text(a["spent"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
        } else if let w = worst {
            RoomBar(used: w["used"].dbl, kept: w["kept"].dbl)
            Text(waits ? "waits until \(Crew.when(a["room"]["until"]))" : "\(w["name"].s) \(Int(w["used"].dbl.rounded()))% used").font(.caption).foregroundStyle(waits ? Theme.warn : Theme.muted).lineLimit(1)
        } else { Text("no usage reading yet").font(.caption).foregroundStyle(Theme.muted) }
    }
    private var waits: Bool { !a["room"]["eligible"].truthy && !a["room"]["until"].isNull }
    private var trouble: JSON { ["id": a["id"], "kind": "agent", "name": a["name"], "say": a["trouble"]["say"], "fix": a["trouble"]["fix"]] }

    private func turn(_ on: Bool) {
        if !on { store.act { AppState.change("\(name) gets no more work") { try Models.removeProvider(id) } } }
        else if !a["installed"].truthy, !a["custom"].truthy { store.setUp(id, install: true) }
        else if keyed || a["look"].isNull || a["look"]["ok"].truthy { store.act({ AppState.change("\(name) gets work") { try Models.onboard(id) } }) { _ in store.lookAtAgents(after: 0) } }
        else { store.setUp(id, install: false) }
    }

    // ------------------------------------------------------------ who pays
    private var account: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("Who pays for its runs")
            Picker("Who pays for \(name)", selection: Binding(get: { keyed || asking ? "key" : "plan" }, set: choose)) {
                Text("Your plan").tag("plan"); Text("An API key").tag("key")
            }.pickerStyle(.segmented).labelsHidden().frame(width: 240).disabled(busy)
            if asking { form } else if keyed { byKey } else { byPlan }
        }
    }
    private func choose(_ way: String) {
        if way == "plan" { if asking { asking = false; key = "" } else if keyed { pay("\(name) runs on the plan") { try Accounts.usePlan(id) } } }
        else if kept, !keyed { pay("\(name) runs on the API key") { try Accounts.useKey(id) } }
        else if !keyed { ask() }
    }
    /// Opens the form with what holds now, so that a new key keeps the limit and the gateway of the old one.
    private func ask() {
        let now = a["account"], most = now["limit"].dbl
        limit = most > 0 ? String(format: "%g", most) : ""; url = now["url"].s; gateway = !url.isEmpty; key = ""
        asking = true
    }
    private func pay(_ done: String, _ f: @escaping () throws -> Void) {
        store.act(key: "account-\(id)", { AppState.change(done) { try f() } }) { r in
            if r["ok"].truthy { asking = false; key = ""; url = ""; limit = ""; gateway = false; store.lookAtAgents(after: 0) }
        }
    }

    private var byPlan: some View {
        VStack(alignment: .leading, spacing: 10) {
            let look = a["look"], organisation = look["organisation"].s
            Text(!a["installed"].truthy ? "\(name) is not installed on this Mac." : look.isNull ? "Asking \(name) who is signed in…"
                 : look["ok"].truthy ? "Signed in: \(look["login"].s)\(organisation.isEmpty ? "" : ", \(organisation)").\(look["checked"] == false ? " Its command line cannot say whether that still works." : "")" : "Nobody is signed in.")
                .font(.callout).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if !a["installed"].truthy { if !a["custom"].truthy { Button("Install…") { store.setUp(id, install: true) }.buttonStyle(Pill(primary: true)) } }
                else {
                    Button(signedIn ? "Sign in again…" : "Sign in…") { store.setUp(id, install: false) }.buttonStyle(Pill(primary: !signedIn))
                    if signedIn, a["adapter"].s != "gemini" { Button("Sign out…") { signingOut = true }.buttonStyle(Pill()).disabled(only) }
                }
                if kept { Text("The API key \(a["account"]["hint"].s) is still in your Keychain.").font(.caption).foregroundStyle(Theme.muted); Button("Remove it…") { forgetting = true }.buttonStyle(.borderless).font(.caption) }
            }
        }
    }
    private var byKey: some View {
        VStack(alignment: .leading, spacing: 10) {
            let account = a["account"], host = URL(string: account["url"].s)?.host ?? ""
            Text("Key \(account["hint"].s)\(host.isEmpty ? "" : " through \(host)"). " + (account["checked"].truthy ? "Checked: it may use \(Links.count(account["models"].arr.count, "model"))." : "The gateway lists no models, so nobody could check it."))
                .font(.callout).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                limitField
                Button("Set") { pay("The limit of \(name) is set") { try Accounts.setLimit(id, amount()) } }.buttonStyle(Pill()).disabled(limit.isEmpty || busy)
                Spacer(minLength: 8)
                Button("Another key…") { ask() }.buttonStyle(Pill())
                Button("Remove key…") { forgetting = true }.buttonStyle(Pill())
            }
        }
    }
    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            SecureField("API key of \(a["maker"].s.isEmpty ? name : a["maker"].s)", text: $key).textFieldStyle(.roundedBorder).frame(maxWidth: 440).onSubmit(save)
            limitField
            DisclosureGroup("Through a gateway of your organisation\(url.isEmpty ? "" : ": " + (URL(string: url)?.host ?? url))", isExpanded: $gateway) {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("https://llm.example.com", text: $url).textFieldStyle(.roundedBorder).frame(maxWidth: 440)
                    Text("Give the key of the gateway above. Leave the address empty for \(a["maker"].s.isEmpty ? "the provider" : a["maker"].s) itself. It has to speak \(a["maker"].s.isEmpty ? "the provider" : a["maker"].s)'s own API.").font(.caption).foregroundStyle(Theme.muted)
                }.padding(.top, 6)
            }.font(.callout).foregroundStyle(Theme.muted)
            HStack(spacing: 10) {
                Button("Check and use this key", action: save).buttonStyle(Pill(primary: true)).disabled(key.isEmpty || busy)
                Button("Cancel") { asking = false; key = "" }.buttonStyle(Pill())
                if busy { ProgressView().controlSize(.small) }
                if let page = Self.pages[a["adapter"].s], url.isEmpty { Link(destination: page) { Text("Get a key") }.font(.callout) }
            }
            Text("The check asks for the list of models, which costs nothing. The key goes into your Keychain.").font(.caption).foregroundStyle(Theme.muted)
        }
    }
    private static let pages = ["claude": URL(string: "https://platform.claude.com/settings/keys")!, "codex": URL(string: "https://platform.openai.com/api-keys")!,
                                "gemini": URL(string: "https://aistudio.google.com/apikey")!]
    private var limitField: some View {
        HStack(spacing: 6) {
            Text("Stop after").foregroundStyle(Theme.muted)
            TextField(a["account"]["limit"].dbl > 0 ? String(format: "%g", a["account"]["limit"].dbl) : "no limit", text: $limit).textFieldStyle(.roundedBorder).frame(width: 90).accessibilityLabel("Monthly limit")
            Text(Accounts.unit(id) == "usd" ? "dollars a month" : "million tokens a month").foregroundStyle(Theme.muted)
        }.font(.callout)
    }
    /// The limit as typed; a comma counts as a point. Empty is no limit.
    private func amount() throws -> Double {
        let t = limit.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !t.isEmpty else { return 0 }
        guard let v = Double(t) else { throw StudioError.value("\(limit) is no number") }
        return v
    }
    private func save() {
        guard !key.isEmpty, !busy else { return }
        let k = key, u = url
        let most: Double
        do { most = try amount() } catch { store.say("\(error)", failed: true); return }
        pay("\(name) runs on your API key") { try Accounts.use(key: k, for: id, url: u, limit: most) }
    }

    // ------------------------------------------------------------ the room
    @ViewBuilder private var room: some View {
        let windows = a["windows"].arr
        if !keyed, !windows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                heading("Room in the plan")
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    ForEach(Array(windows.enumerated()), id: \.offset) { _, w in
                        GridRow {
                            Text(w["name"].s.prefix(1).uppercased() + w["name"].s.dropFirst()).foregroundStyle(Theme.text)
                            RoomBar(used: w["used"].dbl, kept: w["kept"].dbl).frame(width: 180)
                            Text("\(Int(w["used"].dbl.rounded()))% used" + (w["kept"].dbl > 0 ? ", \(Int(w["kept"].dbl))% kept for you" : ""))
                            Text(w["resets_at"].isNull ? "" : "resets \(Crew.when(w["resets_at"]))")
                        }.font(.callout).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
    }

    // ------------------------------------------------------------ the models
    private var models: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Its models")
            FlowLayout(spacing: 14) {
                ForEach([("cheap", "Small steps"), ("standard", "Normal work"), ("deep", "Hard work")], id: \.0) { tier, label in
                    HStack(spacing: 6) {
                        Text(label).foregroundStyle(Theme.muted).fixedSize()
                        Choice(label: "\(name), \(label)", value: a["models"][tier].s, options: a["model_list"].strings) { v in
                            store.act { AppState.change("\(name) uses \(v) for \(label.lowercased())") { try Models.choose(id, tier, v) } }
                        }
                    }
                }
            }.font(.callout).controlSize(.small)
        }
    }

    // ------------------------------------------------------------ facts
    private var facts: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Its command line")
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                LinkFact("Program", a["look"]["path"].s.isEmpty ? (a["installed"].truthy ? "found, not asked yet" : "not on this Mac") : a["look"]["path"].s)
                LinkFact("Speaks as", ["claude": "Claude Code", "codex": "Codex", "gemini": "Gemini CLI"][a["adapter"].s] ?? a["adapter"].s)
                if !a["runs"]["at"].isNull { LinkFact("Last run", AppState.when(a["runs"]["at"].dbl)) }
                LinkFact("Asked", a["look"]["at"].isNull ? "not yet" : AppState.when(a["look"]["at"].dbl)) {
                    Button("Ask again") { store.check("agent:\(id)") }.buttonStyle(.borderless).disabled(store.busy.contains("check-agent:\(id)"))
                }
            }
            if a["custom"].truthy { Button("Remove this agent…") { deleting = true }.buttonStyle(Pill()).disabled(only) }
        }
    }
    private func heading(_ t: String) -> some View { Text(t).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text) }
}
