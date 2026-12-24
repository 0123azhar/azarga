// The Files tab of a work item's window: the app's files (changed ones first), a plain text editor and Save, all inside the
// studio so no other editor is needed for a quick look or fix. Logic lives in OwnerFiles (StudioCore).
@_spi(Internal) import SwilChainCore
import SwiftUI
import StudioCore

struct FilesPane: View {
    @ObservedObject var editor: FileEditor
    var live = false                                        // an agent is at work: look again now and then
    @State private var files: [String] = []
    @State private var changed: Set<String> = []
    @State private var filter = ""
    @State private var onlyChanged = false

    private var shown: [String] {
        let f = filter.trimmed.lowercased()
        let all = files.filter { (!onlyChanged || changed.contains($0)) && (f.isEmpty || $0.lowercased().contains(f)) }
        return Array((all.filter { changed.contains($0) } + all.filter { !changed.contains($0) }).prefix(400))
    }

    var body: some View {
        let file = editor.file, unsaved = file.unsaved
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    TextField("Filter files", text: $filter).textFieldStyle(.roundedBorder)
                    Toggle("Changed", isOn: $onlyChanged).toggleStyle(.checkbox).help("Only files that differ from the last commit")
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if shown.isEmpty { Text(files.isEmpty ? "No files." : "Nothing matches.").foregroundStyle(Theme.muted).padding(4) }
                        ForEach(shown, id: \.self) { f in
                            Button { editor.file.open(f) } label: {
                                HStack(spacing: 5) {
                                    Circle().fill(changed.contains(f) ? Theme.warn : Color.clear).frame(width: 6, height: 6)
                                        .accessibilityLabel("Changed").accessibilityHidden(!changed.contains(f))
                                    Text(verbatim: (f as NSString).lastPathComponent).foregroundStyle(Theme.text)
                                    Text(verbatim: (f as NSString).deletingLastPathComponent).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.head)
                                    Spacer(minLength: 0)
                                }
                                .font(.system(size: 12)).padding(.horizontal, 6).padding(.vertical, 3)
                                .background(file.name == f ? Theme.accent.opacity(0.18) : Color.clear).clipShape(RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(f)
                        }
                    }
                }
                Text("\(files.count) file\(files.count == 1 ? "" : "s") · \(changed.count) changed").font(.caption2).foregroundStyle(Theme.muted)
            }
            .padding(8).frame(width: 270)
            Divider().overlay(Theme.line)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(verbatim: file.name ?? "Choose a file").font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.head)
                    if unsaved { Text("edited").font(.caption).foregroundStyle(Theme.warn) }
                    Spacer()
                    if !file.note.isEmpty { Text(file.note).font(.caption).foregroundStyle(file.note.hasPrefix("Saved") ? Theme.good : Theme.bad).lineLimit(3).help(file.note) }
                    Button("Revert") { editor.file.revert() }.disabled(!unsaved).help("Back to what the file says now")
                    Button("Save") { if editor.file.save() { reload() } }.keyboardShortcut("s", modifiers: .command).disabled(!unsaved)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                Divider().overlay(Theme.line)
                if file.name == nil {
                    Text("Files of this app. A dot marks files changed since the last commit. Edits are saved straight to the app's folder.")
                        .foregroundStyle(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity).padding()
                } else {
                    TextEditor(text: $editor.file.text).font(.system(size: 12, design: .monospaced)).scrollContentBackground(.hidden).background(Theme.bg)
                        .autocorrectionDisabled()
                }
            }
        }
        .background(Theme.bg)
        .task(id: live) {
            repeat {
                editor.file.refresh(); reload()
                try? await Task.sleep(for: .seconds(10))
            } while live && !Task.isCancelled
        }
    }

    private func reload() {
        let root = editor.file.root
        DispatchQueue.global(qos: .userInitiated).async {
            let l = OwnerFiles.list(root)
            DispatchQueue.main.async { if files != l.files { files = l.files }; if changed != l.changed { changed = l.changed } }
        }
    }
}
