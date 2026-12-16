import Foundation
import SQLite3
import XCTest
import ZDraftCore
@testable import ZDraft

final class LocalDataCleanupTests: XCTestCase {
    @MainActor
    func testExplicitCleanupRemovesOnlyCorrespondingLegacyFileAndDoesNotReimport() throws {
        let fixture = LocalDataCleanupFixture()
        defer { fixture.cleanup() }
        let database = LocalDatabase(fileURL: fixture.fileURL)
        let oldSnapshots = fixture.directory.appending(path: "draft-snapshots.jsonl")
        let oldUsage = fixture.directory.appending(path: "usage-statistics.json")
        let snapshot = DraftSnapshot(draftID: UUID(), text: "Earlier text", reason: .beforeClear)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(snapshot).write(to: oldSnapshots)
        var earlier = UsageStatistics()
        earlier.recordTranslationCompletion(text: "Translation")
        try JSONEncoder().encode(earlier).write(to: oldUsage)
        let snapshots = DraftSnapshotStore(database: database, legacyFileURL: oldSnapshots)
        let usage = UsageStatisticsStore(database: database, legacyFileURL: oldUsage)
        XCTAssertEqual(snapshots.loadSnapshots().first?.text, snapshot.text)
        XCTAssertEqual(usage.statistics.summary(for: .today).translationCompletions, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldSnapshots.path))
        try fixture.rejectDeletion(from: "draft_snapshots")
        snapshots.clear()
        XCTAssertNotNil(snapshots.lastError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldSnapshots.path))
        try fixture.allowDeletion()
        snapshots.clear()
        XCTAssertNil(snapshots.lastError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldSnapshots.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldUsage.path))
        XCTAssertEqual(usage.statistics.summary(for: .today).translationCompletions, 1)
        usage.clear()
        XCTAssertNil(usage.lastError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldUsage.path))
        let reopened = LocalDatabase(fileURL: fixture.fileURL)
        XCTAssertTrue(DraftSnapshotStore(database: reopened, legacyFileURL: oldSnapshots).loadSnapshots().isEmpty)
        XCTAssertTrue(UsageStatisticsStore(database: reopened, legacyFileURL: oldUsage).statistics.dailyActivity.isEmpty)
    }

    @MainActor
    func testInvalidLegacyFilesAreKeptAndReportedWithoutRecursingIntoDirectories() throws {
        let fixture = LocalDataCleanupFixture()
        defer { fixture.cleanup() }
        let database = LocalDatabase(fileURL: fixture.fileURL)
        let snapshotsURL = fixture.directory.appending(path: "draft-snapshots.jsonl")
        let usageURL = fixture.directory.appending(path: "usage-statistics.json")
        try Data("unrecognized".utf8).write(to: snapshotsURL)
        try FileManager.default.createDirectory(at: usageURL, withIntermediateDirectories: false)
        let snapshots = DraftSnapshotStore(database: database, legacyFileURL: snapshotsURL)
        let usage = UsageStatisticsStore(database: database, legacyFileURL: usageURL)
        snapshots.clear()
        usage.clear()
        XCTAssertNotNil(snapshots.lastError)
        XCTAssertNotNil(usage.lastError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshotsURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: usageURL.path))
    }

    @MainActor
    func testFailedActivityResetPreservesLegacyFileCountersAndRunningInterval() throws {
        let fixture = LocalDataCleanupFixture()
        defer { fixture.cleanup() }
        let database = LocalDatabase(fileURL: fixture.fileURL)
        let url = fixture.directory.appending(path: "usage-statistics.json")
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3_600)
        var old = UsageStatistics()
        old.recordCopyAction(at: start)
        try JSONEncoder().encode(old).write(to: url)
        let usage = UsageStatisticsStore(database: database, legacyFileURL: url, now: start)
        try fixture.execute("""
            CREATE TRIGGER reject_activity_reset BEFORE UPDATE ON app_state
            BEGIN SELECT RAISE(ABORT, 'Simulated reset failure'); END;
            """)
        usage.clear(at: start.addingTimeInterval(45))
        XCTAssertNotNil(usage.lastError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        try fixture.execute("DROP TRIGGER reject_activity_reset;")
        usage.recordActiveInterval(from: start, to: start.addingTimeInterval(60))
        XCTAssertEqual(usage.statistics.dailyActivity.first?.activeSeconds, 60)
        XCTAssertEqual(usage.statistics.dailyActivity.first?.copyActions, 1)
    }

    func testFailedSnapshotDeletionPreservesRecoveryDataUntilSuccessfulRetry() throws {
        let fixture = LocalDataCleanupFixture()
        defer { fixture.cleanup() }
        let database = LocalDatabase(fileURL: fixture.fileURL)
        let store = DraftSnapshotStore(database: database)
        let draftID = UUID()
        store.record(draftID: draftID, text: "Recovery text", reason: .beforePolish)
        let snapshots = store.loadSnapshots()
        XCTAssertEqual(snapshots.count, 1)
        try fixture.rejectDeletion(from: "draft_snapshots")

        store.clear()
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(store.loadSnapshots(), snapshots)
        XCTAssertEqual(try database.loadDraftSnapshots(limit: 10).map(\.text), ["Recovery text"])
        store.record(draftID: draftID, text: "Recovery text", reason: .beforePolish)
        XCTAssertEqual(store.loadSnapshots(), snapshots, "A failed delete must also retain duplicate suppression")

        try fixture.allowDeletion()
        store.clear()
        XCTAssertNil(store.lastError)
        XCTAssertTrue(store.loadSnapshots().isEmpty)
        let reloaded = DraftSnapshotStore(database: LocalDatabase(fileURL: fixture.fileURL))
        XCTAssertTrue(reloaded.loadSnapshots().isEmpty)
        store.record(draftID: draftID, text: "Recovery text", reason: .beforePolish)
        XCTAssertEqual(store.loadSnapshots().count, 1, "Successful deletion resets duplicate suppression")
    }

    func testFailedWritingHistoryDeletionReportsErrorAndCanBeRetried() throws {
        let fixture = LocalDataCleanupFixture()
        defer { fixture.cleanup() }
        let database = LocalDatabase(fileURL: fixture.fileURL)
        let store = WritingMemoryStore(database: database)
        store.record(WritingMemoryRecord(scene: .externalWriting, finalText: "Saved writing history", outcome: .natural))
        let records = store.loadRecords()
        XCTAssertEqual(records.count, 1)
        try fixture.rejectDeletion(from: "writing_memory")

        store.clear()
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(store.loadRecords(), records)
        XCTAssertEqual(try database.loadWritingMemoryRecords(limit: 10).map(\.finalText), ["Saved writing history"])

        try fixture.allowDeletion()
        store.clear()
        XCTAssertNil(store.lastError)
        XCTAssertTrue(store.loadRecords().isEmpty)
        XCTAssertTrue(WritingMemoryStore(database: LocalDatabase(fileURL: fixture.fileURL)).loadRecords().isEmpty)
    }

    func testUnavailablePersistentDatabaseCannotReportSuccessfulDeletion() throws {
        let fixture = LocalDataCleanupFixture()
        defer { fixture.cleanup() }
        let database = LocalDatabase(fileURL: fixture.fileURL)
        let snapshots = DraftSnapshotStore(database: database)
        snapshots.record(draftID: UUID(), text: "Existing recovery text", reason: .beforePolish)
        let memory = WritingMemoryStore(database: database)
        memory.record(WritingMemoryRecord(scene: .externalWriting, finalText: "Existing history", outcome: .natural))
        try fixture.execute("PRAGMA user_version = 99;")
        let unavailable = LocalDatabase(fileURL: fixture.fileURL)
        XCTAssertFalse(unavailable.isPersistent)

        let unavailableSnapshots = DraftSnapshotStore(database: unavailable)
        let unavailableMemory = WritingMemoryStore(database: unavailable)
        unavailableSnapshots.clear()
        unavailableMemory.clear()
        XCTAssertNotNil(unavailableSnapshots.lastError)
        XCTAssertNotNil(unavailableMemory.lastError)
        XCTAssertEqual(try database.loadDraftSnapshots(limit: 10).map(\.text), ["Existing recovery text"])
        XCTAssertEqual(try database.loadWritingMemoryRecords(limit: 10).map(\.finalText), ["Existing history"])
    }
}

private struct LocalDataCleanupFixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: "local-cleanup-\(UUID())")
    var fileURL: URL { directory.appending(path: "state.sqlite") }

    func rejectDeletion(from table: String) throws {
        try execute("""
            CREATE TRIGGER reject_local_data_delete BEFORE DELETE ON \(table)
            BEGIN SELECT RAISE(ABORT, 'Simulated delete failure'); END;
            """)
    }

    func allowDeletion() throws { try execute("DROP TRIGGER reject_local_data_delete;") }

    func execute(_ sql: String) throws {
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(fileURL.path, &connection), SQLITE_OK)
        defer { sqlite3_close(connection) }
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "LocalDataCleanupTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(connection))])
        }
    }

    func cleanup() { try? FileManager.default.removeItem(at: directory) }
}
