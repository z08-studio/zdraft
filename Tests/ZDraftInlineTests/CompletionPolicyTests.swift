import Foundation
import XCTest
import ZDraftCore

final class CompletionPolicyTests: XCTestCase {
    func testCompletionSurfaceClassificationKeepsWritingInputsAndSuppressesUtilityFields() {
        XCTAssertEqual(
            CompletionSurfaceClassifier.classify(
                CompletionSurfaceMetadata(
                    bundleIdentifier: "com.apple.Safari",
                    role: "AXTextField",
                    subrole: "AXSearchField",
                    placeholder: "Search"
                )
            ),
            .searchField
        )
        XCTAssertEqual(
            CompletionSurfaceClassifier.classify(
                CompletionSurfaceMetadata(
                    bundleIdentifier: "com.apple.dt.Xcode",
                    role: "AXTextArea",
                    identifier: "SourceEditor.SourceEditorView",
                    frameSize: CGSize(width: 900, height: 600)
                )
            ),
            .codeEditor
        )
        XCTAssertEqual(
            CompletionSurfaceClassifier.classify(
                CompletionSurfaceMetadata(
                    bundleIdentifier: "com.microsoft.VSCode",
                    role: "AXTextArea",
                    placeholder: "Ask Copilot",
                    frameSize: CGSize(width: 600, height: 240)
                )
            ),
            .writing
        )
        XCTAssertEqual(
            CompletionSurfaceClassifier.classify(
                CompletionSurfaceMetadata(
                    bundleIdentifier: "com.tinyspeck.slackmacgap",
                    role: "AXTextArea",
                    placeholder: "Message"
                )
            ),
            .writing
        )
    }

    func testCompletionRequestPolicyActivatesOnlyEligibleWriting() {
        XCTAssertEqual(
            CompletionRequestPolicy.decision(
                surface: .searchField,
                prefix: "swift package",
                hasLikelyMisspelledTrailingWord: false
            ),
            .searchField
        )
        XCTAssertEqual(
            CompletionRequestPolicy.decision(
                surface: .codeEditor,
                prefix: "let result =",
                hasLikelyMisspelledTrailingWord: false
            ),
            .codeEditor
        )
        XCTAssertEqual(
            CompletionRequestPolicy.decision(
                surface: .writing,
                prefix: "Please snd",
                hasLikelyMisspelledTrailingWord: true
            ),
            .likelyMisspelledTrailingWord
        )
        XCTAssertEqual(
            CompletionRequestPolicy.decision(
                surface: .writing,
                prefix: "Ok",
                hasLikelyMisspelledTrailingWord: false
            ),
            .insufficientContext
        )
        XCTAssertEqual(
            CompletionRequestPolicy.decision(
                surface: .writing,
                prefix: "Please send",
                hasLikelyMisspelledTrailingWord: false
            ),
            .request
        )
        XCTAssertEqual(CompletionTypingHeuristics.trailingLatinToken(in: "Please snd"), "snd")
        XCTAssertNil(CompletionTypingHeuristics.trailingLatinToken(in: "Please send "))
        XCTAssertFalse(CompletionTypingHeuristics.shouldCheckSpelling(of: "API"))
        XCTAssertTrue(CompletionTypingHeuristics.shouldCheckSpelling(of: "snd"))
    }

    func testNormalizationRemovesEchoedContextWrappersAndExplanations() {
        XCTAssertEqual(
            InlineSuggestion.normalized(
                "Review the proposal with the team tomorrow morning",
                prefix: "Review the",
                suffix: ""
            ),
            " proposal with the team"
        )
        XCTAssertEqual(
            InlineSuggestion.normalized(
                "```text\n send it after review\n```",
                prefix: "We should",
                suffix: ""
            ),
            " send it after review"
        )
        XCTAssertEqual(
            InlineSuggestion.normalized(
                " now before merging the PR.",
                prefix: "Run the tests",
                suffix: " before merging the PR."
            ),
            " now"
        )
        XCTAssertEqual(
            InlineSuggestion.normalized(
                "Completion: send it tomorrow\nExplanation: this is concise.",
                prefix: "We can",
                suffix: ""
            ),
            " send it tomorrow"
        )
        XCTAssertEqual(
            InlineSuggestion.normalized(
                " proposal ready",
                prefix: "Review the ",
                suffix: ""
            ),
            "proposal ready"
        )
        XCTAssertEqual(
            InlineSuggestion.normalized(
                "Here is the completion: send it tomorrow",
                prefix: "We can",
                suffix: ""
            ),
            ""
        )
        XCTAssertEqual(
            InlineSuggestion.normalized(
                "试试这个方案是否可行",
                prefix: "看看这个方案是否",
                suffix: ""
            ),
            "可行"
        )
        XCTAssertEqual(
            InlineSuggestion.normalized(
                "是否稳定",
                prefix: "再确认一下是否",
                suffix: ""
            ),
            "稳定"
        )
        XCTAssertEqual(
            InlineSuggestion.normalized(
                "明天继续检查",
                prefix: "这个问题需要",
                suffix: ""
            ),
            "明天继续检查"
        )
    }

