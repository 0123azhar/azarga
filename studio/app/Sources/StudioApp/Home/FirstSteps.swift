// The top of Home for somebody who has no app in the studio yet: three steps, each with the button that takes it. And the offer of a newer version.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct FirstSteps: View {
    @EnvironmentObject var store: Store
    @Environment(\.openPage) private var openPage
    @State private var starting = false

    var body: some View {
        let ready = store.state["connections"]["agents"].arr.filter { $0["active"].truthy && Connections.word($0) == "ready" }.map { $0["name"].s }
        Card {
            step(1, "See it work",
                 "Agents build a feature, a test and a review catch their mistakes, and the last answer is yours. It takes a minute, needs no account and costs nothing.") {
                Button {
                    starting = true
                    store.background({ ["ok": true, "message": J(try Demo.launch())] }) { starting = false; store.say($0) }
                } label: { Label(starting ? "Starting…" : "Play the demo", systemImage: "play.fill") }
                    .buttonStyle(Pill(primary: true)).disabled(starting)
            }
            Divider().overlay(Theme.line)
            step(2, ready.isEmpty ? "Connect an agent" : ready.joined(separator: " and ") + (ready.count == 1 ? " is ready" : " are ready"),
                 ready.isEmpty ? "Claude Code, Codex or Gemini does the work, with the account that you already have. The studio keeps no password and no key of it."
                     : "The studio picks the agent and the model for each step. You can choose them yourself in Run settings.", done: !ready.isEmpty) {
                Button { openPage(.connections) } label: { Label("Connections", systemImage: "point.3.connected.trianglepath.dotted") }.buttonStyle(Pill())
            }
            Divider().overlay(Theme.line)
            step(3, "Add your app", "A new one, or a repository that you have. There the studio works on a branch in a folder of its own, and your checkout stays as it is.") {
                Button { store.newApp = true } label: { Label("Add app", systemImage: "plus") }.buttonStyle(Pill(primary: !ready.isEmpty))
            }
        }
    }

    private func step<B: View>(_ n: Int, _ title: String, _ text: String, done: Bool = false, @ViewBuilder _ button: () -> B) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle").font(.title2).foregroundStyle(done ? Theme.good : Theme.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(Theme.text)
                Text(text).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            button()
        }
        .padding(.vertical, 4)
    }
}

/// A newer version is there. Installing it takes one click; the app opens again by itself.
struct UpdateBanner: View {
    @EnvironmentObject var store: Store
    let update: JSON
    @State private var installing = false
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill").font(.title3).foregroundStyle(Theme.accent).accessibilityHidden(true)
            Text("\(AppBundle.name) \(update["version"].s) is there.").font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
            if let page = URL(string: update["page"].s), page.scheme == "https" { Link("What is new", destination: page).font(.callout) }
            Spacer()
            Button(installing ? "Installing…" : "Update and Reopen") {
                installing = true
                store.background({ ["ok": true, "message": J(try AppUpdate.install())] }) { r in
                    installing = false
                    store.say(r)
                    if r["ok"].truthy { AppDelegate.reopen(AppBundle.installed()) }
                }
            }
            .buttonStyle(Pill(primary: true)).disabled(installing)
            .help("Takes the place of this version, which is kept with its data in the restore points")
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.6)))
    }
}
