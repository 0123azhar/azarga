// Semantic search model: SwilChainEmbed's CoreMLEmbedder, found by `Wiring.embedder` (studio/FRAMEWORK.md). The model is optional.
// Without it (CLI built from source, tests) `Embed.current` is nil and Rag searches by keyword only. It is looked for in the app bundle
// (Contents/Resources/embed) and then in <studio home>/../models/embed; embed_model.sh creates it.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Embed {
    /// Replaces the bundled model (tests).
    public static var override: Embedder?

    static func modelDirs() -> [String] {
        var dirs: [String] = []
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            dirs.append(exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/embed").path)
        }
        return dirs + [Files.join(Config.gsHome(), "models", "embed")]
    }

    /// The embedding model in use, or nil when none is installed or rag.semantic is off.
    public static var current: Embedder? { override ?? (try! Blocking.wait { await Wiring.embedder.current }) }
}