    func testLatinCandidateHasFourWordHardLimit() {
        XCTAssertEqual(
            CompletionPolicy.limitedCandidate(" send the final report tomorrow morning"),
            " send the final report"
        )
        XCTAssertEqual(
            CompletionPolicy.limitedCandidate(" use a state-of-the-art model"),
            " use a state-of-the-art model"
        )
        XCTAssertEqual(
            CompletionPolicy.limitedCandidate(" don't send it yet, please"),
            " don't send it yet,"
        )
        XCTAssertEqual(
            CompletionPolicy.limitedCandidate(" keep 中文版本 ready now"),
            " keep 中文版本 ready"
        )
    }

    func testDisplayableCandidateRejectsBrokenInsertionBoundariesAndOverlongOutput() {
        XCTAssertEqual(
            CompletionPolicy.displayableCandidate(
                from: "send it tomorrow",
                prefix: "Please",
                suffix: "",
                streamIsComplete: true
            ),
            " send it tomorrow"
        )
        XCTAssertEqual(
            CompletionPolicy.displayableCandidate(
                from: " send it tomorrow",
                prefix: "Please",
                suffix: "",
                streamIsComplete: true
            ),
            " send it tomorrow"
        )
        XCTAssertNil(
            CompletionPolicy.displayableCandidate(
                from: "send it",
                prefix: "Please ",
                suffix: "tomorrow",
                streamIsComplete: true
            )
        )
        XCTAssertNil(
            CompletionPolicy.displayableCandidate(
                from: " send the revised file tomorrow",
                prefix: "Please",
                suffix: "",
                streamIsComplete: true
            )
        )
        XCTAssertFalse(CompletionPolicy.fitsLengthBudget(" keep 中文版本 ready now"))
    }

    func testStableDisplayBuffersPartialWordsAndAllowsNaturalOneWordFinish() {
        XCTAssertNil(
            CompletionPolicy.displayableCandidate(
                from: " send the rep",
                prefix: "Please",
                suffix: "",
                streamIsComplete: false
            )
        )
        XCTAssertEqual(
            CompletionPolicy.displayableCandidate(
                from: " send the ",
                prefix: "Please",
                suffix: "",
                streamIsComplete: false
            ),
            " send the "
        )
        XCTAssertNil(
            CompletionPolicy.displayableCandidate(
                from: " tomorrow ",
                prefix: "Let's meet",
                suffix: "",
                streamIsComplete: false
            )
        )
        XCTAssertEqual(
            CompletionPolicy.displayableCandidate(
                from: " tomorrow",
                prefix: "Let's meet",
                suffix: "",
                streamIsComplete: true
            ),
            " tomorrow"
        )
        XCTAssertEqual(
            CompletionPolicy.displayableCandidate(
                from: " tomorrow.",
                prefix: "Let's meet",
                suffix: "",
                streamIsComplete: false
            ),
            " tomorrow."
        )
    }

    func testCJKCandidatesUseCharacterLimitAndPhraseAcceptance() {
        XCTAssertEqual(
            CompletionPolicy.limitedCandidate("明天下午一起讨论项目进展情况"),
            "明天下午一起讨论项目"
        )
        XCTAssertNil(
            CompletionPolicy.displayableCandidate(
                from: "明天下午",
                prefix: "我们",
                suffix: "",
                streamIsComplete: false
            )
        )
        XCTAssertEqual(
            CompletionPolicy.displayableCandidate(
                from: "明天下午见。",
                prefix: "我们",
                suffix: "",
                streamIsComplete: false
            ),
            "明天下午见。"
        )
        XCTAssertEqual(
            InlineSuggestion.firstAcceptableSegment(in: " 明天下午见。后续"),
            " 明天下午见。"
        )
    }

