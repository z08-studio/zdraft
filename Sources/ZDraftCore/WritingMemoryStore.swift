import Foundation

public enum WritingMemoryScene: String, Codable, Sendable {
    case externalWriting
    case acceptedCompletion
    case editorAccept
    case editorFinalEdit
    case editorMessageArchived
    // Retained so Writing Memory created by versions before Archive still decodes.
    case editorDraftClosed
    case editorMessageHidden
}

public enum WritingMemoryOutcome: String, Codable, Sendable {
    case natural
    case accepted
    case modified
    case rejected
}

public struct WritingMemoryRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let bundleIdentifier: String?
    public let scene: WritingMemoryScene
    public let originalText: String?
    public let finalText: String?
    public let outcome: WritingMemoryOutcome
    public let rejectedSuggestionFingerprint: String?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        bundleIdentifier: String? = nil,
        scene: WritingMemoryScene,
        originalText: String? = nil,
        finalText: String? = nil,
        outcome: WritingMemoryOutcome,
        rejectedSuggestionFingerprint: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.bundleIdentifier = bundleIdentifier
        self.scene = scene
        self.originalText = originalText
        self.finalText = finalText
        self.outcome = outcome
        self.rejectedSuggestionFingerprint = rejectedSuggestionFingerprint
    }
}

public struct WritingMemoryExample: Equatable, Sendable {
    public let originalText: String
    public let finalText: String

    public init(originalText: String, finalText: String) {
        self.originalText = originalText
        self.finalText = finalText
    }
}

public final class WritingMemoryStore {
    public static let defaultMaximumRecordCount = 2_000
    public private(set) var lastError: String?

    private let database: LocalDatabase
    public let maximumRecordCount: Int
    private var records: [WritingMemoryRecord]

    public init(
        database: LocalDatabase,
        maximumRecordCount: Int = WritingMemoryStore.defaultMaximumRecordCount
    ) {
        self.database = database
        self.maximumRecordCount = max(maximumRecordCount, 1)
        do {
            records = try database.loadWritingMemoryRecords(limit: self.maximumRecordCount)
            lastError = database.lastError
        } catch {
            records = []
            lastError = error.localizedDescription
        }
    }

