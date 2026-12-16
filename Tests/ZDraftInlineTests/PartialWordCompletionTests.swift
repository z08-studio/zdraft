import AppKit
import XCTest
import ZDraftCore
@testable import ZDraft

final class PartialWordCompletionTests: XCTestCase {
    func testInsertionModeDefaultsToProtectedNextWords() throws {
        XCTAssertEqual(WritingCompletionRequest(prefix: "Please rev").insertionMode, .nextWords)
        let mode = CompletionInsertionMode.wordContinuation
        XCTAssertEqual(try JSONDecoder().decode(CompletionInsertionMode.self,
                                                from: JSONEncoder().encode(mode)), mode)
        XCTAssertEqual(mode.rawValue, "wordContinuation")
        XCTAssertEqual(CompletionPolicy.displayableCandidate(
            from: "iew the proposal", prefix: "Please rev", suffix: "", streamIsComplete: true
        ), " iew the proposal")
        XCTAssertFalse(CompletionPolicy.hasValidInsertionBoundaries(
            prefix: "Please rev", candidate: "iew", suffix: ""
        ))
    }

    func testWordContinuationJoinsMissingLettersAndRecoversFullPrefixEcho() {
        for raw in ["iew the proposal", " iew the proposal", "Completion: iew the proposal",
                    "Please review the proposal", "```text\niew the proposal\n```"] {
            let result = CompletionPolicy.displayableCandidate(
                from: raw, prefix: "Please rev", suffix: "", streamIsComplete: true,
                insertionMode: .wordContinuation
            )
            XCTAssertEqual(result, "iew the proposal", raw)
            XCTAssertEqual("Please rev" + (result ?? ""), "Please review the proposal")
        }
        XCTAssertEqual(InlineSuggestion.normalized(
            "iew the review", prefix: "Please rev", suffix: "", insertionMode: .wordContinuation
        ), "iew the review")
        XCTAssertEqual(CompletionPolicy.displayableCandidate(
            from: "iew", prefix: "Please rev", suffix: "", streamIsComplete: true,
            insertionMode: .wordContinuation
        ), "iew")
    }

    func testContinuationRetainsRightBoundaryAndStreamingProtections() {
        XCTAssertNil(CompletionPolicy.displayableCandidate(
            from: "iew", prefix: "Please rev", suffix: "tomorrow", streamIsComplete: true,
            insertionMode: .wordContinuation
        ))
        for prefix in ["Please ", "We have 42", "继续讨论", "Please rev-", "Use API"] {
            XCTAssertNil(CompletionPolicy.displayableCandidate(
                from: "iew", prefix: prefix, suffix: "", streamIsComplete: true,
                insertionMode: .wordContinuation
            ), prefix)
        }
        XCTAssertNil(CompletionPolicy.displayableCandidate(
            from: "中文", prefix: "Please rev", suffix: "", streamIsComplete: true,
            insertionMode: .wordContinuation
        ))
        XCTAssertNil(CompletionPolicy.displayableCandidate(
            from: "ie", prefix: "Please rev", suffix: "", streamIsComplete: false,
            insertionMode: .wordContinuation
        ))
        XCTAssertEqual(CompletionPolicy.displayableCandidate(
            from: "review the proposal", prefix: "Please", suffix: "", streamIsComplete: true
        ), " review the proposal")
        XCTAssertEqual(CompletionPolicy.displayableCandidate(
            from: "一下方案", prefix: "我们再讨论", suffix: "", streamIsComplete: true
        ), "一下方案")
    }

    func testDictionaryEvidenceRequiresExpansionWithoutAnExactWord() {
        XCTAssertTrue(CompletionTypingHeuristics.hasUnfinishedLatinToken(
            "rev", dictionaryCompletions: ["review", "revenue"]
        ))
        XCTAssertTrue(CompletionTypingHeuristics.hasUnfinishedLatinToken(
            "Revi", dictionaryCompletions: ["Review", "Reviewed"]
        ))
        XCTAssertTrue(CompletionTypingHeuristics.hasUnfinishedLatinToken(
            "wi", dictionaryCompletions: ["with", "will"]
        ))
        for (token, dictionary) in [
            ("the", ["they", "the", "there"]),
            ("review", ["reviews", "review"]),
            ("teh", ["the"]),
            ("snd", []),
            ("API", ["APIs"]),
            ("r", ["review"]),
            ("re-", ["re-entry"]),
            ("café", ["cafés"]),
        ] {
            XCTAssertFalse(CompletionTypingHeuristics.hasUnfinishedLatinToken(
                token, dictionaryCompletions: dictionary
            ), token)
        }
    }

