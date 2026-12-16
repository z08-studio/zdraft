import AppKit
import Combine
import SwiftUI
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class PolishUndoTests: XCTestCase {
    func testCompletedPolishIsOneNativeUndoActionAndKeepsEarlierTyping() async throws {
        let fixture = try NativePolishFixture(text: "A draft")
        defer { fixture.close() }
        try await fixture.mount()
        let source = fixture.source
        source.insertText(" to improve", replacementRange: source.selectedRange())
        source.breakUndoCoalescing()
        try await fixture.settle()
        XCTAssertEqual(fixture.editor.inputText, "A draft to improve")

        try await fixture.polish(to: "An improved draft.")
        XCTAssertTrue(fixture.source === source)
        XCTAssertTrue(fixture.window.firstResponder === source)
        XCTAssertEqual(source.undoManager?.undoActionName, "Polish")
        source.undoManager?.undo()
        XCTAssertEqual(fixture.editor.inputText, "A draft to improve")
        source.undoManager?.undo()
        XCTAssertEqual(fixture.editor.inputText, "A draft")
        source.undoManager?.redo()
        XCTAssertEqual(fixture.editor.inputText, "A draft to improve")
        source.undoManager?.redo()
        XCTAssertEqual(fixture.editor.inputText, "An improved draft.")
    }

    func testUndoRemainsAvailableForLongReviewThenTypingUsesNativeUndoHistory() async throws {
        let fixture = try NativePolishFixture(text: "Original wording")
        defer { fixture.close() }
        try await fixture.mount()
        try await fixture.polish(to: "Improved wording.")
        XCTAssertTrue(fixture.editor.canUndoAppliedPolish)
        // Long-form review must not lose the action after its former ten-second limit.
        let bannerExpired = expectation(description: "The Polish undo action must not expire")
        bannerExpired.isInverted = true
        let observation = fixture.editor.$canUndoAppliedPolish.dropFirst().filter { !$0 }.prefix(1).sink { _ in
            bannerExpired.fulfill()
        }
        defer { observation.cancel() }
        await fulfillment(of: [bannerExpired], timeout: 10.2)
        observation.cancel()
        XCTAssertTrue(fixture.editor.canUndoAppliedPolish)
        fixture.source.insertText(" More detail.", replacementRange: fixture.source.selectedRange())
        fixture.source.breakUndoCoalescing()
        try await fixture.settle()
        XCTAssertEqual(fixture.editor.inputText, "Improved wording. More detail.")
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        fixture.editor.undoAppliedPolish()
        XCTAssertEqual(fixture.editor.inputText, "Improved wording. More detail.")

        fixture.source.undoManager?.undo()
        XCTAssertEqual(fixture.editor.inputText, "Improved wording.")
        fixture.source.undoManager?.undo()
        XCTAssertEqual(fixture.editor.inputText, "Original wording")
        fixture.source.undoManager?.redo()
        XCTAssertEqual(fixture.editor.inputText, "Improved wording.")
        fixture.source.undoManager?.redo()
        XCTAssertEqual(fixture.editor.inputText, "Improved wording. More detail.")
    }

    func testPolishUndoUsesTheNativeTransactionAndLeavesRedoAvailable() async throws {
        let fixture = try NativePolishFixture(text: "Original wording")
        defer { fixture.close() }
        try await fixture.mount()
        try await fixture.polish(to: "Improved wording.")
        fixture.editor.undoAppliedPolish()
        XCTAssertEqual(fixture.editor.inputText, "Original wording")
        XCTAssertEqual(fixture.source.string, "Original wording")
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
        XCTAssertTrue(fixture.source.undoManager?.canRedo == true)
        try await fixture.settle()

        fixture.source.undoManager?.redo()
        XCTAssertEqual(fixture.editor.inputText, "Improved wording.")
        fixture.source.undoManager?.undo()
        XCTAssertEqual(fixture.editor.inputText, "Original wording")
    }

    func testTypingDuringPolishKeepsFocusAndDiscardsTheLateResult() async throws {
        let fixture = try NativePolishFixture(text: "Original wording")
        defer { fixture.close() }
        try await fixture.mount()
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        try await fixture.settle()
        XCTAssertTrue(fixture.source.isEditable)
        XCTAssertTrue(fixture.source.isSelectable)
        XCTAssertTrue(fixture.window.firstResponder === fixture.source)
        fixture.source.insertText(" with my change", replacementRange: fixture.source.selectedRange())
        await fixture.engine.finish("Obsolete rewrite.")
        try await fixture.settle()

        XCTAssertEqual(fixture.editor.inputText, "Original wording with my change")
        XCTAssertEqual(fixture.source.string, fixture.editor.inputText)
        XCTAssertFalse(fixture.editor.isPolishingInput)
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
    }

    func testPolishDoesNotReplaceAnActiveIMEComposition() async throws {
        let fixture = try NativePolishFixture(text: "原文")
        defer { fixture.close() }
        try await fixture.mount()
        fixture.editor.polishInput()
        try await fixture.waitForRequest()
        fixture.source.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        let composingText = fixture.source.string
        XCTAssertTrue(fixture.source.hasMarkedText())
        XCTAssertFalse(fixture.source.applyPolishedText("不可覆盖", replacing: composingText))
        await fixture.engine.finish("不可覆盖")
        try await fixture.settle()

        XCTAssertTrue(fixture.source.hasMarkedText())
        XCTAssertEqual(fixture.source.string, composingText)
        XCTAssertNotEqual(fixture.editor.inputText, "不可覆盖")
        XCTAssertFalse(fixture.editor.canUndoAppliedPolish)
    }
}

