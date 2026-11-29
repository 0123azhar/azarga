// Semantic search (vectors fused with keywords), the WordPiece tokenizer and owner preferences.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainEmbed
import Foundation
import XCTest
@testable import StudioCore

final class SemanticTests: Base {
    override func setUpWithError() throws {
        try super.setUpWithError()
        addTeardownBlock { [previous = Embed.override] in Embed.override = previous }
        Embed.override = ConceptEmbedder()
    }

    func testMeaningFindsWhatKeywordsMiss() throws {
        _ = try Rag.ingestText("project:a", "docs/save.md", "# Storage\n\nThe game writes a checkpoint after each level.", "requirements")
        _ = try Rag.ingestText("project:a", "docs/shop.md", "# Shop\n\nCoins are sold through a checkout sheet.", "requirements")
        _ = try Rag.ingestText("project:b", "docs/other.md", "# Other\n\nAnother app keeps its own checkpoint.", "requirements")
        XCTAssertEqual(try Rag.search("project:a", "persist progress", semantic: false), [])            // no shared word
        let hits = try Rag.search("project:a", "persist progress")
        XCTAssertEqual(hits.map { $0["source"].s }, ["docs/save.md"])                                    // the shop is below the similarity floor
        XCTAssertEqual(hits[0]["similarity"].dbl, 1)
        XCTAssertFalse(try Rag.search("project:a", "persist progress").contains { $0["scope"].s == "project:b" })
        XCTAssertEqual(try Rag.search("project:a", "persist progress", kinds: ["lesson"]), [])
        XCTAssertEqual(try Rag.search("project:a", "unrelated zebra"), [])
        let ev = try Rag.evaluate([["scope": "project:a", "query": "payment", "expect": "shop.md"]])
        XCTAssertEqual(ev["recall_at_k"].dbl, 1)
        XCTAssertEqual(try Rag.evaluate([["scope": "project:a", "query": "payment", "expect": "shop.md"]], semantic: false)["recall_at_k"].dbl, 0)
    }

    func testBothRankingsAreFused() throws {
        _ = try Rag.ingestText("project:a", "docs/k.md", "# Notes\n\nquokka settings screen", "requirements")           // keyword only
        _ = try Rag.ingestText("project:a", "docs/m.md", "# Notes\n\nan abort on launch", "requirements")               // meaning only
        _ = try Rag.ingestText("project:a", "docs/b.md", "# Notes\n\nquokka crash report", "requirements")              // both
        XCTAssertEqual(try Rag.search("project:a", "quokka crash").map { $0["source"].s }, ["docs/b.md", "docs/k.md", "docs/m.md"])   // both first; ties keep insertion order
        XCTAssertEqual(try Rag.search("project:a", "quokka crash", semantic: false).map { $0["source"].s }, ["docs/b.md", "docs/k.md"])
    }

