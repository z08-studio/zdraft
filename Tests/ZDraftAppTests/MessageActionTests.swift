import AppKit
import SQLite3
import SwiftUI
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class MessageActionTests: XCTestCase {
    func testMessageTitleRequiresHoverBeforeDragAndStillOpensWithOneClick() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let expansion = DraftExpansionState()
        let window = WorkspaceTestWindow(sessionEditor: fixture.editor, expansion: expansion)
        defer { window.close() }
        window.setContentSize(NSSize(width: 1000, height: 420))
        let title = try window.titleDragSource(for: fixture.targetID)
        let point = title.convert(NSPoint(x: title.bounds.midX, y: title.bounds.midY), to: nil)
        let hover = try window.mouseEvent(.mouseMoved, at: point)
        let fullHover = DraftReorderSourceView.hoverDelay + .milliseconds(100)
        XCTAssertLessThan(title.bounds.width, 230, "Blank space past a short title must not become a drag handle")

        title.mouseEntered(with: hover)
        XCTAssertFalse(title.isReadyToDrag)
        title.mouseExited(with: hover)
        try await Task.sleep(for: fullHover)
        XCTAssertFalse(title.isReadyToDrag, "Moving away must cancel the pending hover")

        title.mouseEntered(with: hover)
        NSApp.sendEvent(try window.mouseEvent(.leftMouseDown, at: point))
        try await Task.sleep(for: fullHover)
        XCTAssertFalse(title.isReadyToDrag, "Holding the mouse button down must not count as hovering")
        let moved = NSPoint(x: point.x + 10, y: point.y)
        NSApp.sendEvent(try window.mouseEvent(.leftMouseDragged, at: moved))
        NSApp.sendEvent(try window.mouseEvent(.leftMouseUp, at: moved))
        XCTAssertNil(title.reordering?.item)
        XCTAssertEqual(expansion.messageIDs, [fixture.activeID])
        XCTAssertEqual(fixture.editor.messagesInSelectedSession.map(\.id), [fixture.activeID, fixture.targetID])

        title.mouseEntered(with: hover)
        try await Task.sleep(for: fullHover)
        XCTAssertTrue(title.isReadyToDrag)
        try await window.click(at: point)
        XCTAssertTrue(expansion.messageIDs.contains(fixture.targetID))
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, fixture.targetID)
        XCTAssertNil(title.reordering?.item, "A stationary click on an armed title still toggles disclosure")
    }

    func testGeneralToDoSwitchMovesFlagsInTheOpenSessionAndPersists() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        let manualOrder = [fixture.activeID, fixture.targetID]
        let legacy = try JSONDecoder().decode(AppConfiguration.self, from: Data("{}".utf8))
        XCTAssertFalse(legacy.showToDosFirst)
        XCTAssertFalse(fixture.config.configuration.showToDosFirst)
        editor.setMessageToDo(fixture.targetID, isToDo: true)
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.id), manualOrder)
        let expansion = DraftExpansionState()
        let workspace = WorkspaceTestWindow(sessionEditor: editor, expansion: expansion)
        defer { workspace.close() }
        workspace.setContentSize(NSSize(width: 1000, height: 400))

        let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
                                styleMask: [.titled], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        let usage = UsageStatisticsStore(database: fixture.database,
                                         legacyFileURL: fixture.directory.appending(path: "no-usage.json"))
        let host = NSHostingView(rootView: SettingsView(configStore: fixture.config,
                                                       usageStatisticsStore: usage, editorViewModel: editor))
        settings.contentView = host
        settings.orderBack(nil)
        defer { settings.close() }
        func toDoSwitch(in view: NSView) -> NSSwitch? {
            if let control = view as? NSSwitch { return control }
            return view.subviews.lazy.compactMap { toDoSwitch(in: $0) }.first
        }
        func setToDosFirst(_ enabled: Bool) async throws {
            host.layoutSubtreeIfNeeded()
            let control = try XCTUnwrap(toDoSwitch(in: host))
            XCTAssertEqual(control.state, enabled ? .off : .on)
            control.performClick(nil)
            for _ in 0..<50 where fixture.config.configuration.showToDosFirst != enabled {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(fixture.config.configuration.showToDosFirst, enabled)
        }
        let configURL = fixture.directory.appending(path: "config.json")
        try await setToDosFirst(true)
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.id), manualOrder.reversed())
        let reopened = EditorViewModel(configStore: ConfigStore(fileURL: configURL),
            initialDraftCollection: try fixture.database.loadSourceDraftCollection(),
            polishEngine: fixture.engine, translationEngine: fixture.engine)
        XCTAssertEqual(reopened.messagesInSelectedSession.map(\.id), manualOrder.reversed())
        let list = try workspace.messageListFrame()
        let firstFlag = NSPoint(x: list.minX + MessageEditorLayout.horizontalMargin + 43,
                                y: list.maxY - MessageEditorLayout.messageSpacing - MessageEditorLayout.summaryHeight / 2)
        try await workspace.click(at: firstFlag)
        XCTAssertEqual(editor.toDoCount, 0, "The first visible flag must complete the previously second message")
        XCTAssertEqual(editor.selectedSourceDraftID, fixture.activeID)
        XCTAssertEqual(expansion.messageIDs, [fixture.activeID])
        editor.undoToDoChange()
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.id), manualOrder.reversed())
        try await setToDosFirst(false)
        XCTAssertFalse(ConfigStore(fileURL: configURL).configuration.showToDosFirst)
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.id), manualOrder)
        XCTAssertEqual(fixture.store.draftsInSelectedSession.map(\.id), manualOrder)
    }

    func testToDoGroupsPreserveManualSlotsAndUseVisibleNeighbors() throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        let session = try XCTUnwrap(editor.selectedSourceSessionID)
        let first = fixture.activeID, second = fixture.targetID
        editor.createSourceDraft()
        let third = try XCTUnwrap(editor.selectedSourceDraftID)
        editor.createSourceDraft()
        let fourth = try XCTUnwrap(editor.selectedSourceDraftID)
        editor.setMessageToDo(second, isToDo: true)
        editor.setMessageToDo(fourth, isToDo: true)
        XCTAssertTrue(editor.createSourceSession(customTitle: "Other session"))
        let elsewhere = try XCTUnwrap(editor.selectedSourceDraftID)
        editor.toggleSelectedDraftToDo()

        var preferences = fixture.config.configuration
        preferences.showToDosFirst = true
        XCTAssertTrue(fixture.config.save(preferences))
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.id), [elsewhere])
        editor.selectSourceSession(session)
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.id), [second, fourth, first, third])
        XCTAssertEqual(fixture.store.draftsInSelectedSession.map(\.id), [first, second, third, fourth])
        editor.selectPreviousSourceDraft()
        XCTAssertEqual(editor.selectedSourceDraftID, second)
        editor.selectPreviousSourceDraft()
        XCTAssertEqual(editor.selectedSourceDraftID, third)
        editor.selectNextSourceDraft()
        XCTAssertEqual(editor.selectedSourceDraftID, second)

        XCTAssertFalse(editor.moveSourceDraft(first, before: second))
        try fixture.failWorkspaceWrites()
        XCTAssertFalse(editor.moveSourceDraft(second, before: nil))
        preferences.showToDosFirst = false
        XCTAssertTrue(fixture.config.save(preferences))
        try fixture.allowWorkspaceWrites()
        editor.retryDraftSave()
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.id), [first, fourth, third, second])
        preferences.showToDosFirst = true
        XCTAssertTrue(fixture.config.save(preferences))
        XCTAssertTrue(editor.moveSourceDraft(third, before: first))
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.id), [fourth, second, third, first])
        XCTAssertEqual(fixture.store.draftsInSelectedSession.map(\.id), [third, fourth, first, second])
        XCTAssertTrue(editor.selectSourceDraft(fourth))
        editor.archiveSourceDraft(fourth)
        XCTAssertEqual(editor.selectedSourceDraftID, second)
        editor.undoArchiveDraft()
        let restored = try XCTUnwrap(editor.selectedSourceDraftID)
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.id), [restored, second, third, first])
        preferences.showToDosFirst = false
        XCTAssertTrue(fixture.config.save(preferences))
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.id), [third, restored, first, second])
    }

    func testToDosFindAndOpenOriginalMessagesAcrossSessionsThenCompleteUndoAndArchive() throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        let firstSession = try XCTUnwrap(editor.selectedSourceSessionID)
        editor.renameSourceSession(firstSession, customTitle: "Writing")
        editor.inputText = "First line\n检查 翻译"
        XCTAssertTrue(editor.createSourceSession(customTitle: "工作笔记"))
        let secondID = try XCTUnwrap(editor.selectedSourceDraftID)
        editor.inputText = "CAFÉ\n这里还有 翻译"
        editor.setMessageToDo(fixture.activeID, isToDo: true)
        editor.setMessageToDo(secondID, isToDo: true)
        let expectedOrder = [secondID, fixture.activeID]
        XCTAssertEqual(editor.toDoMessages(matching: "").map(\.id), expectedOrder)
        XCTAssertEqual(editor.toDoMessages(matching: "工作 ｃａｆｅ 翻译").map(\.id), [secondID])
        XCTAssertEqual(editor.toDoMessages(matching: "WRITING 翻译").map(\.id), [fixture.activeID])
        XCTAssertEqual(editor.selectedSourceDraftID, secondID)
        let originalMark = editor.toDoMessages(matching: "Writing").first?.markedAt
        editor.showToDos()
        XCTAssertTrue(editor.isShowingToDos)
        XCTAssertFalse(editor.openToDoMessage(fixture.targetID))
        XCTAssertTrue(editor.isShowingToDos)
        XCTAssertTrue(editor.openToDoMessage(fixture.activeID))
        XCTAssertFalse(editor.isShowingToDos)
        XCTAssertEqual(editor.selectedSourceSessionID, firstSession)
        XCTAssertEqual(editor.inputText, "First line\n检查 翻译")

        editor.showToDos()
        editor.setMessageToDo(fixture.activeID, isToDo: false)
        XCTAssertEqual(editor.toDoMessages(matching: "").map(\.id), [secondID])
        XCTAssertEqual(editor.sourceDrafts.count, 3)
        XCTAssertTrue(try fixture.store.loadHistory().isEmpty)
        editor.undoToDoChange()
        XCTAssertEqual(editor.toDoMessages(matching: "").map(\.id), expectedOrder)
        XCTAssertEqual(editor.toDoMessages(matching: "Writing").first?.markedAt, originalMark)
        editor.selectSourceSession(firstSession)
        XCTAssertFalse(editor.isShowingToDos, "Clicking the already selected session must reopen it")
        editor.archiveSourceDraft(fixture.activeID)
        editor.archiveSourceSession(try XCTUnwrap(editor.sourceDrafts.first { $0.id == secondID }?.sessionID))
        XCTAssertEqual(editor.toDoCount, 0)
        XCTAssertEqual(Set(try fixture.store.loadHistory().map(\.text)), ["First line\n检查 翻译", "CAFÉ\n这里还有 翻译"])
        XCTAssertFalse(editor.openToDoMessage(fixture.activeID))
    }

    func testLeadingFlagTogglesFoldedAndExpandedMessagesInPlace() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        editor.inputText = "核对 Dev 版的发布说明"
        XCTAssertTrue(editor.selectSourceDraft(fixture.targetID))
        editor.inputText = "检查消息折叠和展开时的显示效果"
        let expansion = DraftExpansionState()
        let window = WorkspaceTestWindow(sessionEditor: editor, expansion: expansion)
        defer { window.close() }
        window.setContentSize(NSSize(width: 1000, height: 400))
        XCTAssertEqual(editor.messagesInSelectedSession.first?.id, fixture.activeID)

        func firstHeaderPoint(inset: CGFloat) throws -> NSPoint {
            let list = try window.messageListFrame()
            return NSPoint(x: list.minX + MessageEditorLayout.horizontalMargin + inset,
                           y: list.maxY - MessageEditorLayout.messageSpacing - MessageEditorLayout.summaryHeight / 2)
        }
        let host = try XCTUnwrap(window.contentView)
        func clickFlag(expectingMarked: Bool) async throws {
            let selected = editor.selectedSourceDraftID
            let expanded = expansion.messageIDs
            let editing = editor.inputText
            window.displayIfNeeded()
            try await window.click(at: firstHeaderPoint(inset: 43))
            XCTAssertEqual(editor.toDoMessages(matching: "").map(\.id), expectingMarked ? [fixture.activeID] : [])
            XCTAssertEqual(editor.selectedSourceDraftID, selected)
            XCTAssertEqual(expansion.messageIDs, expanded)
            XCTAssertEqual(editor.inputText, editing)
        }

        XCTAssertEqual(expansion.messageIDs, [fixture.targetID])
        try writeSnapshot(host, name: "message-leading-todo")
        try await clickFlag(expectingMarked: true)
        editor.dismissToDoFeedback()
        window.displayIfNeeded()
        try writeSnapshot(host, name: "message-folded-todo")
        try await clickFlag(expectingMarked: false)
        window.setContentSize(NSSize(width: 720, height: 400))
        let title = try firstHeaderPoint(inset: 146)
        try await window.click(at: title)
        XCTAssertEqual(editor.selectedSourceDraftID, fixture.activeID)
        XCTAssertTrue(expansion.messageIDs.contains(fixture.activeID))
        try await Task.sleep(for: .milliseconds(220))
        window.displayIfNeeded()
        try writeSnapshot(host, name: "message-narrow-todo")
        try await clickFlag(expectingMarked: true)
        try await window.click(at: title)
        XCTAssertFalse(expansion.messageIDs.contains(fixture.activeID))
        try await Task.sleep(for: .milliseconds(220))
        try await clickFlag(expectingMarked: false)
    }

    func testToDoNavigationHonorsCompositionAndMetadataChangesDoNotSwitchEditors() throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        var commits = 0
        editor.commitDraftEditing = { commits += 1; return false }
        editor.setMessageToDo(fixture.targetID, isToDo: true)
        XCTAssertEqual(commits, 0)
        XCTAssertEqual(editor.selectedSourceDraftID, fixture.activeID)
        editor.showToDos()
        XCTAssertFalse(editor.isShowingToDos)
        editor.commitDraftEditing = { true }
        editor.showToDos()
        editor.commitDraftEditing = { false }
        XCTAssertFalse(editor.openToDoMessage(fixture.targetID))
        XCTAssertTrue(editor.isShowingToDos)
        XCTAssertEqual(editor.selectedSourceDraftID, fixture.activeID)
    }

    func testFailedToDoWritesKeepPreviousStateAndUndoCanBeRetried() throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        try fixture.failWorkspaceWrites()
        editor.setMessageToDo(fixture.targetID, isToDo: true)
        XCTAssertNotNil(editor.draftStorageError)
        XCTAssertNil(editor.lastToDoChange)
        XCTAssertEqual(editor.toDoCount, 0)
        try fixture.allowWorkspaceWrites()
        editor.retryDraftSave()
        let mark = try XCTUnwrap(editor.lastToDoChange)
        XCTAssertEqual(editor.toDoCount, 1)

        try fixture.failWorkspaceWrites()
        editor.undoToDoChange()
        XCTAssertNotNil(editor.draftStorageError)
        XCTAssertEqual(editor.lastToDoChange, mark)
        XCTAssertEqual(editor.toDoCount, 1)
        try fixture.allowWorkspaceWrites()
        editor.retryDraftSave()
        XCTAssertNil(editor.lastToDoChange)
        XCTAssertEqual(editor.toDoCount, 0)
        XCTAssertTrue(try XCTUnwrap(fixture.database.loadSourceDraftCollection()).drafts.allSatisfy { !$0.isToDo })
        editor.setMessageToDo(fixture.targetID, isToDo: true)
        editor.archiveSourceDraft(fixture.targetID)
        editor.undoToDoChange()
        XCTAssertNil(editor.lastToDoChange)
        XCTAssertEqual(editor.toDoCount, 0)
    }

    func testCheckingToDoSavesOnClickAndAllowsAnotherClickAfterAWriteFailure() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        editor.setMessageToDo(fixture.targetID, isToDo: true)
        let window = WorkspaceTestWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 340),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: MessageToDoList(viewModel: editor, query: .constant(""), open: { _ in }))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let checkbox = NSPoint(x: MessageEditorLayout.horizontalMargin + 27,
                               y: host.bounds.height - 51 - MessageEditorLayout.messageSpacing - 21)

        try fixture.failWorkspaceWrites()
        try await window.click(at: checkbox)
        XCTAssertNotNil(editor.draftStorageError)
        XCTAssertEqual(editor.toDoCount, 1)
        try await Task.sleep(for: .milliseconds(220))
        try fixture.allowWorkspaceWrites()
        try await window.click(at: checkbox)
        window.contentView = nil

        XCTAssertEqual(editor.toDoCount, 0)
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(saved.drafts.first { $0.id == fixture.targetID }?.isToDo, false)
    }

    func testFailedUndoCanRetryAfterFeedbackExpires() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        editor.feedbackDismissDelay = .milliseconds(30)
        editor.setMessageToDo(fixture.targetID, isToDo: true)
        try fixture.failWorkspaceWrites()
        editor.undoToDoChange()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(editor.lastToDoChange)
        try fixture.allowWorkspaceWrites()
        editor.retryDraftSave()
        XCTAssertEqual(editor.toDoCount, 0)

        let originalTexts = editor.messagesInSelectedSession.map(\.text)
        editor.archiveSourceDraft(fixture.targetID)
        try fixture.failWorkspaceWrites()
        editor.undoArchiveDraft()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(editor.lastArchivedDraftUndo)
        try fixture.allowWorkspaceWrites()
        editor.retryDraftSave()
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(saved.drafts.map(\.text), originalTexts)
        XCTAssertTrue(saved.drafts.allSatisfy { !$0.isToDo })
        XCTAssertEqual(saved.selectedDraftID, fixture.activeID)
        XCTAssertEqual(try fixture.store.loadHistory().count, 1)
    }

    func testArchiveCopyCommitsContentAndSelectionTogetherOnRetry() throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        let originalIDs = editor.messagesInSelectedSession.map(\.id)
        editor.presentSearch(.archiveHistory)
        try fixture.execute("""
            CREATE TRIGGER fail_workspace BEFORE UPDATE ON app_state
            WHEN NEW.key = 'source-drafts' AND instr(CAST(NEW.payload AS TEXT), 'Restored archive text') > 0
            BEGIN SELECT RAISE(ABORT, 'simulated archive body write failure'); END;
            """)
        XCTAssertNil(editor.createDraftFromSavedText("Restored archive text"))
        XCTAssertNotNil(editor.draftStorageError)
        XCTAssertEqual(editor.presentedSearch, .archiveHistory)
        XCTAssertEqual(editor.selectedSourceDraftID, fixture.activeID)
        let failed = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(failed.drafts.map(\.id), originalIDs)
        XCTAssertEqual(failed.selectedDraftID, fixture.activeID)

        try fixture.allowWorkspaceWrites()
        editor.retryDraftSave()
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(saved.drafts.count, originalIDs.count + 1)
        XCTAssertEqual(saved.drafts.filter { $0.text == "Restored archive text" }.map(\.id), [saved.selectedDraftID])
        XCTAssertEqual(editor.selectedSourceDraftID, saved.selectedDraftID)
        XCTAssertEqual(editor.inputText, "Restored archive text")
        XCTAssertNil(editor.presentedSearch)
    }

    func testQuickSwitcherKeepsSessionResultsOpenWhenSelectionCannotCommit() throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        let original = try XCTUnwrap(editor.selectedSourceSessionID)
        let newSession = try XCTUnwrap(editor.createInlineSession())
        let item = try XCTUnwrap(editor.quickSwitchItems(matching: "").first {
            if case .session(let id) = $0.kind { return id == original }
            return false
        })
        editor.presentSearch(.quickSwitcher)
        editor.commitDraftEditing = { false }
        editor.openQuickSwitchItem(item)
        XCTAssertEqual(editor.selectedSourceSessionID, newSession)
        XCTAssertEqual(editor.presentedSearch, .quickSwitcher)
        editor.commitDraftEditing = { true }
        editor.openQuickSwitchItem(item)
        XCTAssertEqual(editor.selectedSourceSessionID, original)
        XCTAssertNil(editor.presentedSearch)
    }

    func testArchiveDraftUndoRestoresContentToDoPositionAndReArchivesWithoutIDCollision() throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        editor.setMessageToDo(fixture.targetID, isToDo: true)
        let originalTarget = try XCTUnwrap(editor.sourceDrafts.first { $0.id == fixture.targetID })
        let originalOrder = editor.messagesInSelectedSession.map(\.text)

        editor.archiveSourceDraft(fixture.targetID)
        XCTAssertEqual(editor.messagesInSelectedSession.count, 1)
        XCTAssertNotNil(editor.lastArchivedDraftUndo)
        XCTAssertEqual(editor.archivedMessageCount, 1)
        XCTAssertEqual(try fixture.store.loadHistory().count, 1)

        editor.undoArchiveDraft()
        XCTAssertEqual(editor.archivedMessageCount, 1)
        XCTAssertNil(editor.lastArchivedDraftUndo)
        XCTAssertEqual(editor.messagesInSelectedSession.map(\.text), originalOrder)
        let restored = try XCTUnwrap(editor.messagesInSelectedSession.first { $0.text == originalTarget.text })
        XCTAssertNotEqual(restored.id, originalTarget.id)
        XCTAssertEqual(restored.toDoMarkedAt, originalTarget.toDoMarkedAt)
        XCTAssertEqual(editor.toDoCount, 1)

        // Archiving the restored message again must succeed without colliding in read-only history.
        editor.archiveSourceDraft(restored.id)
        XCTAssertEqual(editor.archivedMessageCount, 2)
        XCTAssertEqual(try fixture.store.loadHistory().count, 2)
    }

    func testWorkspaceFeedbackAutoDismissesAndPausesWhileHovered() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        editor.feedbackDismissDelay = .milliseconds(45)

        editor.setFeedbackHoverPaused(true)
        editor.setMessageToDo(fixture.activeID, isToDo: true)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNotNil(editor.lastToDoChange, "Hovered feedback must not auto-dismiss")

        editor.setFeedbackHoverPaused(false)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertNil(editor.lastToDoChange, "Feedback should auto-dismiss once hover ends")
    }

    func testQuickSwitcherInlineSessionAndArchiveRestoreCreateAndNavigateCleanly() throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        editor.setMessageToDo(fixture.targetID, isToDo: true)

        let inlineSessionID = try XCTUnwrap(editor.createInlineSession())
        XCTAssertEqual(editor.sessionRenameTarget, .sidebar(inlineSessionID))
        XCTAssertEqual(editor.selectedSourceSessionID, inlineSessionID)
        editor.renameSourceSession(inlineSessionID, customTitle: "Design Polish")
        editor.sessionRenameTarget = nil
        editor.inputText = "Compact blueprint layout"

        let results = editor.quickSwitchItems(matching: "improve")
        let targetItem = try XCTUnwrap(results.first {
            if case .toDo(let id) = $0.kind { return id == fixture.targetID }
            return false
        })
        let jumpedID = editor.openQuickSwitchItem(targetItem)
        XCTAssertEqual(jumpedID, fixture.targetID)
        XCTAssertEqual(editor.selectedSourceDraftID, fixture.targetID)
        XCTAssertEqual(editor.highlightedDraftID, fixture.targetID)

        editor.toggleToDos()
        XCTAssertTrue(editor.isShowingToDos)
        editor.toggleToDos()
        XCTAssertFalse(editor.isShowingToDos)

        let createdFromHistory = try XCTUnwrap(editor.createDraftFromSavedText("Restored archived note"))
        XCTAssertEqual(editor.selectedSourceDraftID, createdFromHistory)
        XCTAssertEqual(editor.inputText, "Restored archived note")
    }

    func testNewDraftAtEndOfSessionAcceptsClicksAcrossTheWideButton() async throws {
        for width in [720, 1790] {
            let fixture = try MessageActionFixture()
            defer { fixture.cleanup() }
            let editor = fixture.editor
            let sessionID = editor.selectedSourceSessionID
            let expansion = DraftExpansionState()
            let window = WorkspaceTestWindow(sessionEditor: editor, expansion: expansion)
            defer { window.close() }
            window.setContentSize(NSSize(width: width, height: 420))
            let list = try window.messageListFrame()
            let title = try window.titleDragSource(for: fixture.targetID)
            let lastRow = title.convert(title.bounds, to: nil)
            let columnWidth = min(list.width - 2 * MessageEditorLayout.horizontalMargin,
                                  MessageEditorLayout.maximumContentWidth)
            let rightEdge = list.midX + columnWidth / 2 - 14
            let centerY = lastRow.midY - MessageEditorLayout.summaryHeight / 2 - MessageEditorLayout.messageSpacing - 20
            let host = try XCTUnwrap(window.contentView)
            try writeSnapshot(host, name: "session-new-draft-\(width)")

            if width == 720 {
                fixture.config.configuration.newDraftShortcut = .unassigned
                XCTAssertEqual(editor.newDraftShortcut, .unassigned)
                host.layoutSubtreeIfNeeded()
                try writeSnapshot(host, name: "session-new-draft-unassigned")
            }

            // Click the padding on either side, outside the text and shortcut.
            try await window.click(at: NSPoint(x: rightEdge - (width == 720 ? 12 : 208), y: centerY))
            XCTAssertEqual(editor.selectedSourceSessionID, sessionID)
            XCTAssertEqual(editor.messagesInSelectedSession.count, 3)
            XCTAssertEqual(editor.selectedSourceDraftID, editor.messagesInSelectedSession.last?.id)
            XCTAssertEqual(editor.inputText, "")

            // The trailing header action now expands the session without adding another draft.
            window.displayIfNeeded()
            try await window.click(at: NSPoint(x: rightEdge - 20, y: list.maxY + 25))
            XCTAssertEqual(editor.messagesInSelectedSession.count, 3)
            XCTAssertEqual(expansion.messageIDs, Set(editor.messagesInSelectedSession.map(\.id)))
        }
    }

    func testSessionHeaderRenameSavesCancelsAndRestoresAutomaticNames() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        let session = try XCTUnwrap(editor.selectedSourceSessionID)
        let automaticTitle = editor.sessionTitle(session)
        let window = WorkspaceTestWindow(sessionEditor: editor)
        defer { window.close() }

        func edit(_ name: String?, cancel: Bool = false) async throws {
            let field = try await window.editSessionTitle(displaying: editor.sessionTitle(session))
            if let name {
                field.insertText(name, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
            }
            let key = cancel ? "\u{1B}" : "\r"
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                keyCode: cancel ? 53 : 36))
            window.sendEvent(event)
            try await waitForSessionRenameToEnd(editor)
        }

        try await edit(nil)
        XCTAssertNil(fixture.store.selectedSession?.customTitle)
        try await edit("  发布计划  ")
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection()?.selectedSession?.customTitle, "发布计划")
        try await edit("Discarded name", cancel: true)
        XCTAssertEqual(editor.sessionTitle(session), "发布计划")
        editor.persistSessionSidebarCollapsed(true)
        try await edit("")
        XCTAssertNil(fixture.store.selectedSession?.customTitle)
        XCTAssertEqual(editor.sessionTitle(session), automaticTitle)
        XCTAssertEqual(editor.selectedSourceDraftID, fixture.activeID)
        XCTAssertEqual(editor.inputText, "The active message")

        XCTAssertTrue(editor.createSourceSession(customTitle: "Other session"))
        let other = try XCTUnwrap(editor.selectedSourceSessionID)
        editor.selectSourceSession(session)
        let field = try await window.editSessionTitle(displaying: automaticTitle)
        field.insertText("Before switching", replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        editor.selectSourceSession(other)
        try await waitForSessionRenameToEnd(editor)
        XCTAssertEqual(editor.sessionTitle(session), "Before switching")
        XCTAssertEqual(fixture.store.selectedSession?.customTitle, "Other session")
    }

    func testSessionTitleSavesOnOutsideClicksAndOpensTheClickedSidebarSession() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        let session = try XCTUnwrap(editor.selectedSourceSessionID)
        let document = DraftDocumentState()
        let window = WorkspaceTestWindow(sessionEditor: editor, document: document)
        defer { window.close() }

        for collapsed in [false, true] {
            editor.persistSessionSidebarCollapsed(collapsed)
            let field = try await window.editSessionTitle(displaying: editor.sessionTitle(session))
            let name = collapsed ? "列表留白" : "标题栏留白"
            field.insertText(name, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
            try await window.click(at: field.convert(NSPoint(x: 6, y: field.bounds.midY), to: nil))
            XCTAssertEqual(editor.sessionRenameTarget, .header(session), "Clicking inside must keep the title editable")

            let list = try window.messageListFrame()
            let blank = collapsed ? NSPoint(x: list.midX, y: list.minY + 16)
                                  : NSPoint(x: list.minX + 5, y: list.maxY + 25)
            try await window.click(at: blank)
            try await waitForSessionRenameToEnd(editor)
            XCTAssertEqual(try fixture.database.loadSourceDraftCollection()?.selectedSession?.customTitle, name)
        }

        let composing = try await window.editSessionTitle(displaying: editor.sessionTitle(session))
        composing.setMarkedText("中文标题", selectedRange: NSRange(location: 4, length: 0),
            replacementRange: NSRange(location: 0, length: composing.string.utf16.count))
        XCTAssertTrue(composing.hasMarkedText())
        let message = document.sections(for: fixture.activeID).sourceEditor
        try await window.click(at: message.convert(NSPoint(x: 10, y: 10), to: nil))
        try await waitForSessionRenameToEnd(editor)
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection()?.selectedSession?.customTitle, "中文标题")
        XCTAssertEqual(editor.inputText, "The active message")

        XCTAssertTrue(editor.createSourceSession(customTitle: "Other session"))
        let other = try XCTUnwrap(editor.selectedSourceSessionID)
        editor.selectSourceSession(session)
        editor.persistSessionSidebarCollapsed(false)
        let field = try await window.editSessionTitle(displaying: editor.sessionTitle(session))
        field.setMarkedText("切换前的名称", selectedRange: NSRange(location: 6, length: 0),
            replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        XCTAssertEqual(editor.sourceSessions.first?.id, other)
        let list = try window.messageListFrame()
        try await window.click(at: NSPoint(x: list.minX / 2, y: list.maxY - 18))
        try await waitForSessionRenameToEnd(editor)
        XCTAssertEqual(editor.selectedSourceSessionID, other, "The same click should open the session under the pointer")
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(saved.sessions.first { $0.id == session }?.customTitle, "切换前的名称")
        XCTAssertEqual(saved.selectedSession?.customTitle, "Other session")

        let lastEdit = try await window.editSessionTitle(displaying: "Other session")
        lastEdit.insertText("Switching windows", replacementRange: NSRange(location: 0, length: lastEdit.string.utf16.count))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        try await waitForSessionRenameToEnd(editor)
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection()?.selectedSession?.customTitle, "Switching windows")
    }

    private func waitForSessionRenameToEnd(_ editor: EditorViewModel) async throws {
        for _ in 0..<50 where editor.sessionRenameTarget != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(editor.sessionRenameTarget)
    }

    func testWorkspaceSearchRespectsCompositionAndReturnsToTheRestoredDraft() throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        editor.commitDraftEditing = { false }
        editor.presentSearch(.archiveHistory)
        XCTAssertNil(editor.presentedSearch)
        editor.toggleQuickSwitcher()
        XCTAssertNil(editor.presentedSearch)

        editor.commitDraftEditing = { true }
        editor.showToDos()
        editor.presentSearch(.archiveHistory)
        editor.toggleQuickSwitcher()
        XCTAssertEqual(editor.presentedSearch, .quickSwitcher)
        editor.toggleQuickSwitcher()
        XCTAssertNil(editor.presentedSearch)
        XCTAssertTrue(editor.isShowingToDos)
        XCTAssertEqual(editor.selectedSourceDraftID, fixture.activeID)

        editor.presentSearch(.archiveHistory)
        XCTAssertNil(editor.createDraftFromSavedText(" "))
        XCTAssertEqual(editor.presentedSearch, .archiveHistory)
        let restored = try XCTUnwrap(editor.createDraftFromSavedText("Archived design note"))
        XCTAssertNil(editor.presentedSearch)
        XCTAssertFalse(editor.isShowingToDos)
        XCTAssertEqual(editor.selectedSourceDraftID, restored)
    }

    func testWorkspaceSearchPanelsAlignInCompactAndWideWindows() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let editor = fixture.editor
        let session = try XCTUnwrap(editor.selectedSourceSessionID)
        editor.renameSourceSession(session, customTitle: "Design review")
        editor.inputText = "Review keyboard navigation"
        editor.setMessageToDo(fixture.activeID, isToDo: true)
        for note in ["First-run walkthrough", "Sidebar spacing", "Keyboard shortcuts",
                     "Search result ordering", "Draft recovery", "Copy feedback", "Release checklist"] {
            editor.createSourceDraft()
            editor.inputText = note
            editor.archiveSourceDraft(try XCTUnwrap(editor.selectedSourceDraftID))
        }
        editor.dismissArchiveFeedback()
        let documentState = DraftDocumentState()
        let host = NSHostingView(rootView: MainPanelView(viewModel: editor, documentState: documentState))
        let window = WorkspaceTestWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        func searchField(in view: NSView, prompt: String) -> NSTextField? {
            if let field = view as? NSTextField, field.placeholderString == prompt { return field }
            return view.subviews.lazy.compactMap { searchField(in: $0, prompt: prompt) }.first
        }

        for size in [NSSize(width: 720, height: 360), NSSize(width: 1100, height: 650)] {
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            let draft = try XCTUnwrap(editor.selectedSourceDraftID)
            window.makeFirstResponder(documentState.sections(for: draft).sourceEditor)
            var fields: [NSRect] = []
            for mode in [WorkspaceSearchMode.quickSwitcher, .archiveHistory] {
                editor.presentSearch(mode)
                for _ in 0..<50 {
                    host.layoutSubtreeIfNeeded()
                    if searchField(in: host, prompt: mode.prompt)?.currentEditor() != nil { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                let field = try XCTUnwrap(searchField(in: host, prompt: mode.prompt))
                let fieldEditor = try XCTUnwrap(field.currentEditor(), "Opening \(mode.title) should focus search")
                XCTAssertTrue(window.firstResponder === fieldEditor)
                let frame = host.convert(field.bounds, from: field)
                XCTAssertTrue(host.bounds.contains(frame))
                XCTAssertGreaterThan(frame.width, 300)
                fields.append(frame)
                try writeSnapshot(host, name: "\(mode.rawValue)-\(Int(size.width))")
            }
            XCTAssertEqual(fields[0], fields[1])
            editor.presentSearch(nil)
        }
    }

    func testMissingProviderShowsFeedbackForBothActionsWithoutOpeningTranslation() async throws {
        let message = PolishGenerationError.missingAPIKey.localizedDescription
        for action in [SourceDraftAction.polish, .translate] {
            let fixture = try MessageActionFixture()
            defer { fixture.cleanup() }
            fixture.editor.refreshProviderAccess(
                canPolish: false, canTranslate: false, statusMessage: message
            )
            let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 650),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(40))

            switch action {
            case .polish: fixture.editor.polishInput()
            case .translate: fixture.editor.translate()
            }
            try await Task.sleep(for: .milliseconds(40))
            host.layoutSubtreeIfNeeded()

            XCTAssertEqual(fixture.editor.writingAccessMessage, message)
            XCTAssertNil(fixture.editor.errorMessage, "Access feedback must not depend on the translation panel")
            XCTAssertFalse(fixture.editor.isTranslationVisible)
            XCTAssertFalse(fixture.editor.isLoading)
            XCTAssertFalse(fixture.editor.isPolishingInput)
            XCTAssertEqual(fixture.editor.inputText, "The active message")
            XCTAssertTrue(fixture.editor.outputText.isEmpty)
            let requestCount = await fixture.engine.totalRequestCount
            XCTAssertEqual(requestCount, 0)
            try writeSnapshot(host, name: "missing-provider-\(action)")
        }
    }

    func testWritingAccessFeedbackUpdatesAndClearsWhenRequestedFeatureRecovers() throws {
        for action in [SourceDraftAction.polish, .translate] {
            let fixture = try MessageActionFixture()
            defer { fixture.cleanup() }
            fixture.editor.refreshProviderAccess(canPolish: false, canTranslate: false)
            switch action {
            case .polish: fixture.editor.polishInput()
            case .translate: fixture.editor.translate()
            }
            XCTAssertEqual(fixture.editor.writingAccessMessage,
                "Choose a provider in Settings → AI Providers to use Polish and Translate.")

            let message = "Choose an AI provider on this Mac."
            fixture.editor.refreshProviderAccess(
                canPolish: action == .translate, canTranslate: action == .polish, statusMessage: message
            )
            XCTAssertEqual(fixture.editor.writingAccessMessage, message,
                "Unrelated access changes must not clear the blocked action's notice")
            fixture.editor.refreshProviderAccess(canPolish: true, canTranslate: true)
            XCTAssertNil(fixture.editor.writingAccessMessage)
        }
    }

    func testWritingAccessFeedbackDismissesOnEditDraftChangeAndProviderChange() throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        fixture.editor.refreshProviderAccess(canPolish: false, canTranslate: false)
        fixture.editor.translate()
        XCTAssertNotNil(fixture.editor.writingAccessMessage)
        fixture.editor.dismissWritingAccessMessage()
        XCTAssertNil(fixture.editor.writingAccessMessage)
        fixture.editor.polishInput()
        XCTAssertNotNil(fixture.editor.writingAccessMessage)
        fixture.editor.inputText += " with a local edit"
        XCTAssertNil(fixture.editor.writingAccessMessage)
        fixture.editor.translate()
        XCTAssertNotNil(fixture.editor.writingAccessMessage)
        XCTAssertTrue(fixture.editor.selectSourceDraft(fixture.targetID))
        XCTAssertNil(fixture.editor.writingAccessMessage)
        fixture.editor.polishInput()
        XCTAssertNotNil(fixture.editor.writingAccessMessage)
        fixture.editor.refreshProviderAccess(canPolish: false, canTranslate: false,
            connectionRevision: UUID())
        XCTAssertNil(fixture.editor.writingAccessMessage)
    }

    func testDeniedWritingActionsPreserveTranslationAndPolishUndo() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        fixture.editor.translate()
        try await fixture.engine.waitForTranslation()
        await fixture.engine.finishTranslation("An existing translation")
        try await fixture.waitForIdle()
        fixture.editor.polishInput()
        try await fixture.engine.waitForPolish()
        await fixture.engine.finishPolish("An improved active message.")
        try await fixture.waitForIdle()
        let polishStatus = fixture.editor.polishStatusMessage
        fixture.editor.collapseTranslation()
        fixture.editor.refreshProviderAccess(canPolish: false, canTranslate: false,
            statusMessage: PolishGenerationError.missingAPIKey.localizedDescription)

        for action in [SourceDraftAction.polish, .translate] {
            switch action {
            case .polish: fixture.editor.polishInput()
            case .translate: fixture.editor.translate()
            }
            XCTAssertNotNil(fixture.editor.writingAccessMessage)
            XCTAssertEqual(fixture.editor.inputText, "An improved active message.")
            XCTAssertEqual(fixture.editor.outputText, "An existing translation")
            XCTAssertFalse(fixture.editor.isTranslationVisible)
            XCTAssertTrue(fixture.editor.canUndoAppliedPolish)
            XCTAssertEqual(fixture.editor.polishStatusMessage, polishStatus)
            fixture.editor.dismissWritingAccessMessage()
            XCTAssertTrue(fixture.editor.canUndoAppliedPolish, "Dismissing access feedback must keep Undo available")
        }
        let requestCount = await fixture.engine.totalRequestCount
        XCTAssertEqual(requestCount, 2, "Denied actions must not send additional requests")
        fixture.editor.undoAppliedPolish()
        XCTAssertEqual(fixture.editor.inputText, "The active message")
        XCTAssertEqual(fixture.editor.outputText, "An existing translation")
    }

    func testCopyingAnotherMessageKeepsActiveEditorFocusCompositionAndPendingPolish() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        let state = DraftDocumentState()
        let host = NSHostingView(rootView: DraftDocumentEditor(viewModel: fixture.editor,
            isSourceFocused: .constant(true), sourcePlaceholder: "Type", documentState: state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(40))
        let source = state.sections(for: fixture.activeID).sourceEditor
        window.makeFirstResponder(source)
        fixture.editor.polishInput()
        try await fixture.engine.waitForPolish()
        let text = fixture.editor.inputText
        let selection = source.selectedRange()
        let feedback = fixture.editor.draftCopyFeedbackTrigger
        var commits = 0
        fixture.editor.commitDraftEditing = { commits += 1; return false }

        XCTAssertTrue(fixture.editor.copySourceDraft(fixture.targetID))
        XCTAssertEqual(fixture.clipboard.values, ["The other message to improve"])
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, fixture.activeID)
        XCTAssertEqual(fixture.editor.inputText, text)
        XCTAssertTrue(window.firstResponder === source)
        XCTAssertEqual(source.selectedRange(), selection)
        XCTAssertEqual(commits, 0, "A different message's Copy must leave active composition alone")
        XCTAssertEqual(fixture.editor.draftCopyFeedbackTrigger, feedback)
        XCTAssertTrue(fixture.editor.isPolishingInput)
        await fixture.engine.finishPolish("An improved active message.")
        try await fixture.waitForIdle()
        XCTAssertEqual(fixture.editor.inputText, "An improved active message.")
    }

    func testCopyingActiveMessageCommitsLatestInputAndHonorsCommitFailure() throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        fixture.editor.commitDraftEditing = { [weak editor = fixture.editor] in
            editor?.inputText = "Newly committed composition"
            return true
        }
        XCTAssertTrue(fixture.editor.copySourceDraft(fixture.activeID))
        XCTAssertEqual(fixture.clipboard.values, ["Newly committed composition"])
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, fixture.activeID)

        fixture.editor.commitDraftEditing = { false }
        XCTAssertFalse(fixture.editor.copySourceDraft(fixture.activeID))
        XCTAssertEqual(fixture.clipboard.values.count, 1)
    }

    func testMissingAndArchivedMessagesNeverCopySelectOrStartAI() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        fixture.editor.archiveSourceDraft(fixture.targetID)
        var commits = 0
        fixture.editor.commitDraftEditing = { commits += 1; return true }
        for id in [UUID(), fixture.targetID] {
            XCTAssertFalse(fixture.editor.copySourceDraft(id))
            XCTAssertFalse(fixture.editor.prepareSourceDraftAction(id))
            XCTAssertFalse(fixture.editor.performPreparedSourceDraftAction(.polish, draftID: id))
            XCTAssertFalse(fixture.editor.performPreparedSourceDraftAction(.translate, draftID: id))
        }
        XCTAssertEqual(commits, 0)
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, fixture.activeID)
        XCTAssertTrue(fixture.clipboard.values.isEmpty)
        let requestCount = await fixture.engine.totalRequestCount
        XCTAssertEqual(requestCount, 0)
    }

    func testPreparingActiveMessagePreservesItsSelectionAndInFlightRequest() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        fixture.editor.translate()
        try await fixture.engine.waitForTranslation()
        var commits = 0
        fixture.editor.commitDraftEditing = { commits += 1; return true }
        XCTAssertTrue(fixture.editor.prepareSourceDraftAction(fixture.activeID))
        XCTAssertEqual(commits, 1)
        XCTAssertTrue(fixture.editor.isLoading)
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, fixture.activeID)
        await fixture.engine.finishTranslation("Active translation")
        try await fixture.waitForIdle()
        XCTAssertEqual(fixture.editor.outputText, "Active translation")
    }

    func testPreparingAnotherMessagePersistsCurrentCompositionBeforeSelectingIt() throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        fixture.editor.commitDraftEditing = { [weak editor = fixture.editor] in
            editor?.inputText = "Latest source and committed composition"
            return true
        }
        XCTAssertTrue(fixture.editor.prepareSourceDraftAction(fixture.targetID))
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, fixture.targetID)
        XCTAssertEqual(fixture.editor.inputText, "The other message to improve")
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(saved.selectedDraftID, fixture.targetID)
        XCTAssertEqual(saved.drafts.first(where: { $0.id == fixture.activeID })?.text,
            "Latest source and committed composition")
    }

    func testTargetedPolishWaitsForMatchingNativeEditorAndUsesTargetSnapshot() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        var mountedID = fixture.activeID
        fixture.editor.isSourceEditorReady = { mountedID == $0 }
        XCTAssertTrue(fixture.editor.prepareSourceDraftAction(fixture.targetID))
        XCTAssertFalse(fixture.editor.isSourceDraftReadyForAction(fixture.targetID))
        XCTAssertFalse(fixture.editor.performPreparedSourceDraftAction(.polish, draftID: fixture.targetID))
        var requestCount = await fixture.engine.totalRequestCount
        XCTAssertEqual(requestCount, 0)

        mountedID = fixture.targetID
        XCTAssertTrue(fixture.editor.isSourceDraftReadyForAction(fixture.targetID))
        XCTAssertTrue(fixture.editor.performPreparedSourceDraftAction(.polish, draftID: fixture.targetID))
        try await fixture.engine.waitForPolish()
        let capturedRequest = await fixture.engine.lastPolishRequest
        let request = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(request.source.draftID, fixture.targetID)
        XCTAssertEqual(request.source.text, "The other message to improve")
        await fixture.engine.finishPolish("The improved other message.")
        try await fixture.waitForIdle()
        XCTAssertEqual(fixture.editor.inputText, "The improved other message.")
        XCTAssertEqual(fixture.editor.sourceDrafts.first(where: { $0.id == fixture.activeID })?.text,
            "The active message")
        requestCount = await fixture.engine.totalRequestCount
        XCTAssertEqual(requestCount, 1)
    }

    func testTargetedTranslationFlushesTargetCompositionAndUsesOnlyTarget() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        XCTAssertTrue(fixture.editor.prepareSourceDraftAction(fixture.targetID))
        fixture.editor.isSourceEditorReady = { [targetID = fixture.targetID] in $0 == targetID }
        fixture.editor.commitDraftEditing = { [weak editor = fixture.editor] in
            editor?.inputText = "最新提交的目标消息"
            return true
        }
        XCTAssertTrue(fixture.editor.performPreparedSourceDraftAction(.translate, draftID: fixture.targetID))
        try await fixture.engine.waitForTranslation()
        let capturedRequest = await fixture.engine.lastTranslationRequest
        let request = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(request.source.draftID, fixture.targetID)
        XCTAssertEqual(request.source.text, "最新提交的目标消息")
        await fixture.engine.finishTranslation("The latest target message")
        try await fixture.waitForIdle()
        XCTAssertEqual(fixture.editor.outputText, "The latest target message")
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, fixture.targetID)
    }

    func testFailedCompositionCommitRejectsSelectionAndPreparedDispatch() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        fixture.editor.commitDraftEditing = { false }
        XCTAssertFalse(fixture.editor.prepareSourceDraftAction(fixture.targetID))
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, fixture.activeID)
        XCTAssertFalse(fixture.editor.performPreparedSourceDraftAction(.polish, draftID: fixture.activeID))
        XCTAssertFalse(fixture.editor.performPreparedSourceDraftAction(.translate, draftID: fixture.activeID))
        let requestCount = await fixture.engine.totalRequestCount
        XCTAssertEqual(requestCount, 0)
    }

    func testFailedSelectionSaveKeepsCurrentMessageAndCannotStartTargetAI() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        fixture.editor.inputText = "Latest unsaved active text"
        let persisted = try fixture.database.loadSourceDraftCollection()
        try fixture.failWorkspaceWrites()
        XCTAssertFalse(fixture.editor.prepareSourceDraftAction(fixture.targetID))
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, fixture.activeID)
        XCTAssertEqual(fixture.store.selectedDraftID, fixture.activeID)
        XCTAssertEqual(fixture.editor.inputText, "Latest unsaved active text")
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection(), persisted)
        XCTAssertNotNil(fixture.editor.draftStorageError)
        XCTAssertFalse(fixture.editor.performPreparedSourceDraftAction(.polish, draftID: fixture.targetID))
        XCTAssertFalse(fixture.editor.performPreparedSourceDraftAction(.translate, draftID: fixture.targetID))
        let requestCount = await fixture.engine.totalRequestCount
        XCTAssertEqual(requestCount, 0)
    }

    func testChangingTargetWhileWaitingNeverDispatchesOrReselectsStaleAction() async throws {
        let fixture = try MessageActionFixture()
        defer { fixture.cleanup() }
        XCTAssertTrue(fixture.editor.prepareSourceDraftAction(fixture.targetID))
        XCTAssertTrue(fixture.editor.selectSourceDraft(fixture.activeID))
        fixture.editor.isSourceEditorReady = { _ in true }
        XCTAssertFalse(fixture.editor.performPreparedSourceDraftAction(.polish, draftID: fixture.targetID))
        XCTAssertFalse(fixture.editor.performPreparedSourceDraftAction(.translate, draftID: fixture.targetID))
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, fixture.activeID)
        let requestCount = await fixture.engine.totalRequestCount
        XCTAssertEqual(requestCount, 0)
    }

    private func writeSnapshot(_ host: NSView, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"] else { return }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let folder = URL(filePath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: name + ".png"))
    }
}

