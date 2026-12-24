// Where the studio works on an app and how its branch follows the owner's.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

/// The app's folder moved, its disk is not connected, or macOS does not let this app read it: says so and takes the folder's new place.
struct FolderTroubleCard: View {
    let slug: String, trouble: JSON
    @EnvironmentObject var store: Store
    @State private var moving = false
    var body: some View {
        let kind = trouble["kind"].s, found = trouble["found"].strings
        Card(title: "The studio cannot use this app's folder") {
            Label(trouble["why"].s, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Text((!found.isEmpty ? "The folder below holds this app's commits."
                  : kind == "gone" ? "If you moved or renamed it, choose where it is now." : trouble["fix"].s)
                 + " The app's history and queued work stay; work that waits for the folder continues by itself.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(found, id: \.self) { folder in
                HStack(spacing: 8) {
                    Button { move(folder) } label: { Label("Use this folder", systemImage: "checkmark.circle") }.buttonStyle(Pill(primary: true)).disabled(moving)
                    Text(folder).font(.system(.callout, design: .monospaced)).foregroundStyle(Theme.muted).textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle).help(folder)
                }
            }
            HStack(spacing: 8) {
                if kind == "denied", let settings = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders") {
                    Button { NSWorkspace.shared.open(settings) } label: { Label("Open System Settings", systemImage: "gear") }.buttonStyle(Pill(primary: true))
                }
                Button { choose() } label: { Label(found.isEmpty ? "Choose the folder…" : "Choose another folder…", systemImage: "folder") }
                    .buttonStyle(Pill(primary: found.isEmpty && kind == "gone")).disabled(moving)
                Button { store.act { AppState.refreshGit() } } label: { Label("Check again", systemImage: "arrow.clockwise") }.buttonStyle(Pill())
                Spacer()
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder that holds this app's repository now."
        panel.prompt = "Use this folder"
        if panel.runModal() == .OK, let url = panel.url { move(url.path) }
    }

    private func move(_ folder: String) {
        moving = true
        store.act({ AppState.moveFolder(slug, to: folder) }, done: { _ in moving = false })
    }
}

/// Switch an app between the shared folder (studio works in the owner's checkout) and a separate studio copy (worktree + branch).
struct FolderModeCard: View {
    let slug: String, separate: Bool, s: JSON
    @EnvironmentObject var store: Store
    @State private var confirm = false
    @State private var guide = false
    var body: some View {
        let ahead = s["ahead"].int, mine = s["mine"].int, base = s["base"].s.isEmpty ? "your base branch" : s["base"].s
        let blocked = separate && (s["busy"].truthy || s["dirty"].truthy || ahead > 0)
        Card(title: "Where the studio works") {
            Label(separate ? "Now: separate copy. The studio commits on \(s["branch"].s) in its own folder; you combine the two branches."
                           : "Now: shared folder. The studio commits straight onto the branch checked out in your folder. Nothing to combine.",
                  systemImage: separate ? "square.on.square" : "folder").font(.caption).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { confirm = true } label: { Label(separate ? "Switch to shared folder…" : "Switch to separate copy…", systemImage: "arrow.left.arrow.right") }
                    .buttonStyle(Pill()).disabled(blocked || store.busy.contains("sync:\(slug)"))
                if blocked { Text(ahead > 0 ? "First add the studio's \(ahead) commits to \(base) (or throw them away)." : "Available when no work is running and the studio's copy is clean.")
                    .font(.caption).foregroundStyle(Theme.warn) }
                Spacer()
            }
            DisclosureGroup("Which one should I use, and is switching safe?", isExpanded: $guide) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("• Separate copy (safer): the studio never touches your folder. Pick it if you also edit this code yourself. After work finishes, press Combine to bring it into \(base).")
                    Text("• Shared folder (simpler): the studio edits and commits in your folder. Pick it if only the studio changes this code, or if you don't edit while work runs. What you leave uncommitted gets a commit of its own before the studio's first.")
                    Text("• Switching never deletes commits or your uncommitted files. It is refused while work is unfinished or the studio has commits you have not combined, and the old studio tip is kept as a backup.")
                    Text("• Switched by mistake? Press the button above again to switch back; you end up where you started.")
                    Text(separate ? "• Next: queue work as usual, then use Combine in the card below."
                                  : (mine > 0 ? "• Next: you have \(mine) uncommitted file\(mine == 1 ? "" : "s") here. The next work starts from them. Commit them first if you want to word that commit yourself."
                                              : "• Next: nothing to do. The studio's commits appear directly in your folder."))
                        .foregroundStyle(!separate && mine > 0 ? Theme.warn : Theme.muted)
                }.font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }.font(.caption)
        }
        .confirmationDialog(separate ? "Let the studio work in your own folder?" : "Give the studio its own copy?", isPresented: $confirm) {
            Button("Switch") { store.act(key: "sync:\(slug)") { AppState.setShared(slug, separate) } }
        } message: {
            Text(separate ? "The studio's worktree and \(s["branch"].s) are removed (a backup ref is kept; nothing of yours changes). From then on its agents edit and commit in your folder, so don't edit there while work runs. You can switch back any time."
                          : "A worktree on studio/\(slug) is created from the last commit on \(base). Your folder is no longer touched by the studio; you bring its work in with Combine."
                            + (mine > 0 ? " Your \(mine) uncommitted files stay in your folder, but the studio will not see them until you commit them." : "") + " You can switch back any time.")
        }
    }
}