@MainActor
private final class NativePolishFixture {
    let directory = FileManager.default.temporaryDirectory.appending(path: "native-polish-\(UUID())")
    let engine = NativePolishEngine()
    let editor: EditorViewModel
    let draftID: UUID
    let state = DraftDocumentState()
    let window: NSWindow
    let host: NSHostingView<DraftDocumentEditor>

    var source: DocumentSectionTextView { state.sections(for: draftID).sourceEditor }

    init(text: String) throws {
        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        let database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
        let drafts = SourceDraftStore(database: database, legacyFileURL: directory.appending(path: "no-drafts.json"))
        XCTAssertTrue(drafts.createSession())
        draftID = try XCTUnwrap(drafts.selectedDraftID)
        editor = EditorViewModel(configStore: config, sourceDraftStore: drafts,
            polishEngine: engine, translationEngine: engine,
            clipboardWriter: { _ in })
        editor.inputText = text
        host = NSHostingView(rootView: DraftDocumentEditor(viewModel: editor,
            isSourceFocused: .constant(true), sourcePlaceholder: "Type", documentState: state))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
    }

    func mount() async throws {
        try await settle()
        window.makeFirstResponder(source)
        source.setSelectedRange(NSRange(location: (source.string as NSString).length, length: 0))
        XCTAssertNotNil(editor.applyPolishedText)
        XCTAssertNotNil(editor.undoPolishedText)
    }

    func polish(to text: String) async throws {
        editor.polishInput()
        try await waitForRequest()
        await engine.finish(text)
        for _ in 0..<200 where editor.isPolishingInput {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(editor.isPolishingInput)
        XCTAssertEqual(editor.inputText, text)
        try await settle()
        XCTAssertEqual(source.string, text)
    }

    func waitForRequest() async throws {
        for _ in 0..<200 {
            if await engine.hasRequest { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Polish did not start")
        throw PolishGenerationError.timedOut
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(30))
        host.layoutSubtreeIfNeeded()
    }

    func close() { window.close() }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

private actor NativePolishEngine: WritingEngine, TranslationEngine {
    private var request: WritingEditRequest?
    private var continuation: CheckedContinuation<WritingEditResult, Error>?
    var hasRequest: Bool { request != nil }

    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        self.request = request
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func finish(_ text: String) {
        guard let request, let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: WritingEditResult(requestID: request.requestID, text: text))
    }

    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        throw PolishGenerationError.unavailable
    }
}
