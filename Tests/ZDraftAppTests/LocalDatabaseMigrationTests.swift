import Foundation
import SQLite3
import XCTest
import ZDraftCore
@testable import ZDraft

final class LocalDatabaseMigrationTests: XCTestCase {
    func testUpgradingLegacyVersionsPreservesPayloadsAndAddsHistoryOnce() throws {
        for version in [0, 1] {
            let fixture = try MigrationFixture()
            defer { fixture.cleanup() }
            try fixture.execute("""
                CREATE TABLE app_state (key TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL, updated_at REAL NOT NULL);
                INSERT INTO app_state VALUES ('existing-state', X'01020304', 123);
                PRAGMA user_version = \(version);
                """)
            for _ in 0..<2 {
                let database = LocalDatabase(fileURL: fixture.fileURL)
                XCTAssertTrue(database.isPersistent)
                XCTAssertNil(database.lastError)
                XCTAssertEqual(try fixture.value("PRAGMA user_version;"), "4")
                XCTAssertEqual(try fixture.value("SELECT hex(payload) FROM app_state WHERE key = 'existing-state';"), "01020304")
                XCTAssertEqual(try fixture.value("SELECT COUNT(*) FROM draft_history;"), "0")
                XCTAssertEqual(try fixture.value("SELECT COUNT(*) FROM sqlite_master WHERE name = 'window_reference_screenshots';"), "0")
            }
        }
    }

    func testVersion2PreservesHistoryWithoutCreatingAttachmentStorage() throws {
        let fixture = try MigrationFixture()
        defer { fixture.cleanup() }
        try fixture.execute("""
            CREATE TABLE app_state (key TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL, updated_at REAL NOT NULL);
            CREATE TABLE draft_history (id TEXT PRIMARY KEY NOT NULL, closed_at REAL NOT NULL, payload BLOB NOT NULL);
            INSERT INTO app_state VALUES ('existing-state', X'01020304', 123);
            INSERT INTO draft_history VALUES ('archived-draft', 123, X'05060708');
            PRAGMA user_version = 2;
            """)
        for _ in 0..<2 {
            let database = LocalDatabase(fileURL: fixture.fileURL)
            XCTAssertTrue(database.isPersistent)
            XCTAssertNil(database.lastError)
            XCTAssertEqual(try fixture.value("PRAGMA user_version;"), "4")
            XCTAssertEqual(try fixture.value("SELECT hex(payload) FROM app_state;"), "01020304")
            XCTAssertEqual(try fixture.value("SELECT hex(payload) FROM draft_history;"), "05060708")
            XCTAssertEqual(try fixture.value("SELECT COUNT(*) FROM sqlite_master WHERE name = 'window_reference_screenshots';"), "0")
        }
    }

    @MainActor
    func testVersion3OpensTextOnlyDraftsAndPreservesLegacyAttachmentsAcrossSaves() throws {
        let fixture = try MigrationFixture()
        defer { fixture.cleanup() }
        let draftID = UUID()
        let archivedID = UUID()
        let imageOnlyID = UUID()
        let screenshotID = UUID()
        let timestamp = "2026-11-30T09:00:00Z"
        let reference = """
            {"id":"\(UUID())","appName":"Preview","windowTitle":"Release notes","source":"ocr","text":"Original excerpt","capturedAt":"\(timestamp)","screenshotID":"\(screenshotID)"}
            """
        try fixture.execute("""
            CREATE TABLE app_state (key TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL, updated_at REAL NOT NULL);
            CREATE TABLE draft_history (id TEXT PRIMARY KEY NOT NULL, closed_at REAL NOT NULL, payload BLOB NOT NULL);
            CREATE TABLE window_reference_screenshots (id TEXT PRIMARY KEY NOT NULL, jpeg_data BLOB NOT NULL);
            INSERT INTO window_reference_screenshots VALUES ('\(screenshotID)', X'FFD80102FFD9');
            INSERT INTO app_state VALUES ('source-drafts', CAST(json_object('version',8,'selectedDraftID','\(draftID)',
                'drafts',json_array(json_object('id','\(draftID)','text','Working draft','customTitle','Keep the title',
                'createdAt','\(timestamp)','updatedAt','\(timestamp)','windowReference',json('\(reference)')),
                json_object('id','\(imageOnlyID)','text','','createdAt','\(timestamp)','updatedAt','\(timestamp)',
                'windowReference',json('\(reference)')))) AS BLOB),123);
            INSERT INTO draft_history VALUES ('\(archivedID)',123,CAST(json_object('id','\(archivedID)',
                'text','Archived draft','createdAt','\(timestamp)','closedAt','\(timestamp)','windowReference',json('\(reference)')) AS BLOB));
            PRAGMA user_version = 3;
            """)

        let database = LocalDatabase(fileURL: fixture.fileURL)
        XCTAssertEqual(try fixture.value("""
            SELECT json_extract(CAST(payload AS TEXT),'$.version') FROM app_state WHERE key = 'source-drafts';
            """), String(SourceDraftCollection.currentVersion))
        XCTAssertEqual(try fixture.value("""
            SELECT count(*) FROM app_state WHERE key = 'source-drafts'
                AND json_type(CAST(payload AS TEXT),'$.drafts[0].windowReference') IS NOT NULL;
            """), "0")
        let store = SourceDraftStore(database: database, legacyFileURL: fixture.directory.appending(path: "unused.json"))
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.selectedDraftID, draftID)
        XCTAssertEqual(store.selectedDraft?.customTitle, "Keep the title")
        XCTAssertEqual(store.selectedDraft?.text, "Working draft")
        XCTAssertEqual(try store.loadHistory().first?.text, "Archived draft")
        XCTAssertTrue(store.archiveDraft(id: imageOnlyID, learn: false, retainedMemoryCount: 0))
        store.updateSelectedDraftText("Edited after upgrade")
        XCTAssertTrue(store.archiveDraft(id: draftID, learn: false, retainedMemoryCount: 0))

