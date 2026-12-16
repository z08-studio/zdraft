import AppKit
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class WritingWindowControllerTests: XCTestCase {
    func testRegularWindowUsesNativeFullscreenAndItsOwnPlacement() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let controller = makeController(fixture)
        defer { controller.window.close() }
        XCTAssertFalse(controller.window is NSPanel)
        XCTAssertEqual(controller.window.level, .normal)
        XCTAssertTrue(controller.window.styleMask.contains(.miniaturizable))
        XCTAssertTrue(controller.window.styleMask.contains(.resizable))
        XCTAssertTrue(controller.window.collectionBehavior.contains(.fullScreenPrimary))
        XCTAssertFalse(controller.window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertEqual(controller.window.titleVisibility, .hidden)
        XCTAssertEqual(controller.window.toolbarStyle, .unified)
        XCTAssertNotNil(controller.window.toolbar)
        XCTAssertFalse(controller.window.isMovableByWindowBackground)
        XCTAssertEqual(controller.window.frameAutosaveName, fixture.autosaveName)
        if let visibleFrame = controller.window.screen?.visibleFrame {
            XCTAssertTrue(visibleFrame.contains(controller.window.frame))
        }
    }

    func testWindowTitleUsesOnlyTheSessionNameAndStaysStableWhileEditing() throws {
        for sessionTitle: String? in ["Long writing", nil] {
            let fixture = try makeFixture(sessionTitle: sessionTitle)
            defer { fixture.cleanUp() }
            let controller = makeController(fixture)
            defer { controller.window.close() }
            let expectedTitle = sessionTitle ?? "Writing"
            XCTAssertEqual(fixture.state.sessionTitle, expectedTitle)
            XCTAssertEqual(controller.window.title, expectedTitle + " — " + ApplicationEnvironment.current.displayName)
            fixture.editor.inputText = "Private message content must never become a window title."
            XCTAssertEqual(fixture.state.sessionTitle, expectedTitle)
            XCTAssertEqual(controller.window.title, expectedTitle + " — " + ApplicationEnvironment.current.displayName)
        }
    }

    func testToolbarKeepsNativeControlsAndAccessoriesSeparateAtMinimumWidth() async throws {
        let fixture = try makeFixture(sessionTitle: String(repeating: "Long session name ", count: 6))
        defer { fixture.cleanUp() }
        let controller = makeController(fixture)
        defer { controller.window.close() }
        for width: CGFloat in [620, 1180] {
            controller.window.setContentSize(NSSize(width: width, height: 440))
            controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: controller.window))
            try await Task.sleep(for: .milliseconds(40))
            controller.window.contentView?.superview?.layoutSubtreeIfNeeded()
            let left = try XCTUnwrap(controller.window.titlebarAccessoryViewControllers.first { $0.layoutAttribute == .left }).view
            let right = try XCTUnwrap(controller.window.titlebarAccessoryViewControllers.first { $0.layoutAttribute == .right }).view
            let close = try XCTUnwrap(controller.window.standardWindowButton(.closeButton))
            let zoom = try XCTUnwrap(controller.window.standardWindowButton(.zoomButton))
            let leftFrame = left.convert(left.bounds, to: nil)
            let rightFrame = right.convert(right.bounds, to: nil)
            XCTAssertGreaterThan(leftFrame.minX, zoom.convert(zoom.bounds, to: nil).maxX)
            XCTAssertLessThan(leftFrame.maxX, rightFrame.minX)
            XCTAssertEqual(leftFrame.midY, close.convert(close.bounds, to: nil).midY, accuracy: 1)
            XCTAssertEqual(rightFrame.midY, leftFrame.midY, accuracy: 1)
            XCTAssertLessThanOrEqual(rightFrame.maxX, controller.window.frame.width)
            XCTAssertLessThanOrEqual(right.fittingSize.width, right.bounds.width + 0.5)
        }
    }

    func testTranslationStillSplitsAtNineHundredWindowPoints() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let document = DraftDocumentState()
        let controller = makeController(fixture, document: document)
        defer { controller.window.close() }
        let id = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        XCTAssertTrue(controller.open(draftID: id))
        try await settle(controller)
        fixture.state.mode = .translation
        for width: CGFloat in [900, 899, 900] {
            controller.window.setContentSize(NSSize(width: width, height: 500))
            try await settle(controller)
            let layout = try XCTUnwrap(document.sections(for: id).owner?.writingLayout)
            XCTAssertEqual(layout.sourcePane.isHidden, width < 900)
            XCTAssertFalse(layout.translationPane.isHidden)
        }
    }

    func testDeclinedCommitKeepsTheSessionEditorInPlace() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        var hides = 0
        let controller = makeController(fixture, onHide: { hides += 1 })
        defer { controller.window.close() }
        fixture.editor.commitDraftEditing = { false }
        let draftID = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        XCTAssertFalse(controller.open(draftID: draftID))
        XCTAssertFalse(fixture.state.isPresented)
        XCTAssertFalse(controller.window.isVisible)
        XCTAssertEqual(hides, 0)
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, draftID)
    }

    func testCloseCommitsBeforeReturningAndUnmountsWritingContent() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        var hides = 0
        var returns = 0
        let controller = makeController(fixture, onHide: { hides += 1 }, onReturn: { returns += 1 })
        defer { controller.window.close() }
        let draftID = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        var commits = 0
        fixture.editor.commitDraftEditing = { commits += 1; return true }
        XCTAssertTrue(controller.open(draftID: draftID))
        XCTAssertEqual(commits, 1)
        XCTAssertTrue(fixture.state.isPresented)
        XCTAssertEqual(hides, 1)
        try await settle(controller)
        XCTAssertTrue(controller.window.isVisible)
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, draftID)

        fixture.editor.commitDraftEditing = { false }
        controller.returnToMain()
        XCTAssertTrue(fixture.state.isPresented)
        XCTAssertTrue(controller.window.isVisible)
        XCTAssertEqual(returns, 0)

        fixture.editor.commitDraftEditing = { commits += 1; return true }
        controller.returnToMain()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(commits, 2)
        XCTAssertFalse(fixture.state.isPresented)
        XCTAssertFalse(controller.window.isVisible)
        XCTAssertNil(controller.window.contentView)
        XCTAssertEqual(returns, 1)
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, draftID)
        XCTAssertEqual(fixture.editor.inputText, "A long draft worth keeping.")
    }

    func testAnExistingWritingWindowCannotRetargetAnotherMessage() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let controller = makeController(fixture)
        defer { controller.window.close() }
        let originalID = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        XCTAssertTrue(controller.open(draftID: originalID))
        try await settle(controller)
        let originalContent = controller.window.contentView
        XCTAssertFalse(controller.open(draftID: UUID()))
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, originalID)
        XCTAssertTrue(controller.window.contentView === originalContent)
        XCTAssertTrue(controller.open(draftID: originalID))
        XCTAssertTrue(controller.window.contentView === originalContent)
    }

    func testWindowFrameFitsSmallAndOffsetDisplays() {
        let visibleFrame = NSRect(x: -1280, y: 35, width: 1000, height: 680)
        let oversized = NSRect(x: -500, y: -400, width: 1180, height: 840)
        XCTAssertEqual(WritingWindowController.constrainedFrame(oversized, visibleFrame: visibleFrame), visibleFrame)
        let small = NSRect(x: -1600, y: 900, width: 700, height: 500)
        XCTAssertEqual(
            WritingWindowController.constrainedFrame(small, visibleFrame: visibleFrame),
            NSRect(x: -1280, y: 215, width: 700, height: 500)
        )
    }

    private func makeController(
        _ fixture: Fixture,
        document: DraftDocumentState = DraftDocumentState(),
        onHide: @escaping () -> Void = {},
        onReturn: @escaping () -> Void = {}
    ) -> WritingWindowController {
        WritingWindowController(viewModel: fixture.editor, documentState: document,
            writingWindowState: fixture.state, onHideMain: onHide, onReturnToMain: onReturn,
            openProviderSettings: {}, frameAutosaveName: fixture.autosaveName)
    }

    private func settle(_ controller: WritingWindowController) async throws {
        try await Task.sleep(for: .milliseconds(120))
        controller.window.contentView?.layoutSubtreeIfNeeded()
    }

    private func makeFixture(sessionTitle: String? = "Long writing") throws -> Fixture {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appending(path: "writing-window-tests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        var collection = SourceDraftCollection.default
        collection.createSession(customTitle: sessionTitle)
        collection.updateSelectedDraftText("A long draft worth keeping.")
        let engine = WritingWindowTestEngine()
        return Fixture(directory: directory, autosaveName: "WritingWindowTests.\(UUID())",
            editor: EditorViewModel(configStore: config, initialDraftCollection: collection,
                polishEngine: engine, translationEngine: engine,
                clipboardWriter: { _ in }), state: WritingWindowState())
    }

    private struct Fixture {
        let directory: URL
        let autosaveName: String
        let editor: EditorViewModel
        let state: WritingWindowState

        @MainActor func cleanUp() {
            editor.stop()
            NSWindow.removeFrame(usingName: autosaveName)
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

private actor WritingWindowTestEngine: WritingEngine, TranslationEngine {
    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult { throw CancellationError() }
    func translate(_ request: TranslationRequest) async throws -> TranslationResult { throw CancellationError() }
    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
