import AppKit
import SwiftUI
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class ThemeWorkspaceTests: XCTestCase {
    func testSwitchingAppearanceAndPanelsKeepsTheMountedEditorSelectionAndUndoHistory() async throws {
        let appearance = ZDraftAppearance.shared
        let original = AppConfiguration(appearanceMode: appearance.mode, translucentPanels: appearance.translucentPanels,
                                        editorZoomPercentage: appearance.editorZoomPercentage)
        defer { appearance.apply(original) }
        appearance.apply(mode: .light)

        let directory = FileManager.default.temporaryDirectory.appending(path: "theme-workspace-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        var collection = SourceDraftCollection.default
        collection.createSession(customTitle: "A little clarity")
        collection.updateSelectedDraftText("A thought to keep. 中文内容。")
        let engine = ThemeWorkspaceEngine()
        let editor = EditorViewModel(configStore: config, initialDraftCollection: collection,
            polishEngine: engine, translationEngine: engine,
            clipboardWriter: { _ in })
        let host = NSHostingView(rootView: MainPanelView(viewModel: editor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await settle(host)
        let source = try XCTUnwrap(sourceEditor(in: host))
        window.makeFirstResponder(source)
        let before = source.string
        source.insertText(" Keep this edit.", replacementRange: NSRange(location: (before as NSString).length, length: 0))
        source.breakUndoCoalescing()
        try await settle(host)
        let edited = source.string
        let selection = NSRange(location: 2, length: 7)
        source.setSelectedRange(selection)
        let draftID = editor.selectedSourceDraftID

        func hasWindowBlur(_ view: NSView) -> Bool {
            if let blur = view as? NSVisualEffectView, blur.blendingMode == .behindWindow, blur.material == .sidebar {
                return true
            }
            return view.subviews.contains { hasWindowBlur($0) }
        }
        let canUseGlass = !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            && !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        for (mode, glass) in [(AppAppearanceMode.light, false), (.light, true), (.dark, true), (.system, true)] {
            appearance.apply(AppConfiguration(appearanceMode: mode, translucentPanels: glass))
            try await settle(host)
            XCTAssertEqual(appearance.translucentPanels, glass)
            XCTAssertEqual(hasWindowBlur(host), glass && canUseGlass)
            XCTAssertTrue(sourceEditor(in: host) === source, "Changing appearance must keep the native editor mounted")
            XCTAssertTrue(window.firstResponder === source)
            XCTAssertEqual(source.string, edited)
            XCTAssertEqual(editor.inputText, edited)
            XCTAssertEqual(source.selectedRange(), selection)
            XCTAssertEqual(editor.selectedSourceDraftID, draftID)
            XCTAssertEqual(source.font, MessageEditorLayout.bodyFont)
            XCTAssertTrue(source.undoManager?.canUndo == true)
        }
        source.undoManager?.undo()
        XCTAssertEqual(source.string, before)
        XCTAssertEqual(editor.inputText, before)
        source.undoManager?.redo()
        XCTAssertEqual(source.string, edited)
        XCTAssertFalse(window.isVisible)
    }

    func testCollapsingSidebarKeepsEditorSelectionUndoAndExpandedWidth() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "sidebar-workspace-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let configURL = directory.appending(path: "config.json")
        let config = ConfigStore(fileURL: configURL)
        config.configuration.sessionSidebarWidth = 244
        var collection = SourceDraftCollection.default
        collection.createSession(customTitle: "Product review")
        collection.updateSelectedDraftText("A thought to keep.")
        let engine = ThemeWorkspaceEngine()
        let editor = EditorViewModel(configStore: config, initialDraftCollection: collection,
            polishEngine: engine, translationEngine: engine,
            clipboardWriter: { _ in })
        defer { editor.stop() }
        let host = NSHostingView(rootView: MainPanelView(viewModel: editor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await settle(host)
        let source = try XCTUnwrap(sourceEditor(in: host))
        window.makeFirstResponder(source)
        let original = source.string
        source.insertText(" Keep this edit.", replacementRange: NSRange(location: (original as NSString).length, length: 0))
        source.breakUndoCoalescing()
        try await settle(host)
        let edited = source.string
        let selection = NSRange(location: 2, length: 7)
        source.setSelectedRange(selection)
        let draftID = editor.selectedSourceDraftID
        let sessionID = editor.selectedSourceSessionID
        let expandedEditorWidth = source.frame.width

        for collapsed in [true, false, true] {
            editor.persistSessionSidebarCollapsed(collapsed)
            try await settle(host)
            XCTAssertEqual(editor.isSessionSidebarCollapsed, collapsed)
            XCTAssertEqual(ConfigStore(fileURL: configURL).configuration.isSessionSidebarCollapsed, collapsed)
            XCTAssertEqual(config.configuration.sessionSidebarWidth, 244)
            XCTAssertTrue(sourceEditor(in: host) === source)
            XCTAssertTrue(window.firstResponder === source)
            XCTAssertEqual(source.string, edited)
            XCTAssertEqual(source.selectedRange(), selection)
            XCTAssertEqual(editor.selectedSourceDraftID, draftID)
            XCTAssertEqual(editor.selectedSourceSessionID, sessionID)
            if collapsed {
                XCTAssertGreaterThan(source.frame.width, expandedEditorWidth + 150)
            } else {
                XCTAssertEqual(source.frame.width, expandedEditorWidth, accuracy: 2)
            }
            if let directory = ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"],
               let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: directory).appending(path: "sidebar-\(collapsed ? "collapsed" : "expanded").png"))
            }
        }
        source.undoManager?.undo()
        XCTAssertEqual(source.string, original)
        XCTAssertEqual(editor.inputText, original)
        source.undoManager?.redo()
        XCTAssertEqual(source.string, edited)

        let restoredHost = NSHostingView(rootView: MainPanelView(viewModel: editor))
        let restoredWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 460),
            styleMask: [.titled], backing: .buffered, defer: false)
        restoredWindow.isReleasedWhenClosed = false
        restoredWindow.contentView = restoredHost
        defer { restoredWindow.close() }
        try await settle(restoredHost)
        let restoredSource = try XCTUnwrap(sourceEditor(in: restoredHost))
        XCTAssertGreaterThan(restoredSource.frame.width, 500)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(restoredWindow.isVisible)
    }

    private func settle(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
    }

    private func sourceEditor(in view: NSView) -> DocumentSectionTextView? {
        if let editor = view as? DocumentSectionTextView, editor.accessibilityLabel() == "Message" {
            return editor
        }
        return view.subviews.lazy.compactMap { self.sourceEditor(in: $0) }.first
    }
}

private actor ThemeWorkspaceEngine: WritingEngine, TranslationEngine {
    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        throw CancellationError()
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        throw CancellationError()
    }

    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
