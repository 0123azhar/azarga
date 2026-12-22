// MCPServer file tools: repo_delete never removes the repository root.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class RepoDeleteTests: Base {
    func testRepoRootCannotBeDeleted() throws {
        try project(workdir: try gitRepo())
        try DB.x("UPDATE projects SET policy=? WHERE slug='demo'", (["write": ["**"]] as JSON).dump())
        let s = try MCPServer(role: "engineer", project: "demo")
        XCTAssertTrue(s.call("repo_delete", ["path": "x"]).contains("does not exist"))   // scope does allow writes
        XCTAssertTrue(s.call("repo_delete", ["path": "."]).hasPrefix("FAIL"))
    }
}
