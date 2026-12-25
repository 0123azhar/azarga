// Copy text, show files in Finder and start the studio again.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore

func copyText(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }

func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

/// Quit and open the installed app again, which is a newer version by now. The chat bot says when the studio is back. Returns when the owner
/// keeps this one open for edits that are not saved.
@MainActor func relaunchStudio() {
    guard AppDelegate.settleEdits() else { return }              // before the new start is ordered: it would find this one still open
    ChatBot.markRestarted()
    _ = Sh.detach(["/bin/sh", "-c", "sleep 1; /usr/bin/open \"$HOME/Applications/Game Studio.app\""])
    NSApp.terminate(nil)
}

/// Work that reads files or the index, for a view's task: on a queue, because the core waits in places where a Swift task must not.
func offMain<T>(_ work: @escaping () -> T) async -> T {
    await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: work()) } }
}