    @MainActor
    func testFixedDictionaryRoutesFragmentsWhileKeepingKnownTermsAndTyposSafe() {
        XCTAssertEqual(CompletionSpellingGuard.insertionMode(in: "Please rev", isKnownTerm: { _ in false }, dictionary: .testEnglish),
                       .wordContinuation)
        XCTAssertEqual(CompletionSpellingGuard.insertionMode(in: "👋🏼 请帮我 revi", isKnownTerm: { _ in false }, dictionary: .testEnglish),
                       .wordContinuation)
        for prefix in ["Could you please", "Review the", "We should review", "继续讨论", "Please "] {
            XCTAssertEqual(CompletionSpellingGuard.insertionMode(in: prefix, isKnownTerm: { _ in false }, dictionary: .testEnglish),
                           .nextWords, prefix)
        }
        XCTAssertEqual(CompletionSpellingGuard.insertionMode(in: "Use cotypist", isKnownTerm: { $0 == "cotypist" }, dictionary: .testEnglish),
                       .nextWords)
        XCTAssertEqual(CompletionSpellingGuard.insertionMode(in: "Use rev", isKnownTerm: { $0 == "rev" }, dictionary: .testEnglish),
                       .nextWords)
        for prefix in ["Please teh", "Please snd"] {
            XCTAssertNil(CompletionSpellingGuard.insertionMode(in: prefix, isKnownTerm: { _ in false }, dictionary: .testEnglish))
        }
    }

    @MainActor
    func testDictionaryDifferencesDoNotForceFragmentInsertion() {
        var dictionary = CompletionSpellingGuard.Dictionary.testEnglish
        dictionary.completions = { _ in ["rev", "review"] }
        XCTAssertEqual(CompletionSpellingGuard.insertionMode(
            in: "Please rev", isKnownTerm: { _ in false }, dictionary: dictionary
        ), .nextWords)

        dictionary.completions = { _ in [] }
        dictionary.guesses = { _ in ["review"] }
        XCTAssertNil(CompletionSpellingGuard.insertionMode(
            in: "Please revi", isKnownTerm: { _ in false }, dictionary: dictionary
        ))
    }

    func testPartialWordAcceptanceAndTypeThroughPreserveUTF16CursorAndSuffix() {
        let prefix = "你好 👋🏼 Please rev"
        let suffix = "\nNext paragraph"
        let insertion = "iew the proposal"
        let cursor = (prefix as NSString).length
        XCTAssertEqual(InlineSuggestion.firstAcceptableSegment(in: insertion), "iew ")
        XCTAssertEqual(CompletionPolicy.typeThroughRemainder(
            previousText: prefix + suffix, previousSelection: NSRange(location: cursor, length: 0),
            currentText: prefix + "i" + suffix, currentSelection: NSRange(location: cursor + 1, length: 0),
            suggestion: insertion
        ), "ew the proposal")
        XCTAssertEqual(CompletionPolicy.typeThroughRemainder(
            previousText: prefix + suffix, previousSelection: NSRange(location: cursor, length: 0),
            currentText: prefix + "iew " + suffix, currentSelection: NSRange(location: cursor + 4, length: 0),
            suggestion: insertion
        ), "the proposal")
        XCTAssertNil(CompletionPolicy.typeThroughRemainder(
            previousText: prefix + suffix, previousSelection: NSRange(location: cursor, length: 0),
            currentText: prefix + "e" + suffix, currentSelection: NSRange(location: cursor + 1, length: 0),
            suggestion: insertion
        ))
    }

    @MainActor
    func testCompletedWordValidationRejectsEchoesWithoutRejectingValidRepeatedStems() {
        XCTAssertTrue(CompletionSpellingGuard.hasValidCompletedWord(
            in: "iew the proposal", prefix: "Please rev", insertionMode: .wordContinuation,
            isKnownTerm: { _ in false }, dictionary: .testEnglish
        ))
        XCTAssertFalse(CompletionSpellingGuard.hasValidCompletedWord(
            in: "review the proposal", prefix: "Please rev", insertionMode: .wordContinuation,
            isKnownTerm: { _ in false }, dictionary: .testEnglish
        ))
        XCTAssertTrue(CompletionSpellingGuard.hasValidCompletedWord(
            in: "read the proposal", prefix: "Please re", insertionMode: .wordContinuation,
            isKnownTerm: { _ in false }, dictionary: .testEnglish
        ))
        XCTAssertTrue(CompletionSpellingGuard.hasValidCompletedWord(
            in: "pist support", prefix: "Enable coty", insertionMode: .wordContinuation,
            isKnownTerm: { $0 == "cotypist" }, dictionary: .testEnglish
        ))
        XCTAssertFalse(CompletionSpellingGuard.hasValidCompletedWord(
            in: " review", prefix: "Please rev", insertionMode: .wordContinuation,
            isKnownTerm: { _ in true }, dictionary: .testEnglish
        ))
        XCTAssertTrue(CompletionSpellingGuard.hasValidCompletedWord(
            in: " unusual domain terminology", prefix: "Use", insertionMode: .nextWords,
            isKnownTerm: { _ in false }, dictionary: .testEnglish
        ))
    }
}
