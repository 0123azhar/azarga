// Each git command is a process, and one work item starts hundreds of them. One operation asks git the same thing once.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class GitLaunchTests: FactoryCase {
    /// The git commands that `body` starts, without the folder they run in and without those that git starts itself.
    private func launches(_ body: () throws -> Void) throws -> [String] {
        let log = Files.join(tmp, "git-\(randomHex(4)).log")
        setenv("GIT_TRACE2_EVENT", log, 1)
        defer { unsetenv("GIT_TRACE2_EVENT") }
        try body()
        return (Files.read(log) ?? "").lines.compactMap { JSON.parse($0) }.filter { $0["event"].s == "start" && !$0["sid"].s.contains("/") }
            .map { $0["argv"].strings.dropFirst().joined(separator: " ").replacingOccurrences(of: "-C \(wt) ", with: "") }
    }

    /// The questions about a branch, a ref or a setting that `body` asks more than once although nothing has changed them in between.
    private func askedAgain(_ body: () throws -> Void) throws -> [String] {
        var asked = Set<String>(), again: [String] = []
        for command in try launches(body) {
            if ["update-ref", "commit ", "reset", "switch", "merge "].contains(where: command.hasPrefix) { asked = []; continue }
            if ["rev-parse", "for-each-ref", "remote", "config"].contains(where: command.hasPrefix), !asked.insert(command).inserted { again.append(command) }
        }
        return again
    }

    func testAnOperationOnTheItemsEditsAsksOnce() throws {
        let w = try Projects.enqueue("demo", "feature", "Add a timer")
        try Files.write(Files.join(wt, "app.txt"), "the owner's\n")
        XCTAssertEqual(try askedAgain { try OwnerEdits.begin(p, work: w) }, [])
        try OwnerEdits.turn(p, work: w) { try Files.write(Files.join(wt, "Timer.swift"), "let a = 1\n") }
        XCTAssertEqual(try askedAgain { XCTAssertEqual(try OwnerEdits.changed(p, work: w), ["Timer.swift"]) }, [])
        XCTAssertEqual(try askedAgain { _ = try OwnerEdits.altered(p, work: w) }, [])
        XCTAssertEqual(try askedAgain { OwnerEdits.end(p, work: w) }, [])
        XCTAssertEqual(try askedAgain { try OwnerEdits.begin(p, work: w) }, [])
        XCTAssertEqual(try askedAgain { XCTAssertEqual(try OwnerEdits.undo(p, ["Timer.swift"], work: w), ["Timer.swift"]) }, [])
        XCTAssertEqual(try askedAgain { XCTAssertNotNil(try OwnerEdits.commit(p, work: w)) }, [])
    }

    func testTheRepositorysNameIsLookedUpOnce() throws {
        XCTAssertEqual(try askedAgain { XCTAssertEqual(try GitHubBridge.repo(p).0, "acme") }, [])
    }

    /// Only the looks at whether the studio may still act ask for the base branch anew.
    func testARoundReadsTheBaseBranchOnce() throws {
        _ = try opened(.trial)
        let asked = try launches { try round() }.filter { $0.hasSuffix("rev-parse -q --verify refs/heads/main") }
        XCTAssertLessThanOrEqual(asked.count, 4, "\(asked)")
    }
}
