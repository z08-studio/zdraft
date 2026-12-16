import AppKit
import SwiftUI
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class DraftEditorOwnershipTests: XCTestCase {
    func testReturningToAMountedRowRestoresItsEditingHooksAndNativeUndo() async throws {
        let fixture = try OwnershipFixture()
        defer { fixture.close() }
        fixture.oldWindow.contentView = fixture.makeHost(draftID: fixture.firstID)
        fixture.newWindow.contentView = fixture.makeHost(draftID: fixture.secondID)
        try await fixture.settle()
        let source = fixture.state.sections(for: fixture.firstID).sourceEditor
        let undoManager = try XCTUnwrap(source.undoManager)
        source.insertText(" edited", replacementRange: NSRange(location: (source.string as NSString).length, length: 0))
        source.breakUndoCoalescing()
        source.setSelectedRange(NSRange(location: 4, length: 5))

        XCTAssertTrue(fixture.editor.selectSourceDraft(fixture.secondID))
        try await fixture.settle()
        let secondSource = fixture.state.sections(for: fixture.secondID).sourceEditor
        XCTAssertTrue(secondSource.window === fixture.newWindow)
        XCTAssertEqual(secondSource.string, "The second session's message")

        XCTAssertTrue(fixture.editor.selectSourceDraft(fixture.firstID))
        try await fixture.settle()
        XCTAssertTrue(source.window === fixture.oldWindow)
        XCTAssertTrue(source.undoManager === undoManager)
        XCTAssertEqual(source.selectedRange(), NSRange(location: 4, length: 5))
        XCTAssertTrue(fixture.editor.isSourceEditorReady?(fixture.firstID) == true)
        undoManager.undo()
        XCTAssertEqual(fixture.editor.inputText, "The first session's message")
        undoManager.redo()
        XCTAssertEqual(fixture.editor.inputText, "The first session's message edited")
    }

    func testRetiringMessageRowCannotFollowSelectionAndStealTheNewRowsEditor() async throws {
        let fixture = try OwnershipFixture()
        defer { fixture.close() }
        let oldHost = fixture.makeHost(draftID: fixture.firstID)
        fixture.oldWindow.contentView = oldHost
        try await fixture.settle()
        let oldSource = fixture.state.sections(for: fixture.firstID).sourceEditor
        let oldCoordinator = try XCTUnwrap(oldSource.delegate as? DraftDocumentEditor.Coordinator)
        XCTAssertEqual(oldSource.string, "The first session's message")

        XCTAssertTrue(fixture.editor.selectSourceDraft(fixture.secondID))
        try await fixture.settle()
        XCTAssertEqual(oldCoordinator.draftID, fixture.firstID,
                       "An outgoing row must keep its own document identity until SwiftUI dismantles it")
        XCTAssertEqual(oldSource.string, "The first session's message")

        let newHost = fixture.makeHost(draftID: fixture.secondID)
        fixture.newWindow.contentView = newHost
        try await fixture.settle()
        let newSource = fixture.state.sections(for: fixture.secondID).sourceEditor
        let newDocument = try XCTUnwrap(draftDocument(containing: newSource))
        let newDelegate = newSource.delegate
        XCTAssertTrue(newSource.window === fixture.newWindow)

        // SwiftUI can deliver an outgoing representable one last update after the
        // new row mounts. Replacing this same root forces that ordering reliably.
        oldHost.rootView = fixture.representable(draftID: fixture.firstID)
        oldHost.layoutSubtreeIfNeeded()
        try await fixture.settle()
        XCTAssertTrue(fixture.state.sections(for: fixture.secondID).owner === newDocument)
        XCTAssertTrue(newSource.delegate === newDelegate)
        XCTAssertTrue(newSource.window === fixture.newWindow)
        XCTAssertEqual(newSource.string, "The second session's message")

        fixture.oldWindow.contentView = nil
        try await fixture.settle()
        XCTAssertTrue(newSource.window === fixture.newWindow)
        newSource.insertText(" stays editable", replacementRange: NSRange(location: (newSource.string as NSString).length, length: 0))
        XCTAssertEqual(fixture.editor.inputText, "The second session's message stays editable")
    }
}

@MainActor
private final class OwnershipFixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: "draft-editor-ownership-\(UUID())")
    let firstID = UUID()
    let secondID = UUID()
    let editor: EditorViewModel
    let state = DraftDocumentState()
    let oldWindow = OwnershipFixture.window()
    let newWindow = OwnershipFixture.window()

    init() throws {
        _ = NSApplication.shared
        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        let engine = OwnershipEngine()
        let collection = SourceDraftCollection(selectedDraftID: firstID, drafts: [
            SourceDraft(id: firstID, sessionID: UUID(), text: "The first session's message"),
            SourceDraft(id: secondID, sessionID: UUID(), text: "The second session's message")
        ])
        let database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
        try database.saveSourceDraftCollection(collection)
        let drafts = SourceDraftStore(database: database, legacyFileURL: directory.appending(path: "missing.json"))
        editor = EditorViewModel(configStore: config, sourceDraftStore: drafts,
            polishEngine: engine, translationEngine: engine,
            clipboardWriter: { _ in })
    }

    func representable(draftID: UUID) -> DraftDocumentEditor {
        DraftDocumentEditor(viewModel: editor, isSourceFocused: .constant(false),
            sourcePlaceholder: "Type", documentState: state, draftID: draftID)
    }

    func makeHost(draftID: UUID) -> NSHostingView<DraftDocumentEditor> {
        NSHostingView(rootView: representable(draftID: draftID))
    }

    private static func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(40))
        oldWindow.contentView?.layoutSubtreeIfNeeded()
        newWindow.contentView?.layoutSubtreeIfNeeded()
    }

    func close() { oldWindow.close(); newWindow.close() }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

private actor OwnershipEngine: WritingEngine, TranslationEngine {
    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult { throw CancellationError() }
    func translate(_ request: TranslationRequest) async throws -> TranslationResult { throw CancellationError() }
    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
