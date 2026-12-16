import AppKit
import SwiftUI
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class CollapsedPolishTests: XCTestCase {
    func testCollapsedMessageAppliesCompletedPolishAndKeepsNativeUndoAfterReopening() async throws {
        let fixture = try CollapsedPolishFixture(text: "A draft")
        defer { fixture.close() }
        try await fixture.expand()
        let source = fixture.source
        source.insertText(" to improve", replacementRange: source.selectedRange())
        source.breakUndoCoalescing()
        try await fixture.settle()
        XCTAssertEqual(fixture.editor.inputText, "A draft to improve")

        fixture.editor.polishInput()
        try await fixture.engine.waitForRequest()
        try await fixture.collapse()
        await fixture.finishPolish("An improved draft.")
        XCTAssertEqual(fixture.editor.inputText, "An improved draft.")
        XCTAssertEqual(source.string, "An improved draft.")
        XCTAssertEqual(source.undoManager?.undoActionName, "Polish")
        XCTAssertFalse(fixture.editor.canRetryPolish)
        fixture.store.save()
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection()?.selectedDraft?.text,
                       "An improved draft.")

        try await fixture.expand()
        XCTAssertTrue(fixture.source === source)
        source.undoManager?.undo()
        XCTAssertEqual(fixture.editor.inputText, "A draft to improve")
        source.undoManager?.undo()
        XCTAssertEqual(fixture.editor.inputText, "A draft")
        source.undoManager?.redo()
        source.undoManager?.redo()
        XCTAssertEqual(fixture.editor.inputText, "An improved draft.")
    }

    func testTimedUndoOfDetachedPolishUsesNativeTransactionAndPreservesRedo() async throws {
        let fixture = try CollapsedPolishFixture(text: "Original wording")
        defer { fixture.close() }
        try await fixture.expand()
        fixture.editor.polishInput()
        try await fixture.engine.waitForRequest()
        try await fixture.collapse()
        await fixture.finishPolish("Improved wording.")
        XCTAssertTrue(fixture.editor.canUndoAppliedPolish)

        fixture.editor.undoAppliedPolish()
        XCTAssertEqual(fixture.editor.inputText, "Original wording")
        XCTAssertEqual(fixture.source.string, "Original wording")
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        XCTAssertTrue(fixture.source.undoManager?.canRedo == true)
        try await fixture.expand()
        fixture.source.undoManager?.redo()
        XCTAssertEqual(fixture.editor.inputText, "Improved wording.")
    }

    func testDetachedHooksCannotEditAnotherSelectionOrResurrectArchivedMessages() async throws {
        let fixture = try CollapsedPolishFixture(text: "Original wording")
        defer { fixture.close() }
        try await fixture.expand()
        let source = fixture.source
        let apply = try XCTUnwrap(fixture.editor.applyPolishedText)
        let undo = try XCTUnwrap(fixture.editor.undoPolishedText)
        try await fixture.collapse()
        fixture.editor.createSourceDraft()
        let newID = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        fixture.editor.inputText = "Original wording"
        XCTAssertFalse(apply(fixture.draftID, "Original wording", "An obsolete rewrite"))
        XCTAssertFalse(apply(newID, "Original wording", "An obsolete rewrite"))
        XCTAssertFalse(undo(fixture.draftID, "Original wording", "An obsolete source"))

        fixture.editor.archiveSourceDraft(fixture.draftID)
        fixture.state.retain(openIDs: Set(fixture.editor.sourceDrafts.map(\.id)))
        XCTAssertFalse(apply(fixture.draftID, "Original wording", "Resurrected text"))
        XCTAssertFalse(undo(fixture.draftID, "Original wording", "Resurrected text"))
        XCTAssertEqual(source.string, "Original wording")
        XCTAssertEqual(fixture.editor.inputText, "Original wording")
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, newID)
        XCTAssertFalse(fixture.editor.sourceDrafts.contains { $0.id == fixture.draftID })
    }
}

@MainActor
private final class CollapsedPolishFixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: "collapsed-polish-\(UUID())")
    let database: LocalDatabase
    let store: SourceDraftStore
    let editor: EditorViewModel
    let engine = CollapsedPolishEngine()
    let state = DraftDocumentState()
    let draftID: UUID
    let window: NSWindow
    let host: NSHostingView<AnyView>

    var source: DocumentSectionTextView { state.sections(for: draftID).sourceEditor }

    init(text: String) throws {
        _ = NSApplication.shared
        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
        store = SourceDraftStore(database: database, legacyFileURL: directory.appending(path: "missing.json"))
        XCTAssertTrue(store.createDraft())
        draftID = try XCTUnwrap(store.selectedDraftID)
        editor = EditorViewModel(configStore: config, sourceDraftStore: store,
            polishEngine: engine, translationEngine: engine,
            clipboardWriter: { _ in })
        editor.inputText = text
        host = NSHostingView(rootView: AnyView(Color.clear))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
    }

    func expand() async throws {
        host.rootView = AnyView(DraftDocumentEditor(viewModel: editor,
            isSourceFocused: .constant(true), sourcePlaceholder: "Type", documentState: state))
        try await settle()
        window.makeFirstResponder(source)
        source.setSelectedRange(NSRange(location: (source.string as NSString).length, length: 0))
        XCTAssertNotNil(source.window)
        XCTAssertNotNil(source.delegate as? DraftDocumentEditor.Coordinator)
    }

    func collapse() async throws {
        weak var coordinator = source.delegate as? DraftDocumentEditor.Coordinator
        window.makeFirstResponder(nil)
        // Mirrors MainPanelView removing the conditional native editor while its
        // DraftDocumentState continues to own the Message's text and undo manager.
        host.rootView = AnyView(Color.clear)
        try await settle()
        XCTAssertNil(source.window)
        XCTAssertNil(coordinator, "The regression must not keep the mounted coordinator alive")
    }

    func finishPolish(_ result: String) async {
        await engine.finish(result)
        for _ in 0..<200 where editor.isPolishingInput {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(editor.isPolishingInput)
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
    }

    func close() {
        editor.stop()
        store.save()
        window.close()
        try? FileManager.default.removeItem(at: directory)
    }
}

private actor CollapsedPolishEngine: WritingEngine, TranslationEngine {
    private var pending: (WritingEditRequest, CheckedContinuation<WritingEditResult, Error>)?

    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        try await withCheckedThrowingContinuation { pending = (request, $0) }
    }

    func waitForRequest() async throws {
        for _ in 0..<200 {
            if pending != nil { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw PolishGenerationError.timedOut
    }

    func finish(_ text: String) {
        guard let (request, continuation) = pending else { return }
        pending = nil
        continuation.resume(returning: WritingEditResult(requestID: request.requestID, text: text))
    }

    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        throw PolishGenerationError.unavailable
    }
}
