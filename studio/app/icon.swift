// Draws the app's icon, a game controller in Studio's blue, as AppIcon.icns. Usage: swift icon.swift (then commit AppIcon.icns)
import AppKit

/// The icon on macOS's grid: a rounded square of 824 points in a canvas of 1024.
func draw(_ c: CGContext) {
    func rgb(_ hex: Int) -> CGColor {
        CGColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    let plate = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.3))
    c.addPath(plate); c.setFillColor(rgb(0x3B78E7)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(plate); c.clip()
    let blue = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [rgb(0x6FA4FA), rgb(0x2B5FD0), rgb(0x143A94)] as CFArray, locations: [0, 0.55, 1])!
    c.drawLinearGradient(blue, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    c.restoreGState()

    // The controller around its centre: the right half, mirrored for the left. Even-odd filling cuts the cross and the buttons out.
    c.translateBy(x: 512, y: 530)
    let pad = CGMutablePath()
    func side(_ x: CGFloat) -> (CGFloat, CGFloat) -> CGPoint { { CGPoint(x: x * $0, y: $1) } }
    let r = side(1), l = side(-1)
    pad.move(to: l(150, 150)); pad.addLine(to: r(150, 150))
    pad.addCurve(to: r(278, 52), control1: r(222, 150), control2: r(260, 116))
    pad.addCurve(to: r(326, -140), control1: r(302, -30), control2: r(322, -92))
    pad.addCurve(to: r(240, -218), control1: r(330, -194), control2: r(284, -226))
    pad.addCurve(to: r(118, -104), control1: r(190, -209), control2: r(168, -104))
    pad.addLine(to: l(118, -104))
    pad.addCurve(to: l(240, -218), control1: l(168, -104), control2: l(190, -209))
    pad.addCurve(to: l(326, -140), control1: l(284, -226), control2: l(330, -194))
    pad.addCurve(to: l(278, 52), control1: l(322, -92), control2: l(302, -30))
    pad.addCurve(to: l(150, 150), control1: l(260, 116), control2: l(222, 150))
    pad.closeSubpath()
    let arm: CGFloat = 22, reach: CGFloat = 66, at = CGPoint(x: -146, y: 32)
    pad.addLines(between: [(-arm, reach), (arm, reach), (arm, arm), (reach, arm), (reach, -arm), (arm, -arm), (arm, -reach), (-arm, -reach),
                           (-arm, -arm), (-reach, -arm), (-reach, arm), (-arm, arm)].map { CGPoint(x: at.x + $0.0, y: at.y + $0.1) })
    pad.closeSubpath()
    for button in [CGPoint(x: 112, y: 2), CGPoint(x: 180, y: 66)] { pad.addEllipse(in: CGRect(x: button.x - 33, y: button.y - 33, width: 66, height: 66)) }
    c.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: CGColor(gray: 0, alpha: 0.25))
    c.addPath(pad); c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fillPath(using: .evenOdd)
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let side = points * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
        context.scaleBy(x: CGFloat(side) / 1024, y: CGFloat(side) / 1024)
        draw(context)
        try bitmap.representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
    }
}
let tool = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", "-o", "AppIcon.icns", set.path])
tool.waitUntilExit()
print(tool.terminationStatus == 0 ? "OK: AppIcon.icns" : "FAIL: iconutil")
