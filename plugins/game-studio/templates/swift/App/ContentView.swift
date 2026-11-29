import SwiftUI

struct ContentView: View {
    @State private var counter = Counter()

    var body: some View {
        VStack(spacing: 16) {
            Text("{{NAME}}")
                .font(.largeTitle)
                .accessibilityAddTraits(.isHeader)
            Text("\(counter.value)")
                .font(.system(.title, design: .rounded))
                .accessibilityLabel("Count \(counter.value)")
            Button("Add one") { counter.increment() }
                .keyboardShortcut(.defaultAction)
        }
        .padding()
    }
}
