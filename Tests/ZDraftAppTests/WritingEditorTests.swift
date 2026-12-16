import AppKit
import SwiftUI
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class WritingEditorTests: XCTestCase {
    func testLiveZoomReflowsBothWindowsAndKeepsTextSelectionFocusAndUndo() async throws {
        let appearance = ZDraftAppearance.shared
        let previous = AppConfiguration(appearanceMode: appearance.mode,
            editorZoomPercentage: appearance.editorZoomPercentage)
        defer { appearance.apply(previous) }
        appearance.apply(.default)
        let fixture = try WritingEditorFixture(text: "A draft")
        defer { fixture.close() }
        try await fixture.mount()
        fixture.editor.translate()
        try await fixture.waitUntil { !fixture.editor.isLoading }
        let source = fixture.source
        let translation = fixture.sections.translationEditor
        source.insertText(" to improve", replacementRange: NSRange(location: 7, length: 0))
        source.breakUndoCoalescing()
        source.setSelectedRange(NSRange(location: 2, length: 5))
        try await fixture.settle()
        let undo = try XCTUnwrap(source.undoManager)
        let originalSize = try XCTUnwrap(source.font).pointSize
        for percentage in [200, 80, 100] {
            appearance.apply(AppConfiguration(editorZoomPercentage: percentage))
            try await fixture.settle()
            let expected = originalSize * CGFloat(percentage) / 100
            XCTAssertEqual(try XCTUnwrap(source.font).pointSize, expected, accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(translation.font).pointSize, expected, accuracy: 0.01)
            XCTAssertEqual(fixture.sections.bounds.maxY - translation.frame.maxY - MessageEditorLayout.bodyVerticalInset,
                           MessageEditorLayout.bodyLineHeight, accuracy: 1, "Reserve one blank line at each editor zoom")
            XCTAssertEqual((source.typingAttributes[.font] as? NSFont)?.pointSize, source.font?.pointSize)
            XCTAssertEqual(source.selectedRange(), NSRange(location: 2, length: 5))
            XCTAssertTrue(fixture.mainWindow.firstResponder === source)
            XCTAssertEqual(source.string, "A draft to improve")
            XCTAssertEqual(translation.string, "A draft")
        }
        try await fixture.openWriting(mode: .translation)
        let writingSize = try XCTUnwrap(source.font).pointSize
        appearance.apply(AppConfiguration(editorZoomPercentage: 80))
        try await fixture.settle()
        XCTAssertEqual(try XCTUnwrap(source.font).pointSize, writingSize * 0.8, accuracy: 0.01)
        XCTAssertEqual(translation.font?.pointSize, source.font?.pointSize)
        XCTAssertTrue(fixture.writingWindow.firstResponder === source)
        XCTAssertEqual(source.selectedRange(), NSRange(location: 2, length: 5))
        undo.undo()
        XCTAssertEqual(source.string, "A draft")
        undo.redo()
        XCTAssertEqual(source.string, "A draft to improve")
        try await fixture.returnToSession()
        XCTAssertEqual(try XCTUnwrap(source.font).pointSize, originalSize * 0.8, accuracy: 0.01)
    }

    func testTranslationBackgroundFollowsSystemAppearance() async throws {
        let appearance = ZDraftAppearance.shared
        let previousMode = appearance.mode
        defer { appearance.apply(mode: previousMode) }

        appearance.apply(mode: .system)
        let fixture = try WritingEditorFixture(text: "Source and translation stay readable.")
        defer { fixture.close() }
        fixture.writingWindow.appearance = NSAppearance(named: .aqua)
        try await fixture.mount()
        fixture.editor.translate()
        try await fixture.waitUntil { !fixture.editor.isLoading }
        try await fixture.openWriting(mode: .translation)
        let layout = try XCTUnwrap(fixture.sections.owner?.writingLayout)

        for name in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
            fixture.writingWindow.appearance = NSAppearance(named: name)
            try await fixture.settle()
            XCTAssertEqual(layout.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), name)
            let bitmap = try XCTUnwrap(layout.bitmapImageRepForCachingDisplay(in: layout.bounds))
            layout.cacheDisplay(in: layout.bounds, to: bitmap)
            // Sample empty space below the translation, away from text and scrollbars.
            let actual = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide * 3 / 4,
                y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            // Allow display color-profile differences while catching a stale light/dark fill.
            if name == .darkAqua {
                XCTAssertLessThan(actual.brightnessComponent, 0.4, name.rawValue)
            } else {
                XCTAssertGreaterThan(actual.brightnessComponent, 0.8, name.rawValue)
            }
        }
    }

    func testWindowTransferKeepsSelectionNativeUndoAndContinuesEditingAfterReturn() async throws {
        let fixture = try WritingEditorFixture(text: "A draft")
        defer { fixture.close() }
        try await fixture.mount()
        let source = fixture.source
        let undoManager = try XCTUnwrap(source.undoManager)
        source.insertText(" to improve", replacementRange: NSRange(location: 7, length: 0))
        source.breakUndoCoalescing()
        source.setSelectedRange(NSRange(location: 2, length: 5))
        try await fixture.settle()

        try await fixture.openWriting()
        XCTAssertTrue(fixture.source === source)
        XCTAssertTrue(source.undoManager === undoManager)
        XCTAssertEqual(source.selectedRange(), NSRange(location: 2, length: 5))
        XCTAssertTrue(source.window === fixture.writingWindow)
        undoManager.undo()
        XCTAssertEqual(fixture.editor.inputText, "A draft")
        undoManager.redo()
        XCTAssertEqual(fixture.editor.inputText, "A draft to improve")

        try await fixture.returnToSession()
        XCTAssertTrue(source.window === fixture.mainWindow)
        XCTAssertTrue(source.undoManager === undoManager)
        source.insertText(" again", replacementRange: NSRange(location: (source.string as NSString).length, length: 0))
        source.breakUndoCoalescing()
        XCTAssertEqual(fixture.editor.inputText, "A draft to improve again")
        undoManager.undo()
        XCTAssertEqual(fixture.editor.inputText, "A draft to improve")
        undoManager.undo()
        XCTAssertEqual(fixture.editor.inputText, "A draft")
    }

    func testSuspendedSessionAndRetiredWritingPaneCannotChangeActiveEditors() async throws {
        let fixture = try WritingEditorFixture(text: WritingEditorFixture.longText)
        defer { fixture.close() }
        try await fixture.mount()
        let mainDocument = try XCTUnwrap(draftDocument(containing: fixture.source))
        let sessionHeight = mainDocument.intrinsicContentSize.height
        try await fixture.openWriting()
        let writingDocument = try XCTUnwrap(draftDocument(containing: fixture.source))
        let layout = try XCTUnwrap(writingDocument.writingLayout)
        let writingDelegate = fixture.source.delegate
        let writingFrame = fixture.source.frame

        mainDocument.needsLayout = true
        mainDocument.layoutSubtreeIfNeeded()
        mainDocument.focusSourceIfRequested()
        fixture.editor.inputText += "\nA change while the session is hidden."
        try await fixture.settle()
        XCTAssertTrue(fixture.sections.owner === writingDocument)
        XCTAssertTrue(fixture.source.delegate === writingDelegate)
        XCTAssertTrue(fixture.source.window === fixture.writingWindow)
        XCTAssertEqual(fixture.source.frame.width, writingFrame.width, accuracy: 0.5)
        XCTAssertEqual(mainDocument.intrinsicContentSize.height, sessionHeight, accuracy: 0.5)

        try await fixture.returnToSession()
        let returnedFrame = fixture.source.frame
        layout.sourcePane.layoutPage()
        layout.translationPane.layoutPage()
        XCTAssertEqual(fixture.source.frame, returnedFrame,
                       "Queued layout in the retired writing pane must not resize the reclaimed editor")
        XCTAssertTrue(fixture.sections.owner === mainDocument)
        XCTAssertEqual(fixture.source.string, fixture.editor.inputText)
    }

    func testTranslationScrollPositionsStayIndependentAcrossModeChangesAndReopening() async throws {
        let fixture = try WritingEditorFixture(text: WritingEditorFixture.longText)
        defer { fixture.close() }
        try await fixture.mount()
        fixture.editor.translate()
        try await fixture.waitUntil { !fixture.editor.isLoading }
        try await fixture.openWriting(mode: .translation)
        var layout = try XCTUnwrap(draftDocument(containing: fixture.source)?.writingLayout)
        fixture.scroll(layout.sourcePane, to: 320)
        fixture.scroll(layout.translationPane, to: 640)
        XCTAssertEqual(layout.sourcePane.readingPosition.y, 320, accuracy: 0.5)
        XCTAssertEqual(layout.translationPane.readingPosition.y, 640, accuracy: 0.5)

        fixture.setWritingMode(.source)
        try await fixture.settle()
        fixture.setWritingMode(.translation)
        try await fixture.settle()
        XCTAssertEqual(layout.sourcePane.readingPosition.y, 320, accuracy: 0.5)
        XCTAssertEqual(layout.translationPane.readingPosition.y, 640, accuracy: 0.5)

        try await fixture.returnToSession()
        try await fixture.openWriting(mode: .translation)
        layout = try XCTUnwrap(draftDocument(containing: fixture.source)?.writingLayout)
        XCTAssertEqual(layout.sourcePane.readingPosition.y, 320, accuracy: 0.5)
        XCTAssertEqual(layout.translationPane.readingPosition.y, 640, accuracy: 0.5)
        fixture.scroll(layout.translationPane, to: 850)
        XCTAssertEqual(layout.sourcePane.readingPosition.y, 320, accuracy: 0.5)
    }

    func testNewSuspendedSessionHostCannotClaimAnEditorAlreadyInWriting() async throws {
        let fixture = try WritingEditorFixture(text: "A message selected just before opening Writing")
        defer { fixture.close() }
        try await fixture.mount()
        try await fixture.openWriting()
        let owner = fixture.sections.owner
        let delegate = fixture.source.delegate
        let delayedHost = NSHostingView(rootView: DraftDocumentEditor(viewModel: fixture.editor,
            isSourceFocused: .constant(true), sourcePlaceholder: "Type", documentState: fixture.state,
            isSuspended: true))
        let delayedWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620),
            styleMask: [.titled], backing: .buffered, defer: false)
        delayedWindow.isReleasedWhenClosed = false
        defer { delayedWindow.close() }
        delayedWindow.contentView = delayedHost
        try await fixture.settle()
        delayedHost.layoutSubtreeIfNeeded()

        XCTAssertTrue(fixture.sections.owner === owner)
        XCTAssertTrue(fixture.source.delegate === delegate)
        XCTAssertTrue(fixture.source.window === fixture.writingWindow)
    }

    func testNarrowTranslationTabMovesTypingFocusToTheVisibleEditor() async throws {
        let fixture = try WritingEditorFixture(text: WritingEditorFixture.longText)
        defer { fixture.close() }
        try await fixture.mount()
        fixture.editor.translate()
        try await fixture.waitUntil { !fixture.editor.isLoading }
        fixture.writingWindow.setContentSize(NSSize(width: 700, height: 620))
        try await fixture.openWriting(mode: .source)
        XCTAssertTrue(fixture.writingWindow.firstResponder === fixture.source)
        let originalSource = fixture.editor.inputText
        let layout = try XCTUnwrap(draftDocument(containing: fixture.source)?.writingLayout)
        fixture.scroll(layout.sourcePane, to: 320)

        fixture.setWritingMode(.translation)
        try await fixture.settle()
        XCTAssertTrue(layout.sourcePane.isHidden)
        XCTAssertFalse(layout.translationPane.isHidden)
        let focused = try XCTUnwrap(fixture.writingWindow.firstResponder as? NSTextView)
        XCTAssertTrue(focused === fixture.sections.translationEditor)
        focused.insertText("Edited translation. ", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(fixture.editor.inputText, originalSource)
        XCTAssertTrue(fixture.editor.outputText.hasPrefix("Edited translation. "))

        fixture.setWritingMode(.source)
        try await fixture.settle()
        XCTAssertTrue(fixture.writingWindow.firstResponder === fixture.source)
        XCTAssertFalse(layout.sourcePane.isHidden)
        XCTAssertEqual(layout.sourcePane.readingPosition.y, 320, accuracy: 0.5)
    }

    func testPolishStartedInSessionFinishesInWritingAndRemainsUndoableAfterReturn() async throws {
        let fixture = try WritingEditorFixture(text: "A draft")
        defer { fixture.close() }
        try await fixture.mount()
        fixture.source.insertText(" to improve", replacementRange: NSRange(location: 7, length: 0))
        fixture.source.breakUndoCoalescing()
        fixture.editor.polishInput()
        try await fixture.engine.waitForPolish()
        try await fixture.openWriting()
        await fixture.engine.finishPolish("An improved draft.")
        try await fixture.waitUntil { !fixture.editor.isPolishingInput }
        XCTAssertEqual(fixture.source.string, "An improved draft.")
        XCTAssertEqual(fixture.source.undoManager?.undoActionName, "Polish")
        XCTAssertTrue(fixture.editor.canUndoAppliedPolish)

        try await fixture.returnToSession()
        fixture.editor.undoAppliedPolish()
        XCTAssertEqual(fixture.source.string, "A draft to improve")
        XCTAssertEqual(fixture.editor.inputText, "A draft to improve")
        fixture.source.undoManager?.undo()
        XCTAssertEqual(fixture.editor.inputText, "A draft")
    }

    func testMarkedInputCommitsBeforeTransferAndNewCompositionStillPublishesAfterReturn() async throws {
        let fixture = try WritingEditorFixture(text: "原文")
        defer { fixture.close() }
        try await fixture.mount()
        fixture.source.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: 2, length: 0))
        XCTAssertTrue(fixture.source.hasMarkedText())
        let composingText = fixture.source.string
        try await fixture.openWriting()
        XCTAssertFalse(fixture.source.hasMarkedText())
        XCTAssertEqual(fixture.source.string, composingText)
        XCTAssertEqual(fixture.editor.inputText, composingText)

        try await fixture.returnToSession()
        fixture.source.setMarkedText("yin", selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: (fixture.source.string as NSString).length, length: 0))
        fixture.source.insertText("音", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(fixture.source.hasMarkedText())
        XCTAssertEqual(fixture.editor.inputText, composingText + "音")
    }
}

