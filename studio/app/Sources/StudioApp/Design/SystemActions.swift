// Copy text, show files in Finder and start the studio again.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore

func copyText(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }

func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

/// Quit and open the installed app again, which is a newer version by now. The chat bot says when the studio is back.
@MainActor func relaunchStudio() {
    ChatBot.markRestarted()
    _ = Sh.detach(["/bin/sh", "-c", "sleep 1; /usr/bin/open \"$HOME/Applications/Game Studio.app\""])
    NSApp.terminate(nil)
}
