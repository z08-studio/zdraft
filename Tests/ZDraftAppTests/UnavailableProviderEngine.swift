import ZDraftCore

struct UnavailableProviderEngine: WritingEngine, TranslationEngine {
    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        throw PolishGenerationError.missingAPIKey
    }
    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        throw PolishGenerationError.missingAPIKey
    }
    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        throw PolishGenerationError.missingAPIKey
    }
}