@MainActor
private final class WritingEditorFixture {
    static let longText = (1...90).map {
        "Paragraph \($0): Keep the original wording, its conditions, and its reading position while this long document moves between windows."
    }.joined(separator: "\n\n")

    let directory = FileManager.default.temporaryDirectory.appending(path: "writing-editor-\(UUID())")
    let engine = WritingEditorEngine()
    let editor: EditorViewModel
    let state = DraftDocumentState()
    let draftID: UUID
    let mainWindow: NSWindow
    let writingWindow: NSWindow
    let mainHost: NSHostingView<AnyView>
    let writingHost = NSHostingView(rootView: AnyView(Color.clear))
    var sections: DraftDocumentSections { state.sections(for: draftID) }
    var source: DocumentSectionTextView { sections.sourceEditor }

    init(text: String) throws {
        _ = NSApplication.shared
        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        let database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
        let drafts = SourceDraftStore(database: database, legacyFileURL: directory.appending(path: "missing.json"))
        XCTAssertTrue(drafts.createSession())
        draftID = try XCTUnwrap(drafts.selectedDraftID)
        editor = EditorViewModel(configStore: config, sourceDraftStore: drafts,
            polishEngine: engine, translationEngine: engine,
            clipboardWriter: { _ in })
        editor.inputText = text
        mainHost = NSHostingView(rootView: AnyView(Color.clear))
        mainWindow = Self.makeWindow(width: 760)
        writingWindow = Self.makeWindow(width: 1180)
        mainWindow.contentView = mainHost
        writingWindow.contentView = writingHost
        setSessionSuspended(false)
    }

