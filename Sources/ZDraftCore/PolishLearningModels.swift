import Foundation

public struct PolishSessionEvent: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var draftID: UUID
    public var sourceText: String
    public var proposedText: String
    public var finalText: String?
    public var decision: PolishSessionDecision
    public var sourceApp: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        draftID: UUID,
        sourceText: String,
        proposedText: String,
        finalText: String? = nil,
        decision: PolishSessionDecision,
        sourceApp: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.draftID = draftID
        self.sourceText = sourceText
        self.proposedText = proposedText
        self.finalText = finalText
        self.decision = decision
        self.sourceApp = sourceApp
        self.createdAt = createdAt
    }
}

public enum PolishSessionDecision: String, Codable, Equatable, Sendable {
    case accepted
    case rejected
    case manuallyEdited
}

public struct DraftSnapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var draftID: UUID
    public var text: String
    public var reason: DraftSnapshotReason
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        draftID: UUID,
        text: String,
        reason: DraftSnapshotReason,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.draftID = draftID
        self.text = text
        self.reason = reason
        self.createdAt = createdAt
    }
}

public enum DraftSnapshotReason: String, Codable, Equatable, Sendable {
    case beforePolish
    case afterPolishAccept
    case afterPolishApply
    case afterPolishUndo
    case beforeClear
    case beforeLargeReplacement
}

public struct PersonalTerm: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var observedForms: [String]
    public var canonicalForm: String
    public var acceptedCount: Int
    public var rejectedCount: Int
    public var lastUsedAt: Date
    public var source: PersonalTermSource

    public init(
        id: UUID = UUID(),
        observedForms: [String],
        canonicalForm: String,
        acceptedCount: Int = 0,
        rejectedCount: Int = 0,
        lastUsedAt: Date = Date(),
        source: PersonalTermSource
    ) {
        self.id = id
        self.observedForms = observedForms
        self.canonicalForm = canonicalForm
        self.acceptedCount = acceptedCount
        self.rejectedCount = rejectedCount
        self.lastUsedAt = lastUsedAt
        self.source = source
    }
}

public enum PersonalTermSource: String, Codable, Equatable, Sendable {
    // Retained so existing local learning files continue to decode.
    case acceptedCandidate
    case acceptedPolish
    case repeatedManualCorrection
    case importedByUser
}
