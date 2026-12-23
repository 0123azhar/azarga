// Phone chat: pair a Telegram chat with the studio.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

/// Telegram phone chat: no tunnel, the Mac only polls Telegram. Set up the bot, pair your account, start/stop, pick the model.
struct ChatPage: View {
    @EnvironmentObject var store: Store
    @State private var token = ""
    var body: some View {
        let c = store.state["chat"], bot = c["bot"].s
        VStack(alignment: .leading, spacing: 16) {
            Text("Phone chat").font(.system(size: 26, weight: .medium))
            Text("Chat with the studio from Telegram on your phone. No tunnel: this Mac only makes outgoing requests to Telegram, so nothing here is reachable from the internet. Only your paired Telegram account is answered; release approvals stay on the Mac.")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)

            Card(title: c["configured"].truthy ? "Bot  @\(bot)" : "1 · Create a bot") {
                if !c["configured"].truthy {
                    Text("In Telegram, message @BotFather, send /newbot, choose a name, and copy the token it gives you.").foregroundStyle(Theme.text)
                }
                HStack {
                    SecureField(c["configured"].truthy ? "Replace the bot token" : "Paste the bot token", text: $token).textFieldStyle(.roundedBorder)
                    Button("Save") {
                        let t = token
                        token = ""
                        store.shell([Store.studioBin, "phone", "setup"], "Bot saved; pair it below", input: t + "\n")
                    }
                    .buttonStyle(Pill(primary: !c["configured"].truthy)).disabled(token.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("The token is kept in your macOS Keychain, never in a file.").font(.caption).foregroundStyle(Theme.muted)
            }

            if c["configured"].truthy {
                Card(title: c["paired"].truthy ? "Paired with \(c["username"].s)" : "2 · Pair your Telegram account") {
                    if c["paired"].truthy {
                        HStack {
                            Text("Only this account is answered.").foregroundStyle(Theme.muted)
                            Spacer()
                            Button("Unpair") { store.shell([Store.studioBin, "phone", "unpair"], "Unpaired") }.buttonStyle(Pill())
                        }
                    } else if !c["pair_code"].s.isEmpty {
                        Text("Open t.me/\(bot) and send:").foregroundStyle(Theme.text)
                        Text("/pair \(c["pair_code"].s)").font(.system(size: 34, weight: .medium, design: .monospaced)).textSelection(.enabled)
                        HStack {
                            Link("Open @\(bot) in Telegram", destination: URL(string: "https://t.me/\(bot)")!).foregroundStyle(Theme.accent)
                            Spacer()
                            Text("Valid 15 minutes. Start the chat below first so the bot can hear you.").font(.caption).foregroundStyle(Theme.muted)
                        }
                    } else {
                        Button("Get a pairing code") { store.shell([Store.studioBin, "phone", "pair"], "Pairing code ready") }.buttonStyle(Pill(primary: true))
                    }
                }

                Card(title: "3 · Run") {
                    HStack(spacing: 10) {
                        Circle().fill(c["running"].truthy ? Theme.good : Theme.muted).frame(width: 10, height: 10)
                        Text(c["running"].truthy ? "Running, also after restarts" : "Stopped").foregroundStyle(Theme.text)
                        Spacer()
                        Text("Answers with").foregroundStyle(Theme.muted)
                        Choice(label: "Provider that answers", value: c["provider"].s, options: ["auto"] + store.state["models"]["providers"].arr.map { $0["name"].s },
                               names: ["auto": "whichever has quota"]) { v in store.shell([Store.studioBin, "phone", "provider", v], "Phone chat answers with \(v)") }
                        Button(c["running"].truthy ? "Stop" : "Start") {
                            store.shell([Store.studioBin, "phone", c["running"].truthy ? "stop" : "start"], c["running"].truthy ? "Phone chat stopped" : "Phone chat started")
                        }
                        .buttonStyle(Pill(primary: !c["running"].truthy))
                    }
                    Text("In Telegram: ask in plain words. /status is instant, /new starts a fresh conversation.").font(.caption).foregroundStyle(Theme.muted)
                }
            }
        }
    }
}
