import Foundation

/// Keeps the accepted proposal's lineage long enough to learn one stable manual
/// revision without treating unrelated later drafting as Polish feedback.
public struct PolishManualEditSession: Equatable, Sendable {
    public static let maximumTrackingDuration: TimeInterval = 120

    public var draftID: UUID
    public var sourceText: String
    public var proposedText: String
    public var acceptedText: String
    public var acceptedAt: Date

    public init(
        draftID: UUID,
        sourceText: String,
        proposedText: String,
        acceptedText: String,
        acceptedAt: Date = Date()
    ) {
        self.draftID = draftID
        self.sourceText = sourceText
        self.proposedText = proposedText
        self.acceptedText = acceptedText
        self.acceptedAt = acceptedAt
    }

    public func manualEditEvent(
        finalText: String,
        at date: Date = Date()
    ) -> PolishSessionEvent? {
        let elapsed = date.timeIntervalSince(acceptedAt)
        guard elapsed >= 0,
              elapsed <= Self.maximumTrackingDuration,
              finalText != acceptedText,
              !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        return PolishSessionEvent(
            draftID: draftID,
            sourceText: sourceText,
            proposedText: proposedText,
            finalText: finalText,
            decision: .manuallyEdited,
            createdAt: date
        )
    }
}
