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
            if let a = store.held.about(q.work) { HeldAnswer(answer: a) }
            Group {
                if !q.checks.isEmpty { failures }
                ViewThatFits(in: .horizontal) {                      // beside each other only when every choice can be read
                    HStack { choices }.fixedSize()
                    VStack(alignment: .leading) { choices }
                }
            }
            .disabled(store.busy.contains(key) || store.held.about(q.work) != nil)
        }
        .confirmationDialog("Cancel #\(q.work)?", isPresented: $confirmCancel) {
            Button("Cancel work item", role: .destructive) { answer(Decide.cancel) }
            Button("Keep it", role: .cancel) {}
        } message: { Text(WorkRow.whatCancelDoes) }
    }

    /// Several quick checks: tick what fails. One answer has to name them all, because the studio takes the others as working.
    private var failures: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("If a check fails, tick it. The ones you leave open are recorded as working.").font(.caption).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(q.checks, id: \.id) { check in
                Toggle(isOn: Binding(get: { failed.contains(check.id) }, set: { on in if on { failed.insert(check.id) } else { failed.remove(check.id) } })) {
                    Text("\(check.id) fails: \(check.text)").foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.checkbox)
            }
            Button { answer(q.failing(failed)) } label: { Text(failed.isEmpty ? "❌  Report what fails" : "❌  \(failed.sorted().joined(separator: ", ")) fail\(failed.count == 1 ? "s" : "")") }
                .buttonStyle(Pill(primary: !failed.isEmpty)).disabled(failed.isEmpty)
        }
    }

    private var choices: some View {
        ForEach(Array(q.buttons.enumerated()), id: \.offset) { i, choice in
            Button { if choice == Decide.cancel { confirmCancel = true } else { answer(choice) } } label: { Text(choice).multilineTextAlignment(.leading) }
                .buttonStyle(Pill(primary: i == 0 && failed.isEmpty))
                .disabled(choice == Decide.verified && !failed.isEmpty)       // "it works" and a ticked check contradict each other
        }
    }

    private func answer(_ choice: String) {
        store.answer(q, choice) { if $0["ok"].truthy { failed = [] } }
    }
}

/// An answer that is not on record yet, and the way back.
struct HeldAnswer: View {
    @EnvironmentObject var store: Store
    let answer: HeldAnswers.Answer
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock").foregroundStyle(Theme.accent).accessibilityHidden(true)
            TimelineView(.periodic(from: .now, by: 1)) { t in
                Text("#\(answer.work): “\(answer.said)” is recorded in \(answer.left(at: t.date)) s").monospacedDigit()
                    .foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Undo") { store.undoAnswer(answer.work) }.buttonStyle(Pill(primary: true))
                .accessibilityLabel("Undo the answer about #\(answer.work)")
        }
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