        let reopened = LocalDatabase(fileURL: fixture.fileURL)
        XCTAssertNil(reopened.lastError)
        XCTAssertEqual(try reopened.loadDraftHistory().map(\.text), ["Edited after upgrade", "Archived draft"])
        for id in [draftID, imageOnlyID] {
            XCTAssertEqual(try fixture.value("""
                SELECT json_extract(CAST(payload AS TEXT),'$."\(id)"') FROM app_state
                WHERE key = 'legacy-window-references';
                """), reference)
        }
        XCTAssertEqual(try fixture.value("""
            SELECT json_extract(CAST(payload AS TEXT),'$.windowReference.screenshotID') FROM draft_history
            WHERE id = '\(archivedID)';
            """), screenshotID.uuidString)
        XCTAssertEqual(try fixture.value("SELECT hex(jpeg_data) FROM window_reference_screenshots WHERE id = '\(screenshotID)';"),
                       "FFD80102FFD9")
    }

    func testInterruptedAttachmentMigrationRollsBackAndRetries() throws {
        let fixture = try MigrationFixture()
        defer { fixture.cleanup() }
        let draftID = UUID()
        let payload = """
            {"version":7,"drafts":[{"id":"\(draftID)","text":"Draft","windowReference":{"text":"Text-only attachment"}}]}
            """
        try fixture.execute("""
            CREATE TABLE app_state (key TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL, updated_at REAL NOT NULL);
            INSERT INTO app_state VALUES ('source-drafts', CAST('\(payload)' AS BLOB), 123);
            CREATE TRIGGER block_workspace_save BEFORE UPDATE ON app_state WHEN OLD.key = 'source-drafts'
                BEGIN SELECT RAISE(ABORT, 'simulated write failure'); END;
            PRAGMA user_version = 2;
            """)
        let failed = LocalDatabase(fileURL: fixture.fileURL)
        XCTAssertFalse(failed.isPersistent)
        XCTAssertEqual(try fixture.value("PRAGMA user_version;"), "2")
        XCTAssertEqual(try fixture.value("SELECT CAST(payload AS TEXT) FROM app_state WHERE key = 'source-drafts';"), payload)
        XCTAssertEqual(try fixture.value("SELECT COUNT(*) FROM app_state WHERE key = 'legacy-window-references';"), "0")

        try fixture.execute("DROP TRIGGER block_workspace_save;")
        let recovered = LocalDatabase(fileURL: fixture.fileURL)
        XCTAssertTrue(recovered.isPersistent)
        XCTAssertEqual(try recovered.loadSourceDraftCollection()?.drafts.first?.text, "Draft")
        XCTAssertEqual(try fixture.value("""
            SELECT json_extract(CAST(payload AS TEXT),'$."\(draftID)".text') FROM app_state
            WHERE key = 'legacy-window-references';
            """), "Text-only attachment")
    }

    func testUnreadableWorkspaceLeavesOtherRecordsAvailableAndRetriesMigrationAfterRecovery() throws {
        for payload in ["invalid JSON", #"{"version":99,"drafts":[]}"#] {
            let fixture = try MigrationFixture()
            defer { fixture.cleanup() }
            let usage = UsageStatistics(dailyActivity: [.init(day: Date(timeIntervalSince1970: 86400), appActivations: 2)])
            do {
                let original = LocalDatabase(fileURL: fixture.fileURL)
                try original.saveUsageStatistics(usage)
            }
            let archivedID = UUID()
            try fixture.execute("""
                INSERT INTO app_state VALUES ('source-drafts', CAST('\(payload)' AS BLOB), 123);
                INSERT INTO draft_history VALUES ('\(archivedID)', 123, CAST(json_object(
                    'id', '\(archivedID)', 'text', 'Archived message',
                    'createdAt', '2026-11-30T09:00:00Z', 'closedAt', '2026-11-30T10:00:00Z') AS BLOB));
                PRAGMA user_version = 3;
                """)

            let database = LocalDatabase(fileURL: fixture.fileURL)
            XCTAssertTrue(database.isPersistent)
            XCTAssertThrowsError(try database.loadSourceDraftCollection())
            XCTAssertThrowsError(try database.saveSourceDraftCollection(.default))
            XCTAssertEqual(try database.loadDraftHistory().map(\.text), ["Archived message"])
            XCTAssertEqual(try database.loadUsageStatistics(), usage)
            try database.clearUsageStatistics()
            XCTAssertEqual(try fixture.value("SELECT CAST(payload AS TEXT) FROM app_state WHERE key = 'source-drafts';"), payload)
            XCTAssertEqual(try fixture.value("PRAGMA user_version;"), "3")

            try fixture.execute("""
                UPDATE app_state SET payload = CAST('{"version":8,"drafts":[]}' AS BLOB) WHERE key = 'source-drafts';
                """)
            let reopened = LocalDatabase(fileURL: fixture.fileURL)
            XCTAssertEqual(try reopened.loadSourceDraftCollection(), .default)
            XCTAssertEqual(try reopened.loadUsageStatistics(), UsageStatistics())
            XCTAssertEqual(try fixture.value("PRAGMA user_version;"), "4")
        }
    }

    func testNewerDatabaseIsPreservedAndPersistentWritesAreUnavailable() throws {
        let fixture = try MigrationFixture()
        defer { fixture.cleanup() }
        try fixture.execute("""
            CREATE TABLE future_data (value TEXT NOT NULL);
            INSERT INTO future_data VALUES ('keep newer data');
            PRAGMA user_version = 99;
            """)
        let before = try Data(contentsOf: fixture.fileURL)
        let database = LocalDatabase(fileURL: fixture.fileURL)
        XCTAssertFalse(database.isPersistent)
        XCTAssertTrue(database.lastError?.contains("newer version") == true)
        XCTAssertEqual(try fixture.value("PRAGMA user_version;"), "99")
        XCTAssertEqual(try fixture.value("SELECT value FROM future_data;"), "keep newer data")
        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), before)
    }

    func testFailedMigrationDoesNotAdvanceVersionOrLeavePartialTables() throws {
        let fixture = try MigrationFixture()
        defer { fixture.cleanup() }
        // An incompatible legacy table makes the history index fail after other
        // tables have been created. The entire upgrade must roll back.
        try fixture.execute("CREATE TABLE draft_history (id TEXT); PRAGMA user_version = 1;")
        let database = LocalDatabase(fileURL: fixture.fileURL)
        XCTAssertFalse(database.isPersistent)
        XCTAssertNotNil(database.lastError)
        XCTAssertEqual(try fixture.value("PRAGMA user_version;"), "1")
        XCTAssertEqual(try fixture.value("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table';"), "1")
    }
}

private struct MigrationFixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: "local-migration-\(UUID())")
    var fileURL: URL { directory.appending(path: "state.sqlite") }

    init() throws { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    func cleanup() { try? FileManager.default.removeItem(at: directory) }

    func execute(_ sql: String) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_open(fileURL.path, &database), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
    }

    func value(_ sql: String) throws -> String {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_open_v2(fileURL.path, &database, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        XCTAssertEqual(sqlite3_prepare_v2(database, sql, -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        return String(cString: try XCTUnwrap(sqlite3_column_text(statement, 0)))
    }
}
