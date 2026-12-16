import AppKit
import XCTest
import ZDraftCore
@testable import ZDraft

final class GhostTextTests: XCTestCase {
    @MainActor
    func testCompletionSpellingGuardPausesLikelyTyposButTrustsKnownTerms() {
        XCTAssertTrue(
            CompletionSpellingGuard.hasLikelyMisspelledTrailingWord(
                in: "Please snd",
                isKnownTerm: { _ in false }, dictionary: .testEnglish
            )
        )
        XCTAssertTrue(
            CompletionSpellingGuard.hasLikelyMisspelledTrailingWord(
                in: "Please teh",
                isKnownTerm: { _ in false }, dictionary: .testEnglish
            )
        )
        XCTAssertFalse(
            CompletionSpellingGuard.hasLikelyMisspelledTrailingWord(
                in: "Could you please",
                isKnownTerm: { _ in false }, dictionary: .testEnglish
            )
        )
        XCTAssertFalse(
            CompletionSpellingGuard.hasLikelyMisspelledTrailingWord(
                in: "Use cotypist",
                isKnownTerm: { $0 == "cotypist" }, dictionary: .testEnglish
            )
        )
    }

    func testConditionalShortcutsPreserveTypingAndRejectConflicts() {
        let defaults = InlineShortcutConfiguration.default
        XCTAssertEqual(defaults.action(keyCode: 48, modifierFlags: 0), .acceptWord)
        XCTAssertEqual(defaults.action(keyCode: 53, modifierFlags: 0), .dismiss)
        XCTAssertNil(defaults.action(keyCode: 48, modifierFlags: 1 << 19))
        XCTAssertNil(defaults.action(keyCode: 48, modifierFlags: 1 << 18))
        XCTAssertFalse(InlineShortcutConfiguration.allows(.init(keyCode: 0, modifierFlags: 0)))
        XCTAssertFalse(InlineShortcutConfiguration.allows(.init(keyCode: 0, modifierFlags: 1 << 17)))
        var custom = defaults
        custom.dismiss = defaults.acceptWord
        XCTAssertFalse(custom.isValid())
        custom.dismiss = .defaultTranslateShortcut
        XCTAssertFalse(custom.isValid(avoiding: [.defaultTranslateShortcut]))
    }

    func testGeometryRejectsBrokenAndOffscreenCaretWithoutFallback() {
        let field = CGRect(x: 200, y: 300, width: 400, height: 200)
        XCTAssertTrue(InlinePresentation.validCaret(CGRect(x: 250, y: 320, width: 0, height: 20), inside: field))
        for caret in [CGRect.zero, CGRect(x: 0, y: 0, width: 0, height: 20),
                      CGRect(x: 250, y: 320, width: 250, height: 20),
                      CGRect(x: 250, y: 490, width: 0, height: 20)] {
            XCTAssertFalse(InlinePresentation.validCaret(caret, inside: field))
        }
        XCTAssertEqual(InlinePresentation.appKitFrame(fromAX: CGRect(x: -600, y: 100, width: 200, height: 40), primaryScreenTop: 900),
                       CGRect(x: -600, y: 760, width: 200, height: 40))
        XCTAssertFalse(InlinePresentation.hasRoomAfterCursor(suffix: "existing text"))
        XCTAssertTrue(InlinePresentation.hasRoomAfterCursor(suffix: "\nNext paragraph"))
    }

    @MainActor
    func testGhostLayoutWrapsAndNeverAcceptsInvisibleLines() async {
        let text = "a few words that wrap onto several lines of ghost text"
        let layout = GhostTextLayout(text: text, font: .systemFont(ofSize: 14), color: .gray,
                                     size: CGSize(width: 150, height: 40), firstLineIndent: 65, lineHeight: 20)
        XCTAssertFalse(layout.visibleText.isEmpty)
        XCTAssertTrue(text.hasPrefix(layout.visibleText))
        XCTAssertLessThan(layout.visibleText.count, text.count)
        let clipped = GhostTextLayout(text: text, font: .systemFont(ofSize: 14), color: .gray,
                                      size: CGSize(width: 150, height: 8), firstLineIndent: 0, lineHeight: 20)
        XCTAssertEqual(clipped.visibleText, "")
    }

    @MainActor
    func testAcceptedInsertionIsOneUndoStepAtUnicodeCursor() async {
        let view = GhostTextView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        view.isRichText = false
        view.allowsUndo = true
        view.string = "你好 👋\nNext paragraph"
        let cursor = ("你好 👋" as NSString).length
        view.setSelectedRange(NSRange(location: cursor, length: 0))
        let manager = view.undoManager!
        manager.beginUndoGrouping()
        view.insertText("，欢迎", replacementRange: view.selectedRange())
        manager.endUndoGrouping()
        XCTAssertEqual(view.string, "你好 👋，欢迎\nNext paragraph")
        XCTAssertEqual(view.selectedRange().location, cursor + ("，欢迎" as NSString).length)
        XCTAssertTrue(manager.canUndo)
        manager.undo()
        XCTAssertEqual(view.string, "你好 👋\nNext paragraph")
        manager.redo()
        XCTAssertEqual(view.string, "你好 👋，欢迎\nNext paragraph")
    }

    @MainActor
    func testPreviewDoesNotMutateDocumentAndIMEInvalidatesIt() async {
        let view = GhostTextView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        view.isRichText = false
        view.allowsUndo = true
        view.string = "Review the "
        view.setSelectedRange(NSRange(location: 11, length: 0))
        view.suggestionSnapshot = view.snapshot
        view.suggestion = "proposal"
        XCTAssertEqual(view.string, "Review the ")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 11, length: 0))
        XCTAssertFalse(view.undoManager?.canUndo ?? false)
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(view.suggestion, "")
    }
}
