// Rag recall, isolation, exclusions and expiry.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore
import SwilChainRAG
@_spi(Internal) import SwilChainTools

final class RagTests: Base {
    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = try Rag.ingestText("project:a", "docs/a.md", "# Saving\n\nAlpha saves progress with a versioned plist migration.", "requirements")
        _ = try Rag.ingestText("project:b", "docs/b.md", "# Saving\n\nBravo stores highscores in iCloud key value storage.", "requirements")
        _ = try Rag.ingestText("shared", "apple:storekit", "# StoreKit\n\nStoreKit 2 transactions are verified on device.", "apple-doc")
    }

    func testRecallAndIsolation() throws {
        let ev = try Rag.evaluate([["scope": "project:a", "query": "versioned migration", "expect": "docs/a.md"],
                                   ["scope": "project:b", "query": "iCloud highscores", "expect": "docs/b.md"],
                                   ["scope": "project:a", "query": "StoreKit transactions", "expect": "apple:storekit"]])
        XCTAssertEqual(ev["recall_at_k"].dbl, 1.0)
        let hits = try Rag.search("project:a", "iCloud highscores Bravo")
        XCTAssertTrue(hits.allSatisfy { ["project:a", "shared"].contains($0["scope"].s) })
        XCTAssertFalse(hits.map { $0["source"].s }.contains("docs/b.md"))
        XCTAssertEqual(try Rag.search("project:%", "Saving"), [])             // scopes match exactly, no wildcards
        XCTAssertThrowsError(try Rag.search("b", "x"))
    }

    func testSecretAndEmployerExclusion() throws {
        XCTAssertTrue(try Rag.ingestText("project:a", "config/.env", "TOKEN=1", "requirements").hasPrefix("excluded"))
        XCTAssertTrue(try Rag.ingestText("project:a", "keys/AuthKey.p8", "x", "requirements").hasPrefix("excluded"))
        _ = try Rag.ingestText("project:a", "docs/leak.md", "zebracorn sk-abcdefghijklmnopqrstuvwx", "requirements")
        XCTAssertEqual(try Rag.search("project:a", "zebracorn"), [])
        try Config.set("rag.employer_terms", ["Initech"])
        XCTAssertEqual(try Rag.ingestText("project:a", "docs/w.md", "Initech roadmap", "requirements"), "excluded: employer material")
    }

    // git lists "docs/Übersicht.md" in quotes and escaped, so such a file was never found and never indexed.
    func testFilesWithAnyNameAreIndexed() throws {
        let p = try Projects.new("Umlaut", parent: tmp, scaffold: false), root = p["workdir"].s
        try Files.write(Files.join(root, "docs/Übersicht – Ziele.md"), "# Ziele\n\nDer Zaubertrank heilt das Quokka.\n")
        checkedGit(root, "add", "-A"); checkedGit(root, "commit", "-qm", "docs")
        _ = try Rag.ingestProject("umlaut")
        XCTAssertEqual(try Rag.search("project:umlaut", "Zaubertrank Quokka").first?["source"].s.precomposedStringWithCanonicalMapping, "docs/Übersicht – Ziele.md")
    }

    // Re-indexing deleted every lesson of an app (they are in its scope, but in none of its files), and the whole index of an app whose disk
    // was not connected.
    func testReindexingKeepsTheLessonsAndAnAppThatCannotBeRead() throws {
        let root = try Projects.new("Quokka", parent: tmp, scaffold: false)["workdir"].s
        try Files.write(Files.join(root, "docs/alarm.md"), "# Alarm\n\nIt rings at seven.\n")
        try Files.write(Files.join(root, "docs/snooze.md"), "# Snooze\n\nNine minutes.\n")
        checkedGit(root, "add", "-A"); checkedGit(root, "commit", "-qm", "docs")
        _ = try Rag.ingestText("project:quokka", "lesson:work-1-1", "Cause: the wrong time zone", "lesson", title: "lesson", ttlDays: 9)
        func indexed() throws -> Set<String> { Set(try DB.q("SELECT source FROM rag_docs WHERE scope='project:quokka'").map { $0["source"].s }) }
        _ = try Rag.refresh()
        XCTAssertTrue(try indexed().isSuperset(of: ["docs/alarm.md", "docs/snooze.md", "lesson:work-1-1"]))
        checkedGit(root, "rm", "-q", "docs/snooze.md")
        _ = try Rag.refresh("project:quokka")
        XCTAssertFalse(try indexed().contains("docs/snooze.md"))
        XCTAssertTrue(try indexed().contains("lesson:work-1-1"))
        let before = try indexed()
        try FileManager.default.moveItem(atPath: root, toPath: root + "-away")
        let r = CLI.main(["rag", "--scope", "project:quokka"])
        XCTAssertEqual(r.code, 1)
        XCTAssertTrue(r.out.contains("the files of 1 app cannot be read") && r.out.contains("project:quokka: The folder \(root) does not exist any more."), r.out)
        XCTAssertEqual(try indexed(), before)
        XCTAssertThrowsError(try Rag.refresh("project:typo"))
        try DB.x("UPDATE projects SET state='deleted'")
        XCTAssertNil(try Rag.refresh().obj["project:quokka"])
    }

    // The loader for approved sites was wired and shown on the Components page, but nothing called it: the shared sources stayed empty.
    func testAPageOfAnApprovedSiteCanBeAddedForEveryApp() throws {
        let page = "<html><head><title>Timers</title></head><body><p>" + String(repeating: "A quokka timer fires once. ", count: 20) + "</p></body></html>"
        let site = WebDocumentLoader(approvedDomains: { ["docs.swift.org"] }, fetch: { _ in Data(page.utf8) })
        XCTAssertEqual(try Rag.ingestURL("https://docs.swift.org/timers", from: site), "added")
        XCTAssertEqual(try Rag.ingestURL("https://docs.swift.org/timers", from: site), "unchanged")
        try project("a")
        XCTAssertEqual(try Rag.search("project:a", "quokka timer").first?["source"].s, "https://docs.swift.org/timers")
        let refused = CLI.main(["rag", "--add", "https://example.com/x"])
        XCTAssertEqual(refused.code, 1)
        XCTAssertTrue(refused.out.contains("example.com is not an approved domain") && refused.out.contains("developer.apple.com"), refused.out)
    }

    func testExpiry() throws {
        _ = try Rag.ingestText("shared", "web:old", "# Old\n\nquokka guidance", "apple-doc", ttlDays: 1)
        try DB.x("UPDATE rag_docs SET expires=? WHERE source='web:old'", now() - 1)
        XCTAssertEqual(try Rag.refresh("shared")["shared"]["marked_stale"].int, 1)
        _ = try Rag.ingestText("project:a", "web:gone", "# Gone\n\nzebracorn guidance", "apple-doc", ttlDays: -1)
        let expired: [(label: String, scope: String, query: String)] = [
            ("expired, then marked by refresh", "shared", "quokka"),
            ("already expired when ingested", "project:a", "zebracorn"),
        ]
        for c in expired {
            XCTAssertEqual(try Rag.search(c.scope, c.query), [], c.label)                                  // hidden by default
            XCTAssertEqual(try Rag.search(c.scope, c.query, includeStale: true).first?["stale"], true, c.label)
        }
    }
}

final class BugHuntRagTests: Base {
    // rag_search caps k at 8 but not below: k = -1 reached prefix(k * 4) in the semantic ranking and trapped the role MCP server.
    func testNegativeKIsNotACrash() throws {
        Embed.override = ConceptEmbedder()
        defer { Embed.override = nil }
        XCTAssertEqual(try Rag.search("project:demo", "save progress", k: -1).count, 0)
    }
}
