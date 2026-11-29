// Liquid Glass helpers. Glass is for the floating navigation layer (rail, run settings, composer, top-bar controls), never for
// content cards. On macOS 26+ they use the system glass; on macOS 14–15 a frosted material with a hairline stands in.
import SwiftUI

extension View {
    @ViewBuilder func glass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26, *) {
            glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            background(tint.map { AnyShapeStyle($0.opacity(0.25)) } ?? AnyShapeStyle(.clear), in: shape)
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Theme.line))
        }
    }
}

/// Groups neighbouring glass shapes so they render in one pass and blend into each other (GlassEffectContainer on macOS 26+).
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var content: Content
    var body: some View {
        if #available(macOS 26, *) { GlassEffectContainer(spacing: spacing) { content } } else { content }
    }
}

/// The studio's button: the system glass button (prominent, accent-tinted for the main action) on macOS 26+, a capsule before.
struct Pill: PrimitiveButtonStyle {
    var primary = false
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if #available(macOS 26, *) {
            // the system .glass style would take the window's accent tint and look prominent, so secondary buttons use clear glass
            if primary { Button(configuration).buttonStyle(.glassProminent).tint(Theme.prominent) } else { Button(configuration).buttonStyle(CapsulePill(glass: true)) }
        } else {
            Button(configuration).buttonStyle(CapsulePill(primary: primary))
        }
    }
}

private struct CapsulePill: ButtonStyle {
    var primary = false, glass = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.callout.weight(.medium))
            .padding(.horizontal, 14).padding(.vertical, 6)
            .foregroundStyle(primary ? Theme.accentInk : Theme.text)
            .contentShape(Capsule())
        Group {
            if glass { label.glass(Capsule(), interactive: enabled) }
            else { label.background(Capsule().fill(primary ? Theme.accent : Theme.raised)).overlay(Capsule().stroke(primary ? .clear : Theme.line)) }
        }
        .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
    }
}