private final class WorkspaceTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }

    convenience init(sessionEditor: EditorViewModel, document: DraftDocumentState = DraftDocumentState(),
                     expansion: DraftExpansionState = DraftExpansionState()) {
        self.init(contentRect: NSRect(x: 0, y: 0, width: 720, height: 420),
                  styleMask: [.titled], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        contentView = NSHostingView(rootView: MainPanelView(viewModel: sessionEditor, expansionState: expansion,
                                                            documentState: document))
        orderBack(nil)
    }

    func messageListFrame() throws -> NSRect {
        func findScrollView(in view: NSView) -> DraftSessionScrollView? {
            if let scroll = view as? DraftSessionScrollView { return scroll }
            return view.subviews.lazy.compactMap { findScrollView(in: $0) }.first
        }
        let host = try XCTUnwrap(contentView)
        host.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(findScrollView(in: host))
        return scroll.convert(scroll.bounds, to: nil)
    }

    func titleDragSource(for id: UUID) throws -> DraftReorderSourceView {
        func find(in view: NSView) -> DraftReorderSourceView? {
            if let title = view as? DraftReorderSourceView, title.item?.draftID == id,
               title.enclosingScrollView != nil, !title.isHiddenOrHasHiddenAncestor { return title }
            return view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        let host = try XCTUnwrap(contentView)
        host.layoutSubtreeIfNeeded()
        return try XCTUnwrap(find(in: host))
    }

    func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
    }

    func click(at point: NSPoint) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApplication.shared.sendEvent(try mouseEvent(type, at: point))
            if type == .leftMouseDown { try await Task.sleep(for: .milliseconds(40)) }
        }
    }

    func editSessionTitle(displaying title: String) async throws -> NSTextView {
        let list = try messageListFrame()
        try await click(at: NSPoint(x: list.minX + MessageEditorLayout.horizontalMargin + 24, y: list.maxY + 25))
        for _ in 0..<50 {
            contentView?.layoutSubtreeIfNeeded()
            if (firstResponder as? NSTextView)?.isFieldEditor == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let editor = try XCTUnwrap((firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? $0 : nil },
                                   "A single click on the title should focus the name field")
        XCTAssertEqual(editor.string, title)
        return editor
    }
}

