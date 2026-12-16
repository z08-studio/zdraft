import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class PolishVocabularyTests: XCTestCase {
    func testVocabularyEntrySanitizesAndMergesDuplicateTermsAndBackwardDecodesConfig() throws {
        let merged = PolishVocabularyEntry.sanitized([
            PolishVocabularyEntry(term: " zdraft ", aliases: ["子草稿", "zdraft", "Z draft"]),
            PolishVocabularyEntry(term: "ZDRAFT", aliases: ["兹草稿", "子草稿"], note: "App"),
            PolishVocabularyEntry(term: "   ")
        ])

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].term, "zdraft")
        XCTAssertEqual(merged[0].aliases, ["子草稿", "Z draft", "兹草稿"])
        XCTAssertEqual(merged[0].note, "App")

        let legacyConfig = try JSONDecoder().decode(AppConfiguration.self, from: Data("{}".utf8))
        XCTAssertTrue(legacyConfig.polishVocabulary.isEmpty)

        var updated = legacyConfig
        updated.polishVocabulary = merged
        XCTAssertEqual(try JSONDecoder().decode(AppConfiguration.self, from: JSONEncoder().encode(updated)).polishVocabulary, merged)
    }

    func testReviewMatchesExactContextAndProtectsCodeAndDates() throws {
        let source = SourceSnapshot(draftID: UUID(), text: "😀 用瑞森德发邮件。另一个瑞森德。周四发。\u{0060}TestFoo\u{0060}")
        let request = WritingEditRequest(source: source, intent: .refine)
        let reply = """
        {"corrections":[],"questions":
        [{"original":"瑞森德","choices":["Resend","Resend"],"context":"用瑞森德发邮件"},
         {"original":"周四","choices":["周五"]},
         {"original":"TestFoo","choices":["TestFood"]}]}
        """
        let review = try PolishReview.analyze(reply, for: request)
        XCTAssertEqual(review.items.map(\.choices), [["Resend"]])
        XCTAssertEqual(try review.applying(["Resend"]), "😀 用Resend发邮件。另一个瑞森德。周四发。\u{0060}TestFoo\u{0060}")
        XCTAssertThrowsError(try review.applying([""]))
        XCTAssertThrowsError(try review.applying(["sk-or-v1-test"]))
        XCTAssertThrowsError(try PolishReview.analyze("{}", for: request))
        XCTAssertThrowsError(try PolishReview.analyze("broken", for: request))
        XCTAssertThrowsError(try PolishReview.analyze("直接返回的文字", for: request))
        let ambiguous = #"{"corrections":[],"questions":[{"original":"瑞森德","choices":["Resend"]}]}"#
        XCTAssertTrue(try PolishReview.analyze(ambiguous, for: request).items.isEmpty)
    }

    func testInteractivePromptOnlyIncludesRelevantVocabularyAndHonorsDecisions() throws {
        let source = SourceSnapshot(draftID: UUID(), text: "用瑞森德发邮件")
        let vocabulary = [PolishVocabularyEntry(term: "Resend", aliases: ["瑞森德"]),
                          PolishVocabularyEntry(term: "UnrelatedProject")]
        var request = WritingEditRequest(source: source, intent: .refine,
            customVocabulary: PolishReview.relevantVocabulary(vocabulary, in: source.text))
        let first = PromptBuilder.semanticPolishMessages(request: request)
        XCTAssertTrue(first[0].content.contains("\"corrections\""))
        XCTAssertTrue(first[1].content.contains("Resend"))
        XCTAssertFalse(first[1].content.contains("UnrelatedProject"))
        request.reviewedTerms = ["瑞森德"]
        let final = PromptBuilder.refinementMessages(request: request)
        XCTAssertFalse(final[0].content.contains("\"corrections\""))
        XCTAssertTrue(final[1].content.contains("reviewedTerms"))
        XCTAssertThrowsError(try PolishReview.analyze(#"{"corrections":[],"questions":[{"original":"瑞森德","choices":["Resend"]}]}"#, for: request))
    }

    func testReviewAndVocabularyMatchWholeEnglishTermsInMixedText() throws {
        let vocabulary = [PolishVocabularyEntry(term: "Art"), PolishVocabularyEntry(term: "Git")]
        let text = "start 和 GitHub，用git提交。"
        XCTAssertEqual(PolishReview.relevantVocabulary(vocabulary, in: text), [vocabulary[1]])
        let request = WritingEditRequest(source: SourceSnapshot(draftID: UUID(), text: text), intent: .refine)
        XCTAssertTrue(try PolishReview.analyze(#"{"corrections":[],"questions":[{"original":"art","choices":["Art"]}]}"#, for: request).items.isEmpty)
        XCTAssertTrue(PolishReview.preservesReviewedTerms(["Git"], from: "用Git", in: "请使用 Git。"))
        XCTAssertFalse(PolishReview.preservesReviewedTerms(["Git"], from: "用Git", in: "用GitHub"))
        XCTAssertFalse(PolishReview.preservesReviewedTerms(["Git"], from: "Git 和 Git", in: "Git"))
    }

    func testCredentialsInVocabularyBlockPolishRequest() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "polish-vocab-cred-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }

        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        XCTAssertFalse(config.save(AppConfiguration(
            polishVocabulary: [PolishVocabularyEntry(term: "sk-or-v1-secret-token")]
        )))
        XCTAssertTrue(config.configuration.polishVocabulary.isEmpty)
    }
}
