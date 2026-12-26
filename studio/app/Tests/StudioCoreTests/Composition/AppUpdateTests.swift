// New versions of the app: who asks for them, what is refused, and that a failure leaves the old app where it was.
@_spi(Internal) import SwilChainCore
import CryptoKit
import XCTest
@testable import StudioCore

final class AppUpdateTests: Base {
    private let hooks = (AppUpdate.fetch, AppUpdate.team, AppUpdate.genuine, AppUpdate.starts, AppUpdate.version, AppUpdate.system, AppUpdate.put)
    private let here = AppBundle.here, folders = AppBundle.folders
    private let asked = Locked([String]())
    private var web: [String: Data] = [:]
    private var installed: String { Files.join(Files.resolve(tmp), "Applications", "Azarga.app") }

    override func setUpWithError() throws {
        try super.setUpWithError()
        AppUpdate.fetch = { [unowned self] url, _ in
            asked.v.append((url as NSString).lastPathComponent)
            return web[url].map { (200, $0) } ?? (404, Data())
        }
        AppUpdate.team = { "TEAM" }
        AppUpdate.genuine = { _, team in team == "TEAM" }
        AppUpdate.starts = { _ in true }
        AppUpdate.system = { "27.2" }
        AppUpdate.version = { AppBundle.info(AppBundle.running, "CFBundleShortVersionString") }
        try app(installed, "0.3.0")
        AppBundle.here = { [installed] in installed }
        AppBundle.folders = { [installed] in [(installed as NSString).deletingLastPathComponent] }
    }
    override func tearDownWithError() throws {
        (AppUpdate.fetch, AppUpdate.team, AppUpdate.genuine, AppUpdate.starts, AppUpdate.version, AppUpdate.system, AppUpdate.put) = hooks
        AppBundle.here = here; AppBundle.folders = folders
        try super.tearDownWithError()
    }

    private func app(_ path: String, _ version: String) throws {
        try Files.write(Files.join(path, "Contents", "Info.plist"), #"<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>"# + version + "</string></dict></plist>")
        try Files.write(Files.join(path, "Contents", "Resources", "toolkit", "studio", "app", "restore_app.sh"), "#!/bin/bash\n# of \(version)\n")
    }

    /// Puts a release on the web: `says` is the version in its note, `holds` the one in the app.
    private func release(_ says: String, holds: String? = nil, minimum: String = "14.0", sha: String? = nil, url: String? = nil) throws {
        let source = Files.join(tmp, "build-\(says)", "Azarga.app"), zip = Files.join(tmp, "\(says).zip")
        try app(source, holds ?? says)
        XCTAssertTrue(Sh.run(["/usr/bin/ditto", "-c", "-k", "--keepParent", source, zip]).ok)
        let data = try Data(contentsOf: URL(fileURLWithPath: zip)), at = url ?? "https://github.com/0123azhar/azarga/releases/download/v\(says)/Azarga-\(says).zip"
        web[at] = data
        web[AppUpdate.note] = Data((["version": J(says), "build": "9", "minimum": J(minimum), "url": J(at), "page": "https://github.com/0123azhar/azarga/releases/tag/v\(says)",
                                     "sha256": J(sha ?? SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())] as JSON).dump().utf8)
    }
    private var version: String { AppBundle.info(installed, "CFBundleShortVersionString") }

    /// Nothing was changed, and nothing half done is left.
    private func assertUntouched(_ why: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try AppUpdate.install(), why, file: file, line: line) { XCTAssertTrue("\($0)".contains(why), "\($0)", file: file, line: line) }
        XCTAssertEqual(version, "0.3.0", why, file: file, line: line)
        XCTAssertEqual(Files.ls((installed as NSString).deletingLastPathComponent), ["Azarga.app"], why, file: file, line: line)
        XCTAssertFalse(Files.exists(Files.join(Config.gsHome(), "updates")), why, file: file, line: line)
    }

    // A build from source has nobody's signature to compare with, and git brings it up to date.
    func testOnlyASignedDownloadAsks() throws {
        try release("0.3.1")
        AppUpdate.team = { "" }
        XCTAssertThrowsError(try AppUpdate.check()) { XCTAssertTrue("\($0)".contains("built from source"), "\($0)") }
        AppUpdate.team = { "TEAM" }
        try Components.set("updates", on: false)
        XCTAssertThrowsError(try AppUpdate.check()) { XCTAssertTrue("\($0)".contains("switched off"), "\($0)") }
        XCTAssertEqual(asked.v, [])
        XCTAssertNil(AppUpdate.offer())
    }

