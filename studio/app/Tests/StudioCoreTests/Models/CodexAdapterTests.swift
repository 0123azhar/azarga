@_spi(Internal) import SwilChainBackends
import XCTest
@testable import StudioCore

final class CodexAdapterTests: XCTestCase {
    func testCodexNeverSendsMinimalEffort() {
        XCTAssertEqual(Codex.codexEffort("minimal"), "low")
        XCTAssertEqual(Codex.codexEffort("high"), "high")
    }
}