/// One local checkout: path, branch, last commit, uncommitted changes, upstream, and its remotes (GitHub links open in the browser).
/// The studio's branch vs the owner's base branch: update (fast-forward or merge), reset with a list of what is dropped, undo.
/// Every action is refused by the engine while work runs or the worktree has changes, and keeps a backup first.
struct SyncCard: View {
    let slug: String, s: JSON
    @EnvironmentObject var store: Store
    @State private var confirm: Sync.Mode?
    @State private var confirmCombine = false
    private var key: String { "sync:\(slug)" }                  // one change of the branches at a time, also after a look at another page
    var body: some View {
        let ahead = s["ahead"].int, behind = s["behind"].int, base = s["base"].s, mine = s["mine"].int
        let working = store.busy.contains(key), blocked = working || s["busy"].truthy || s["dirty"].truthy
        Card(title: "Combine your work with the studio's") {
            Label("You commit on \(base); the studio commits on \(s["branch"].s). Combining gives both sides everything.", systemImage: "arrow.triangle.branch")
                .font(.caption).foregroundStyle(Theme.muted)
            HStack(spacing: 10) {
                branch(s["branch"].s, "Studio's branch", "hammer.fill")
                VStack(spacing: 2) {
                    Image(systemName: "arrow.left.arrow.right").foregroundStyle(Theme.accent)
                    Text("COMBINE").font(.caption2.weight(.bold)).foregroundStyle(Theme.muted)
                }
                branch(base, "Your branch", "person.fill")
            }
            HStack(spacing: 8) {
                Chip(text: behind == 0 ? "studio has all your commits" : "\(behind) of your commits not in studio yet", color: behind == 0 ? Theme.good : Theme.warn)
                if ahead > 0 { Chip(text: "\(ahead) studio commits not in \(base)" + (s["in_progress"].truthy ? " (work in progress)" : ""), color: s["in_progress"].truthy ? Theme.muted : Theme.warn) }
                Spacer()
            }
            if s["busy"].truthy { Text("The studio is working on this app. Combine after it finishes, or pause the work first.").font(.caption).foregroundStyle(Theme.warn) }
            if s["dirty"].truthy {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Blocked: the studio's copy has uncommitted files", systemImage: "pause.circle.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.warn)
                    Text("Keep commits them to \(s["branch"].s). Discard removes them after making a backup.").font(.caption).foregroundStyle(Theme.muted)
                    HStack(spacing: 8) {
                        Button { run(.save) } label: { Label("Keep changes", systemImage: "checkmark.circle") }.buttonStyle(Pill(primary: true)).disabled(working || s["busy"].truthy)
                        Button { confirm = .discard } label: { Label("Discard changes…", systemImage: "trash") }.buttonStyle(Pill()).disabled(working || s["busy"].truthy)
                    }
                }
            }
            if behind > 0 && ahead == 0 { Text("Fast-forward only, nothing is lost. The studio also does this by itself before each work item.").font(.caption).foregroundStyle(Theme.muted) }
            if ahead > 0 && !s["dirty"].truthy {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Choose what happens to \(ahead) studio commit\(ahead == 1 ? "" : "s"):").font(.caption.weight(.semibold)).foregroundStyle(s["in_progress"].truthy ? Theme.text : Theme.warn)
                    Label("Keep → Combine & relaunch, or Add studio's work to \(base)", systemImage: "arrow.up.circle").font(.caption).foregroundStyle(Theme.muted)
                    Label("Remove → Throw away studio's work (backup kept)", systemImage: "arrow.uturn.backward.circle").font(.caption).foregroundStyle(Theme.muted)
                    Label("Decide later → Do nothing", systemImage: "clock").font(.caption).foregroundStyle(Theme.muted)
                }.fixedSize(horizontal: false, vertical: true)
            }
            if behind > 0 && ahead > 0 { Text("Send my commits to studio merges \(base) in and keeps the studio's commits; if they conflict, nothing changes.").font(.caption).foregroundStyle(Theme.muted) }
            HStack(spacing: 8) {
                let rebuilding = store.rebuilding.contains(slug), atWork = working || rebuilding
                Button { confirmCombine = true } label: {
                    Label(working ? "Working…" : rebuilding ? "Rebuilding…" : "Combine & relaunch…", systemImage: atWork ? "hourglass" : "wand.and.stars")
                }
                    .buttonStyle(Pill(primary: true)).disabled(atWork || s["busy"].truthy || (mine == 0 && ahead == 0 && behind == 0 && !s["dirty"].truthy))
                    .help("One click: commit your uncommitted files, merge both branches, then rebuild and relaunch.")
                Text(mine > 0 ? "\(mine) uncommitted file\(mine == 1 ? "" : "s") in your folder" : "Recommended: does every single step below for you").font(.caption).foregroundStyle(mine > 0 ? Theme.warn : Theme.muted)
            }
            .confirmationDialog("Combine \(base) and \(s["branch"].s), then relaunch?", isPresented: $confirmCombine) {
                Button("Combine & relaunch") { combine() }
            } message: {
                Text((mine > 0 ? "1. Commits your \(mine) uncommitted file\(mine == 1 ? "" : "s") to \(base).\n" : "1. Nothing to commit in your folder.\n")
                     + "2. Merges \(base) into \(s["branch"].s). If both only changed a version number, the higher one is kept; any other conflict stops here and the merge is undone.\n"
                     + "3. Brings the studio's commits into \(base) (not pushed).\n4. Rebuilds and relaunches.")
            }
            if !s["base_commits"].arr.isEmpty { commits("New in \(base)", s["base_commits"].strings, behind) }
            if !s["studio_commits"].arr.isEmpty { commits("Only on the studio branch", s["studio_commits"].strings, ahead) }
            Text("Or one step at a time:").font(.caption).foregroundStyle(Theme.muted)
            HStack(spacing: 8) {
                Button { run(.merge) } label: { Label("Send my commits to studio", systemImage: "arrow.left.circle") }
                    .buttonStyle(Pill()).disabled(blocked || behind == 0)
                    .help("Merges \(base) into \(s["branch"].s), so the studio works from your latest commits.")
                Button { run(.deliver) } label: { Label("Add studio's work to \(base)", systemImage: "arrow.right.circle") }
                    .buttonStyle(Pill()).disabled(blocked || ahead == 0)
                    .help("Brings the studio's commits into \(base) in your checkout. Nothing is pushed.")
                Button { confirm = .reset } label: { Label("Throw away studio's work…", systemImage: "arrow.uturn.backward.circle") }
                    .buttonStyle(Pill()).disabled(blocked || ahead == 0)
                    .help("Resets \(s["branch"].s) to \(base). The removed commits are kept in a backup.")
                Button { confirm = .undo } label: { Label("Undo last change…", systemImage: "clock.arrow.circlepath") }
                    .buttonStyle(Pill()).disabled(blocked || s["backups"].arr.isEmpty)
                Spacer()
            }
        }
        .confirmationDialog(confirm == .reset ? "Throw away the studio's work on \(s["branch"].s)?" : confirm == .discard ? "Discard uncommitted changes?" : "Undo the last change?",
                            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button(confirm == .reset ? "Throw away" : confirm == .discard ? "Discard" : "Undo", role: .destructive) { if let m = confirm { run(m) }; confirm = nil }
        } message: {
            Text(confirm == .discard ? "The changes are saved in a backup first; Undo last change brings them back as a commit." : confirm == .reset
                 ? "The \(ahead) studio commits not in \(base) leave the branch:\n" + s["studio_commits"].strings.prefix(6).joined(separator: "\n")
                   + "\n\nThey are kept in a backup; Undo last change brings them back."
                 : "The branch goes back to \(s["backups"].strings.first.map { String($0.split(separator: "/").last ?? "") } ?? "the last backup"). The current state is backed up first.")
        }
    }

    func commits(_ title: String, _ list: [String], _ total: Int) -> some View {
        DisclosureGroup("\(title) (\(total))") {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(list, id: \.self) { Text($0).font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(1).textSelection(.enabled) }
                if total > list.count { Text("… \(total - list.count) more").font(.caption).foregroundStyle(Theme.muted) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.font(.caption).foregroundStyle(Theme.text)
    }

    func branch(_ name: String, _ purpose: String, _ icon: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).foregroundStyle(Theme.accent)
            Text(name).font(.caption.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
            Text(purpose).font(.caption2).foregroundStyle(Theme.muted)
        }.frame(maxWidth: .infinity).padding(8).background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    func run(_ m: Sync.Mode) { let slug = slug; store.act(key: key) { AppState.sync(slug, m) } }

    func combine() {
        let slug = slug, store = store
        store.act(key: key) { AppState.combine(slug) } done: { if $0["ok"].truthy { store.rebuild(slug) } }
    }
}