    public func reload() {
        do {
            records = try database.loadWritingMemoryRecords(limit: maximumRecordCount)
            lastError = database.lastError
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Archiving is natural writing evidence, never an accepted transformation or term correction.
    public static func archivedDraftRecord(_ entry: DraftHistoryEntry) -> WritingMemoryRecord? {
        naturalDraftRecord(
            id: entry.id,
            text: entry.text,
            createdAt: entry.closedAt,
            scene: .editorMessageArchived
        )
    }

    private static func naturalDraftRecord(
        id: UUID,
        text: String,
        createdAt: Date,
        scene: WritingMemoryScene
    ) -> WritingMemoryRecord? {
        let normalizedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedText.count >= 3, normalizedText.contains(where: \.isLetter),
              !containsObviousCredential(normalizedText) else { return nil }
        return WritingMemoryRecord(
            id: id,
            createdAt: createdAt,
            scene: scene,
            finalText: text,
            outcome: .natural
        )
    }

    static func containsObviousCredential(_ text: String) -> Bool {
        let patterns = [
            #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
            #"(?i)(?:\b(?:api[_ -]?key|password|secret|token|authorization)|密码|密钥|验证码)["']?\s*[:=：]\s*\S+"#,
            #"(?i)(?:\bBearer\s+\S+|\bsk-[A-Za-z0-9_-]+|\bgh[pousr]_[A-Za-z0-9]+|\bgithub_pat_\w+|\bAKIA[A-Z0-9]{16})"#,
            #"\b0x[0-9a-fA-F]{64}\b"#
        ]
        return patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    public func record(_ record: WritingMemoryRecord) {
        guard lastError == nil, Self.isMeaningful(record) else { return }
        do {
            try database.appendWritingMemoryRecord(record, retainedCount: maximumRecordCount)
            records.removeAll { $0.id == record.id }
            records.append(record)
            records = Array(records.suffix(maximumRecordCount))
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func loadRecords() -> [WritingMemoryRecord] {
        records
    }

    public func relevantExamples(
        for text: String,
        bundleIdentifier: String? = nil,
        limit: Int = 3
    ) -> [WritingMemoryExample] {
        let queryTerms = SourceAnalyzer.retrievalTerms(in: text)
        guard !queryTerms.isEmpty else { return [] }

        return records.compactMap { record -> (WritingMemoryRecord, Int)? in
            guard record.outcome != .rejected,
                  let finalText = record.finalText,
                  let originalText = record.originalText,
                  finalText != originalText else {
                return nil
            }
            let overlap = queryTerms.intersection(SourceAnalyzer.retrievalTerms(in: originalText)).count
            guard overlap > 0 else { return nil }
            let appBonus = bundleIdentifier != nil && record.bundleIdentifier == bundleIdentifier ? 2 : 0
            let outcomeBonus = record.outcome == .modified ? 2 : 1
            return (record, overlap * 4 + appBonus + outcomeBonus)
        }
        .sorted { left, right in
            left.1 == right.1 ? left.0.createdAt > right.0.createdAt : left.1 > right.1
        }
        .prefix(max(limit, 0))
        .compactMap { record, _ in
            guard let original = record.originalText, let final = record.finalText else { return nil }
            return WritingMemoryExample(
                originalText: String(original.prefix(800)),
                finalText: String(final.prefix(800))
            )
        }
    }

    public func relevantTexts(
        for text: String,
        bundleIdentifier: String? = nil,
        limit: Int = 3
    ) -> [String] {
        let queryTerms = SourceAnalyzer.retrievalTerms(in: text)
        guard !queryTerms.isEmpty else { return [] }
        var seen = Set<String>()
        return records.compactMap { record -> (String, Int, Date)? in
            guard record.outcome != .rejected,
                  let finalText = record.finalText else { return nil }
            let overlap = queryTerms.intersection(SourceAnalyzer.retrievalTerms(in: finalText)).count
            guard overlap > 0 else { return nil }
            let appBonus = bundleIdentifier != nil && record.bundleIdentifier == bundleIdentifier ? 2 : 0
            let authorshipBonus = record.outcome == .modified || record.outcome == .natural ? 2 : 1
            return (finalText, overlap * 4 + appBonus + authorshipBonus, record.createdAt)
        }
        .sorted { left, right in
            left.1 == right.1 ? left.2 > right.2 : left.1 > right.1
        }
        .filter { seen.insert(Self.normalized($0.0)).inserted }
        .prefix(max(limit, 0))
        .map { String($0.0.prefix(800)) }
    }

    /// Completion retrieval favors the current app, the user's final authored wording, and
    /// recent evidence. It deliberately returns only a few short local examples so history
    /// cannot overwhelm the current prefix or inflate generation latency.
    public func relevantCompletionTexts(
        for text: String,
        bundleIdentifier: String? = nil,
        limit: Int = 3,
        now: Date = Date()
    ) -> [String] {
        let queryText = String(text.suffix(320))
        let queryTerms = SourceAnalyzer.retrievalTerms(in: queryText)
        guard !queryTerms.isEmpty else { return [] }

        var seen = Set<String>()
        return records.compactMap { record -> (String, Int, Date)? in
            guard record.outcome != .rejected,
                  let finalText = record.finalText,
                  !Self.containsObviousCredential(finalText) else {
                return nil
            }
            let overlap = queryTerms.intersection(
                SourceAnalyzer.retrievalTerms(in: String(finalText.suffix(1_200)))
            ).count
            guard overlap > 0 else { return nil }

            let appBonus = bundleIdentifier != nil && record.bundleIdentifier == bundleIdentifier
                ? 10 : 0
            let outcomeBonus = switch record.outcome {
            case .modified: 6
            case .natural: 5
            case .accepted: 3
            case .rejected: 0
            }
            let sceneBonus = switch record.scene {
            case .editorFinalEdit: 5
            case .externalWriting, .editorMessageArchived, .editorDraftClosed, .editorMessageHidden: 4
            case .acceptedCompletion, .editorAccept: 2
            }
            let age = max(0, now.timeIntervalSince(record.createdAt))
            let recencyBonus: Int
            if age <= 7 * 86_400 {
                recencyBonus = 4
            } else if age <= 30 * 86_400 {
                recencyBonus = 2
            } else if age <= 90 * 86_400 {
                recencyBonus = 1
            } else {
                recencyBonus = 0
            }
            return (
                Self.completionExcerpt(finalText),
                overlap * 6 + appBonus + outcomeBonus + sceneBonus + recencyBonus,
                record.createdAt
            )
        }
        .sorted { left, right in
            left.1 == right.1 ? left.2 > right.2 : left.1 > right.1
        }
        .filter { seen.insert(Self.normalized($0.0)).inserted }
        .prefix(max(limit, 0))
        .map(\.0)
    }

    public func isKnownCompletionTerm(
        _ term: String,
        bundleIdentifier: String? = nil
    ) -> Bool {
        let normalizedTerm = Self.normalized(term)
            .lowercased()
        guard normalizedTerm.count >= 2 else { return false }
        var totalEvidence = 0
        for record in records where record.outcome != .rejected {
            guard let finalText = record.finalText,
                  SourceAnalyzer.retrievalTerms(in: finalText).contains(normalizedTerm) else {
                continue
            }
            if let bundleIdentifier, record.bundleIdentifier == bundleIdentifier {
                return true
            }
            totalEvidence += 1
            if totalEvidence >= 2 { return true }
        }
        return false
    }

    public func wasRejectedCompletion(
        _ suggestion: String,
        bundleIdentifier: String? = nil
    ) -> Bool {
        let fingerprint = SourceSnapshot(draftID: UUID(), text: suggestion).contentHash
        return records.reversed().contains { record in
            record.outcome == .rejected
                && record.rejectedSuggestionFingerprint == fingerprint
                && (record.bundleIdentifier == nil
                    || bundleIdentifier == nil
                    || record.bundleIdentifier == bundleIdentifier)
        }
    }

    public func relevantTermHints(for text: String, limit: Int = 12) -> [PersonalTermHint] {
        let normalizedText = Self.normalized(text)
        var evidence: [String: (observed: String, canonical: String, count: Int)] = [:]
        for record in records where record.outcome != .rejected {
            guard let original = record.originalText, let final = record.finalText else { continue }
            for hunk in TextDiffEngine.diff(original: original, polished: final).hunks {
                let observed = hunk.changedSegments.filter { $0.kind == .removed }
                    .map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                let canonical = hunk.changedSegments.filter { $0.kind == .added }
                    .map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.isLearnableTerm(observed), Self.isLearnableTerm(canonical) else { continue }
                let key = Self.normalized(observed) + "→" + Self.normalized(canonical)
                let current = evidence[key]
                evidence[key] = (observed, canonical, (current?.count ?? 0) + 1)
            }
        }
        return evidence.values
            .filter { normalizedText.contains(Self.normalized($0.observed)) }
            .sorted { $0.count > $1.count }
            .prefix(max(limit, 0))
            .map {
                PersonalTermHint(
                    observedForm: $0.observed,
                    canonicalForm: $0.canonical,
                    evidenceCount: $0.count
                )
            }
    }

    public func clear() {
        do {
            try database.clearWritingMemory()
            records = []
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private static func isMeaningful(_ record: WritingMemoryRecord) -> Bool {
        if record.outcome == .rejected {
            return record.rejectedSuggestionFingerprint?.isEmpty == false
        }
        return record.finalText?.trimmingCharacters(in: .whitespacesAndNewlines).count ?? 0 >= 3
    }

    private static func isLearnableTerm(_ text: String) -> Bool {
        (2...80).contains(text.count) && !text.contains("\n") && text.contains(where: \.isLetter)
    }

    private static func completionExcerpt(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 400 else { return trimmed }
        return String(trimmed.suffix(400))
    }

    private static func normalized(_ text: String) -> String {
        text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
