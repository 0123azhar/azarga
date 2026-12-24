// The SwilChain framework is its own package (studio/FRAMEWORK.md, step 14): the studio manifest declares none of its
// targets, takes every library from the `swilchain-public` package at an exact release, and Package.resolved pins that same release.
// The studio's own builds keep the pin (Apple.pinnedResolution). The framework's own rules are checked by its FrameworkRulesTests.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class FrameworkBoundaryTests: Base {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testStudioPinsTheFrameworkRelease() throws {
        var vars = environment()
        for key in ["SWILCHAIN_PATH", "SWIFTPM_BUILD_DIR"] { vars.removeValue(forKey: key) }     // the second one wins over --scratch-path, and the tests hold its lock
        let dump = Sh.run(["swift", "package", "--scratch-path", Files.join(tmp, "manifest"), "dump-package"], cwd: Self.root.path, env: vars)
        XCTAssertTrue(dump.ok, dump.err)
        let manifest = try XCTUnwrap(JSON.parse(dump.out))
        let targets = manifest["targets"].arr
        XCTAssertFalse(targets.contains { $0["name"].s.hasPrefix("SwilChain") })
        let core = try XCTUnwrap(targets.first { $0["name"].s == "StudioCore" })
        let products = core["dependencies"].arr.compactMap { $0["product"].arr.first?.s }
        XCTAssertTrue(products.contains("SwilChainCore"))
        XCTAssertTrue(core["dependencies"].arr.allSatisfy { $0["product"][1].s == "swilchain-public" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: Self.root.appendingPathComponent("Sources/SwilChainCore").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: Self.root.appendingPathComponent("../swilchain/Package.swift").path), "in-repo copy is back")

        let url = "https://github.com/0123azhar/swilchain-public.git"
        let dependency = try XCTUnwrap(manifest["dependencies"].arr.compactMap { $0["sourceControl"].arr.first }.first { $0["identity"].s == "swilchain-public" })
        XCTAssertEqual(dependency["location"]["remote"][0]["urlString"].s, url)
        let version = try XCTUnwrap(dependency["requirement"]["exact"].strings.first)
        let resolved = try JSON.parse(String(contentsOf: Self.root.appendingPathComponent("Package.resolved"), encoding: .utf8)) ?? .null
        let pin = try XCTUnwrap(resolved["pins"].arr.first { $0["identity"].s == "swilchain-public" }, "Package.resolved has no swilchain-public pin")
        XCTAssertEqual(pin["location"].s, url)
        XCTAssertEqual(pin["state"]["version"].s, version, "Package.resolved and Package.swift pin different releases")
        XCTAssertEqual(pin["state"]["revision"].s.count, 40)
    }

    func testSelfBuildsKeepThePinUnlessALocalCheckoutIsUsed() {
        let old = env("SWILCHAIN_PATH")
        defer { if let old { setenv("SWILCHAIN_PATH", old, 1) } else { unsetenv("SWILCHAIN_PATH") } }
        for value: String? in [nil, "", "/tmp/swilchain"] {
            if let value { setenv("SWILCHAIN_PATH", value, 1) } else { unsetenv("SWILCHAIN_PATH") }
            XCTAssertEqual(Apple.pinnedResolution, value?.isEmpty == false ? [] : ["--disable-automatic-resolution"], value ?? "unset")
        }
    }
}
