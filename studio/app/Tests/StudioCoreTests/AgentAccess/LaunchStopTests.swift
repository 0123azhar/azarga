// A launch check must finish even when the app under test ignores SIGTERM.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class LaunchStopTests: Base {
    func testMacSmokeKillsAnAppThatIgnoresSIGTERM() throws {
        let w = try project("stubborn")
        try DB.kvSet("toolchain", ["ts": .double(now()), "xcode": "16.0", "sdks": ["macosx": "15.0"], "macos": "15.0"])
        let macos = Files.join(Config.artifacts("stubborn"), "DerivedData-macos", "Build", "Products", "Debug", "Stubborn.app", "Contents", "MacOS")
        try Files.mkdir(macos)
        let exe = Files.join(macos, "Stubborn")
        try Files.write(exe, "#!/bin/sh\ntrap '' TERM\nexec /bin/sleep 60\n")
        chmod(exe, 0o755)
        let child = Locked<Process?>(nil)
        defer {
            if let process = child.v, process.isRunning {
                let pid = process.processIdentifier
                kill(getpgid(pid) == pid ? -pid : pid, SIGKILL)
            }
        }
        let done = expectation(description: "macSmoke returns")
        var result: JSON = .null
        Thread.detachNewThread {
            result = (try? Apple.macSmoke("stubborn", w, seconds: 0.5, stopGrace: 0.3, didLaunch: { child.v = $0 })) ?? .null
            done.fulfill()
        }
        wait(for: [done], timeout: 20)
        XCTAssertEqual(result["result"].s, "pass", result.dump())
    }
}
