import AppKit
import SQLite3
import SwiftUI
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class EmptyWorkspaceTests: XCTestCase {
    func testFreshStoreAndReloadKeepAnActuallyEmptyWorkspace() throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        assertEmptyWorkspace(fixture.editor)
        XCTAssertTrue(fixture.store.sessions.isEmpty)
        XCTAssertTrue(fixture.store.drafts.isEmpty)
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertTrue(saved.sessions.isEmpty)
        XCTAssertTrue(saved.drafts.isEmpty)
        XCTAssertNil(saved.selectedSessionID)
        XCTAssertNil(saved.selectedDraftID)

        fixture.editor.reloadDraftHistory()
        fixture.editor.loadMoreDraftHistory()
        let reloaded = SourceDraftStore(database: fixture.database,
            legacyFileURL: fixture.directory.appending(path: "missing.json"))
        XCTAssertEqual(reloaded.collection, saved)
        assertEmptyWorkspace(fixture.editor)
    }

    func testHeadlessDefaultIsEmptyAndExplicitFixtureCollectionIsRespected() throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        let config = ConfigStore(fileURL: fixture.directory.appending(path: "headless-config.json"))
        let headless = EditorViewModel(configStore: config, polishEngine: fixture.engine,
            translationEngine: fixture.engine, clipboardWriter: { _ in })
        assertEmptyWorkspace(headless)

        var collection = SourceDraftCollection.default
        collection.createSession()
        collection.updateSelectedDraftText("Explicit fixture text")
        let seeded = EditorViewModel(configStore: config, initialDraftCollection: collection,
            polishEngine: fixture.engine,
            translationEngine: fixture.engine, clipboardWriter: { _ in })
        XCTAssertEqual(seeded.selectedSourceDraftID, collection.selectedDraftID)
        XCTAssertEqual(seeded.inputText, "Explicit fixture text")
        XCTAssertEqual(seeded.sourceDrafts, collection.drafts)
    }

    func testNewMessageCommandCreatesTheFirstSessionAndMessageOnlyWhenInvoked() throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        assertEmptyWorkspace(fixture.editor)
        XCTAssertTrue(fixture.editor.canCreateSourceDraft)
        // The main window's New draft control and configured new-message shortcut share this action.
        fixture.editor.createSourceDraft()
        let first = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        let session = try XCTUnwrap(fixture.editor.selectedSourceSessionID)
        XCTAssertEqual(fixture.editor.sourceSessions.map(\.id), [session])
        XCTAssertEqual(fixture.editor.sourceDrafts.map(\.id), [first])
        XCTAssertEqual(fixture.editor.inputText, "")
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(saved.selectedDraftID, first)
        XCTAssertEqual(saved.selectedSessionID, session)
        XCTAssertEqual(saved.drafts.count, 1)
        XCTAssertEqual(fixture.usage.statistics.dailyActivity.reduce(0) { $0 + $1.sessionsCreated }, 1)
        XCTAssertEqual(fixture.usage.statistics.dailyActivity.reduce(0) { $0 + $1.messagesCreated }, 1)

        fixture.editor.createSourceDraft()
        let second = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(fixture.editor.sourceSessions.map(\.id), [session])
        XCTAssertEqual(fixture.editor.sourceDrafts.map(\.id), [first, second])
        XCTAssertEqual(fixture.usage.statistics.dailyActivity.reduce(0) { $0 + $1.sessionsCreated }, 1)
        XCTAssertEqual(fixture.usage.statistics.dailyActivity.reduce(0) { $0 + $1.messagesCreated }, 2)
    }

    func testArchivingLastBlankMessageLeavesItsSessionEmptyAndReloadDoesNotRefillIt() throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        XCTAssertTrue(fixture.editor.createSourceSession(customTitle: "Keep this session"))
        let session = try XCTUnwrap(fixture.editor.selectedSourceSessionID)
        let draft = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        XCTAssertTrue(fixture.editor.canArchiveSourceDraft(draft))
        fixture.editor.archiveSourceDraft(draft)
        XCTAssertEqual(fixture.editor.sourceSessions.map(\.id), [session])
        XCTAssertEqual(fixture.editor.selectedSourceSessionID, session)
        XCTAssertNil(fixture.editor.selectedSourceDraftID)
        XCTAssertNil(fixture.editor.sourceSessions[0].selectedDraftID)
        XCTAssertTrue(fixture.editor.sourceDrafts.isEmpty)
        XCTAssertEqual(fixture.editor.inputText, "")
        XCTAssertTrue(try fixture.store.loadHistory().isEmpty)
        let reloaded = SourceDraftStore(database: fixture.database,
            legacyFileURL: fixture.directory.appending(path: "missing.json"))
        XCTAssertEqual(reloaded.sessions.map(\.id), [session])
        XCTAssertTrue(reloaded.drafts.isEmpty)
        XCTAssertNil(reloaded.selectedDraftID)

        fixture.editor.createSourceDraft()
        XCTAssertEqual(fixture.editor.selectedSourceSessionID, session)
        XCTAssertNotEqual(try XCTUnwrap(fixture.editor.selectedSourceDraftID), draft)
        XCTAssertEqual(fixture.editor.sourceDrafts.count, 1)
    }

    func testArchivingLastSessionPreservesContentHistoryAndLeavesZeroSessions() throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        XCTAssertTrue(fixture.editor.createSourceSession(customTitle: "Release plan"))
        let session = try XCTUnwrap(fixture.editor.selectedSourceSessionID)
        fixture.editor.inputText = "Release plan that must remain in history"
        fixture.editor.createSourceDraft()
        XCTAssertTrue(fixture.editor.canArchiveSourceSession(session))
        fixture.editor.archiveSourceSession(session)
        assertEmptyWorkspace(fixture.editor)
        XCTAssertEqual(try fixture.store.loadHistory().map(\.text), ["Release plan that must remain in history"])
        let reloaded = SourceDraftStore(database: fixture.database,
            legacyFileURL: fixture.directory.appending(path: "missing.json"))
        XCTAssertTrue(reloaded.sessions.isEmpty)
        XCTAssertTrue(reloaded.drafts.isEmpty)
        XCTAssertNil(reloaded.selectedSessionID)
        XCTAssertNil(reloaded.selectedDraftID)
    }

    func testArchivingLastBlankSessionIsAllowedAndCreatesNoHistory() throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        fixture.editor.createSourceDraft()
        let session = try XCTUnwrap(fixture.editor.selectedSourceSessionID)
        XCTAssertTrue(fixture.editor.canArchiveSourceSession(session))
        fixture.editor.archiveSourceSession(session)
        assertEmptyWorkspace(fixture.editor)
        XCTAssertTrue(try fixture.store.loadHistory().isEmpty)
    }

    func testFailedFirstCreationLeavesNoInMemoryOrPersistedPlaceholders() throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        let saved = try fixture.database.loadSourceDraftCollection()
        try fixture.failWorkspaceWrites()
        fixture.editor.createSourceDraft()
        assertEmptyWorkspace(fixture.editor)
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection(), saved)
        XCTAssertNotNil(fixture.editor.draftStorageError)
        XCTAssertFalse(fixture.editor.createSourceSession(customTitle: "Cannot save yet"))
        assertEmptyWorkspace(fixture.editor)
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection(), saved)
        XCTAssertTrue(try fixture.store.loadHistory().isEmpty)
    }

    func testFailedLastSessionArchiveKeepsWorkspaceAndHistoryUnchanged() throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        fixture.editor.createSourceDraft()
        let draft = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        let session = try XCTUnwrap(fixture.editor.selectedSourceSessionID)
        fixture.editor.inputText = "Text that cannot be archived yet"
        fixture.store.save()
        let saved = try fixture.database.loadSourceDraftCollection()
        try fixture.failWorkspaceWrites()
        fixture.editor.archiveSourceSession(session)
        XCTAssertEqual(fixture.editor.sourceSessions.map(\.id), [session])
        XCTAssertEqual(fixture.editor.sourceDrafts.map(\.id), [draft])
        XCTAssertEqual(fixture.editor.selectedSourceSessionID, session)
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, draft)
        XCTAssertEqual(fixture.editor.inputText, "Text that cannot be archived yet")
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection(), saved)
        XCTAssertTrue(try fixture.store.loadHistory().isEmpty)
        XCTAssertTrue(try fixture.database.loadWritingMemoryRecords(limit: 100).isEmpty)
        XCTAssertNotNil(fixture.editor.draftStorageError)
    }

    func testLatePolishAndTranslationCannotRecreateAnArchivedWorkspace() async throws {
        for isPolish in [true, false] {
            let fixture = EmptyWorkspaceFixture()
            defer { fixture.cleanup() }
            fixture.editor.createSourceDraft()
            let session = try XCTUnwrap(fixture.editor.selectedSourceSessionID)
            fixture.editor.inputText = "Original message awaiting a result"
            if isPolish { fixture.editor.polishInput() } else { fixture.editor.translate() }
            try await fixture.engine.waitForRequest()
            fixture.editor.archiveSourceSession(session)
            assertEmptyWorkspace(fixture.editor)
            await fixture.engine.finish("A late result must not return")
            try await Task.sleep(for: .milliseconds(50))
            assertEmptyWorkspace(fixture.editor)
            XCTAssertFalse(fixture.editor.isPolishingInput)
            XCTAssertFalse(fixture.editor.isLoading)
            XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
            XCTAssertEqual(fixture.editor.outputText, "")
            let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
            XCTAssertTrue(saved.sessions.isEmpty)
            XCTAssertTrue(saved.drafts.isEmpty)
            XCTAssertEqual(try fixture.store.loadHistory().map(\.text), ["Original message awaiting a result"])
        }
    }

    func testEmptyWorkspaceRejectsStaleTextAndAIWithoutCallingNativeHooks() async throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        fixture.editor.commitDraftEditing = { XCTFail("No selected editor exists to commit"); return false }
        fixture.editor.inputText = "Stale native source callback"
        fixture.editor.outputText = "Stale native translation callback"
        fixture.editor.polishInput()
        fixture.editor.translate()
        fixture.editor.copyDraft()
        fixture.editor.clearInput()
        try await Task.sleep(for: .milliseconds(20))
        assertEmptyWorkspace(fixture.editor)
        XCTAssertEqual(fixture.editor.outputText, "")
        XCTAssertFalse(fixture.editor.isPolishingInput)
        XCTAssertFalse(fixture.editor.isLoading)
        let count = await fixture.engine.requestCount
        XCTAssertEqual(count, 0)
    }

    func testExplicitFirstCreationDoesNotCommitAnAbsentEditor() throws {
        for createsNamedSession in [false, true] {
            let fixture = EmptyWorkspaceFixture()
            defer { fixture.cleanup() }
            fixture.editor.commitDraftEditing = { XCTFail("An empty workspace has no editor to commit"); return false }
            if createsNamedSession {
                XCTAssertTrue(fixture.editor.createSourceSession(customTitle: "First session"))
            } else {
                fixture.editor.createSourceDraft()
            }
            XCTAssertEqual(fixture.editor.sourceSessions.count, 1)
            XCTAssertEqual(fixture.editor.sourceDrafts.count, 1)
            _ = try XCTUnwrap(fixture.editor.selectedSourceSessionID)
            _ = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        }
    }

    func testSelectingAnEmptySessionPreservesItsIdentityUntilExplicitNewMessage() throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        fixture.editor.createSourceDraft()
        let emptySession = try XCTUnwrap(fixture.editor.selectedSourceSessionID)
        fixture.editor.archiveSourceDraft(try XCTUnwrap(fixture.editor.selectedSourceDraftID))
        XCTAssertTrue(fixture.editor.createSourceSession(customTitle: "Another session"))
        let secondSession = try XCTUnwrap(fixture.editor.selectedSourceSessionID)
        let secondDraft = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        fixture.editor.inputText = "Other session's content"
        fixture.editor.selectSourceSession(emptySession)
        XCTAssertEqual(fixture.editor.selectedSourceSessionID, emptySession)
        XCTAssertNil(fixture.editor.selectedSourceDraftID)
        XCTAssertEqual(fixture.editor.inputText, "")
        XCTAssertEqual(fixture.editor.sourceDrafts.map(\.id), [secondDraft])
        XCTAssertEqual(fixture.editor.sourceDrafts[0].sessionID, secondSession)
        fixture.editor.createSourceDraft()
        XCTAssertEqual(fixture.editor.selectedSourceSessionID, emptySession)
        let newDraft = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        XCTAssertNotEqual(newDraft, secondDraft)
        XCTAssertEqual(fixture.editor.sourceDrafts.first(where: { $0.id == secondDraft })?.text,
            "Other session's content")
        XCTAssertEqual(fixture.editor.sourceSessions.count, 2)
    }

    func testMainPanelRendersEmptyInitiallyAndAfterArchivingItsLastSession() async throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()
        assertEmptyWorkspace(fixture.editor)
        XCTAssertTrue(nativeEditors(in: host).isEmpty)
        XCTAssertGreaterThan(host.fittingSize.width, 0)
        try writeSnapshot(host, name: "workspace-empty-first-launch")

        fixture.editor.createSourceDraft()
        fixture.editor.inputText = "A temporary test message to archive"
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(nativeEditors(in: host).count, 1)
        let session = try XCTUnwrap(fixture.editor.selectedSourceSessionID)
        fixture.editor.archiveSourceSession(session)
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()
        assertEmptyWorkspace(fixture.editor)
        XCTAssertTrue(nativeEditors(in: host).isEmpty)
        XCTAssertEqual(try fixture.store.loadHistory().map(\.text), ["A temporary test message to archive"])
        try writeSnapshot(host, name: "workspace-empty-after-archive")
    }

    func testRecreatedEditorRestoresNativeUndoHooksAndRejectsArchivedCoordinatorEvents() async throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        fixture.editor.createSourceDraft()
        fixture.editor.inputText = "The message that will be archived"
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()
        let oldSource = try XCTUnwrap(nativeEditors(in: host).first)
        let oldDocument = try XCTUnwrap(draftDocument(containing: oldSource))
        let oldCoordinator = try XCTUnwrap(oldSource.delegate as? DraftDocumentEditor.Coordinator)
        fixture.editor.archiveSourceSession(try XCTUnwrap(fixture.editor.selectedSourceSessionID))
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()
        assertEmptyWorkspace(fixture.editor)
        XCTAssertNil(fixture.editor.applyPolishedText)
        XCTAssertNil(fixture.editor.undoPolishedText)
        XCTAssertNil(fixture.editor.isSourceEditorReady)

        fixture.editor.createSourceDraft()
        fixture.editor.inputText = "New writing after archival"
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()
        let source = try XCTUnwrap(nativeEditors(in: host).first)
        let draftID = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        XCTAssertFalse(source === oldSource)
        XCTAssertNotNil(fixture.editor.commitDraftEditing)
        XCTAssertNotNil(fixture.editor.applyPolishedText)
        XCTAssertNotNil(fixture.editor.undoPolishedText)
        XCTAssertTrue(fixture.editor.isSourceEditorReady?(draftID) == true)
        window.makeFirstResponder(source)

        // Hold the old native hierarchy alive to simulate a queued delegate notification
        // after its message has left the workspace and a new editor has mounted.
        withExtendedLifetime(oldDocument) {
            oldSource.string = "A stale editor must not write into the new message"
            oldCoordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: oldSource))
            oldCoordinator.updateInlineState()
        }
        XCTAssertEqual(fixture.editor.inputText, "New writing after archival")
        XCTAssertEqual(fixture.editor.outputText, "")
        XCTAssertEqual(source.string, "New writing after archival")

        fixture.editor.polishInput()
        try await fixture.engine.waitForRequest()
        await fixture.engine.finish("Polished new writing.")
        for _ in 0..<200 where fixture.editor.isPolishingInput {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(fixture.editor.isPolishingInput)
        XCTAssertEqual(fixture.editor.inputText, "Polished new writing.")
        XCTAssertEqual(source.string, "Polished new writing.")
        XCTAssertEqual(source.undoManager?.undoActionName, "Polish")
        XCTAssertTrue(window.firstResponder === source)
        source.undoManager?.undo()
        XCTAssertEqual(fixture.editor.inputText, "New writing after archival")
        XCTAssertEqual(source.string, "New writing after archival")
    }

    func testCoalescedArchiveAndCreationReinstallHooksInTheSameNativeCoordinator() async throws {
        let fixture = EmptyWorkspaceFixture()
        defer { fixture.cleanup() }
        fixture.editor.createSourceDraft()
        fixture.editor.inputText = "The original native editor"
        let state = DraftDocumentState()
        let host = NSHostingView(rootView: DraftDocumentEditor(viewModel: fixture.editor,
            isSourceFocused: .constant(true), sourcePlaceholder: "Type", documentState: state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(50))
        let original = state.sections(for: try XCTUnwrap(fixture.editor.selectedSourceDraftID)).sourceEditor
        let document = try XCTUnwrap(draftDocument(containing: original))
        let coordinator = try XCTUnwrap(original.delegate as? DraftDocumentEditor.Coordinator)

        // Keep both mutations on one main-loop turn: SwiftUI should update the existing
        // representable directly to the new draft without mounting an intervening empty view.
        fixture.editor.archiveSourceSession(try XCTUnwrap(fixture.editor.selectedSourceSessionID))
        XCTAssertNil(fixture.editor.applyPolishedText)
        fixture.editor.createSourceDraft()
        fixture.editor.inputText = "A new draft in the reused native view"
        let draftID = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        let source = state.sections(for: draftID).sourceEditor
        XCTAssertTrue(draftDocument(containing: source) === document)
        XCTAssertTrue(source.delegate === coordinator)
        XCTAssertFalse(source === original)
        XCTAssertTrue(fixture.editor.isSourceEditorReady?(draftID) == true)
        XCTAssertNotNil(fixture.editor.applyPolishedText)
        XCTAssertNotNil(fixture.editor.undoPolishedText)
        window.makeFirstResponder(source)

        fixture.editor.polishInput()
        try await fixture.engine.waitForRequest()
        await fixture.engine.finish("A polished draft in the reused view.")
        for _ in 0..<200 where fixture.editor.isPolishingInput {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(source.string, "A polished draft in the reused view.")
        XCTAssertEqual(source.undoManager?.undoActionName, "Polish")
        source.undoManager?.undo()
        XCTAssertEqual(fixture.editor.inputText, "A new draft in the reused native view")
        XCTAssertEqual(source.string, "A new draft in the reused native view")
    }

    private func nativeEditors(in view: NSView) -> [DocumentSectionTextView] {
        guard !view.isHidden else { return [] }
        return (view as? DocumentSectionTextView).map { [$0] }
            ?? view.subviews.flatMap { nativeEditors(in: $0) }
    }

    private func writeSnapshot(_ host: NSView, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"] else { return }
        let folder = URL(filePath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: folder.appending(path: name + ".png"))
    }

    private func assertEmptyWorkspace(_ editor: EditorViewModel,
                                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(editor.sourceSessions.isEmpty, file: file, line: line)
        XCTAssertTrue(editor.sourceDrafts.isEmpty, file: file, line: line)
        XCTAssertNil(editor.selectedSourceSessionID, file: file, line: line)
        XCTAssertNil(editor.selectedSourceDraftID, file: file, line: line)
        XCTAssertEqual(editor.inputText, "", file: file, line: line)
    }
}

@MainActor
private final class EmptyWorkspaceFixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: "empty-workspace-\(UUID())")
    let database: LocalDatabase
    let store: SourceDraftStore
    let engine = EmptyWorkspaceEngine()
    let usage: UsageStatisticsStore
    let editor: EditorViewModel

    init() {
        database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
        store = SourceDraftStore(database: database, legacyFileURL: directory.appending(path: "missing.json"))
        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        usage = UsageStatisticsStore(database: database, legacyFileURL: directory.appending(path: "no-usage.json"))
        editor = EditorViewModel(configStore: config, sourceDraftStore: store,
            polishEngine: engine, translationEngine: engine,
            usageStatisticsStore: usage, clipboardWriter: { _ in })
    }

    func failWorkspaceWrites() throws {
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appending(path: "state.sqlite").path, &connection), SQLITE_OK)
        defer { sqlite3_close(connection) }
        let status = sqlite3_exec(connection, """
            CREATE TRIGGER fail_workspace BEFORE UPDATE ON app_state
            WHEN NEW.key = 'source-drafts'
            BEGIN SELECT RAISE(ABORT, 'simulated disk write failure'); END;
            """, nil, nil, nil)
        guard status == SQLITE_OK else { throw NSError(domain: "EmptyWorkspaceSQLite", code: Int(status)) }
    }

    func cleanup() {
        store.save()
        try? FileManager.default.removeItem(at: directory)
    }
}

private actor EmptyWorkspaceEngine: WritingEngine, TranslationEngine {
    private(set) var requestCount = 0
    private var polish: (WritingEditRequest, CheckedContinuation<WritingEditResult, Error>)?
    private var translation: (TranslationRequest, CheckedContinuation<TranslationResult, Error>)?

    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        requestCount += 1
        return try await withCheckedThrowingContinuation { polish = (request, $0) }
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        requestCount += 1
        return try await withCheckedThrowingContinuation { translation = (request, $0) }
    }

    func waitForRequest() async throws {
        for _ in 0..<200 {
            if polish != nil || translation != nil { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw PolishGenerationError.timedOut
    }

    func finish(_ text: String) {
        if let (request, continuation) = polish {
            polish = nil
            continuation.resume(returning: WritingEditResult(requestID: request.requestID, text: text))
        }
        if let (request, continuation) = translation {
            translation = nil
            continuation.resume(returning: TranslationResult(requestID: request.requestID,
                candidates: [TranslationCandidate(kind: .idiomatic, text: text)]))
        }
    }

    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
