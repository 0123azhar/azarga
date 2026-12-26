// Where the app is, under which name, and that a downloaded one finds its place.
@_spi(Internal) import SwilChainCore
import XCTest
@testable import StudioCore

final class AppBundleTests: Base {
    private let here = AppBundle.here, folders = AppBundle.folders
    private var own: String { Files.join(tmp, "own") }
    private var shared: String { Files.join(tmp, "shared") }

    override func setUpWithError() throws {
        try super.setUpWithError()
        AppBundle.here = { "/usr/local/bin" }
        AppBundle.folders = { [own, shared] in [own, shared] }
    }
    override func tearDownWithError() throws {
        AppBundle.here = here; AppBundle.folders = folders
        try super.tearDownWithError()
    }

    @discardableResult private func app(_ folder: String, _ name: String = "Azarga.app", version: String = "1") throws -> String {
        let path = Files.join(folder, name)
        try Files.write(Files.join(path, "Contents", "Info.plist"), #"<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>"# + version + "</string></dict></plist>")
        return Files.resolve(path)
    }

    // A restore point copied nothing and an update replaced nothing for an app in /Applications: only ~/Applications was looked at.
    func testTheInstalledAppIsFoundInBothFoldersAndUnderBothNames() throws {
        XCTAssertEqual(AppBundle.installed(), Files.join(own, "Azarga.app"), "where one would go")
        let old = try app(own, "Game Studio.app")
        XCTAssertEqual(AppBundle.installed(), old)
        let download = try app(shared)
        XCTAssertEqual(AppBundle.installed(), download, "the present name comes first")
        let mine = try app(own)
        XCTAssertEqual(AppBundle.installed(), mine)
        AppBundle.here = { download }
        XCTAssertEqual(AppBundle.installed(), download, "the one that runs")
        AppBundle.here = { [tmp] in Files.join(tmp, "dist", "Azarga.app") }
        XCTAssertEqual(AppBundle.installed(), mine, "a build in the repository is not installed")
    }

    // An installation leaves a link under the former name. It is not a second app.
    func testTheLinkUnderTheFormerNameLeadsToTheApp() throws {
        let mine = try app(own)
        try FileManager.default.createSymbolicLink(atPath: Files.join(own, "Game Studio.app"), withDestinationPath: "Azarga.app")
        AppBundle.here = { [own] in Files.join(own, "Game Studio.app") }
        XCTAssertEqual(AppBundle.running, mine)
        XCTAssertEqual(AppBundle.installed(), mine)
    }

    func testAnAppOnItsDiskImageHasToMove() {
        for (path, moves) in [("/private/var/folders/x/T/AppTranslocation/ABC/d/Azarga.app", true), ("/Applications/Azarga.app", false), ("/usr/local/bin", false)] {
            AppBundle.here = { path }
            XCTAssertEqual(AppBundle.misplaced, moves, path)
        }
    }

    func testMovingCopiesTheAppToTheFolderForEverybody() throws {
        let download = try app(Files.join(tmp, "Downloads"), version: "7")
        try Files.mkdir(own); try Files.mkdir(shared)
        AppBundle.here = { download }
        let moved = try AppBundle.move()
        XCTAssertEqual(moved, Files.join(shared, "Azarga.app"))
        XCTAssertEqual(AppBundle.info(moved, "CFBundleShortVersionString"), "7")
        XCTAssertEqual(Files.ls(shared), ["Azarga.app"], "nothing half done is left")
        XCTAssertTrue(Files.exists(download))
    }

    func testWithoutAccessToTheFolderForEverybodyItIsTheOwnersOwn() throws {
        let download = try app(Files.join(tmp, "Downloads"))
        try Files.mkdir(shared)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: shared)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shared) }
        try Files.mkdir(own)
        AppBundle.here = { download }
        XCTAssertEqual(try AppBundle.move(), Files.join(own, "Azarga.app"))
    }

    func testTheSettingsUnderTheFormerIdentifierAreTakenOverOnce() throws {
        let suite = "azarga-tests-\(randomHex(4))", now = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { now.removePersistentDomain(forName: suite) }
        now.set(false, forKey: "chosen")
        AppBundle.adoptOldSettings(now, old: ["chosen": true, "width": 7])
        XCTAssertEqual([now.bool(forKey: "chosen") ? 1 : 0, now.integer(forKey: "width")], [0, 7], "what was chosen since then stays")
        now.removeObject(forKey: "width")
        AppBundle.adoptOldSettings(now, old: ["width": 7])
        XCTAssertNil(now.object(forKey: "width"))
    }
}
