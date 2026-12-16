import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public final class OpenRouterPolishEngine: WritingEditing, Sendable {
    private let connection: @Sendable () async throws -> PolishCloudConnection
    private let client: OpenRouterClient

    public init(
        session: URLSession? = nil,
        connection: @escaping @Sendable () async throws -> PolishCloudConnection
    ) {
        self.connection = connection
        client = OpenRouterClient(session: session)
    }

    public func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        try await edit(request, onProgress: { _ in })
    }

    public func edit(
        _ request: WritingEditRequest,
        onProgress: @escaping @Sendable (String) async -> Void
    ) async throws -> WritingEditResult {
        guard request.intent == .refine else { throw PolishGenerationError.invalidStream }
        try PolishConfiguration.validatePreferences(
            request.writingPreferences,
            vocabulary: request.customVocabulary
        )
        let connection = try await connection()
        try Task.checkCancellation()
        var final = request
        if request.reviewedTerms.isEmpty {
            let messages = PromptBuilder.semanticPolishMessages(request: request)
            let budget = try connection.writingBudget(messages: messages, source: request.source.text)
            let response = try await client.generate(connection: connection, messages: messages,
                                                     budget: budget, semanticCheck: true)
            try Task.checkCancellation()
            let review = try PolishReview.analyze(response, for: request)
            if !review.items.isEmpty {
                return WritingEditResult(requestID: request.requestID, text: request.source.text, review: review)
            }
            let corrected = try review.applying([])
            if corrected != request.source.text {
                final.source = SourceSnapshot(draftID: request.source.draftID, text: corrected)
            }
        }
        try Task.checkCancellation()
        let messages = PromptBuilder.refinementMessages(request: final)
        let budget = try connection.writingBudget(messages: messages, source: final.source.text)
        let text = try await client.generate(connection: connection, messages: messages,
                                             budget: budget, onProgress: onProgress)
        try Task.checkCancellation()
        guard !PolishReview.isReviewResponse(text) else { throw PolishReview.Failure.invalidReview }
        _ = try PolishResultValidator.validate(
            PolishResult(requestID: request.requestID, polishedText: text), for: final.polishRequest
        )
        return WritingEditResult(requestID: request.requestID, text: text)
    }
}
