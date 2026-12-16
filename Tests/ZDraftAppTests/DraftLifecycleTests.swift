import AppKit
import Combine
import SQLite3
import SwiftUI
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class DraftLifecycleTests: XCTestCase {
    func testNamedSessionRejectsBlankBeforeEditingAndPersistsItsNameWithCreation() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let editor = fixture.makeEditor()
        let originalID = try XCTUnwrap(editor.selectedSourceDraftID)
        editor.inputText = "Keep the active message"
        fixture.store.save()
        let original = fixture.store.collection
        let persisted = try fixture.database.loadSourceDraftCollection()
        var commitCount = 0
        editor.commitDraftEditing = { commitCount += 1; return true }

        XCTAssertFalse(editor.createSourceSession(customTitle: " \n\t "))
        XCTAssertEqual(commitCount, 0)
        XCTAssertEqual(fixture.store.collection, original)
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection(), persisted)

        XCTAssertTrue(editor.createSourceSession(customTitle: "  Release notes  "))
        XCTAssertEqual(commitCount, 1)
        XCTAssertEqual(editor.sourceSessions.count, 2)
        XCTAssertEqual(fixture.store.selectedSession?.customTitle, "Release notes")
        XCTAssertEqual(editor.sessionTitle(try XCTUnwrap(editor.selectedSourceSessionID)), "Release notes")
        XCTAssertEqual(editor.inputText, "")
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(saved.selectedSession?.customTitle, "Release notes")
        XCTAssertEqual(saved.drafts.first { $0.id == originalID }?.text, "Keep the active message")
    }

    func testSessionCreationBeyondNinePreservesDraftsAndPersistsSelection() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let editor = fixture.makeEditor()
        let originalDraftID = try XCTUnwrap(editor.selectedSourceDraftID)
        editor.inputText = "Keep this message while creating more sessions"

        for index in 2...24 {
            XCTAssertTrue(editor.createSourceSession(customTitle: "Session \(index)"))
            XCTAssertEqual(editor.sourceSessions.count, index)
            XCTAssertEqual(fixture.store.selectedSession?.customTitle, "Session \(index)")
            XCTAssertEqual(editor.inputText, "")
        }

        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(saved.sessions.map(\.id), editor.sourceSessions.map(\.id))
        XCTAssertEqual(saved.sessions.map(\.customTitle), editor.sourceSessions.map(\.customTitle))
        XCTAssertEqual(Set(saved.drafts.map(\.id)), Set(editor.sourceDrafts.map(\.id)))
        XCTAssertEqual(saved.drafts.count, 24)
        XCTAssertEqual(saved.selectedSessionID, editor.selectedSourceSessionID)
        XCTAssertEqual(saved.selectedDraftID, editor.selectedSourceDraftID)
        XCTAssertEqual(saved.selectedDraft?.sessionID, saved.selectedSessionID)
        for session in saved.sessions {
            XCTAssertEqual(saved.drafts(inSession: session.id).map(\.id),
                [try XCTUnwrap(session.selectedDraftID)])
        }
        XCTAssertEqual(saved.drafts.first { $0.id == originalDraftID }?.text,
            "Keep this message while creating more sessions")
        let reloaded = SourceDraftStore(database: fixture.database,
            legacyFileURL: fixture.directory.appending(path: "missing.json"))
        XCTAssertEqual(reloaded.collection, saved)
        XCTAssertTrue(reloaded.createSession(customTitle: "After restart"))
        XCTAssertEqual(reloaded.sessions.count, 25)
        let afterRestart = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(afterRestart.sessions.map(\.id), reloaded.sessions.map(\.id))
        XCTAssertEqual(afterRestart.selectedSession?.customTitle, "After restart")
        XCTAssertEqual(afterRestart.selectedDraftID, reloaded.selectedDraftID)
        XCTAssertEqual(Set(afterRestart.drafts.map(\.id)), Set(reloaded.drafts.map(\.id)))
    }

    func testFailedNamedSessionCreationBeyondNineKeepsWorkspaceAndRetriesTheNameAtomically() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        for _ in 1..<9 { XCTAssertTrue(fixture.store.createSession()) }
        let editor = fixture.makeEditor()
        editor.inputText = "Still working on this message"
        fixture.store.save()
        let original = fixture.store.collection
        let persisted = try fixture.database.loadSourceDraftCollection()
        try fixture.failWorkspaceWrites()

        XCTAssertFalse(editor.createSourceSession(customTitle: "  New project  "))
        XCTAssertEqual(fixture.store.collection, original)
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection(), persisted)
        XCTAssertEqual(editor.inputText, "Still working on this message")
        XCTAssertNotNil(editor.draftStorageError)

        try fixture.execute("DROP TRIGGER fail_workspace;")
        editor.retryDraftSave()
        XCTAssertNil(editor.draftStorageError)
        XCTAssertEqual(editor.sourceSessions.count, 10)
        XCTAssertEqual(fixture.store.selectedSession?.customTitle, "New project")
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection()?.selectedSession?.customTitle, "New project")
    }

    func testSuccessfulPersistenceRetiresFailedArchiveBeforeLaterTextSaveRetry() throws {
        enum Recovery: CaseIterable { case messageSelection, sessionSelection, save }

        for recovery in Recovery.allCases {
            let fixture = try Fixture()
            defer { fixture.cleanup() }
            let originalID = try XCTUnwrap(fixture.store.selectedDraftID)
            let originalSessionID = try XCTUnwrap(fixture.store.selectedSessionID)
            fixture.store.updateSelectedDraftText("Keep this message")
            XCTAssertTrue(fixture.store.createDraft())
            XCTAssertTrue(fixture.store.createSession())
            let editor = fixture.makeEditor()
            let originalDraftIDs = Set(editor.sourceDrafts.map(\.id))
            let originalSessionIDs = Set(editor.sourceSessions.map(\.id))
            try fixture.failWorkspaceWrites()

            editor.archiveSourceDraft(originalID)
            XCTAssertNotNil(editor.draftStorageError)
            XCTAssertTrue(editor.sourceDrafts.contains { $0.id == originalID })
            XCTAssertTrue(try fixture.database.loadDraftHistory().isEmpty)

            try fixture.execute("DROP TRIGGER fail_workspace;")
            switch recovery {
            case .messageSelection:
                XCTAssertTrue(editor.selectSourceDraft(originalID))
            case .sessionSelection:
                editor.selectSourceSession(originalSessionID)
                XCTAssertEqual(editor.selectedSourceSessionID, originalSessionID)
            case .save:
                fixture.store.save()
            }
            XCTAssertNil(editor.draftStorageError)

            let selectedID = try XCTUnwrap(editor.selectedSourceDraftID)
            editor.inputText = "A later edit must only be saved"
            try fixture.failWorkspaceWrites()
            fixture.store.save()
            XCTAssertNotNil(editor.draftStorageError)
            try fixture.execute("DROP TRIGGER fail_workspace;")
            editor.retryDraftSave()

            XCTAssertNil(editor.draftStorageError)
            XCTAssertEqual(editor.selectedSourceDraftID, selectedID)
            XCTAssertEqual(Set(editor.sourceDrafts.map(\.id)), originalDraftIDs)
            XCTAssertEqual(Set(editor.sourceSessions.map(\.id)), originalSessionIDs)
            XCTAssertEqual(editor.inputText, "A later edit must only be saved")
            let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
            XCTAssertEqual(Set(saved.drafts.map(\.id)), originalDraftIDs)
            XCTAssertEqual(saved.selectedDraftID, selectedID)
            XCTAssertEqual(saved.selectedDraft?.text, "A later edit must only be saved")
            XCTAssertTrue(try fixture.database.loadDraftHistory().isEmpty)
        }
    }

    func testMessageReorderPreservesActiveTranslationAndReloadsInSavedOrder() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let first = try XCTUnwrap(fixture.store.selectedDraftID)
        fixture.store.updateSelectedDraftText("First message")
        XCTAssertTrue(fixture.store.createDraft())
        let second = try XCTUnwrap(fixture.store.selectedDraftID)
        fixture.store.updateSelectedDraftText("Second message")
        XCTAssertTrue(fixture.store.createDraft())
        let third = try XCTUnwrap(fixture.store.selectedDraftID)
        let engine = LifecycleTranslationEngine()
        let editor = fixture.makeEditor(translationEngine: engine)
        editor.inputText = "The current message, still being edited"
        editor.translate()
        try await engine.waitForRequest()

        XCTAssertTrue(editor.moveSourceDraft(third, before: first))
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.id), [third, first, second])
        XCTAssertEqual(editor.selectedSourceDraftID, third)
        XCTAssertEqual(editor.inputText, "The current message, still being edited")
        XCTAssertTrue(editor.isLoading)
        await engine.finish(text: "The completed translation")
        for _ in 0..<200 where editor.isLoading { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(editor.isLoading)
        XCTAssertEqual(editor.outputText, "The completed translation")
        XCTAssertTrue(editor.isTranslationVisible)

        XCTAssertTrue(editor.moveSourceDraft(first, before: nil))
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.id), [third, second, first])
        XCTAssertEqual(editor.outputText, "The completed translation")
        XCTAssertEqual(editor.selectedSourceDraftID, third)
        let restored = SourceDraftStore(database: fixture.database,
            legacyFileURL: fixture.directory.appending(path: "missing.json"))
        XCTAssertEqual(restored.draftsInSelectedSession.map(\.id), [third, second, first])
        XCTAssertEqual(restored.selectedDraftID, third)
        XCTAssertEqual(restored.selectedDraft?.text, "The current message, still being edited")
    }

    func testMessageReorderFailurePreservesSelectionTextAndOrderUntilRetry() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let first = try XCTUnwrap(fixture.store.selectedDraftID)
        XCTAssertTrue(fixture.store.createDraft())
        let second = try XCTUnwrap(fixture.store.selectedDraftID)
        let editor = fixture.makeEditor()
        editor.inputText = "Latest unsaved text"
        editor.outputText = "A locally edited translation"
        let original = fixture.store.collection
        let persisted = try fixture.database.loadSourceDraftCollection()
        try fixture.failWorkspaceWrites()

        XCTAssertFalse(editor.moveSourceDraft(second, before: first))
        XCTAssertEqual(fixture.store.collection, original)
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection(), persisted)
        XCTAssertEqual(editor.selectedSourceDraftID, second)
        XCTAssertEqual(editor.inputText, "Latest unsaved text")
        XCTAssertEqual(editor.outputText, "A locally edited translation")
        XCTAssertNotNil(editor.draftStorageError)

        try fixture.execute("DROP TRIGGER fail_workspace;")
        editor.retryDraftSave()
        XCTAssertNil(editor.draftStorageError)
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(saved.drafts.map(\.id), [second, first])
        XCTAssertEqual(saved.selectedDraftID, second)
        XCTAssertEqual(saved.selectedDraft?.text, "Latest unsaved text")
    }

    func testInvalidAndNoOpReordersPreservePendingTextSave() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let backgroundID = try XCTUnwrap(fixture.store.selectedDraftID)
        XCTAssertTrue(fixture.store.createSession())
        let editor = fixture.makeEditor()
        let selectedID = try XCTUnwrap(editor.selectedSourceDraftID)
        let pendingSave = expectation(description: "Rejected reorders preserve the scheduled save")
        let observation = fixture.store.$lastError.dropFirst().prefix(1).sink { _ in pendingSave.fulfill() }
        defer { observation.cancel() }
        editor.inputText = "Pending text must still save"
        var commitCount = 0
        editor.commitDraftEditing = { commitCount += 1; return true }
        XCTAssertFalse(editor.moveSourceDraft(backgroundID, before: nil))
        XCTAssertFalse(editor.moveSourceDraft(selectedID, before: backgroundID))
        XCTAssertFalse(editor.moveSourceDraft(selectedID, before: selectedID))
        XCTAssertEqual(commitCount, 0)
        XCTAssertFalse(editor.moveSourceDraft(selectedID, before: nil))
        XCTAssertNil(editor.draftStorageError)
        await fulfillment(of: [pendingSave], timeout: 5)
        XCTAssertNil(fixture.store.lastError)
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection()?.selectedDraft?.text,
            "Pending text must still save")
    }

    func testSelectingAnOlderSessionPreservesRecencyUntilItsTextChanges() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let editor = fixture.makeEditor()
        let first = try XCTUnwrap(editor.selectedSourceSessionID)
        XCTAssertTrue(editor.createSourceSession(customTitle: "Second"))
        let second = try XCTUnwrap(editor.selectedSourceSessionID)
        XCTAssertTrue(editor.createSourceSession(customTitle: "Third"))
        let third = try XCTUnwrap(editor.selectedSourceSessionID)
        XCTAssertEqual(editor.sourceSessions.map(\.id), [third, second, first])
        let originalDates = Dictionary(uniqueKeysWithValues: editor.sourceSessions.map { ($0.id, $0.updatedAt) })

        editor.selectSourceSession(first)
        XCTAssertEqual(editor.sourceSessions.map(\.id), [third, second, first])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: editor.sourceSessions.map { ($0.id, $0.updatedAt) }), originalDates)
        editor.inputText = "This session now has the most recent work"
        XCTAssertEqual(editor.sourceSessions.map(\.id), [first, third, second])
        XCTAssertEqual(editor.selectedSourceSessionID, first)
        fixture.store.save()
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection()?.sessions.map(\.id), [first, third, second])
    }

    func testMessageLimitPreservesPendingSaveAndReopensCapacityAfterArchive() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        for _ in 1..<SourceDraftCollection.maximumMessageCountPerSession {
            XCTAssertTrue(fixture.store.createDraft())
        }
        let ids = fixture.store.drafts.map(\.id)
        let selected = try XCTUnwrap(fixture.store.selectedDraftID)
        let pendingSave = expectation(description: "Reaching the message limit preserves the scheduled save")
        let observation = fixture.store.$lastError.dropFirst().prefix(1).sink { _ in pendingSave.fulfill() }
        defer { observation.cancel() }
        fixture.store.updateSelectedDraftText("Keep pending text at the message limit")
        XCTAssertFalse(fixture.store.createDraft())
        XCTAssertEqual(fixture.store.drafts.map(\.id), ids)
        XCTAssertEqual(fixture.store.selectedDraftID, selected)
        XCTAssertNil(fixture.store.lastError)
        // The debounce starts when its MainActor task runs, which can be delayed on
        // CI. Wait for the save result rather than assuming it ran within 350 ms.
        await fulfillment(of: [pendingSave], timeout: 5)
        XCTAssertNil(fixture.store.lastError)
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(saved.drafts.count, SourceDraftCollection.maximumMessageCountPerSession)
        XCTAssertEqual(saved.selectedDraft?.text, "Keep pending text at the message limit")

        XCTAssertTrue(fixture.store.archiveDraft(id: ids[0], learn: false, retainedMemoryCount: 100))
        XCTAssertTrue(fixture.store.createDraft())
        XCTAssertEqual(fixture.store.drafts.count, SourceDraftCollection.maximumMessageCountPerSession)
        XCTAssertNotEqual(fixture.store.selectedDraftID, selected)
        XCTAssertFalse(fixture.store.createDraft())
    }

    func testExistingWorkspaceAboveFormerSessionLimitKeepsAllSessionsAndAllowsCreation() throws {
        let drafts = (0..<12).map { SourceDraft(text: "Existing draft \($0)") }
        let original = SourceDraftCollection(selectedDraftID: drafts[11].id, drafts: drafts)
        var restored = try JSONDecoder().decode(SourceDraftCollection.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(restored, original)
        let newSessionID = restored.createSession(customTitle: "New project")
        XCTAssertEqual(restored.sessions.count, 13)
        XCTAssertEqual(restored.sessions.filter { $0.id != newSessionID }, original.sessions)
        XCTAssertEqual(restored.drafts.filter { $0.sessionID != newSessionID }, original.drafts)
        XCTAssertEqual(restored.selectedSessionID, newSessionID)
        XCTAssertEqual(restored.selectedSession?.customTitle, "New project")
        XCTAssertEqual(restored.selectedDraft?.sessionID, newSessionID)
        XCTAssertEqual(restored.selectedDraft?.text, "")
        XCTAssertEqual(try JSONDecoder().decode(SourceDraftCollection.self,
            from: JSONEncoder().encode(restored)), restored)
    }

    func testOldCumulativeNumbersAreIgnoredWithoutDiscardingOpenDrafts() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let drafts = ["Existing work", "", ""].map {
            SourceDraft(text: $0, createdAt: now, updatedAt: now)
        }
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(
            SourceDraftCollection(selectedDraftID: drafts[1].id, drafts: drafts)
        )) as? [String: Any])
        var savedDrafts = try XCTUnwrap(payload["drafts"] as? [[String: Any]])
        for index in savedDrafts.indices { savedDrafts[index]["number"] = index + 7 }
        payload["drafts"] = savedDrafts
        payload["sessions"] = nil
        payload["version"] = 2
        payload["nextDraftNumber"] = 10

        var restored = try JSONDecoder().decode(SourceDraftCollection.self, from:
            JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual(restored.drafts, drafts)
        XCTAssertEqual(restored.sessions.map(\.id), drafts.map(\.id))
        XCTAssertEqual(restored.selectedDraftID, drafts[1].id)
        let newID = try XCTUnwrap(restored.createDraft())
        XCTAssertEqual(restored.drafts.map(\.id), [drafts[1].id, newID, drafts[0].id, drafts[2].id])
        XCTAssertEqual(restored.drafts(inSession: drafts[1].id).map(\.id), [drafts[1].id, newID])
        let encoded = try JSONEncoder().encode(restored)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(saved["nextDraftNumber"])
        XCTAssertTrue(try XCTUnwrap(saved["drafts"] as? [[String: Any]]).allSatisfy { $0["number"] == nil })
        XCTAssertEqual(try JSONDecoder().decode(SourceDraftCollection.self, from: encoded), restored)
    }

    func testLegacyDraftRenameAndPinBecomeSessionMetadata() throws {
        let pinnedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let draft = SourceDraft(
            text: "Legacy message",
            customTitle: "  Legacy topic  ",
            pinnedAt: pinnedAt
        )
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(
            SourceDraftCollection(selectedDraftID: draft.id, drafts: [draft])
        )) as? [String: Any])
        payload["version"] = 3
        payload["sessions"] = nil

        let restored = try JSONDecoder().decode(
            SourceDraftCollection.self,
            from: JSONSerialization.data(withJSONObject: payload)
        )
        XCTAssertEqual(restored.sessions.count, 1)
        XCTAssertEqual(restored.selectedSessionID, draft.id)
        XCTAssertEqual(restored.sessions[0].customTitle, "Legacy topic")
        XCTAssertEqual(restored.sessions[0].pinnedAt, pinnedAt)
    }

    func testLegacyMessagesWithoutVisibilityStateDefaultToVisible() throws {
        let sessionID = UUID()
        let first = SourceDraft(sessionID: sessionID, text: "First")
        let second = SourceDraft(sessionID: sessionID, text: "Second")
        let third = SourceDraft(sessionID: sessionID, text: "Third")
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(
            SourceDraftCollection(
                selectedDraftID: second.id,
                drafts: [first, second, third],
                sessions: [DraftSession(id: sessionID, selectedDraftID: second.id)]
            )
        )) as? [String: Any])
        var savedDrafts = try XCTUnwrap(payload["drafts"] as? [[String: Any]])
        for index in savedDrafts.indices { savedDrafts[index]["isHidden"] = nil }
        payload["drafts"] = savedDrafts
        payload["version"] = 4

        let restored = try JSONDecoder().decode(
            SourceDraftCollection.self,
            from: JSONSerialization.data(withJSONObject: payload)
        )
        XCTAssertTrue(restored.drafts.allSatisfy { !$0.isHidden })
        XCTAssertEqual(restored.drafts.map(\.id), [first.id, second.id, third.id])
        XCTAssertEqual(restored.selectedDraftID, second.id)
    }

    func testLegacyHiddenMessagesMigrateToMessageHistoryWithoutLearning() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let sessionID = UUID()
        let visible = SourceDraft(sessionID: sessionID, text: "Visible work")
        let hiddenContent = SourceDraft(
            sessionID: sessionID,
            text: "A previously hidden message",
            isHidden: true
        )
        let hiddenBlank = SourceDraft(sessionID: sessionID, isHidden: true)
        let legacy = SourceDraftCollection(
            selectedDraftID: hiddenContent.id,
            drafts: [visible, hiddenContent, hiddenBlank],
            sessions: [DraftSession(id: sessionID, selectedDraftID: hiddenContent.id)]
        )
        try fixture.database.saveSourceDraftCollection(legacy)

        let migrated = SourceDraftStore(
            database: fixture.database,
            legacyFileURL: fixture.directory.appending(path: "missing.json")
        )
        XCTAssertEqual(migrated.drafts.map(\.id), [visible.id])
        XCTAssertEqual(migrated.selectedDraftID, visible.id)
        XCTAssertTrue(migrated.drafts.allSatisfy { !$0.isHidden })
        XCTAssertEqual(try migrated.loadHistory().map(\.text), ["A previously hidden message"])
        XCTAssertTrue(try fixture.database.loadWritingMemoryRecords(limit: 100).isEmpty)
    }

    func testLegacyFinalHiddenBlankMessageLeavesAnEmptySession() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let sessionID = UUID()
        let hiddenBlank = SourceDraft(sessionID: sessionID, isHidden: true)
        let legacy = SourceDraftCollection(
            selectedDraftID: hiddenBlank.id,
            drafts: [hiddenBlank],
            sessions: [DraftSession(id: sessionID, selectedDraftID: hiddenBlank.id)]
        )
        try fixture.database.saveSourceDraftCollection(legacy)

        let migrated = SourceDraftStore(
            database: fixture.database,
            legacyFileURL: fixture.directory.appending(path: "missing.json")
        )
        XCTAssertTrue(migrated.drafts.isEmpty)
        XCTAssertNil(migrated.selectedDraftID)
        XCTAssertEqual(migrated.sessions.map(\.id), [sessionID])
        XCTAssertEqual(migrated.selectedSessionID, sessionID)
        XCTAssertNil(migrated.sessions[0].selectedDraftID)
        XCTAssertTrue(try migrated.loadHistory().isEmpty)
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertTrue(saved.drafts.isEmpty)
        XCTAssertEqual(saved.sessions.map(\.id), [sessionID])
        XCTAssertNil(saved.selectedDraftID)
    }

    func testArchivingAndInsertingDraftsKeepsContiguousPositionsAndStableIdentity() throws {
        var collection = SourceDraftCollection.default
        collection.createSession()
        let first = try XCTUnwrap(collection.selectedDraftID)
        collection.updateSelectedDraftText("First")
        let second = try XCTUnwrap(collection.createDraft())
        collection.updateSelectedDraftText("Second")
        let third = try XCTUnwrap(collection.createDraft())
        collection.updateSelectedDraftText("Third")
        collection.archiveDraft(id: second)
        XCTAssertEqual(collection.drafts.map(\.id), [first, third])
        XCTAssertEqual(collection.drafts.map(\.text), ["First", "Third"])
        XCTAssertEqual(collection.selectedDraftID, third)

        collection.selectDraft(id: first)
        let inserted = try XCTUnwrap(collection.createDraft())
        XCTAssertEqual(collection.drafts.map(\.id), [first, third, inserted])
        collection.archiveDraft(id: first)
        XCTAssertEqual(collection.drafts.map(\.id), [third, inserted])
        XCTAssertEqual(collection.selectedDraftID, inserted)
        collection.archiveDraft(id: inserted)
        XCTAssertEqual(collection.drafts.map(\.id), [third])
        XCTAssertEqual(collection.selectedDraft?.text, "Third")
        collection.archiveDraft(id: third)
        XCTAssertTrue(collection.drafts.isEmpty)
        XCTAssertNil(collection.selectedDraftID)
        XCTAssertEqual(collection.sessions.count, 1)
        XCTAssertNil(collection.sessions[0].selectedDraftID)
        XCTAssertEqual(try JSONDecoder().decode(SourceDraftCollection.self,
            from: JSONEncoder().encode(collection)), collection)
    }

    func testArchivingOnlyMessageInBackgroundSessionKeepsActiveSelection() throws {
        var collection = SourceDraftCollection.default
        collection.createSession()
        let backgroundSessionID = try XCTUnwrap(collection.selectedSessionID)
        let backgroundMessageID = try XCTUnwrap(collection.selectedDraftID)
        collection.updateSelectedDraftText("Background message")
        collection.createSession()
        let activeSessionID = try XCTUnwrap(collection.selectedSessionID)
        let activeMessageID = try XCTUnwrap(collection.selectedDraftID)
        collection.updateSelectedDraftText("Active message")

        XCTAssertEqual(collection.archiveDraft(id: backgroundMessageID)?.text, "Background message")
        XCTAssertEqual(collection.selectedSessionID, activeSessionID)
        XCTAssertEqual(collection.selectedDraftID, activeMessageID)
        XCTAssertTrue(collection.drafts(inSession: backgroundSessionID).isEmpty)
        XCTAssertNil(collection.sessions.first(where: { $0.id == backgroundSessionID })?.selectedDraftID)
    }

    func testSessionRenameAndPinPersistInVisibleNavigationOrder() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        let first = try XCTUnwrap(fixture.store.selectedSessionID)
        let firstMessage = try XCTUnwrap(fixture.store.selectedDraftID)
        XCTAssertTrue(fixture.store.createSession())
        let second = try XCTUnwrap(fixture.store.selectedSessionID)
        let secondMessage = try XCTUnwrap(fixture.store.selectedDraftID)
        XCTAssertTrue(fixture.store.createSession())
        let third = try XCTUnwrap(fixture.store.selectedSessionID)
        let thirdMessage = try XCTUnwrap(fixture.store.selectedDraftID)

        XCTAssertTrue(fixture.store.renameSession(id: second, customTitle: "  Launch notes  "))
        XCTAssertTrue(fixture.store.setSessionPinned(id: third, isPinned: true))
        XCTAssertTrue(fixture.store.setSessionPinned(id: first, isPinned: true))
        XCTAssertEqual(fixture.store.sessions.map(\.id), [first, third, second])
        XCTAssertEqual(fixture.store.sessions.map(\.isPinned), [true, true, false])
        XCTAssertEqual(fixture.store.sessions.last?.customTitle, "Launch notes")
        XCTAssertEqual(fixture.store.drafts.map(\.id), [firstMessage, thirdMessage, secondMessage])

        fixture.store.save()
        let restored = SourceDraftStore(
            database: fixture.database,
            legacyFileURL: fixture.directory.appending(path: "missing.json")
        )
        XCTAssertEqual(restored.sessions.map(\.id), [first, third, second])
        XCTAssertEqual(restored.sessions.last?.customTitle, "Launch notes")

        XCTAssertTrue(restored.setSessionPinned(id: third, isPinned: false))
        XCTAssertEqual(restored.sessions.map(\.id), [first, third, second])
        restored.selectSession(id: first)
        XCTAssertEqual(restored.selectedDraftID, firstMessage)
        restored.selectSession(id: second)
        XCTAssertEqual(restored.selectedDraftID, secondMessage)
    }

    func testArchivedMessageHistoryUsesMessageContentInsteadOfSessionTitle() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let id = try XCTUnwrap(fixture.store.selectedDraftID)

        fixture.store.updateSelectedDraftText("A detailed release checklist")
        XCTAssertTrue(fixture.store.renameSession(id: try XCTUnwrap(fixture.store.selectedSessionID), customTitle: "Release plan"))
        XCTAssertTrue(fixture.store.archiveDraft(id: id, learn: false, retainedMemoryCount: 100))

        let history = try fixture.store.loadHistory()
        XCTAssertEqual(history.first?.title, "A detailed release checklist")
        XCTAssertEqual(history.first?.text, "A detailed release checklist")
    }

    func testSessionTitleDerivesFromFirstMessageAndStaysCompact() throws {
        var collection = SourceDraftCollection.default
        collection.createSession()
        let sessionID = try XCTUnwrap(collection.selectedSessionID)
        let longTitle = "  A   deliberately long session title that should remain compact in navigation  "
        collection.updateSelectedDraftText("\n\(longTitle)\nMore detail")
        _ = collection.createDraft()
        collection.updateSelectedDraftText("A later message must not replace the session topic")

        let title = collection.title(forSession: sessionID)
        XCTAssertEqual(title, "A deliberately long session tit…")
        XCTAssertLessThanOrEqual(title.count, DraftSession.maximumCustomTitleLength)
    }

    func testArchivingSessionArchivesEveryNonemptyMessageAtomically() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let sessionID = try XCTUnwrap(fixture.store.selectedSessionID)
        fixture.store.updateSelectedDraftText("First session message")
        XCTAssertTrue(fixture.store.createDraft())
        fixture.store.updateSelectedDraftText("Second session message")
        XCTAssertTrue(fixture.store.createDraft(), "An empty Message should leave with the archived Session")
        XCTAssertTrue(fixture.store.createSession())
        let remainingSessionID = try XCTUnwrap(fixture.store.selectedSessionID)
        fixture.store.updateSelectedDraftText("Other session")

        XCTAssertTrue(fixture.store.archiveSession(id: sessionID, learn: false, retainedMemoryCount: 100))
        XCTAssertEqual(fixture.store.sessions.map(\.id), [remainingSessionID])
        XCTAssertEqual(Set(try fixture.store.loadHistory().map(\.text)), [
            "First session message",
            "Second session message",
        ])
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection()?.selectedDraft?.text, "Other session")
    }

    func testUnrenamedHistoryDerivesACompactTitleFromDraftContent() {
        let longFirstLine = String(repeating: "A", count: 80)
        let titledEntry = DraftHistoryEntry(draft: SourceDraft(text: "\n  \(longFirstLine)  \nIgnored"))
        let untitledEntry = DraftHistoryEntry(draft: SourceDraft(text: " \n "))

        XCTAssertEqual(titledEntry.title.count, SourceDraft.maximumCustomTitleLength)
        XCTAssertTrue(titledEntry.title.hasSuffix("…"))
        XCTAssertEqual(untitledEntry.title, "Untitled draft")
    }

    func testArchiveFlushesLatestTextAndDoesNotReappearAfterDebounce() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let id = try XCTUnwrap(fixture.store.selectedDraftID)
        fixture.store.updateSelectedDraftText("最新正文 DraftBuffer")
        XCTAssertTrue(fixture.store.archiveDraft(id: id, learn: true, retainedMemoryCount: 2_000))
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(try fixture.database.loadDraftHistory().map(\.text), ["最新正文 DraftBuffer"])
        XCTAssertFalse(try XCTUnwrap(fixture.database.loadSourceDraftCollection()).drafts.contains { $0.id == id })
        fixture.memory.reload()
        XCTAssertEqual(fixture.memory.relevantTexts(for: "DraftBuffer"), ["最新正文 DraftBuffer"])
        XCTAssertTrue(fixture.memory.relevantExamples(for: "DraftBuffer").isEmpty)
        XCTAssertEqual(fixture.memory.loadRecords().first?.scene, .editorMessageArchived)

        fixture.memory.clear()
        XCTAssertEqual(try fixture.store.loadHistory().count, 1)
        let reloaded = SourceDraftStore(database: fixture.database, legacyFileURL: fixture.directory.appending(path: "missing.json"))
        XCTAssertEqual(try reloaded.loadHistory().count, 1)
        XCTAssertTrue(WritingMemoryStore(database: fixture.database).loadRecords().isEmpty)
    }

    func testArchiveRollsBackHistoryMemoryAndWorkspaceOnSaveFailure() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let id = try XCTUnwrap(fixture.store.selectedDraftID)
        fixture.store.updateSelectedDraftText("Keep the unsaved draft")
        try fixture.execute("""
            CREATE TRIGGER fail_workspace BEFORE UPDATE ON app_state
            WHEN NEW.key = 'source-drafts'
            BEGIN SELECT RAISE(ABORT, 'simulated disk write failure'); END;
            """)
        XCTAssertFalse(fixture.store.archiveDraft(id: id, learn: true, retainedMemoryCount: 2_000))
        XCTAssertEqual(fixture.store.selectedDraftID, id)
        XCTAssertEqual(fixture.store.selectedDraft?.text, "Keep the unsaved draft")
        XCTAssertNotNil(fixture.store.lastError)
        XCTAssertTrue(try fixture.store.loadHistory().isEmpty)
        XCTAssertTrue(try fixture.database.loadWritingMemoryRecords(limit: 100).isEmpty)
        try fixture.execute("DROP TRIGGER fail_workspace;")
        XCTAssertTrue(fixture.store.archiveDraft(id: id, learn: true, retainedMemoryCount: 2_000))
        XCTAssertEqual(try fixture.store.loadHistory().count, 1)
    }

    func testHistoryPaginationAndPausedLearning() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        for index in 0..<53 {
            if fixture.store.selectedDraftID == nil { XCTAssertTrue(fixture.store.createDraft()) }
            fixture.store.updateSelectedDraftText("History entry \(index)")
            XCTAssertTrue(fixture.store.archiveDraft(id: try XCTUnwrap(fixture.store.selectedDraftID), learn: false, retainedMemoryCount: 2_000))
        }
        let first = try fixture.store.loadHistory()
        let second = try fixture.store.loadHistory(offset: first.count)
        XCTAssertEqual(first.count, 50)
        XCTAssertEqual(second.count, 3)
        XCTAssertEqual(Set((first + second).map(\.id)).count, 53)
        XCTAssertTrue(fixture.memory.loadRecords().isEmpty)
        XCTAssertTrue(try fixture.database.loadWritingMemoryRecords(limit: 100).isEmpty)
    }

    func testLegacyDraftsSurviveAndCorruptWorkspaceIsNotOverwritten() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let drafts = ["", "Visible", "", "Hidden"].map {
            SourceDraft(text: $0, createdAt: now, updatedAt: now)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(
            SourceDraftCollection(selectedDraftID: drafts[0].id, drafts: drafts)
        )) as? [String: Any])
        payload["version"] = 1
        payload["sessions"] = nil
        let data = try JSONSerialization.data(withJSONObject: payload)
        let hex = data.map { String(format: "%02x", $0) }.joined()
        try fixture.execute("UPDATE app_state SET payload = X'\(hex)' WHERE key = 'source-drafts';")
        let migrated = SourceDraftStore(database: fixture.database, legacyFileURL: fixture.directory.appending(path: "missing"))
        XCTAssertEqual(migrated.drafts.map(\.text), ["", "Visible", "Hidden"])
        XCTAssertEqual(migrated.sessions.map(\.id), migrated.drafts.map(\.sessionID))
        XCTAssertTrue(try migrated.loadHistory().isEmpty)

        try fixture.execute("UPDATE app_state SET payload = X'00' WHERE key = 'source-drafts';")
        let corrupt = SourceDraftStore(database: fixture.database, legacyFileURL: fixture.directory.appending(path: "missing"))
        XCTAssertNotNil(corrupt.lastError)
        corrupt.updateSelectedDraftText("Must not replace corrupt original")
        corrupt.save()
        XCTAssertFalse(corrupt.createDraft())
        XCTAssertThrowsError(try fixture.database.loadSourceDraftCollection())
    }

    func testArchivingLastBlankDraftPersistsEmptySessionWithoutHistory() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let sessionID = try XCTUnwrap(fixture.store.selectedSessionID)
        fixture.store.updateSelectedDraftText("Previously saved text")
        fixture.store.save()
        fixture.store.updateSelectedDraftText("")
        XCTAssertTrue(fixture.store.archiveDraft(id: try XCTUnwrap(fixture.store.selectedDraftID),
            learn: true, retainedMemoryCount: 100))
        try await Task.sleep(for: .milliseconds(350))
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertTrue(saved.drafts.isEmpty)
        XCTAssertEqual(saved.sessions.map(\.id), [sessionID])
        XCTAssertNil(saved.selectedDraftID)
        XCTAssertNil(saved.sessions[0].selectedDraftID)
        XCTAssertTrue(try fixture.store.loadHistory().isEmpty)
    }

    func testEmptyDraftAndNonselectedArchive() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let first = try XCTUnwrap(fixture.store.selectedDraftID)
        XCTAssertTrue(fixture.store.createDraft())
        let second = try XCTUnwrap(fixture.store.selectedDraftID)
        XCTAssertTrue(fixture.store.archiveDraft(id: first, learn: true, retainedMemoryCount: 100))
        XCTAssertEqual(fixture.store.selectedDraftID, second)
        XCTAssertTrue(try fixture.store.loadHistory().isEmpty)
        XCTAssertTrue(fixture.store.archiveDraft(id: second, learn: true, retainedMemoryCount: 100))
        XCTAssertNil(fixture.store.selectedDraftID)
        XCTAssertTrue(fixture.store.drafts.isEmpty)
        XCTAssertNil(fixture.store.lastError)
    }

    @MainActor
    private final class Fixture {
        let directory: URL
        let database: LocalDatabase
        let store: SourceDraftStore
        let memory: WritingMemoryStore

        init() throws {
            directory = FileManager.default.temporaryDirectory.appending(path: "draft-lifecycle-\(UUID())")
            database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
            store = SourceDraftStore(database: database, legacyFileURL: directory.appending(path: "missing.json"))
            XCTAssertTrue(store.createSession())
            _ = try XCTUnwrap(store.selectedDraftID)
            memory = WritingMemoryStore(database: database)
        }

        func execute(_ sql: String) throws {
            var connection: OpaquePointer?
            XCTAssertEqual(sqlite3_open(directory.appending(path: "state.sqlite").path, &connection), SQLITE_OK)
            defer { sqlite3_close(connection) }
            let status = sqlite3_exec(connection, sql, nil, nil, nil)
            guard status == SQLITE_OK else {
                throw NSError(domain: "DraftTestSQLite", code: Int(status))
            }
        }

        func failWorkspaceWrites() throws {
            try execute("""
                CREATE TRIGGER fail_workspace BEFORE UPDATE ON app_state
                WHEN NEW.key = 'source-drafts'
                BEGIN SELECT RAISE(ABORT, 'simulated disk write failure'); END;
                """)
        }

        func makeEditor(translationEngine: any TranslationEngine = UnavailableProviderEngine()) -> EditorViewModel {
            let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
            return EditorViewModel(configStore: config, sourceDraftStore: store,
                polishEngine: UnavailableProviderEngine(),
                translationEngine: translationEngine, clipboardWriter: { _ in })
        }

        func cleanup() {
            // Cancel pending store writes before removing this test-only directory.
            store.save()
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

private actor LifecycleTranslationEngine: TranslationEngine {
    private var request: TranslationRequest?
    private var continuation: CheckedContinuation<TranslationResult, Error>?

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        self.request = request
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func waitForRequest() async throws {
        for _ in 0..<200 {
            if continuation != nil { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw PolishGenerationError.timedOut
    }

    func finish(text: String) {
        guard let request else { return }
        continuation?.resume(returning: TranslationResult(requestID: request.requestID,
            candidates: [TranslationCandidate(kind: .idiomatic, text: text)]))
        continuation = nil
    }
}
