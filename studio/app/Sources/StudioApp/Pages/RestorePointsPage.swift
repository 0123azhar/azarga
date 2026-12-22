// Restore points: save, list and go back.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct RestorePointsPage: View {
    @EnvironmentObject var store: Store
    @State private var points: [JSON] = []
    @State private var saving = false
    @State private var note = ""
    @State private var repo = ""
    @State private var pointToRestore: JSON?
    @State private var restoreData = false

    private var adoptedApps: [JSON] { store.state["apps"].arr.filter { $0["adopted"].truthy } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card(title: "Restore points", component: "restore") {
                Text("Snapshots keep your app recoverable. Restoring saves the current state first, so it can be undone.")
                    .foregroundStyle(Theme.muted)
                HStack {
                    Button { prepareSave() } label: { Label("Save now", systemImage: "plus") }
                        .buttonStyle(Pill(primary: true)).disabled(adoptedApps.isEmpty)
                    if adoptedApps.isEmpty { Text("Adopt an app to save a restore point.").font(.caption).foregroundStyle(Theme.muted) }
                    Spacer()
                    Button { load() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(Pill()).help("Refresh restore points")
                }
            }
            if points.isEmpty {
                Card { Text("No restore points yet.").foregroundStyle(Theme.muted) }
            } else {
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    RestorePointCard(point: point) { pointToRestore = point; restoreData = false }
                }
            }
        }
        .onAppear(perform: load)
        .sheet(isPresented: $saving) { saveSheet }
        .sheet(isPresented: Binding(get: { pointToRestore != nil }, set: { if !$0 { pointToRestore = nil } })) { restoreSheet }
    }

    private func prepareSave() {
        repo = adoptedApps.first?["repo"].s ?? ""
        note = ""
        saving = true
    }

    private func load() {
        store.fetch({ J(Restore.list()) }) { points = $0.arr }
    }

    private var saveSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Save restore point").font(.title2.weight(.semibold))
            Picker("App", selection: $repo) {
                ForEach(Array(adoptedApps.enumerated()), id: \.offset) { _, app in Text(app["name"].s).tag(app["repo"].s) }
            }
            TextField("Note", text: $note, prompt: Text("What are you saving?"))
            HStack { Spacer(); Button("Cancel") { saving = false }; Button("Save") {
                let selectedRepo = repo, selectedNote = note.trimmed
                saving = false
                store.act {
                    let point = try Restore.save(repo: selectedRepo, note: selectedNote)
                    return ["ok": true, "message": J("Restore point \(point["name"].s) saved.")]
                }
                load()
            }.buttonStyle(Pill(primary: true)).disabled(selectedRepoInvalid || note.trimmed.isEmpty) }
        }.padding(24).frame(width: 420)
    }

    private var selectedRepoInvalid: Bool { !adoptedApps.contains { $0["repo"].s == repo } }

    @ViewBuilder private var restoreSheet: some View {
        if let point = pointToRestore {
            let saved = point["saved"].strings
            VStack(alignment: .leading, spacing: 16) {
                Text("Restore \(point["name"].s)?").font(.title2.weight(.semibold))
                Text("The current state is saved first, so this can be undone.").foregroundStyle(Theme.muted)
                Text("This replaces: \(replacements(saved))").fixedSize(horizontal: false, vertical: true)
                Toggle("Also restore data", isOn: $restoreData)
                Text("Restoring data also restores config and requires restarting the app.").font(.caption).foregroundStyle(Theme.warn)
                HStack { Spacer(); Button("Cancel") { pointToRestore = nil }; Button("Restore") {
                    let name = point["name"].s, data = restoreData
                    pointToRestore = nil
                    store.act { let (_, lines) = try Restore.restore(name, data: data); return ["ok": true, "message": J(lines.joined(separator: "; "))] }
                    load()
                }.buttonStyle(Pill(primary: true)) }
            }.padding(24).frame(width: 460)
        }
    }

    private func replacements(_ saved: [String]) -> String {
        var items = saved.filter { ["code", "app"].contains($0) }
        if restoreData, saved.contains("data") { items += ["data", "config"] }
        return items.isEmpty ? "the saved state" : items.joined(separator: ", ")
    }
}

struct RestorePointCard: View {
    let point: JSON
    let restore: () -> Void
    private var date: String { fmtTime(point["at"].dbl, "MMM d, yyyy h:mm a") }
    var body: some View {
        Card {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack { Text(date).font(.headline); Chip(text: point["auto"].truthy ? "AUTO" : "MANUAL", color: point["auto"].truthy ? Theme.warn : Theme.accent) }
                    Text(point["note"].s.isEmpty ? "No note" : point["note"].s).foregroundStyle(Theme.text)
                    Text(point["repo"].s.components(separatedBy: "/").last ?? point["repo"].s).font(.caption).foregroundStyle(Theme.muted)
                    HStack { ForEach(point["saved"].strings, id: \.self) { Chip(text: $0.uppercased(), color: Theme.good) } }
                }
                Spacer()
                Button("Restore", action: restore).buttonStyle(Pill())
            }
        }
    }
}
