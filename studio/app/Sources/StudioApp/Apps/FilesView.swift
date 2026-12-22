// The Files tab of a work item's window: the app's files (changed ones first), a plain text editor and Save, all inside the
// studio so no other editor is needed for a quick look or fix. Logic lives in OwnerFiles (StudioCore).
@_spi(Internal) import SwilChainCore
import SwiftUI
import StudioCore

struct FilesPane: View {
    let root: String
    @State private var files: [String] = []
    @State private var changed: Set<String> = []
    @State private var filter = ""
    @State private var onlyChanged = false
    @State private var selected: String?
    @State private var text = ""
    @State private var saved = ""
    @State private var note = ""

    private var shown: [String] {
        let f = filter.trimmed.lowercased()
        let all = files.filter { (!onlyChanged || changed.contains($0)) && (f.isEmpty || $0.lowercased().contains(f)) }
        return Array((all.filter { changed.contains($0) } + all.filter { !changed.contains($0) }).prefix(400))
    }
    private var dirty: Bool { selected != nil && text != saved }

    var body: some View {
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
                            Button { open(f) } label: {
                                HStack(spacing: 5) {
                                    Circle().fill(changed.contains(f) ? Theme.warn : Color.clear).frame(width: 6, height: 6)
                                    Text(verbatim: (f as NSString).lastPathComponent).foregroundStyle(Theme.text)
                                    Text(verbatim: (f as NSString).deletingLastPathComponent).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.head)
                                    Spacer(minLength: 0)
                                }
                                .font(.system(size: 12)).padding(.horizontal, 6).padding(.vertical, 3)
                                .background(selected == f ? Theme.accent.opacity(0.18) : Color.clear).clipShape(RoundedRectangle(cornerRadius: 5))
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
                    Text(verbatim: selected ?? "Choose a file").font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.head)
                    if dirty { Text("edited").font(.caption).foregroundStyle(Theme.warn) }
                    Spacer()
                    if !note.isEmpty { Text(note).font(.caption).foregroundStyle(note.hasPrefix("Saved") ? Theme.good : Theme.bad).lineLimit(3).help(note) }
                    // the edit goes even when the file cannot be read any more: otherwise it would keep every other file from opening
                    Button("Revert") { if let f = selected { text = saved; read(f) } }.disabled(!dirty).help("Back to what the file says now")
                    Button("Save") { save() }.keyboardShortcut("s", modifiers: .command).disabled(!dirty)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                Divider().overlay(Theme.line)
                if selected == nil {
                    Text("Files of this app. A dot marks files changed since the last commit. Edits are saved straight to the app's folder.")
                        .foregroundStyle(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity).padding()
                } else {
                    TextEditor(text: $text).font(.system(size: 12, design: .monospaced)).scrollContentBackground(.hidden).background(Theme.bg)
                        .autocorrectionDisabled()
                }
            }
        }
        .background(Theme.bg)
        .onAppear(perform: reload)
    }

    private func reload() {
        let root = root
        DispatchQueue.global(qos: .userInitiated).async {
            let l = OwnerFiles.list(root)
            DispatchQueue.main.async { files = l.files; changed = l.changed }
        }
    }

    private func open(_ f: String) {
        guard !dirty else { if f != selected { note = "Save or revert \((selected! as NSString).lastPathComponent) first" }; return }
        read(f)
    }

    private func read(_ f: String) {
        do { let t = try OwnerFiles.read(root, f); selected = f; text = t; saved = t; note = "" }
        catch { note = "\(error)" }
    }

    private func save() {
        guard let f = selected else { return }
        do { try OwnerFiles.save(root, f, text, opened: saved); saved = text; note = "Saved \(fmtTime(now(), "HH:mm:ss"))"; reload() }
        catch { note = "\(error)" }
    }
}