    private static func makeWindow(width: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 620),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    func mount() async throws {
        try await settle()
        mainWindow.makeFirstResponder(source)
    }

    func openWriting(mode: WritingEditorMode = .source) async throws {
        XCTAssertNotEqual(editor.commitDraftEditing?(), false)
        mainWindow.makeFirstResponder(nil)
        setSessionSuspended(true)
        try await settle()
        setWritingMode(mode)
        try await settle()
        writingWindow.makeFirstResponder(source)
    }

    func returnToSession() async throws {
        XCTAssertNotEqual(editor.commitDraftEditing?(), false)
        writingWindow.makeFirstResponder(nil)
        writingHost.rootView = AnyView(Color.clear)
        try await settle()
        setSessionSuspended(false)
        try await settle()
        mainWindow.makeFirstResponder(source)
    }

    func setWritingMode(_ mode: WritingEditorMode) {
        writingHost.rootView = AnyView(DraftDocumentEditor(viewModel: editor,
            isSourceFocused: .constant(true), sourcePlaceholder: "Type", documentState: state,
            writingMode: mode).frame(maxWidth: .infinity, maxHeight: .infinity))
    }

    private func setSessionSuspended(_ suspended: Bool) {
        mainHost.rootView = AnyView(DraftDocumentEditor(viewModel: editor,
            isSourceFocused: .constant(true), sourcePlaceholder: "Type", documentState: state,
            isSuspended: suspended))
    }

