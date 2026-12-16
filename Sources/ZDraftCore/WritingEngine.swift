import Foundation

public enum WritingEditIntent: Equatable, Sendable {
    case refine
    case english(style: WritingStyle)
}

public struct WritingEditRequest: Equatable, Sendable {
    public var requestID: UUID
    public var source: SourceSnapshot
    public var intent: WritingEditIntent
    public var writingPreferences: String
    public var customVocabulary: [PolishVocabularyEntry]
    public var reviewedTerms: [String]
    public var polishContext: PolishContext
    public var personalTerms: [PersonalTermHint]
    public var terminologyEvidence: [TerminologyEvidence]
    public var historyExamples: [PolishHistoryExample]

    public init(
        requestID: UUID = UUID(),
        source: SourceSnapshot,
        intent: WritingEditIntent,
        writingPreferences: String = "",
        customVocabulary: [PolishVocabularyEntry] = [],
        reviewedTerms: [String] = [],
        polishContext: PolishContext = .init(),
        personalTerms: [PersonalTermHint] = [],
        terminologyEvidence: [TerminologyEvidence] = [],
        historyExamples: [PolishHistoryExample] = []
    ) {
        self.requestID = requestID
        self.source = source
        self.intent = intent
        self.writingPreferences = String(
            writingPreferences.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2_000)
        )
        self.customVocabulary = PolishVocabularyEntry.sanitized(customVocabulary)
        self.reviewedTerms = reviewedTerms
        self.polishContext = polishContext
        self.personalTerms = personalTerms
        self.terminologyEvidence = terminologyEvidence
        self.historyExamples = historyExamples
    }

    public var polishRequest: PolishRequest {
        PolishRequest(
            requestID: requestID,
            source: source,
            writingPreferences: writingPreferences,
            customVocabulary: customVocabulary,
            personalTerms: personalTerms,
            terminologyEvidence: terminologyEvidence,
            historyExamples: historyExamples
        )
    }
}

public struct WritingEditResult: Equatable, Sendable {
    public var requestID: UUID
    public var text: String
    public var review: PolishReview?

    public init(requestID: UUID, text: String, review: PolishReview? = nil) {
        self.requestID = requestID
        self.text = text
        self.review = review
    }
}

public enum CompletionInsertionMode: String, Codable, Sendable {
    case nextWords
    case wordContinuation
}

public struct WritingCompletionRequest: Equatable, Sendable {
    public var requestID: UUID
    public var prefix: String
    public var suffix: String
    public var insertionMode: CompletionInsertionMode

    public init(
        requestID: UUID = UUID(),
        prefix: String,
        suffix: String = "",
        insertionMode: CompletionInsertionMode = .nextWords
    ) {
        self.requestID = requestID
        self.prefix = prefix
        self.suffix = suffix
        self.insertionMode = insertionMode
    }
}

public protocol WritingEditing: Sendable {
    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult
    func edit(
        _ request: WritingEditRequest,
        onProgress: @escaping @Sendable (String) async -> Void
    ) async throws -> WritingEditResult
}

public extension WritingEditing {
    func edit(
        _ request: WritingEditRequest,
        onProgress: @escaping @Sendable (String) async -> Void
    ) async throws -> WritingEditResult {
        try await edit(request)
    }
}

public protocol WritingCompleting: Sendable {
    func complete(
        _ request: WritingCompletionRequest
    ) async throws -> AsyncThrowingStream<String, Error>
}

public protocol WritingEngine: WritingEditing, WritingCompleting {}
