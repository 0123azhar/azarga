// A picture of any page without showing the window: `StudioApp --picture app/NAME FILE.png 1440x1600` (`studio page diagnostics/patterns --save FILE.png` starts it).
// Whoever changes a page can look at it while the owner uses the Mac: nothing comes to the front and no mouse moves.
@_spi(Internal) import SwilChainCore
import AppKit
import StudioCore
import SwiftUI

@main
enum Launch {
    @MainActor static func main() {
        if let picture = PagePicture(CommandLine.arguments) { return picture.take() }
        AppBundle.adoptOldSettings()
        // The page to begin with, as "app/NAME". Not an argument: AppKit takes one for a file to open.
        let page = (ProcessInfo.processInfo.environment["STUDIO_PAGE"] ?? "").components(separatedBy: "/")
        if Page.ids.contains(page[0]) { StudioApp.first = Page.named(page[0], firstApp: page.count > 1 ? page[1] : nil) }
        StudioApp.main()
    }
}

struct PagePicture {
    let page: Page, tab: String, file: String, size: NSSize, place: Double?, work: (app: String, id: Int)?

    init?(_ args: [String]) {
        guard args.count > 3, args[1] == "--picture" else { return nil }
        let whole = args[2].split(separator: "@", maxSplits: 1).map(String.init), item = (whole.first ?? "").split(separator: "#", maxSplits: 1).map(String.init), place = (item.first ?? "").split(separator: "/", maxSplits: 1).map(String.init), size = (args.count > 4 ? args[4] : "").split(separator: "x").compactMap { Double($0) }
        let name = place.first ?? "", tabs = DiagnosticsPage.Tab.allCases.map(\.rawValue)
        guard Page.ids.contains(name) else { Self.refuse("no page \(name); there are \(Page.ids.joined(separator: ", "))") }
        let apps = name == "app" ? ((try? AppState.state()) ?? [:])["apps"].arr.map { $0["slug"].s } : []
        guard place.count < 2 || ["app", "connections", "guide", "usage"].contains(name) || (name == "diagnostics" && tabs.contains(place[1])) || (name == "specialists" && Experts.specialists.contains { $0.name == place[1] }) else { Self.refuse("no such tab; specialists has one for each specialist, diagnostics \(tabs.joined(separator: ", "))") }
        guard name != "app" || place.count < 2 || apps.contains(place[1]) else { Self.refuse("no app \(place[1]); there are \(apps.joined(separator: ", "))") }
        page = Page.named(name, firstApp: place.count > 1 ? place[1] : apps.first)
        tab = ["diagnostics", "specialists", "connections", "guide", "usage"].contains(name) && place.count > 1 ? place[1] : ""
        work = item.count > 1 && place.count > 1 ? Int(item[1]).map { (place[1], $0) } : nil
        self.place = whole.count > 1 ? Double(whole[1]).map { min(100, max(0, $0)) / 100 } : nil
        file = args[3]
        self.size = size.count == 2 ? NSSize(width: size[0], height: size[1]) : NSSize(width: 1440, height: 1200)
    }

    private static func refuse(_ why: String) -> Never { print("FAIL: \(why)"); exit(1) }

    /// Draws until the page has its data and two pictures in a row are the same, at most for a minute.
    @MainActor func take() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let store = Store(quiet: true)
        switch page {
        case .specialists: store.specialist = tab
        case .connections: store.connection = tab
        case .guide, .usage: store.opensWith = tab
        default: store.diagnosticsTab = tab
        }
        store.trackPlace = place
        if let work { store.watched[work.app] = work.id }
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let view = NSHostingView(rootView: ContentView(page: page).environmentObject(store))
        window.contentView = view
        window.setContentSize(size)
        window.orderBack(nil)
        Task { @MainActor in
            var last = Data(), ready = false
            for turn in 1...120 where !ready {
                try? await Task.sleep(for: .milliseconds(500))
                guard store.loaded, store.fetching == 0, let png = Self.draw(view) else { continue }
                ready = png == last && turn > 4
                last = png
            }
            guard !last.isEmpty else { Self.refuse("the page had no data after a minute") }
            do { try last.write(to: URL(fileURLWithPath: file)) } catch { Self.refuse("\(error)") }
            if !ready { Self.refuse("the page did not come to rest in a minute; \(file) shows how far it was") }
            print("OK: \(file)"); exit(0)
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
