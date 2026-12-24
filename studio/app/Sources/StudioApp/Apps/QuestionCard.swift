// A question of the studio with its answers: on the page of its app, and behind a button where its work item is shown.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct QuestionCard: View {
    @EnvironmentObject var store: Store
    let q: Question
    @State private var failed: Set<String> = []
    @State private var confirmCancel = false

    var body: some View {
        let key = "decide-\(q.work)"
        Card {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(Theme.accent).accessibilityHidden(true)
                Text(q.text).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Group {
                if !q.checks.isEmpty { failures(key) }
                ViewThatFits(in: .horizontal) {                      // beside each other only when every choice can be read
                    HStack { choices(key) }.fixedSize()
                    VStack(alignment: .leading) { choices(key) }
                }
            }
            .disabled(store.busy.contains(key))
        }
        .confirmationDialog("Cancel #\(q.work)?", isPresented: $confirmCancel) {
            Button("Cancel work item", role: .destructive) { answer(Decide.cancel, key) }
            Button("Keep it", role: .cancel) {}
        } message: { Text(WorkRow.whatCancelDoes) }
    }

    /// Several quick checks: tick what fails. One answer has to name them all, because the studio takes the others as working.
    private func failures(_ key: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("If a check fails, tick it. The ones you leave open are recorded as working.").font(.caption).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(q.checks, id: \.id) { check in
                Toggle(isOn: Binding(get: { failed.contains(check.id) }, set: { on in if on { failed.insert(check.id) } else { failed.remove(check.id) } })) {
                    Text("\(check.id) fails: \(check.text)").foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.checkbox)
            }
            Button { answer(q.failing(failed), key) } label: { Text(failed.isEmpty ? "❌  Report what fails" : "❌  \(failed.sorted().joined(separator: ", ")) fail\(failed.count == 1 ? "s" : "")") }
                .buttonStyle(Pill(primary: !failed.isEmpty)).disabled(failed.isEmpty)
        }
    }

    private func choices(_ key: String) -> some View {
        ForEach(Array(q.buttons.enumerated()), id: \.offset) { i, choice in
            Button { if choice == Decide.cancel { confirmCancel = true } else { answer(choice, key) } } label: { Text(choice).multilineTextAlignment(.leading) }
                .buttonStyle(Pill(primary: i == 0 && failed.isEmpty))
                .disabled(choice == Decide.verified && !failed.isEmpty)       // "it works" and a ticked check contradict each other
        }
    }

    private func answer(_ choice: String, _ key: String) {
        let work = q.work
        store.act(key: key) { try AppState.act(work, choice) } done: { if $0["ok"].truthy { failed = [] } }
    }
}

/// Where a work item waits for the owner: opens its question. Nothing when it asks nothing.
struct AnswerButton: View {
    @EnvironmentObject var store: Store
    let work: Int
    @State private var asking = false
    var body: some View {
        if let q = Question.about(work: work, in: store.state) {
            Button { asking = true } label: { Label("Answer…", systemImage: "questionmark.bubble") }.buttonStyle(Pill(primary: true))
                .accessibilityLabel("Answer the question about #\(work)")
                .popover(isPresented: $asking) { QuestionCard(q: q).environmentObject(store).frame(width: 480).padding(10) }
        }
    }
}
