@_spi(Internal) import SwilChainCore
@testable import StudioCore
import XCTest

/// macOS remembers the owner's "Allow" for a program's signing identity. An ad hoc signature has none, only the checksum of that one build,
/// so each test run of the pilot app on the Mac asked again for access to the drive that holds its repository.
final class MacSigningTests: XCTestCase {
    func testAMacBuildIsSignedWithTheOwnersCertificate() {
        XCTAssertEqual(Apple.macSigning(own: [], team: "TEAM123456", devIdentity: true),
                       ["CODE_SIGN_STYLE=Automatic", "CODE_SIGN_IDENTITY=Apple Development", "DEVELOPMENT_TEAM=TEAM123456"])
    }

    func testWithoutACertificateTheProjectsOwnSigningStays() {
        XCTAssertEqual(Apple.macSigning(own: [], team: "", devIdentity: true), [])
        XCTAssertEqual(Apple.macSigning(own: [], team: "TEAM123456", devIdentity: false), [])
    }

    func testTheSigningThatTheProjectsPolicyNamesStays() {
        XCTAssertEqual(Apple.macSigning(own: ["CODE_SIGN_IDENTITY=-"], team: "TEAM123456", devIdentity: true), [])
        XCTAssertEqual(Apple.macSigning(own: ["CODE_SIGNING_ALLOWED=NO"], team: "TEAM123456", devIdentity: true), [])
        XCTAssertFalse(Apple.macSigning(own: ["SWIFT_VERSION=6"], team: "TEAM123456", devIdentity: true).isEmpty)
    }

    /// A locked keychain or a capability that needs a profile must not stop checks that pass with the project's own signing.
    func testOnlyASigningFailureIsTriedAgainWithTheProjectsOwnSigning() {
        XCTAssertTrue(Apple.signingFailed("App.app: errSecInternalComponent\nCommand CodeSign failed with a nonzero exit code"))
        XCTAssertTrue(Apple.signingFailed("error: \"App\" requires a provisioning profile. Select a provisioning profile in the editor."))
        XCTAssertTrue(Apple.signingFailed("error: No signing certificate \"Mac Development\" found"))
        XCTAssertTrue(Apple.signingFailed("error: App has conflicting provisioning settings. App is automatically signed, but provisioning profile Mine has been manually specified."))
        XCTAssertFalse(Apple.signingFailed("Tests/AppTests.swift:4: error: XCTAssertEqual failed\n** TEST FAILED **"))
        XCTAssertFalse(Apple.signingFailed("CodeSign /tmp/App.app (in target 'App')\nApp.swift:3: error: cannot find 'x' in scope"))
    }

    /// An adopted app has no bundle id in the studio, and its launch asked the simulator to open "".
    func testAnAppIsLaunchedByTheIdOfItsBuild() throws {
        let app = Files.join(NSTemporaryDirectory(), "studio-\(UUID().uuidString).app")
        try Files.mkdir(app)
        defer { try? FileManager.default.removeItem(atPath: app) }
        XCTAssertEqual(Apple.bundleId(app, ["bundle_id": "com.example.known"]), "com.example.known")
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.built"], format: .binary, options: 0)
        try plist.write(to: URL(fileURLWithPath: Files.join(app, "Info.plist")))
        XCTAssertEqual(Apple.bundleId(app, ["bundle_id": ""]), "com.example.built")
    }
}
