import Foundation
import XCTest
import ZDraftCore

final class CompletionSchedulingTests: XCTestCase {
    func testRequestSurvivesForwardTypingAndReturnsOnlyUntypedText() {
        let origin = input("Please rev")
        let current = input("Please revi")
        XCTAssertTrue(CompletionSchedulingPolicy.canRetainRequest(origin: origin, current: current))
        XCTAssertEqual(CompletionSchedulingPolicy.rebasedCandidate("iew the draft", origin: origin, current: current), "ew the draft")
        XCTAssertNil(CompletionSchedulingPolicy.rebasedCandidate("olution", origin: origin, current: current))
        XCTAssertEqual(CompletionSchedulingPolicy.rebasedCandidate("iew", origin: origin, current: input("Please review")), "")
    }

    func testReplacementDeletionCaretMovementAndChangedSuffixInvalidate() {
        let origin = input("Review this\nnext", caret: 11)
        for changed in [
            input("Review tha\nnext", caret: 10),
            input("Review this\nnext", caret: 10),
            input("Review this now\nother", caret: 15),
            input("Review this\nnew\nnext", caret: 15),
            input("Rewrite this now\nnext", caret: 16),
            input("Review this now\nnext", caret: 11, length: 4)
        ] {
            XCTAssertFalse(CompletionSchedulingPolicy.canRetainRequest(origin: origin, current: changed))
        }
        XCTAssertTrue(CompletionSchedulingPolicy.canRetainRequest(origin: origin, current: input("Review this now\nnext", caret: 15)))
    }

    func testUTF16OffsetsAndBoundedRetention() {
        let origin = input("👍 请你")
        XCTAssertEqual(CompletionSchedulingPolicy.rebasedCandidate("检查一下", origin: origin, current: input("👍 请你检查")), "一下")
        XCTAssertFalse(CompletionSchedulingPolicy.canRetainRequest(origin: origin, current: input(origin.text + String(repeating: "a", count: 65))))
        var anotherApp = origin
        anotherApp.bundleIdentifier = "another.app"
        XCTAssertFalse(CompletionSchedulingPolicy.canRetainRequest(origin: origin, current: anotherApp))
        for caret in [-1, NSNotFound, 1_000] {
            XCTAssertFalse(CompletionSchedulingPolicy.canRetainRequest(origin: origin, current: input(origin.text, caret: caret)))
        }
    }

    func testWordBoundariesTriggerSoonerThanPartialWords() {
        XCTAssertEqual(CompletionSchedulingPolicy.debounceMilliseconds(for: input("Please ")), 150)
        XCTAssertEqual(CompletionSchedulingPolicy.debounceMilliseconds(for: input("好的，")), 150)
        XCTAssertEqual(CompletionSchedulingPolicy.debounceMilliseconds(for: input("Please rev")), 250)
    }

    func testCaretInsideEmojiOrCombiningCharacterCannotRetainRequest() {
        for (text, caret) in [("👩‍💻 next", 2), ("e\u{301} next", 1), ("🇨🇳 next", 2)] {
            let snapshot = input(text, caret: caret)
            XCTAssertFalse(CompletionSchedulingPolicy.canRetainRequest(origin: snapshot, current: snapshot))
            XCTAssertEqual(CompletionSchedulingPolicy.debounceMilliseconds(for: snapshot), 250)
        }
    }

    private func input(_ text: String, caret: Int? = nil, length: Int = 0) -> TextInputSnapshot {
        TextInputSnapshot(bundleIdentifier: "test.app", applicationName: "Test", text: text,
                          selection: NSRange(location: caret ?? text.utf16.count, length: length))
    }
}