    func testVectorsFollowTheirPassages() throws {
        Embed.override = nil
        _ = try Rag.ingestText("project:a", "docs/old.md", "# Old\n\nwritten before the model: checkpoint", "requirements")
        XCTAssertEqual(try DB.one("SELECT count(*) n FROM rag_vec")?["n"].int, 0)
        Embed.override = ConceptEmbedder()
        XCTAssertEqual(try Rag.refresh("shared")["semantic"]["embedded"].int, 1)                        // backfilled
        XCTAssertEqual(try Rag.search("project:a", "persist").count, 1)
        _ = try Rag.ingestText("project:a", "docs/old.md", "# Old\n\nnow about a wombat", "requirements")
        XCTAssertEqual(try DB.one("SELECT count(*) n FROM rag_vec")?["n"].int, 1)                        // the old vector went with the old passage
        XCTAssertEqual(try Rag.search("project:a", "persist"), [])
        Embed.override = ConceptEmbedder(id: "concept-2")                                               // a new model ignores the old vectors
        XCTAssertEqual(try Rag.search("project:a", "wombat", semantic: true).first?["similarity"], .null)
        XCTAssertEqual(try Rag.embedPending(), 1)
        XCTAssertEqual(try DB.q("SELECT model FROM rag_vec").map { $0["model"].s }, ["concept-2"])
        _ = try Rag.ingestText("project:a", "lesson:1", "Symptom: crash\nCause: x\nFix: y", "lesson", title: "lesson")
        try Lessons.forget(try XCTUnwrap(Lessons.list("a").first)["id"].int)
        XCTAssertEqual(try DB.one("SELECT count(*) n FROM rag_vec")?["n"].int, 1)
        // track record: a first-try pass after use counts as helped; two make the lesson shared; three misses with no help retire it
        _ = try Rag.ingestText("project:a", "lesson:2", "Symptom: wombat crash\nCause: nil burrow\nFix: guard burrow", "lesson", title: "lesson")
        _ = try Rag.ingestText("project:a", "lesson:3", "Symptom: wombat hang\nCause: loop\nFix: break", "lesson", title: "lesson")
        let good = try XCTUnwrap(Lessons.list("a").first { $0["text"].s.contains("burrow") })["id"].int
        let bad = try XCTUnwrap(Lessons.list("a").first { $0["text"].s.contains("hang") })["id"].int
        for w in 1...3 {
            XCTAssertFalse(Lessons.forPrompt("a", "wombat crash burrow hang loop", work: w, track: true).isEmpty)
            try DB.kvSet(Lessons.usedKey, [String(w): J([w < 3 ? good : bad, bad])])
            Lessons.outcome(w, passed: false)
            try DB.kvSet(Lessons.usedKey, [String(w): J(w < 3 ? [good] : [])])
            Lessons.outcome(w, passed: true)
        }
        let after = try Lessons.list("a")
        XCTAssertNil(after.first { $0["id"].int == bad })                                                // retired
        XCTAssertEqual(after.first { $0["id"].int == good }?["helped"].int, 2)
        XCTAssertNotNil(after.first { $0["project"].s == "all apps" })                                    // shared with every project
        XCTAssertTrue(Lessons.forPrompt("b", "wombat crash burrow").contains("guard burrow"))
        XCTAssertTrue(Lessons.forPrompt("a", "wombat crash burrow").contains("(helped 2x)"))
    }

    func testWordPiece() throws {
        let f = Files.join(tmp, "vocab.txt")
        try Files.write(f, ["[PAD]", "[UNK]", "[CLS]", "[SEP]", "save", "##d", "game", "cafe", ".", "_", "load", "中"].joined(separator: "\n"))
        let t = try XCTUnwrap(WordPiece(vocabFile: f, lowercase: true))
        XCTAssertEqual(t.encode("Saved  GAME. café", max: 16), [2, 4, 5, 6, 8, 7, 3])
        XCTAssertEqual(t.encode("load_game 中zzz", max: 16), [2, 10, 9, 6, 11, 1, 3])                    // punctuation and CJK split; unknown word → [UNK]
        XCTAssertEqual(t.encode("save save save save", max: 4), [2, 4, 4, 3])                           // truncated, still closed with [SEP]
    }

    /// The Swift tokenizer and Core ML output match the reference recorded by embed_model.sh (skipped when no model is installed).
    func testInstalledModelMatchesReference() async throws {
        guard let dir = env("STUDIO_TEST_EMBED_MODEL"), !dir.isEmpty else { throw XCTSkip("set STUDIO_TEST_EMBED_MODEL to the reference model directory") }
        guard let info = Files.read(Files.join(dir, "info.json")).flatMap(JSON.parse) else { throw StudioError.value("missing reference model info.json") }
        let t = try XCTUnwrap(WordPiece(vocabFile: Files.join(dir, "vocab.txt"), lowercase: true)), e = try XCTUnwrap(CoreMLEmbedder(dir: dir))
        for c in info["check"].arr {
            XCTAssertEqual(t.encode(c["text"].s, max: 512).map(Int.init), c["ids"].arr.map(\.int))
            let vector = await e.embed(c["text"].s, query: false)
            let v = try XCTUnwrap(vector)
            XCTAssertEqual(v.count, info["dim"].int)
            for (got, want) in zip(v, c["head"].arr) { XCTAssertEqual(Double(got), want.dbl, accuracy: 0.01) }
        }
    }

}