    func testFirstAcceptableSegmentHandlesWordsConnectorsAndLeadingPunctuation() {
        XCTAssertEqual(InlineSuggestion.firstAcceptableSegment(in: " the final review"), " the ")
        XCTAssertEqual(InlineSuggestion.firstAcceptableSegment(in: " don't resend it"), " don't ")
        XCTAssertEqual(InlineSuggestion.firstAcceptableSegment(in: ", and continue"), ", and ")
        XCTAssertEqual(InlineSuggestion.firstAcceptableSegment(in: " review, then send"), " review, ")
    }

    func testTypeThroughConsumesSuggestionPrefixUsingUTF16Selections() {
        let previous = TextInputSnapshot(
            bundleIdentifier: "com.example.editor",
            applicationName: "Editor",
            text: "Review the  tomorrow",
            selection: NSRange(location: ("Review the " as NSString).length, length: 0)
        )
        let current = TextInputSnapshot(
            bundleIdentifier: previous.bundleIdentifier,
            applicationName: previous.applicationName,
            text: "Review the pro tomorrow",
            selection: NSRange(location: ("Review the pro" as NSString).length, length: 0)
        )
        XCTAssertEqual(
            CompletionPolicy.typeThroughRemainder(
                previous: previous,
                current: current,
                suggestion: "proposal today"
            ),
            "posal today"
        )

        let unicodePrefix = "你好 👩‍💻 "
        let unicodePrevious = TextInputSnapshot(
            bundleIdentifier: "com.example.editor",
            applicationName: "Editor",
            text: unicodePrefix,
            selection: NSRange(location: (unicodePrefix as NSString).length, length: 0)
        )
        let unicodeCurrent = TextInputSnapshot(
            bundleIdentifier: "com.example.editor",
            applicationName: "Editor",
            text: unicodePrefix + "明天",
            selection: NSRange(location: ((unicodePrefix + "明天") as NSString).length, length: 0)
        )
        XCTAssertEqual(
            CompletionPolicy.typeThroughRemainder(
                previous: unicodePrevious,
                current: unicodeCurrent,
                suggestion: "明天下午见"
            ),
            "下午见"
        )

        let emojiCurrentText = unicodePrefix + "👩‍💻"
        XCTAssertEqual(
            CompletionPolicy.typeThroughRemainder(
                previousText: unicodePrefix,
                previousSelection: unicodePrevious.selection,
                currentText: emojiCurrentText,
                currentSelection: NSRange(
                    location: (emojiCurrentText as NSString).length,
                    length: 0
                ),
                suggestion: "👩‍💻 is ready"
            ),
            " is ready"
        )
    }

    func testTypeThroughRejectsDivergentOrNonInsertionEdits() {
        XCTAssertNil(
            CompletionPolicy.typeThroughRemainder(
                previousText: "Send ",
                previousSelection: NSRange(location: 5, length: 0),
                currentText: "Send x",
                currentSelection: NSRange(location: 6, length: 0),
                suggestion: "tomorrow"
            )
        )
        XCTAssertNil(
            CompletionPolicy.typeThroughRemainder(
                previousText: "Send  now",
                previousSelection: NSRange(location: 5, length: 0),
                currentText: "Changed Send  now",
                currentSelection: NSRange(location: 7, length: 0),
                suggestion: "tomorrow"
            )
        )
        XCTAssertNil(
            CompletionPolicy.typeThroughRemainder(
                previousText: "Send ",
                previousSelection: NSRange(location: 99, length: 0),
                currentText: "Send tomorrow",
                currentSelection: NSRange(location: 13, length: 0),
                suggestion: "tomorrow"
            )
        )
        XCTAssertEqual(
            CompletionPolicy.typeThroughRemainder(
                previousText: "Send ",
                previousSelection: NSRange(location: 5, length: 0),
                currentText: "Send tomorrow",
                currentSelection: NSRange(location: 13, length: 0),
                suggestion: "tomorrow"
            ),
            ""
        )
    }
}
