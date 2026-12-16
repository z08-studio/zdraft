import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class PolishHistoryTests: XCTestCase {
    private func archived(_ text: String) -> DraftHistoryEntry {
        DraftHistoryEntry(draft: SourceDraft(text: text))
    }

    func testNearSoundingNameIsOfferedFromThisDraftEvenWhenModelMissesIt() async throws {
        let index = PolishHistoryIndex()
        let source = SourceSnapshot(draftID: UUID(), text: "试试用 Cloud 和其他工具做摘要。")
        let prior = DraftSnapshot(draftID: source.draftID, text: "试试用 Claude 和其他工具做笔记。", reason: .beforePolish)
        let unrelated = DraftSnapshot(draftID: UUID(), text: "试试用 PrivateName 和其他工具做摘要。", reason: .beforePolish)
        let context = await index.context(for: source, snapshots: [prior, unrelated], vocabulary: [])
        XCTAssertEqual(context.spellings.first?.candidate, "Claude")
        XCTAssertEqual(context.earlierWording, [prior.text])
        let request = WritingEditRequest(source: source, intent: .refine, polishContext: context)
        let review = try PolishReview.analyze(#"{"corrections":[],"questions":[]}"#, for: request)
        XCTAssertEqual(review.items.map(\.original), ["Cloud"])
        XCTAssertEqual(try review.applying(["Cloud"]), source.text)
        XCTAssertEqual(try review.applying(["Claude"]), "试试用 Claude 和其他工具做摘要。")
        XCTAssertFalse(PolishReview.preservesReviewedTerms(["Claude"], from: prior.text, in: source.text))
    }

    func testArchiveMatchesAreHintsOnlyAndTechnicalLiteralsAreExcluded() async throws {
        let index = PolishHistoryIndex()
        let first = archived("使用 Claude 整理这份周报。")
        await index.add([first, first, archived("Claude 的 API_KEY=abc-PRIVATE"), archived("Claude 的文档在 https://example.com")])
        let source = SourceSnapshot(draftID: UUID(), text: "我在 Google Cloud 上部署服务。")
        let one = await index.context(for: source, snapshots: [], vocabulary: [])
        XCTAssertTrue(one.spellings.isEmpty)
        await index.add([archived("请用 Claude 核对一下今天的提纲。")])
        let context = await index.context(for: source, snapshots: [], vocabulary: [])
        XCTAssertEqual(context.spellings.first?.archiveCount, 2)
        XCTAssertFalse(context.relatedMessages.joined().contains("PRIVATE"))
        let request = WritingEditRequest(source: source, intent: .refine, polishContext: context)
        let review = try PolishReview.analyze(#"{"corrections":[],"questions":[]}"#, for: request)
        XCTAssertTrue(review.items.isEmpty)
        XCTAssertEqual(try review.applying([]), source.text)
        let literal = SourceSnapshot(draftID: UUID(), text: "请保留 `Cloud` 和 https://example.com/Cloud")
        let protected = await index.context(for: literal, snapshots: [], vocabulary: [])
        XCTAssertTrue(protected.spellings.isEmpty)
    }

    func testShortAcronymsAndAcceptedCorrectionsDoNotBounceBackOnNextPolish() async throws {
        let index = PolishHistoryIndex()
        await index.add([archived("使用 App 打开文件。"), archived("下周发布 App 的新版。")])
        let source = SourceSnapshot(draftID: UUID(), text: "试试用 Claude 整理 AIP 教程。")
        let prior = DraftSnapshot(draftID: source.draftID, text: "试试用 Cloud 整理 AIP 教程。", reason: .beforePolish)
        let applied = DraftSnapshot(draftID: source.draftID, text: source.text, reason: .afterPolishApply)
        let context = await index.context(for: source, snapshots: [prior, applied], vocabulary: [])
        XCTAssertTrue(context.spellings.isEmpty)
        let request = WritingEditRequest(source: source, intent: .refine, polishContext: context)
        let reply = #"{"corrections":[],"questions":[{"original":"AIP","choices":["App","AI"]}]}"#
        XCTAssertTrue(try PolishReview.analyze(reply, for: request).items.isEmpty)
    }

    func testProductNameNeedsEvidenceForTheWholeReplacement() throws {
        let source = SourceSnapshot(draftID: UUID(), text: "Google Cloud、Cloud Run 和 Cloud Code")
        var context = PolishContext()
        context.relatedMessages = ["用 Claude Code 写个示例。"]
        let request = WritingEditRequest(source: source, intent: .refine, polishContext: context)
        let analysis = """
        {"corrections":[{"original":"Cloud Run","replacement":"Claude Run"}],
         "questions":[{"original":"Cloud","context":"Google Cloud","choices":["Claude"]},
         {"original":"Cloud","context":"Cloud Code","choices":["Claude"]}]}
        """
        let review = try PolishReview.analyze(analysis, for: request)
        XCTAssertEqual(review.items.count, 1)
        XCTAssertEqual(try review.applying(["Claude"]), "Google Cloud、Cloud Run 和 Claude Code")
    }

    func testOnlyTheChangedNameIsReviewedWhenTheModelQuotesASurroundingPhrase() throws {
        let source = SourceSnapshot(draftID: UUID(), text: "AIP 教程可以用 ChatGPT 或 Cloud 等工具。")
        let request = WritingEditRequest(source: source, intent: .refine)
        let analysis = """
        {"corrections":[{"original":"AIP 教程","replacement":"AI 教程"}],
         "questions":[{"original":"或 Cloud 等工具","choices":["或 Claude 等工具"]}]}
        """
        let review = try PolishReview.analyze(analysis, for: request)
        XCTAssertEqual(review.items.map(\.original), ["Cloud"])
        XCTAssertEqual(review.items.first?.choices, ["Claude"])
        XCTAssertEqual(try review.applying(["Claude"]), "AIP 教程可以用 ChatGPT 或 Claude 等工具。")
    }

    func testFirstAndSecondRequestLimitAndSeparateEvidence() async throws {
        let index = PolishHistoryIndex()
        await index.add((1...9).map { archived("我觉得这次课程的难度可以先按第\($0)讲来安排。") })
        await index.add([archived("我觉得这次课程的难度可以先按密码：PRIVATE。")])
        await index.prepareVectors()
        let source = SourceSnapshot(draftID: UUID(), text: "我觉得课程难度可以先这样安排。")
        let context = await index.context(for: source, snapshots: [], vocabulary: [])
        XCTAssertEqual(context.relatedMessages.count, 3)
        XCTAssertEqual(context.styleExamples.count, 2)
        let request = WritingEditRequest(source: source, intent: .refine, polishContext: context)
        let first = PromptBuilder.semanticPolishMessages(request: request)[1].content
        let final = PromptBuilder.refinementMessages(request: request)[1].content
        XCTAssertTrue(first.contains("relatedMessages"))
        XCTAssertFalse(first.contains("styleExamples"))
        XCTAssertTrue(final.contains("styleExamples"))
        XCTAssertFalse(final.contains("relatedMessages"))
        XCTAssertFalse(final.contains("earlierWording"))
        XCTAssertFalse((first + final).contains("PRIVATE"))
        XCTAssertFalse((first + final).contains(source.draftID.uuidString))
    }

    func testSignInCodesNeverBecomeHistoryExcerptsOrStyleExamples() async {
        for (message, prior) in [
            ("请帮忙确认这次登录。", "请帮忙确认这次登录，验证码是 123456。"),
            ("Please confirm the new login.", "Please confirm the new login. Your verification code is 123456."),
            ("Please confirm the new login.", "123456 is your sign-in code. Please confirm the new login."),
            ("Please confirm the new login.", "Please confirm the new login. PIN 1234.")
        ] {
            let source = SourceSnapshot(draftID: UUID(), text: message)
            let index = PolishHistoryIndex()
            await index.add([archived(prior)])
            let snapshot = DraftSnapshot(draftID: source.draftID, text: prior, reason: .beforePolish)
            let context = await index.context(for: source, snapshots: [snapshot], vocabulary: [])
            XCTAssertEqual(context, PolishContext())
        }
    }

    func testRelatedMessagesAreAvailableBeforeEmbeddingPreparation() async {
        let index = PolishHistoryIndex()
        await index.add((1...6).map { archived("设计评审材料的第\($0)版已经准备好了。") })
        await index.add([archived("这周的天气很不错。")])
        let source = SourceSnapshot(draftID: UUID(), text: "设计评审材料准备好了吗？")
        let context = await index.context(for: source, snapshots: [], vocabulary: [])
        XCTAssertEqual(context.relatedMessages.count, 3)
        XCTAssertTrue(context.relatedMessages.allSatisfy { $0.contains("设计评审材料") })
    }

    func testAnEmptyContextCanOnlyMatchAUniqueName() throws {
        let response = #"{"corrections":[],"questions":[{"original":"Cloud","context":"","choices":["Claude"]}]}"#
        let once = WritingEditRequest(source: .init(draftID: UUID(), text: "试试 Cloud。"), intent: .refine)
        let twice = WritingEditRequest(source: .init(draftID: UUID(), text: "从 Cloud 发到 Cloud。"), intent: .refine)
        XCTAssertEqual(try PolishReview.analyze(response, for: once).items.first?.choices, ["Claude"])
        XCTAssertTrue(try PolishReview.analyze(response, for: twice).items.isEmpty)
    }

    func testNewlyArchivedMessagesBecomeAvailableInTheSameWorkspace() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = LocalDatabase(fileURL: directory.appending(path: "test.db"))
        let store = SourceDraftStore(database: db, legacyFileURL: directory.appending(path: "no.json"))
        for text in ["用 Claude 帮我整理一下这篇文章。", "我想用 Claude 来检查邮件的语气。"] {
            XCTAssertTrue(store.createSession())
            let id = try XCTUnwrap(store.selectedDraftID)
            store.updateSelectedDraftText(text)
            XCTAssertTrue(store.archiveDraft(id: id))
        }
        let source = SourceSnapshot(draftID: UUID(), text: "我用 Cloud 写作。")
        let context = await store.polishContext(for: source, snapshots: [], vocabulary: [])
        XCTAssertEqual(context.spellings.first?.candidate, "Claude")
        XCTAssertEqual(context.spellings.first?.archiveCount, 2)
        XCTAssertEqual(try db.countWritingMemoryRecords(), 0)
    }

    func testAutomaticEditsAndQuestionsUseOriginalRangesAndRejectNumericAndCodeChanges() throws {
        let text = "😀 先核对数剧。别等我到了再开始。用 Cloud 查看 1.5 万条数据。保留 `foo`。"
        let request = WritingEditRequest(source: .init(draftID: UUID(), text: text), intent: .refine)
        let reply = """
        {"corrections":[{"original":"数剧","replacement":"数据"},
         {"original":"用 Cloud","replacement":"用 Cloud，"},
         {"original":"查看 1.5 万条数据","replacement":"查看 15 万条数据"},
         {"original":"foo","replacement":"bar"}],
         "questions":[{"kind":"punctuation","original":"别等我到了再开始","choices":["别，等我到了再开始","别来了"]},
         {"original":"Cloud","choices":["Claude"]}]}
        """
        let review = try PolishReview.analyze(reply, for: request)
        XCTAssertEqual(review.items.count, 2)
        XCTAssertEqual(review.items.first?.choices, ["别，等我到了再开始"])
        let resolved = try review.applying(["别，等我到了再开始", "Claude"])
        XCTAssertEqual(resolved, "😀 先核对数据。别，等我到了再开始。用 Claude 查看 1.5 万条数据。保留 `foo`。")
        XCTAssertThrowsError(try review.applying(["别来了", "Claude"]))
        var session = PolishReviewSession(review)
        session.rows[0].selection = "别，等我到了再开始"
        session.rows[0].remember = true
        XCTAssertEqual(session.additions(to: []), [])
    }

    func testPartialPunctuationSpansCannotSplitNumbersOrTimes() throws {
        let source = SourceSnapshot(draftID: UUID(), text: "课程有 1.5 小时，从 10:30 开始，费用为 1,200 元。")
        let request = WritingEditRequest(source: source, intent: .refine)
        let reply = """
        {"corrections":[{"original":"课程有 1.","replacement":"课程有 1。"},
          {"original":":30 开始","replacement":"，30 开始"}],
         "questions":[{"kind":"punctuation","original":"费用为 1,","choices":["费用为 1，"]}]}
        """
        let review = try PolishReview.analyze(reply, for: request)
        XCTAssertTrue(review.items.isEmpty)
        XCTAssertEqual(try review.applying(review.items.map(\.original)), source.text)
    }

    func testConfirmedSpellingCanContainDigits() throws {
        let source = SourceSnapshot(draftID: UUID(), text: "请用模型四校对。")
        let request = WritingEditRequest(source: source, intent: .refine,
            customVocabulary: [PolishVocabularyEntry(term: "Model4", aliases: ["模型四"])])
        let reply = #"{"corrections":[{"original":"模型四","replacement":"Model4"}],"questions":[]}"#
        let review = try PolishReview.analyze(reply, for: request)
        XCTAssertEqual(try review.applying([]), "请用Model4校对。")
    }

    func testIndividualPunctuationEditsLeaveNumbersAndNegationIntact() throws {
        let source = SourceSnapshot(draftID: UUID(), text: "仔细核对后，课程有 1.5 小时，先不用改。")
        let request = WritingEditRequest(source: source, intent: .refine)
        let reply = """
        {"corrections":[{"original":"，","replacement":"","context":"仔细核对后，课程"},
          {"original":".","replacement":"。"},{"original":"先不用改","replacement":"先用改"}],"questions":[]}
        """
        let review = try PolishReview.analyze(reply, for: request)
        XCTAssertEqual(try review.applying([]), "仔细核对后课程有 1.5 小时，先不用改。")
    }
}
