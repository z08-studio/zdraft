import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public final class OpenRouterTranslationEngine: TranslationEngine, Sendable {
    private let connection: @Sendable () async throws -> PolishCloudConnection
    private let client: OpenRouterClient

    public init(
        session: URLSession? = nil,
        connection: @escaping @Sendable () async throws -> PolishCloudConnection
    ) {
        self.connection = connection
        client = OpenRouterClient(session: session)
    }

    public func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        try Task.checkCancellation()
        let connection = try await connection()
        let messages = try TranslationPromptBuilder.messages(request: request)
        let budget = try connection.writingBudget(messages: messages, source: request.source.text)
        let text = try await client.generate(connection: connection, messages: messages, budget: budget)
        try Task.checkCancellation()
        return TranslationResult(requestID: request.requestID,
                                 candidates: [TranslationCandidate(kind: .idiomatic, text: text)])
    }
}
