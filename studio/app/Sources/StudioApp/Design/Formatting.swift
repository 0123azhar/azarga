// Names, icons and numbers as the owner reads them.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

let osNames = ["ios": "iOS", "ipados": "iPadOS", "macos": "macOS"]

func osIcon(_ fam: String) -> String { ["ios": "iphone", "ipados": "ipad", "macos": "macbook"][fam] ?? "shippingbox" }

/// Drop the prefix all of a provider's models share ("gpt-5.6-luna" → "luna").
func shortModel(_ n: String, _ models: [String]) -> String {
    guard models.count > 1, var pre = models.first else { return n }
    for x in models { while !x.hasPrefix(pre) { pre.removeLast() } }
    let r = n.hasPrefix(pre) ? String(n.dropFirst(pre.count)) : n
    return r.isEmpty ? n : r
}

func fmtTokens(_ n: Int) -> String { n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1000 ? String(format: "%.1fk", Double(n) / 1e3) : "\(n)" }

struct MarkdownText: View {
    let text: String
    var body: some View {
        // Inline markdown only, keeping line breaks: the full parser folds a multi-line answer into one paragraph.
        if let value = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) { Text(value) }
        else { Text(text) }
    }
}
