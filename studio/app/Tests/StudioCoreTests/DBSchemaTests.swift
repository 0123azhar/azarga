// DB schema compatibility: a v1-era database still reads and writes, and the schema matches its fixture.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
import Foundation
import XCTest
@testable import StudioCore

final class DBSchemaContractTests: ContractBase {
    func testReadsAndUpdatesHistoricalDatabase() throws {
        let path = Files.join(tmp, "legacy.db")
        let schema = try String(contentsOf: FrameworkBoundaryTests.root.appendingPathComponent("Tests/Fixtures/v1/studio-legacy.sql"), encoding: .utf8)
        let legacy = try SQLiteConnection(path: path) { connection in
            XCTAssertTrue(connection.exec(schema), connection.errorMessage)
        }
        withExtendedLifetime(legacy) {}
        let migrated = SQLiteDatabase(path: { path }, prepare: { try DB.prepare($0) })
        XCTAssertEqual(try migrated.one("SELECT summary, effort FROM steps WHERE id=42"), ["summary": "legacy step", "effort": ""])
        try migrated.x("UPDATE steps SET effort='high' WHERE id=42")
        XCTAssertEqual(try migrated.one("SELECT effort FROM steps WHERE id=42")?["effort"].s, "high")
    }

    func testDatabaseSchema() throws {
        assertGolden("db.schema", .array(try DB.q("SELECT type, name, sql FROM sqlite_master ORDER BY name")))
    }
}