    func testWhatIsOffered() throws {
        try release("0.3.1")
        XCTAssertEqual(try AppUpdate.check(), "Azarga 0.3.1 is there; this is 0.3.0")
        XCTAssertEqual(try AppState.overview()["update"]["version"], "0.3.1")
        for (says, minimum, answer) in [("0.3.0", "14.0", "Azarga 0.3.0 is the newest version"), ("0.2.300", "14.0", "Azarga 0.3.0 is the newest version"), ("0.10.0", "28.0", "Azarga 0.10.0 needs macOS 28.0")] {
            try release(says, minimum: minimum)
            XCTAssertEqual(try AppUpdate.check(), answer)
            XCTAssertNil(AppUpdate.offer(), says)
            XCTAssertTrue(try AppState.overview()["update"].isNull)
        }
    }

    func testANoteFromSomebodyElseIsRefused() throws {
        try release("0.3.1", url: "https://example.com/Azarga-0.3.1.zip")
        XCTAssertThrowsError(try AppUpdate.check())
        web[AppUpdate.note] = Data("<html>captive portal</html>".utf8)
        XCTAssertThrowsError(try AppUpdate.check())
        web = [:]
        XCTAssertThrowsError(try AppUpdate.check()) { XCTAssertTrue("\($0)".contains("HTTP 404"), "\($0)") }
        XCTAssertNil(AppUpdate.offer())
    }

    func testTheNewVersionTakesThePlaceAndTheOldOneIsKeptWithItsData() throws {
        try release("0.3.1")
        try DB.kvSet("marker", "before")
        _ = try AppUpdate.check()
        XCTAssertTrue(try AppUpdate.install().hasPrefix("Azarga 0.3.1 is installed."))
        try DB.kvSet("marker", "after")
        XCTAssertEqual(version, "0.3.1")
        let kept = Files.join(Restore.dir(), "previous-app"), script = Files.join(Restore.dir(), "restore_app.sh")
        XCTAssertEqual(AppBundle.info(Files.join(kept, "Azarga.app"), "CFBundleShortVersionString"), "0.3.0")
        XCTAssertEqual(try SQLiteDatabase(path: { Files.join(kept, "studio.db") }, prepare: { _ in }).get("marker"), "before")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: script))
        XCTAssertTrue(Files.read(script)?.contains("of 0.3.1") == true, "the script of the new version")
        XCTAssertEqual(Files.ls((installed as NSString).deletingLastPathComponent), ["Azarga.app"])
        XCTAssertNil(AppUpdate.offer(), "nothing newer than what is installed now")
        XCTAssertThrowsError(try AppUpdate.install())
    }

    func testAnythingWrongLeavesTheOldAppInPlace() throws {
        try release("0.3.1", sha: String(repeating: "a", count: 64))
        _ = try AppUpdate.check()
        assertUntouched("not the file that was announced")
        try release("0.3.2", holds: "0.2.9")                          // an old app with a known hole, under a new number
        _ = try AppUpdate.check()
        assertUntouched("which is no newer than this one")
        try release("0.3.1")
        _ = try AppUpdate.check()
        AppUpdate.genuine = { _, _ in false }
        assertUntouched("does not carry the signature")
        AppUpdate.genuine = { _, _ in true }
        AppUpdate.starts = { _ in false }
        assertUntouched("does not start on this Mac")
        AppUpdate.starts = { _ in true }
        AppUpdate.put = { _, _ in throw StudioError.runtime("no") }
        assertUntouched("the old one is back")
        AppBundle.folders = { [tmp] in [Files.join(tmp, "elsewhere")] }
        assertUntouched("Move Azarga to the Applications folder first")
    }

    func testWorkInProgressIsNotCutOff() throws {
        try release("0.3.1")
        _ = try AppUpdate.check()
        let s = Scheduler()
        try s.lock()
        defer { s.unlock() }
        assertUntouched("The studio is working")
    }

    func testTheWindowAsksOnceADay() throws {
        try release("0.3.1")
        for _ in 0..<3 { AppUpdate.autoCheck() }
        let end = Date().addingTimeInterval(10)
        while AppUpdate.offer() == nil, Date() < end { usleep(20_000) }
        XCTAssertEqual(AppUpdate.offer()?["version"], "0.3.1")
        XCTAssertEqual(asked.v, ["update.json"])
        try DB.kvSet("update_asked", ["at": .double(now() - 90_000)])
        AppUpdate.autoCheck()
        while asked.v.count < 2, Date() < end { usleep(20_000) }
        XCTAssertEqual(asked.v.count, 2)
    }
}
