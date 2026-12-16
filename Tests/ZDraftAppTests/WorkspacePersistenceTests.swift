import Foundation
import SQLite3
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class WorkspacePersistenceTests: XCTestCase {
    func testVersionNineDraftsGainOptionalToDoMarksWithoutMovingOrRedatingMessages() throws {
        let fixture = WorkspacePersistenceFixture()
        defer { fixture.cleanup() }
        let original = fixture.makeStore()
        XCTAssertTrue(original.createSession(customTitle: "Writing"))
        let firstID = try XCTUnwrap(original.selectedDraftID)
        original.updateSelectedDraftText("First message")
        XCTAssertTrue(original.createDraft())
        let secondID = try XCTUnwrap(original.selectedDraftID)
        original.updateSelectedDraftText("Second message")
        XCTAssertTrue(original.save())
        try fixture.execute("""
            UPDATE app_state SET payload = CAST(json_set(CAST(payload AS TEXT), '$.version', 9) AS BLOB)
            WHERE key = 'source-drafts';
            """)
        let store = fixture.makeStore()
        XCTAssertNil(store.lastError)
        XCTAssertTrue(store.drafts.allSatisfy { !$0.isToDo })
        let before = store.collection
        let stale = fixture.makeStore()
        XCTAssertTrue(store.setToDoMarkedAt(1_800_000_000.125, for: firstID))
        XCTAssertTrue(store.setToDoMarkedAt(1_800_000_000.375, for: secondID))
        XCTAssertFalse(stale.setToDoMarkedAt(1_800_000_001, for: firstID))
        let reopened = fixture.makeStore()
        XCTAssertNil(reopened.lastError)
        XCTAssertEqual(reopened.drafts.map(\.toDoMarkedAt), [1_800_000_000.125, 1_800_000_000.375])
        XCTAssertEqual(reopened.drafts.map(\.id), before.drafts.map(\.id))
        XCTAssertEqual(reopened.drafts.map(\.text), before.drafts.map(\.text))
        XCTAssertEqual(reopened.drafts.map(\.updatedAt), before.drafts.map(\.updatedAt))
        XCTAssertEqual(reopened.sessions, before.sessions)
        XCTAssertEqual(reopened.selectedDraftID, secondID)
    }

    func testStaleSaveAndArchiveCannotOverwriteANewerMessageWithTheSameID() throws {
        let fixture = WorkspacePersistenceFixture()
        defer { fixture.cleanup() }
        let first = fixture.makeStore()
        XCTAssertTrue(first.createSession(customTitle: "Writing"))
        first.updateSelectedDraftText("Initial version")
        first.save()
        let messageID = try XCTUnwrap(first.selectedDraftID)
        let second = fixture.makeStore()
        second.updateSelectedDraftText("Newer work in another instance")
        second.save()
        let persisted = try fixture.read()

        first.updateSelectedDraftText("Unsaved local edit")
        XCTAssertFalse(first.save())
        XCTAssertNotNil(first.lastError)
        XCTAssertEqual(first.selectedDraft?.text, "Unsaved local edit", "Keep the local edit available to copy")
        XCTAssertFalse(first.createDraft())
        XCTAssertFalse(first.archiveDraft(id: messageID, learn: true, retainedMemoryCount: 100))
        XCTAssertEqual(try fixture.read(), persisted)
        XCTAssertTrue(try first.loadHistory().isEmpty)
    }

    func testArchivingAnEmptySessionCannotOverwriteChangesInAnotherSession() throws {
        let fixture = WorkspacePersistenceFixture()
        defer { fixture.cleanup() }
        let first = fixture.makeStore()
        XCTAssertTrue(first.createSession(customTitle: "Empty"))
        let emptyID = try XCTUnwrap(first.selectedSessionID)
        XCTAssertTrue(first.archiveDraft(id: try XCTUnwrap(first.selectedDraftID), learn: false, retainedMemoryCount: 100))
        XCTAssertTrue(first.createSession(customTitle: "Work"))
        first.updateSelectedDraftText("Original work")
        first.save()
        let second = fixture.makeStore()
        second.updateSelectedDraftText("Keep the latest work")
        second.save()
        let persisted = try fixture.read()

        XCTAssertFalse(first.archiveSession(id: emptyID, learn: true, retainedMemoryCount: 100))
        XCTAssertEqual(first.sessions.count, 2)
        XCTAssertEqual(first.archivedMessageCount, 0)
        XCTAssertEqual(try fixture.read(), persisted)
        XCTAssertTrue(try first.loadHistory().isEmpty)
    }

    func testStaleSaveCannotRestoreAnArchivedSession() throws {
        let fixture = WorkspacePersistenceFixture()
        defer { fixture.cleanup() }
        let first = fixture.makeStore()
        XCTAssertTrue(first.createSession())
        first.updateSelectedDraftText("Finished writing")
        first.save()
        let second = fixture.makeStore()
        XCTAssertTrue(second.archiveSession(id: try XCTUnwrap(second.selectedSessionID), learn: false, retainedMemoryCount: 100))

        first.updateSelectedDraftText("Late write from the old instance")
        first.save()
        XCTAssertNotNil(first.lastError)
        XCTAssertTrue(try fixture.read().sessions.isEmpty)
        first.refreshArchivedMessageCount()
        XCTAssertEqual(first.archivedMessageCount, 1)
        XCTAssertEqual(try first.loadHistory().map(\.text), ["Finished writing"])
    }

    func testSuccessiveSavesAndArchiveAllowUnsavedEditsAndFractionalTimestamps() throws {
        let fixture = WorkspacePersistenceFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        XCTAssertTrue(store.createSession())
        store.updateSelectedDraftText("First edit")
        store.save()
        store.updateSelectedDraftText("Second edit")
        XCTAssertTrue(store.createDraft())
        store.updateSelectedDraftText("Latest unsaved message")
        XCTAssertTrue(store.archiveSession(id: try XCTUnwrap(store.selectedSessionID), learn: false, retainedMemoryCount: 100))
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.archivedMessageCount, 2)
        XCTAssertEqual(fixture.makeStore().archivedMessageCount, 2)
        XCTAssertTrue(try fixture.read().sessions.isEmpty)
        XCTAssertEqual(Set(try store.loadHistory().map(\.text)), ["Second edit", "Latest unsaved message"])
    }

    func testFailedFinalSaveKeepsLocalEditsAndCanBeRetried() throws {
        let fixture = WorkspacePersistenceFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        XCTAssertTrue(store.createSession())
        store.updateSelectedDraftText("Saved draft")
        XCTAssertTrue(store.save())
        try fixture.execute("""
            CREATE TRIGGER reject_workspace_save BEFORE UPDATE ON app_state
            WHEN NEW.key = 'source-drafts'
            BEGIN SELECT RAISE(ABORT, 'Simulated write failure'); END;
            """)

        store.updateSelectedDraftText("Latest text to recover")
        XCTAssertFalse(store.save(), "A failed final flush must prevent automatic termination")
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(store.selectedDraft?.text, "Latest text to recover")
        XCTAssertEqual(try fixture.read().selectedDraft?.text, "Saved draft")

        try fixture.execute("DROP TRIGGER reject_workspace_save;")
        XCTAssertTrue(store.save(), "Quitting can be retried after the save error is resolved")
        XCTAssertNil(store.lastError)
        XCTAssertEqual(try fixture.read().selectedDraft?.text, "Latest text to recover")
    }

    func testUnchangedWorkspaceCanQuitAfterAnotherInstanceSaves() throws {
        let fixture = WorkspacePersistenceFixture()
        defer { fixture.cleanup() }
        let first = fixture.makeStore()
        XCTAssertTrue(first.createSession())
        first.updateSelectedDraftText("Initial text")
        XCTAssertTrue(first.save())
        let second = fixture.makeStore()
        second.updateSelectedDraftText("Newer text")
        XCTAssertTrue(second.save())

        XCTAssertTrue(first.save(), "There are no local edits to lose or overwrite")
        XCTAssertEqual(try fixture.read().selectedDraft?.text, "Newer text")
    }
}

@MainActor
private struct WorkspacePersistenceFixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: "workspace-persistence-\(UUID())")
    private var databaseURL: URL { directory.appending(path: "state.sqlite") }

    func makeStore() -> SourceDraftStore {
        SourceDraftStore(database: LocalDatabase(fileURL: databaseURL),
                        legacyFileURL: directory.appending(path: "missing.json"))
    }

    func read() throws -> SourceDraftCollection {
        try XCTUnwrap(LocalDatabase(fileURL: databaseURL).loadSourceDraftCollection())
    }

    func execute(_ sql: String) throws {
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &connection), SQLITE_OK)
        defer { sqlite3_close(connection) }
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "WorkspacePersistenceTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(connection))])
        }
    }

    func cleanup() { try? FileManager.default.removeItem(at: directory) }
}