@MainActor
private final class MessageActionFixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: "message-actions-\(UUID())")
    let database: LocalDatabase
    let store: SourceDraftStore
    let config: ConfigStore
    let editor: EditorViewModel
    let engine = MessageActionEngine()
    let clipboard = MessageActionClipboard()
    let activeID = UUID()
    let targetID = UUID()

    init() throws {
        database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
        let sessionID = UUID()
        try database.saveSourceDraftCollection(SourceDraftCollection(selectedDraftID: activeID, drafts: [
            SourceDraft(id: activeID, sessionID: sessionID, text: "The active message"),
            SourceDraft(id: targetID, sessionID: sessionID, text: "The other message to improve")
        ]))
        store = SourceDraftStore(database: database, legacyFileURL: directory.appending(path: "missing.json"))
        config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        editor = EditorViewModel(configStore: config, sourceDraftStore: store,
            polishEngine: engine, translationEngine: engine,
            clipboardWriter: { [clipboard] in clipboard.values.append($0) })
    }

    func failWorkspaceWrites() throws {
        try execute("""
            CREATE TRIGGER fail_workspace BEFORE UPDATE ON app_state
            WHEN NEW.key = 'source-drafts'
            BEGIN SELECT RAISE(ABORT, 'simulated disk write failure'); END;
            """)
    }

    func allowWorkspaceWrites() throws { try execute("DROP TRIGGER fail_workspace") }

    func execute(_ sql: String) throws {
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appending(path: "state.sqlite").path, &connection), SQLITE_OK)
        defer { sqlite3_close(connection) }
        let status = sqlite3_exec(connection, sql, nil, nil, nil)
        guard status == SQLITE_OK else { throw NSError(domain: "MessageActionSQLite", code: Int(status)) }
    }

    func waitForIdle() async throws {
        for _ in 0..<200 {
            if !editor.isPolishingInput && !editor.isLoading { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw PolishGenerationError.timedOut
    }

    func cleanup() {
        store.save()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private final class MessageActionClipboard {
    var values: [String] = []
}

private actor MessageActionEngine: WritingEngine, TranslationEngine {
    private(set) var lastPolishRequest: WritingEditRequest?
    private(set) var lastTranslationRequest: TranslationRequest?
    private var polishContinuation: CheckedContinuation<WritingEditResult, Error>?
    private var translationContinuation: CheckedContinuation<TranslationResult, Error>?
    private(set) var totalRequestCount = 0

    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        lastPolishRequest = request
        totalRequestCount += 1
        return try await withCheckedThrowingContinuation { polishContinuation = $0 }
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        lastTranslationRequest = request
        totalRequestCount += 1
        return try await withCheckedThrowingContinuation { translationContinuation = $0 }
    }

    func waitForPolish() async throws {
        for _ in 0..<200 {
            if polishContinuation != nil { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw PolishGenerationError.timedOut
    }

    func waitForTranslation() async throws {
        for _ in 0..<200 {
            if translationContinuation != nil { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw PolishGenerationError.timedOut
    }

    func finishPolish(_ text: String) {
        guard let request = lastPolishRequest, let continuation = polishContinuation else { return }
        polishContinuation = nil
        continuation.resume(returning: WritingEditResult(requestID: request.requestID, text: text))
    }

    func finishTranslation(_ text: String) {
        guard let request = lastTranslationRequest, let continuation = translationContinuation else { return }
        translationContinuation = nil
        continuation.resume(returning: TranslationResult(requestID: request.requestID,
            candidates: [TranslationCandidate(kind: .idiomatic, text: text)]))
    }

    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
