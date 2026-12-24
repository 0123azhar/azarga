// What an agent sees of an image file in the app's folder: an icon or artwork it has drawn, or a screenshot for the store. Without this it
// could only measure the file. The first app icon was made that way: right in every size, and too near the edge.
@_spi(Internal) import SwilChainCore
import Foundation
import ImageIO

enum Pictures {
    /// The longest side in pixels that is shown, at most and unless asked for less: enough to judge a picture, and bounded in tokens.
    static let largest = 1000
    private static let types: Set<String> = ["png", "jpg", "jpeg", "heic", "gif", "tif", "tiff", "webp", "icns", "pdf"]

    static func isOne(_ path: String) -> Bool { types.contains((path as NSString).pathExtension.lowercased()) }

    /// The picture, at most `size` pixels long or high, as a PNG file in `folder`, and what is to be known of the original.
    static func look(_ full: String, _ rel: String, size: Int?, folder: String) throws -> (text: String, image: String) {
        guard Files.exists(full), !Files.isDir(full) else { throw StudioError.value("\(rel) does not exist") }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: full) as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let about = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                          kCGImageSourceThumbnailMaxPixelSize: min(size ?? largest, largest)] as CFDictionary) else {
            throw StudioError.value("\(rel) is no picture that can be shown (\(types.sorted().joined(separator: ", ")))")
        }
        let out = Files.join(folder, "picture-\(fmtTime(now(), "HHmmss"))-\(Int.random(in: 100...999)).png")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        guard let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) else { throw StudioError.runtime("cannot write \(out)") }
        CGImageDestinationAddImage(file, small, nil)
        guard CGImageDestinationFinalize(file) else { throw StudioError.runtime("cannot write \(out)") }
        let alpha = about[kCGImagePropertyHasAlpha] as? Bool ?? false, profile = about[kCGImagePropertyProfileName] as? String ?? ""
        guard let width = about[kCGImagePropertyPixelWidth] as? Int, let height = about[kCGImagePropertyPixelHeight] as? Int else {     // a PDF
            return ("\(rel): drawn from lines, without a size in pixels; shown at \(small.width) x \(small.height)", out)
        }
        return ("\(rel): \(width) x \(height) pixels, \(alpha ? "with an alpha channel" : "opaque, no alpha channel")\(profile.isEmpty ? "" : ", \(profile)")"
            + (small.width == width && small.height == height ? "" : "; shown at \(small.width) x \(small.height)"), out)
    }
}
