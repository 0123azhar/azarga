// The guide: catalogue completeness, the `studio` search scope staying in sync, and the Knowledge settings.
import Foundation
import XCTest
@testable import StudioCore

final class GuideTests: Base {
    /// Adding a CLI command or owner tool without a guide entry (or leaving a removed name behind) fails here.
    func testCatalogueCoversEveryCommandAndOwnerTool() {
        let d = Guide.drift()
        XCTAssertEqual(d.missing, [], "add these to Guide.catalogue")
        XCTAssertEqual(d.unknown, [], "these no longer exist; remove them from Guide.catalogue")
        XCTAssertEqual(Set(Guide.catalogue.map(\.id)).count, Guide.catalogue.count)
    }

    func testSyncIndexesOnceAndFollowsChanges() throws {
        let first = try Guide.sync()
        XCTAssertTrue(first["changed"].truthy)
        XCTAssertGreaterThanOrEqual(first["documents"].int, Guide.catalogue.count)
        XCTAssertFalse(try Guide.sync()["changed"].truthy)                       // same fingerprint: nothing re-indexed
        // An entry that is no longer generated disappears from the index, and a stale fingerprint triggers the re-index.
        try Rag.ingestText(Guide.scope, "guide:gone", "# Gone\n\nAn old capability about zeppelins.", "guide")
        try DB.kvSet("guide.sync", ["fingerprint": "old"])
        XCTAssertTrue(try Guide.search("zeppelins").isEmpty)
        // A new embedding model changes the fingerprint and embeds the passages.
        Embed.override = ConceptEmbedder()
        defer { Embed.override = nil }
        XCTAssertTrue(try Guide.sync()["changed"].truthy)
        XCTAssertGreaterThan(try DB.one("SELECT COUNT(*) n FROM rag_vec v JOIN rag_docs d ON d.id=v.doc_id WHERE d.scope='studio' AND v.model='concept-1'")?["n"].int ?? 0, 0)
    }

    func testSearchFindsCapabilitiesAndStaysOutOfProjectSearch() throws {
        let hit = try Guide.search("owner preferences added to every specialist prompt").first
        XCTAssertEqual(hit?["scope"].s, "studio")
        XCTAssertTrue(Guide.answer("set_preference").contains("studio prefs"))
        XCTAssertTrue(try Rag.search("shared", "owner preferences specialist prompt").isEmpty)
        XCTAssertTrue(OwnerMCP().call("studio_guide", ["topic": "restore points"]).hasPrefix("OK"))
        XCTAssertTrue(CLI.main(["guide", "restore", "points"]).out.hasPrefix("OK"))
    }

    func testKnowledgeSettings() throws {
        try Knowledge.setSemantic(false)
        XCTAssertFalse(Knowledge.state()["enabled"].truthy)
        try Knowledge.setSemantic(true)
        try Knowledge.setMinSimilarity(0.55)
        XCTAssertEqual(Knowledge.state()["min_similarity"].dbl, 0.55)
        XCTAssertThrowsError(try Knowledge.setMinSimilarity(1.5))
    }
}
