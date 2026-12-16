import AppKit
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class TextInteractionTests: XCTestCase {
    func testEmptyPlaceholderAndFirstGlyphShareBaselineWithoutEnlargingCaret() throws {
        let fixture = TextInteractionFixture()
        defer { fixture.close() }
        let source = fixture.source
        source.placeholder = "Start writing"
        source.setText("")
        let emptyCaret = fixture.caret(in: source, at: 0)
        let placeholderBaseline = try XCTUnwrap(source.placeholderFirstBaseline)
        XCTAssertEqual(emptyCaret.height, MessageEditorLayout.bodyParagraphStyle.minimumLineHeight, accuracy: 1)

        for text in ["A", "中", "Hello 世界", String(repeating: "Wrapped 中文 text. ", count: 30)] {
            source.setText("")
            // Compare identical text to verify our placeholder uses native metrics,
            // while caret height must remain stable across every writing system.
            source.placeholder = text
            let textPlaceholderBaseline = try XCTUnwrap(source.placeholderFirstBaseline)
            source.insertText(text, replacementRange: NSRange(location: 0, length: 0))
            source.layoutManager?.ensureLayout(for: try XCTUnwrap(source.textContainer))
            let glyph = try XCTUnwrap(source.layoutManager).location(forGlyphAt: 0)
            XCTAssertEqual(source.textContainerOrigin.x + glyph.x, textPlaceholderBaseline.x, accuracy: 0.1)
            XCTAssertEqual(source.textContainerOrigin.y + glyph.y, textPlaceholderBaseline.y, accuracy: 0.1)
            XCTAssertEqual(fixture.caret(in: source, at: 0).height, emptyCaret.height, accuracy: 0.1)
            if text.count > 100 {
                XCTAssertEqual(fixture.caret(in: source, at: 80).height, emptyCaret.height, accuracy: 0.1)
            }
            XCTAssertEqual((source.typingAttributes[.font] as? NSFont)?.pointSize, MessageEditorLayout.bodyPointSize)
        }
        source.setText("")
        source.placeholder = "Start writing"
        XCTAssertEqual(fixture.caret(in: source, at: 0).height, emptyCaret.height, accuracy: 0.1)
        XCTAssertEqual(source.placeholderFirstBaseline, placeholderBaseline)
    }

    func testStyledPasteKeepsPlainTextFontAndCaretMetrics() throws {
        let fixture = TextInteractionFixture()
        defer { fixture.close() }
        let board = NSPasteboard(name: NSPasteboard.Name("zdraft-text-test-\(UUID())"))
        defer { board.releaseGlobally() }
        let text = "Large styled paste 中文"
        let styled = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 40)])
        let richData = try styled.data(from: NSRange(location: 0, length: styled.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        board.declareTypes([.rtf, .string], owner: nil)
        board.setData(richData, forType: .rtf)
        board.setString(text, forType: .string)
        let initialHeight = fixture.caret(in: fixture.source, at: 0).height
        XCTAssertTrue(fixture.source.readSelection(from: board))
        XCTAssertEqual(fixture.source.string, text)
        XCTAssertEqual((fixture.source.typingAttributes[.font] as? NSFont)?.pointSize, MessageEditorLayout.bodyPointSize)
        XCTAssertEqual(fixture.caret(in: fixture.source, at: 0).height, initialHeight, accuracy: 0.1)
    }

    func testContextMenuInsideSelectionPreservesRangeAndScrollPosition() throws {
        let fixture = TextInteractionFixture()
        defer { fixture.close() }
        let source = fixture.source
        source.setText(String(repeating: "alpha beta 中文\n", count: 50))
        let range = NSRange(location: 6, length: 4)
        source.setSelectedRange(range)
        let originalScroll = fixture.sourceScroll.contentView.bounds.origin
        let menu = try XCTUnwrap(source.menu(for: fixture.contextEvent(in: source, at: 7)))
        XCTAssertEqual(source.selectedRange(), range)
        XCTAssertEqual(fixture.sourceScroll.contentView.bounds.origin, originalScroll)
        let copy = try XCTUnwrap(menu.items.first { $0.action == #selector(NSText.copy(_:)) })
        XCTAssertTrue(copy.target as? NSTextView === source)
        XCTAssertTrue(source.validateUserInterfaceItem(copy))

        let board = NSPasteboard(name: NSPasteboard.Name("zdraft-selection-test-\(UUID())"))
        defer { board.releaseGlobally() }
        // Use the types advertised by NSTextView, just as its native Copy command does;
        // AppKit can still expose the legacy string pasteboard type here.
        let types = source.writablePasteboardTypes
        board.declareTypes(types, owner: nil)
        XCTAssertTrue(source.writeSelection(to: board, types: types))
        XCTAssertEqual(board.string(forType: try XCTUnwrap(types.first)), "beta")
        source.setSelectedRange(NSRange(location: 6, length: 0))
        XCTAssertFalse(source.validateUserInterfaceItem(copy))
        let cut = try XCTUnwrap(menu.items.first { $0.action == #selector(NSText.cut(_:)) })
        XCTAssertFalse(source.validateUserInterfaceItem(cut))
    }

    func testContextMenuUsesTheClickedEditorsUndoManagerAndPolishActionName() async throws {
        let fixture = TextInteractionFixture()
        defer { fixture.close() }
        fixture.source.setText("Original")
        XCTAssertTrue(fixture.source.applyPolishedText("Polished", replacing: "Original"))
        fixture.translation.setText("Translation")
        fixture.translation.insertText(" edited", replacementRange: NSRange(location: 11, length: 0))
        fixture.translation.breakUndoCoalescing()
        try await Task.sleep(for: .milliseconds(20))
        fixture.window.makeFirstResponder(fixture.translation)

        let sourceMenu = try XCTUnwrap(fixture.source.menu(for: fixture.contextEvent(in: fixture.source, at: 0)))
        let sourceUndo = try XCTUnwrap(sourceMenu.items.first)
        XCTAssertEqual(sourceUndo.title, "Undo Polish")
        XCTAssertTrue(sourceUndo.target as? NSTextView === fixture.source)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(sourceUndo.action), to: sourceUndo.target, from: sourceUndo))
        XCTAssertEqual(fixture.source.string, "Original")
        XCTAssertEqual(fixture.translation.string, "Translation edited")

        let translationMenu = try XCTUnwrap(fixture.translation.menu(for: fixture.contextEvent(in: fixture.translation, at: 0)))
        let translationUndo = try XCTUnwrap(translationMenu.items.first)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(translationUndo.action), to: translationUndo.target, from: translationUndo))
        XCTAssertEqual(fixture.translation.string, "Translation")
        XCTAssertEqual(fixture.source.string, "Original")
        let redo = try XCTUnwrap(fixture.source.editingMenu(preserving: nil).items.dropFirst().first)
        XCTAssertEqual(redo.title, "Redo Polish")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(redo.action), to: redo.target, from: redo))
        XCTAssertEqual(fixture.source.string, "Polished")
        XCTAssertEqual(fixture.translation.string, "Translation")
    }

    func testRepeatedMenuConstructionKeepsNativeAuxiliaryItemsAndRemovesFormatting() throws {
        let fixture = TextInteractionFixture()
        defer { fixture.close() }
        let native = NSMenu()
        native.addItem(NSMenuItem(title: "Native Copy", action: #selector(NSText.copy(_:)), keyEquivalent: ""))
        let spelling = NSMenuItem(title: "Spelling", action: nil, keyEquivalent: "")
        spelling.submenu = NSMenu()
        spelling.submenu?.addItem(NSMenuItem(title: "Check", action: NSSelectorFromString("checkSpelling:"), keyEquivalent: ""))
        native.addItem(spelling)
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu()
        services.submenu?.addItem(NSMenuItem(title: "Service", action: NSSelectorFromString("syntheticService:"), keyEquivalent: ""))
        native.addItem(services)
        let formatting = NSMenuItem(title: "Localized formatting label", action: nil, keyEquivalent: "")
        formatting.submenu = NSMenu()
        formatting.submenu?.addItem(NSMenuItem(title: "Font panel", action: NSSelectorFromString("orderFrontFontPanel:"), keyEquivalent: ""))
        native.addItem(formatting)

        for _ in 0..<3 {
            let menu = fixture.source.editingMenu(preserving: native)
            XCTAssertEqual(menu.items.filter { $0.action == #selector(NSText.copy(_:)) }.count, 1)
            XCTAssertNotNil(menu.items.first { $0.title == "Spelling" }?.submenu)
            XCTAssertNotNil(menu.items.first { $0.title == "Services" }?.submenu)
            XCTAssertFalse(menu.items.contains { $0.title == formatting.title })
            XCTAssertEqual(native.items.count, 4)
            XCTAssertEqual(spelling.submenu?.items.count, 1)
            XCTAssertTrue(spelling.menu === native)
        }
    }

    func testReadOnlyTranslationKeepsCopyAvailableWithoutConsumingUndoOrRedo() async throws {
        let fixture = TextInteractionFixture()
        defer { fixture.close() }
        let translation = fixture.translation
        translation.setText("Translation")
        translation.insertText(" edited", replacementRange: NSRange(location: 11, length: 0))
        translation.breakUndoCoalescing()
        try await Task.sleep(for: .milliseconds(20))
        translation.isEditable = false
        translation.setSelectedRange(NSRange(location: 0, length: 11))
        let menu = translation.editingMenu(preserving: nil)
        let undo = try XCTUnwrap(menu.items.first)
        let copy = try XCTUnwrap(menu.items.first { $0.action == #selector(NSText.copy(_:)) })
        XCTAssertTrue(translation.validateUserInterfaceItem(copy))
        XCTAssertFalse(translation.validateUserInterfaceItem(undo))
        XCTAssertTrue(translation.undoManager?.canUndo == true)
        // Validate the action guard too: a stale menu must not consume native undo history
        // while a translation request temporarily makes the result read-only.
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(undo.action), to: undo.target, from: undo))
        XCTAssertEqual(translation.string, "Translation edited")
        XCTAssertTrue(translation.undoManager?.canUndo == true)

        translation.isEditable = true
        translation.undoManager?.undo()
        XCTAssertEqual(translation.string, "Translation")
        translation.isEditable = false
        let redo = try XCTUnwrap(translation.editingMenu(preserving: nil).items.dropFirst().first)
        XCTAssertFalse(translation.validateUserInterfaceItem(redo))
        XCTAssertTrue(translation.undoManager?.canRedo == true)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(redo.action), to: redo.target, from: redo))
        XCTAssertEqual(translation.string, "Translation")
        XCTAssertTrue(translation.undoManager?.canRedo == true)
        translation.isEditable = true
        translation.undoManager?.redo()
        XCTAssertEqual(translation.string, "Translation edited")
    }

    func testMenuDoesNotCommitIMEAndNativeSelectionCommandsRemainAvailable() throws {
        let fixture = TextInteractionFixture()
        defer { fixture.close() }
        let source = fixture.source
        source.setText("alpha beta\n第二段文字\n")
        source.setSelectedRange(NSRange(location: 7, length: 0))
        source.selectWord(nil)
        XCTAssertEqual(source.selectedRange(), NSRange(location: 6, length: 4))
        source.selectParagraph(nil)
        XCTAssertEqual(source.selectedRange(), NSRange(location: 0, length: 11))
        source.setSelectedRange(NSRange(location: 0, length: 0))
        source.moveForwardAndModifySelection(nil)
        XCTAssertEqual(source.selectedRange(), NSRange(location: 0, length: 1))
        source.setSelectedRange(NSRange(location: (source.string as NSString).length, length: 0))
        source.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        let markedRange = source.markedRange()
        let selectedRange = source.selectedRange()
        _ = source.menu(for: fixture.contextEvent(in: source, at: selectedRange.location))
        XCTAssertTrue(source.hasMarkedText())
        XCTAssertEqual(source.markedRange(), markedRange)
        XCTAssertEqual(source.selectedRange(), selectedRange)
        source.insertText("拼", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(source.hasMarkedText())
        XCTAssertTrue(source.string.hasSuffix("拼"))
    }

    func testAppearanceModeChangesPreserveNativeEditingStateAndTextHeight() async throws {
        let appearance = ZDraftAppearance.shared
        let previousMode = appearance.mode
        defer { appearance.apply(mode: previousMode) }
        appearance.apply(mode: .light)
        let fixture = TextInteractionFixture()
        defer { fixture.close() }
        let source = fixture.source
        let original = String(repeating: "Give the writing room to breathe. 中文内容也应保持完整。\n", count: 12)
        let polished = original + "A final thought."
        source.setText(original)
        XCTAssertTrue(source.applyPolishedText(polished, replacing: original))
        source.breakUndoCoalescing()
        try await Task.sleep(for: .milliseconds(20))
        let selection = NSRange(location: 5, length: 12)
        source.setSelectedRange(selection)
        let originalHeight = source.contentHeight(for: 420)
        source.frame.size.height = originalHeight
        fixture.sourceScroll.contentView.scroll(to: NSPoint(x: 0, y: 100))
        let scrollOrigin = fixture.sourceScroll.contentView.bounds.origin
        fixture.translation.setText("The retained translation remains selectable.")
        let translationSelection = NSRange(location: 4, length: 8)
        fixture.translation.setSelectedRange(translationSelection)
        fixture.translation.isEditable = false

        for mode in [AppAppearanceMode.dark, .light] {
            appearance.apply(mode: mode)
            source.applyTheme(textColor: ZDraftTheme.Palette.appKitTextPrimary)
            fixture.translation.applyTheme(textColor: ZDraftTheme.Palette.appKitTranslationText)
            XCTAssertEqual(source.string, polished)
            XCTAssertEqual(source.selectedRange(), selection)
            XCTAssertTrue(fixture.window.firstResponder === source)
            XCTAssertEqual(fixture.sourceScroll.contentView.bounds.origin, scrollOrigin)
            XCTAssertEqual(fixture.translation.selectedRange(), translationSelection)
            XCTAssertFalse(fixture.translation.isEditable)
            XCTAssertEqual(source.undoManager?.undoActionName, "Polish")
            XCTAssertEqual(source.font, MessageEditorLayout.bodyFont)
            XCTAssertEqual(fixture.translation.font, MessageEditorLayout.bodyFont)
            XCTAssertEqual(source.contentHeight(for: 420), originalHeight, accuracy: 0.1)
            let storedFont = source.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            XCTAssertEqual(storedFont, MessageEditorLayout.bodyFont)
        }

        source.undoManager?.undo()
        XCTAssertEqual(source.string, original)
        XCTAssertEqual(source.font, MessageEditorLayout.bodyFont)
        XCTAssertEqual(source.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
                       MessageEditorLayout.bodyFont)
        source.undoManager?.redo()
        XCTAssertEqual(source.string, polished)
        XCTAssertEqual(source.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
                       MessageEditorLayout.bodyFont)
    }

    func testAppearanceModeChangePreservesMarkedComposition() throws {
        let appearance = ZDraftAppearance.shared
        let previousMode = appearance.mode
        defer { appearance.apply(mode: previousMode) }
        appearance.apply(mode: .light)
        let fixture = TextInteractionFixture()
        defer { fixture.close() }
        let source = fixture.source
        source.setText("Keep the draft: ")
        source.setSelectedRange(NSRange(location: (source.string as NSString).length, length: 0))
        source.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        let marked = source.markedRange()
        let selection = source.selectedRange()
        let composingFont = source.font
        appearance.apply(mode: .dark)
        source.applyTheme(textColor: ZDraftTheme.Palette.appKitTextPrimary)
        XCTAssertTrue(source.hasMarkedText())
        XCTAssertEqual(source.markedRange(), marked)
        XCTAssertEqual(source.selectedRange(), selection)
        XCTAssertEqual(source.font, composingFont)
        source.insertText("拼", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(source.hasMarkedText())
        XCTAssertEqual(source.string, "Keep the draft: 拼")
        XCTAssertEqual(source.font, MessageEditorLayout.bodyFont)
        XCTAssertEqual(source.typingAttributes[.font] as? NSFont, MessageEditorLayout.bodyFont)
    }

}

@MainActor
private final class TextInteractionFixture {
    let window: NSWindow
    let source = DocumentSectionTextView(label: "Fixture source")
    let translation = DocumentSectionTextView(label: "Fixture translation")
    let sourceScroll = NSScrollView(frame: NSRect(x: 0, y: 220, width: 420, height: 180))

    init() {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 420),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        sourceScroll.documentView = source
        window.contentView?.addSubview(sourceScroll)
        source.frame = NSRect(x: 0, y: 0, width: 420, height: 180)
        translation.frame = NSRect(x: 0, y: 0, width: 420, height: 180)
        window.contentView?.addSubview(translation)
        _ = source.contentHeight(for: 420)
        _ = translation.contentHeight(for: 420)
        window.makeFirstResponder(source)
    }

    func caret(in source: NSTextView, at location: Int) -> NSRect {
        source.layoutManager?.ensureLayout(for: source.textContainer!)
        return source.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
    }

    func contextEvent(in source: NSTextView, at location: Int) -> NSEvent {
        let screenRect = caret(in: source, at: location)
        let rect = window.convertFromScreen(screenRect)
        return NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: rect.minX + 1, y: rect.midY),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    func close() { window.close() }
}
