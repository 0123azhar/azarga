// The app itself: what it is called, where it is installed and who signed it. The window, the command, restore points and updates all ask here.
@_spi(Internal) import SwilChainCore
import Foundation
import Security

public enum AppBundle {
    public static let name = "Azarga"
    static let file = name + ".app"
    /// Its name until December 2026. An installation leaves a link with this name, so that entries in other apps and habits go on working.
    static let oldFile = "Game Studio.app", oldId = "local.game-studio.app"

    /// Test hooks: what this process runs from, also when the command was started through a link to it (Homebrew makes one), and the folders for apps, the
    /// owner's first.
    static var here: () -> String = {
        let me = Files.resolve(Bundle.main.executablePath ?? "")
        return me.range(of: ".app/Contents/MacOS/").map { String(me[..<me.index($0.lowerBound, offsetBy: 4)]) } ?? Bundle.main.bundlePath
    }
    static var folders: () -> [String] = { [Files.join(NSHomeDirectory(), "Applications"), "/Applications"] }

    /// The app that this process runs from; nil for a command in a build folder.
    public static var running: String? {
        let path = Files.resolve(here())
        return path.hasSuffix(".app") ? path : nil
    }

    /// What an app says about itself: its version, its identifier.
    static func info(_ app: String?, _ key: String) -> String {
        app.flatMap { NSDictionary(contentsOfFile: Files.join($0, "Contents", "Info.plist"))?[key] as? String } ?? ""
    }

    /// The installed app, which a restore point keeps and an update replaces: the one that runs, when it stands in a folder for apps, else the first that
    /// is found. Without any it is where one would go.
    public static func installed() -> String {
        let folders = folders().map(Files.resolve)
        if let me = running, folders.contains((me as NSString).deletingLastPathComponent) { return me }
        let places = [file, oldFile].flatMap { f in folders.map { Files.join($0, f) } }
        return places.first(where: Files.isDir).map(Files.resolve) ?? places[0]
    }

    /// An app, installed or built, that `studio ui` can open.
    public static func any() -> String? {
        let kit = Config.toolkit(), repo = ((kit as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        return [env("STUDIO_APP") ?? "", running ?? "", installed(), kit.isEmpty ? "" : Files.join(repo, "studio", "app", "dist", file)].first { !$0.isEmpty && Files.isDir($0) }
    }

    /// The copy of an app in a folder, under its present or its former name.
    static func copy(in folder: String) -> String? { [file, oldFile].map { Files.join(folder, $0) }.first(where: Files.isDir) }

    /// Where a downloaded app must not stay: on its disk image, or where macOS runs it from as long as nobody has moved it. The path of the command stands in
    /// the settings of other apps, and there it is gone with the next start.
    public static var misplaced: Bool {
        let path = here()
        return path.contains("/AppTranslocation/") || (path.hasPrefix("/Volumes/") && path.hasSuffix(".app") && (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true)
    }

    /// Copies this app to the first folder for apps that it may write to, and returns where it is now. An app that is there already goes to the Trash.
    public static func move() throws -> String {
        guard let me = running else { throw StudioError.value("this is no app") }
        let preferred = folders().reversed().first { FileManager.default.isWritableFile(atPath: $0) } ?? folders()[0]
        let target = Files.join(preferred, file), fresh = Files.join(preferred, ".\(name).new.app")
        try Files.mkdir(preferred)
        try? FileManager.default.removeItem(atPath: fresh)
        let copied = Sh.run(["/usr/bin/ditto", me, fresh], timeout: 300)
        guard copied.ok else { throw StudioError.runtime("could not copy the app to \(preferred): \(copied.err.trimmed.cut(200))") }
        // Whoever moves it has opened it, which is what macOS asks about: the copy starts without the question.
        Sh.run(["/usr/bin/xattr", "-dr", "com.apple.quarantine", fresh], timeout: 60)
        if Files.exists(target) { try FileManager.default.trashItem(at: URL(fileURLWithPath: target), resultingItemURL: nil) }
        try FileManager.default.moveItem(atPath: fresh, toPath: target)
        return target
    }

    /// The Team ID in the signature of an app; "" for one that was built here, which has none or a certificate for development.
    static func team(_ path: String) -> String {
        var code: SecStaticCode?, info: CFDictionary?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess, let info = info as? [String: Any],
              satisfies(path, developerID) else { return "" }
        return info[kSecCodeInfoTeamIdentifier as String] as? String ?? ""
    }
    static let developerID = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

    /// Whether the signature of an app is whole and fits what is asked of it.
    static func satisfies(_ path: String, _ requirement: String) -> Bool {
        var code: SecStaticCode?, asked: SecRequirement?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &asked) == errSecSuccess, let asked else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), asked) == errSecSuccess
    }

    /// The settings of the window under the app's former identifier, taken over once.
    public static func adoptOldSettings(_ now: UserDefaults = .standard, old: [String: Any]? = nil) {
        guard !now.bool(forKey: "adoptedOldSettings") else { return }
        for (key, value) in old ?? now.persistentDomain(forName: oldId) ?? [:] where now.object(forKey: key) == nil { now.set(value, forKey: key) }
        now.set(true, forKey: "adoptedOldSettings")
    }
}
