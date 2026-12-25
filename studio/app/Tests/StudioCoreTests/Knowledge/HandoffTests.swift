// A note for the next assistant: kept in the studio, so that it outlives the chat and is found from every one.
@_spi(Internal) import SwilChainCore
import XCTest
@testable import StudioCore

final class HandoffTests: Base {
    func testANoteIsFoundByTheNextAssistant() throws {
        _ = try project("demo")
        let owner = OwnerMCP(actor: "assistant:one")
        XCTAssertEqual(owner.call("handoff"), "OK: no handoff note for the studio")
        XCTAssertTrue(owner.call("handoff", ["text": "Release 2 is out. Next: the icons."]).hasPrefix("OK: handoff note for the studio saved (34 characters)"))
        XCTAssertTrue(owner.call("handoff", ["app": "demo", "text": "Paused by the owner."]).hasPrefix("OK"))

        let next = OwnerMCP(actor: "assistant:two")
        let read = next.call("handoff")
        XCTAssertTrue(read.hasPrefix("OK: handoff for the studio, left ") && read.contains("by assistant:one") && read.hasSuffix("\nRelease 2 is out. Next: the icons."), read)
        XCTAssertTrue(next.call("studio_overview").contains("): Release 2 is out. Next: the icons."))
        XCTAssertTrue(next.call("handoff", ["app": "other"]).hasPrefix("FAIL"), "an app that does not exist")
        XCTAssertTrue(CLI.main(["handoff", "--project", "demo"]).out.contains("Paused by the owner."))
        XCTAssertTrue(CLI.main(["handoff", "demo"]).out.contains("Paused by the owner."), "the app by itself, as other commands take it")
        XCTAssertEqual(try DB.q("SELECT 1 FROM audit WHERE event='handoff'").count, 2)
    }

    func testTheLastFewAreKeptAndAnEmptyOneRemovesThem() throws {
        for k in 1...7 { _ = try Handoff.write("", "note \(k)", by: "t") }
        XCTAssertEqual(try Handoff.notes("").map { $0["text"].s }, ["note 7", "note 6", "note 5", "note 4", "note 3"])
        XCTAssertEqual(CLI.main(["handoff", "--write", ""]).out, "OK: handoff note for the studio removed\n")
        XCTAssertEqual(try Handoff.text(""), "OK: no handoff note for the studio")
        XCTAssertEqual(try Handoff.overview(), [])
    }

    func testANoteIsShortAndHasNoSecrets() throws {
        XCTAssertThrowsError(try Handoff.write("", String(repeating: "x", count: Handoff.maxChars + 1), by: "t"))
        _ = try Handoff.write("", "the key is sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789", by: "t")
        XCTAssertFalse(try Handoff.text("").contains("abcdefghijklmnopqrstuvwxyz"))
    }
}
