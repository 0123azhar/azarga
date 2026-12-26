// Colours, fonts and the small building blocks every page uses.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

enum Theme {
    static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
    static let bg = rgb(0x131314)          // window
    static let rail = rgb(0x1B1C1D)        // sidebar and settings panel
    static let surface = rgb(0x1E1F20)     // cards
    static let raised = rgb(0x282A2C)      // inputs, chips, hover
    static let line = Color.white.opacity(0.08)
    static let text = rgb(0xE3E3E3)
    static let muted = rgb(0xA4AAB0)       // 4.5:1 on every background above, also in a part that is dimmed to 0.8
    static let accent = rgb(0x8AB4F8)
    static let accentInk = rgb(0x062E6F)
    static let prominent = rgb(0x3B78E7)    // tint of the main glass button (white text stays legible)
    static let good = rgb(0x81C995), bad = rgb(0xF28B82), warn = rgb(0xFDD663)
    /// Parts of a chart, in this order. Checked on `surface` for contrast and for colour-blind eyes; good, bad and warn stay for states.
    static let series = [rgb(0x338CED), rgb(0xE76624), rgb(0x00A888)]
    /// An app keeps its colour wherever it is drawn: the first three have one, the others share a grey.
    static func app(_ slug: String, _ apps: [JSON]) -> Color { apps.firstIndex { $0["slug"].s == slug }.flatMap { $0 < series.count ? series[$0] : nil } ?? muted }
}

extension Color {
    static func result(_ r: String) -> Color {
        switch r {
        case "pass", "done": return Theme.good
        case "fail", "cur stuck": return Theme.bad
        case "partial", "cur": return Theme.warn
        default: return Theme.muted
        }
    }
}

extension View {
    /// A click that VoiceOver can do too, for a view that can also be dragged, which a Button cannot.
    func pressable(selected: Bool, _ action: @escaping () -> Void) -> some View {
        onTapGesture(perform: action)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, action)
    }
}

/// A card. `component` (a Components id) tags it with where it comes from: its origin colour on the border and a tag in the corner.
struct Card<Content: View>: View {
    var title = ""
    var component: String? = nil
    @ViewBuilder var content: Content
    @AppStorage(Origins.key) private var originsShown = Origins.atFirst
    var body: some View {
        let origin = originsShown ? component.flatMap(Components.get)?.origin : nil
        VStack(alignment: .leading, spacing: 10) {
            if !title.isEmpty || origin != nil {
                HStack(alignment: .firstTextBaseline) {
                    if !title.isEmpty { Text(title).font(.headline).foregroundStyle(Theme.text) }
                    Spacer(minLength: 8)
                    if origin != nil, let component { ComponentTag(id: component) }
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.surface.opacity(0.82)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(origin?.color.opacity(0.75) ?? Theme.line, lineWidth: origin == nil ? 1 : 2))
    }
}

struct Chip: View {
    let text: String
    var color = Theme.muted
    var filled = false
    var body: some View {
        Text(text).font(.caption.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(filled ? Theme.text : color)
            .background(Capsule().fill(color.opacity(filled ? 0.28 : 0.12)))
            .fixedSize()
    }
}

/// A menu that shows the current value and calls back with the new one. "" is shown as `none`.
struct Choice: View {
    let label: String, value: String, options: [String]
    var none = "default"
    var names: [String: String] = [:]                       // optional display names for values
    let set: (String) -> Void
    var body: some View {
        Picker(label, selection: Binding(get: { value }, set: { if $0 != value { set($0) } })) {
            ForEach(options.contains(value) ? options : [value] + options, id: \.self) { Text($0.isEmpty ? none : names[$0] ?? $0).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
    }
}

/// A text field that grows with its text. Its prompt is a text of its own, because the system's is nearly invisible on glass.
struct PromptField: View {
    let prompt: String
    @Binding var text: String
    @State private var composing = false                    // an input method shows letters that are not in `text` yet (´ before é)
    var body: some View {
        TextField("", text: $text, axis: .vertical).textFieldStyle(.plain).lineLimit(1...6).font(.body).foregroundStyle(Theme.text)
            .overlay(alignment: .topLeading) {
                if text.isEmpty && !composing {
                    Text(prompt).font(.body).foregroundStyle(Theme.text.opacity(0.75)).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSText.didChangeNotification)) { composing = ($0.object as? NSTextView)?.hasMarkedText() == true }
            .accessibilityLabel(prompt)
    }
}

/// A labelled setting row, as in a run-settings panel: small muted label on the left, control on the right.
struct Setting<Control: View>: View {
    let label: String
    @ViewBuilder var control: Control
    var body: some View {
        HStack {
            Text(label).font(.callout).foregroundStyle(Theme.muted)
            Spacer(minLength: 8)
            control
        }
    }
}

/// A page's name with what it is for, and its buttons.
struct PageHeader<Buttons: View>: View {
    let title: String, about: String
    @ViewBuilder var buttons: Buttons
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 26, weight: .medium)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                Text(about).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            buttons
        }
    }
}

/// A part of a page: its name, a line on what it is, and its rows.
struct PagePart<Rows: View>: View {
    let title: String, about: String, rows: Rows
    init(_ title: String, _ about: String, @ViewBuilder _ rows: () -> Rows) { self.title = title; self.about = about; self.rows = rows() }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            if !about.isEmpty { Text(about).font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).padding(.bottom, 2) }
            rows
        }
    }
}
