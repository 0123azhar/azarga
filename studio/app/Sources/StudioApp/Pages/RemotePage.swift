// Remote access: the address, waiting sign-ins and the apps that hold access.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

/// Remote access for ChatGPT: start/stop the Cloudflare tunnel, copy the connector URL, show sign-in codes, revoke apps.
struct RemotePage: View {
    @EnvironmentObject var store: Store
    @State private var busy = false
    var body: some View {
        let r = store.state["remote"], on = r["running"].truthy, url = r["mcp_url"].s
        VStack(alignment: .leading, spacing: 16) {
            Text("Remote access").font(.system(size: 26, weight: .medium))
            Text("Let ChatGPT (or any chat app that takes a remote MCP connector) run the studio from anywhere: status, queue work, platforms and model settings. Signing in needs a code that only this Mac shows. Whether remote apps may approve releases is set on the Privacy & Security page.")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)

            ForEach(Array(r["pending"].arr.enumerated()), id: \.offset) { _, p in
                Card {
                    Label("\(p["client"].s) is signing in", systemImage: "person.badge.key").foregroundStyle(Theme.accent)
                    Text(p["code"].s).font(.system(size: 44, weight: .medium, design: .monospaced)).kerning(8).textSelection(.enabled)
                    Text("Type this code on the sign-in page. Don't share it with anyone else; if you didn't start a sign-in, ignore it.")
                        .font(.callout).foregroundStyle(Theme.muted)
                }
            }

            Card(title: "Tunnel", component: "cloudflared") {
                if r["cloudflared"].s.isEmpty {
                    Text("Remote access uses Cloudflare's free tunnel tool, cloudflared, which isn't installed.").foregroundStyle(Theme.muted)
                    Button("Install cloudflared (Homebrew)") { store.shell(["/opt/homebrew/bin/brew", "install", "cloudflared"], "cloudflared installed") }
                        .buttonStyle(Pill(primary: true))
                } else {
                    HStack(spacing: 10) {
                        Circle().fill(on ? Theme.good : Theme.muted).frame(width: 10, height: 10)
                        Text(on ? (url.isEmpty ? "Starting… waiting for the public address" : "On") : "Off").foregroundStyle(Theme.text)
                        Spacer()
                        Button(on ? "Stop" : "Start") {
                            if on { store.shell([Store.studioBin, "remote", "stop"], "Remote access stopped") } else { store.startRemote() }
                        }
                        .buttonStyle(Pill(primary: !on))
                    }
                    if !on, !r["ended"].s.isEmpty {
                        Label("It stopped: \(r["ended"].s)", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Theme.warn)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if !url.isEmpty {
                        HStack {
                            Text(url).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url, forType: .string); store.say("Connector URL copied") }
                                label: { Label("Copy", systemImage: "doc.on.doc") }.buttonStyle(Pill())
                        }
                        .padding(10).background(RoundedRectangle(cornerRadius: 12).fill(Theme.raised))
                        if !r["agent_card_url"].s.isEmpty {
                            Text("Other agents can also connect over A2A (Agent2Agent) with the same sign-in: point them at \(r["agent_card_url"].s)")
                                .font(.caption).foregroundStyle(Theme.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        if r["tunnel"].s == "quick" {
                            Text("This quick-tunnel address changes each time remote access starts; update the connector in ChatGPT when it does. For a fixed address use a named Cloudflare tunnel: `studio remote start --tunnel NAME --hostname studio.example.com`.")
                                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Card(title: "Connect apps on this Mac") {
                Text("Add the studio's owner tools (game-studio MCP server) to local apps. Configs are backed up first.").foregroundStyle(Theme.muted)
                HStack(spacing: 8) {
                    ForEach([("VS Code", "vscode"), ("Claude Code", "claude-code"), ("Claude", "claude-desktop"), ("Codex", "codex"), ("Xcode", "xcode")], id: \.1) { name, id in
                        Button(name) { store.shell([Store.studioBin, "connect", id], "\(name) connected") }.buttonStyle(Pill())
                    }
                }
            }

            Card(title: "Connect ChatGPT", component: "mcp_server") {
                ForEach(Array(["Start remote access above and copy the connector URL.",
                               "Open ChatGPT in your browser and click Plugins in the main sidebar (not in Settings).",
                               "Choose + › Add custom MCP server: name it Game Studio, paste the URL, choose OAuth as the authentication.",
                               "ChatGPT opens the studio sign-in page. Enter the code this app shows, then Allow.",
                               "In a chat, turn on the Game Studio plugin and ask, e.g. “what is the studio doing?”"].enumerated()), id: \.offset) { i, t in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(i + 1)").font(.caption.weight(.bold)).frame(width: 20, height: 20).background(Circle().fill(Theme.accent.opacity(0.2))).foregroundStyle(Theme.accent)
                        Text(t).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Card(title: "Connected apps", component: "remote") {
                if r["clients"].arr.isEmpty { Text("None yet.").foregroundStyle(Theme.muted) }
                ForEach(Array(r["clients"].arr.enumerated()), id: \.offset) { _, c in
                    HStack {
                        Image(systemName: c["signed_in"].truthy ? "checkmark.seal.fill" : "seal").foregroundStyle(c["signed_in"].truthy ? Theme.good : Theme.muted)
                        Text(c["name"].s).foregroundStyle(Theme.text)
                        Text(c["last_used"].isNull ? "never used" : "last used " + Date(timeIntervalSince1970: c["last_used"].dbl).formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(Theme.muted)
                        Spacer()
                        Button("Revoke") { let id = c["id"].s; store.act { try Remote.revoke(id); return ["ok": true, "message": "Access revoked"] } }.buttonStyle(Pill())
                    }
                }
            }
        }
    }
}
