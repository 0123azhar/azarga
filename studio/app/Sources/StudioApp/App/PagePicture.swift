// A picture of any page without showing the window: `StudioApp --picture diagnostics/patterns FILE.png 1440x1600` (`studio page diagnostics/patterns --save FILE.png` starts it).
// Whoever changes a page can look at it while the owner uses the Mac: nothing comes to the front and no mouse moves.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

@main
enum Launch {
    @MainActor static func main() {
        if let picture = PagePicture(CommandLine.arguments) { picture.take() } else { StudioApp.main() }
    }
}

struct PagePicture {
    let page: Page, tab: String, file: String, size: NSSize

    init?(_ args: [String]) {
        guard args.count > 3, args[1] == "--picture" else { return nil }
        let place = args[2].split(separator: "/", maxSplits: 1).map(String.init), size = (args.count > 4 ? args[4] : "").split(separator: "x").compactMap { Double($0) }
        page = Page.named(place.first ?? "", firstApp: (try? AppState.state())?["apps"].arr.first?["slug"].s)
        tab = place.count > 1 ? place[1] : ""
        file = args[3]
        self.size = size.count == 2 ? NSSize(width: size[0], height: size[1]) : NSSize(width: 1440, height: 1200)
    }

    /// Draws until two pictures in a row are the same (a page loads its data after it is on screen), at most for 15 seconds.
    @MainActor func take() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let store = Store(quiet: true)
        store.diagnosticsTab = tab
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let view = NSHostingView(rootView: ContentView(page: page).environmentObject(store))
        window.contentView = view
        window.setContentSize(size)
        window.orderBack(nil)
        Task { @MainActor in
            var last = Data()
            for turn in 1...30 {
                try? await Task.sleep(for: .milliseconds(500))
                guard store.loaded, let png = Self.draw(view) else { continue }
                if png == last, turn > 4 { break }
                last = png
            }
            do { try last.write(to: URL(fileURLWithPath: file)); print("OK: \(file)"); exit(0) } catch { print("FAIL: \(error)"); exit(1) }
        }
        app.run()
    }

    /// At twice the size, so that small text can be read, on the window's own background: glass and the moving backdrop are not in it.
    @MainActor private static func draw(_ view: NSView) -> Data? {
        let size = view.bounds.size
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        image.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        NSColor(Theme.bg).setFill()
        NSRect(origin: .zero, size: size).fill()
        NSGraphicsContext.restoreGraphicsState()
        view.cacheDisplay(in: view.bounds, to: image)
        return image.representation(using: .png, properties: [:])
    }
}