    func scroll(_ pane: WritingTextPane, to y: CGFloat) {
        pane.scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        pane.scrollView.reflectScrolledClipView(pane.scrollView.contentView)
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(30))
        mainHost.layoutSubtreeIfNeeded()
        writingHost.layoutSubtreeIfNeeded()
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { try await settle(); return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("The writing operation did not finish")
        throw PolishGenerationError.timedOut
    }

    func close() {
        mainWindow.close()
        writingWindow.close()
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

private actor WritingEditorEngine: WritingEngine, TranslationEngine {
    private var polishRequest: WritingEditRequest?
    private var polishContinuation: CheckedContinuation<WritingEditResult, Error>?

    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        polishRequest = request
        return try await withCheckedThrowingContinuation { polishContinuation = $0 }
    }

    func waitForPolish() async throws {
        for _ in 0..<200 {
            if polishContinuation != nil { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw PolishGenerationError.timedOut
    }

    func finishPolish(_ text: String) {
        guard let request = polishRequest, let continuation = polishContinuation else { return }
        polishContinuation = nil
        continuation.resume(returning: WritingEditResult(requestID: request.requestID, text: text))
    }

    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        TranslationResult(requestID: request.requestID,
            candidates: [TranslationCandidate(kind: .idiomatic, text: request.source.text)])
    }
}
