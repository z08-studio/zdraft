import Foundation

public struct TranslationAlternative: Equatable, Sendable {
    public let previousTranslation: String
    public let attempt: Int

    public init(previousTranslation: String, attempt: Int = 0) {
        self.previousTranslation = previousTranslation
        self.attempt = max(0, attempt)
    }
}

public struct TranslationRequest: Equatable, Sendable {
    public var requestID: UUID
    public var source: SourceSnapshot
    public var targetLanguage: TranslationLanguage
    public var alternative: TranslationAlternative?
    public var candidateCount: Int

    public init(
        requestID: UUID = UUID(),
        source: SourceSnapshot,
        targetLanguage: TranslationLanguage = .default,
        alternative: TranslationAlternative? = nil,
        candidateCount: Int = 1
    ) {
        self.requestID = requestID
        self.source = source
        self.targetLanguage = targetLanguage
        self.alternative = alternative
        self.candidateCount = min(max(candidateCount, 1), 2)
    }
}

public enum TranslationCandidateKind: String, Equatable, Sendable {
    case idiomatic
    case faithful
}

public struct TranslationCandidate: Equatable, Sendable {
    public var kind: TranslationCandidateKind
    public var text: String

    public init(kind: TranslationCandidateKind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public struct TranslationResult: Equatable, Sendable {
    public var requestID: UUID
    public var candidates: [TranslationCandidate]

    public init(requestID: UUID, candidates: [TranslationCandidate]) {
        self.requestID = requestID
        self.candidates = candidates
    }
}

public protocol TranslationEngine: Sendable {
    func translate(_ request: TranslationRequest) async throws -> TranslationResult
}
