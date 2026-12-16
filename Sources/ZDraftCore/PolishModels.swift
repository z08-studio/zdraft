import Foundation

public struct SourceSnapshot: Codable, Equatable, Sendable {
    public var id: UUID
    public var draftID: UUID
    public var text: String
    public var contentHash: String
    public var createdAt: Date
    public var protectedSpans: [ProtectedSpan]

    public init(
        id: UUID = UUID(),
        draftID: UUID,
        text: String,
        createdAt: Date = Date(),
        protectedSpans: [ProtectedSpan]? = nil
    ) {
        self.id = id
        self.draftID = draftID
        self.text = text
        contentHash = Self.stableHash(text)
        self.createdAt = createdAt
        self.protectedSpans = protectedSpans ?? SourceAnalyzer.protectedSpans(in: text)
    }

    public func stillMatches(_ text: String) -> Bool {
        contentHash == Self.stableHash(text)
    }

    private static func stableHash(_ text: String) -> String {
        // FNV-1a is deterministic across processes and sufficient for stale-result
        // protection. It is not intended to be a cryptographic content signature.
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}

public struct ProtectedSpan: Codable, Equatable, Sendable {
    public var anchor: TextAnchor
    public var kind: ProtectedSpanKind

    public init(anchor: TextAnchor, kind: ProtectedSpanKind) {
        self.anchor = anchor
        self.kind = kind
    }
}

public enum ProtectedSpanKind: String, Codable, Equatable, Sendable {
    case codeBlock
    case inlineCode
    case url
    case filePath
    case command
    case identifier
    case placeholder
}

public struct TextAnchor: Codable, Equatable, Sendable {
    public var exactText: String
    public var prefix: String?
    public var suffix: String?
    public var occurrence: Int?

    public init(
        exactText: String,
        prefix: String? = nil,
        suffix: String? = nil,
        occurrence: Int? = nil
    ) {
        self.exactText = exactText
        self.prefix = prefix
        self.suffix = suffix
        self.occurrence = occurrence
    }

    private enum CodingKeys: String, CodingKey {
        case exactText
        case prefix
        case suffix
        case occurrence
    }

    public init(from decoder: Decoder) throws {
        if let exactText = try? decoder.singleValueContainer().decode(String.self) {
            self.init(exactText: exactText)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            exactText: try container.decode(String.self, forKey: .exactText),
            prefix: try container.decodeIfPresent(String.self, forKey: .prefix),
            suffix: try container.decodeIfPresent(String.self, forKey: .suffix),
            occurrence: try container.decodeIfPresent(Int.self, forKey: .occurrence)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(exactText, forKey: .exactText)
        try container.encodeIfPresent(prefix, forKey: .prefix)
        try container.encodeIfPresent(suffix, forKey: .suffix)
        try container.encodeIfPresent(occurrence, forKey: .occurrence)
    }

    public func range(in text: String) -> Range<String.Index>? {
        guard !exactText.isEmpty else { return nil }

        var matches: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: exactText, range: searchStart..<text.endIndex) {
            matches.append(range)
            searchStart = range.upperBound
        }

        let contextualMatches = matches.filter { range in
            let prefixMatches = prefix.map { expected in
                text[..<range.lowerBound].hasSuffix(expected)
            } ?? true
            let suffixMatches = suffix.map { expected in
                text[range.upperBound...].hasPrefix(expected)
            } ?? true
            return prefixMatches && suffixMatches
        }

        if let occurrence {
            guard contextualMatches.indices.contains(occurrence) else { return nil }
            return contextualMatches[occurrence]
        }
        return contextualMatches.count == 1 ? contextualMatches[0] : nil
    }

    public func relaxedRange(in text: String) -> Range<String.Index>? {
        if let exactRange = range(in: text) {
            return exactRange
        }

        var matches: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: exactText, range: searchStart..<text.endIndex) {
            matches.append(range)
            searchStart = range.upperBound
        }
        if let occurrence {
            guard matches.indices.contains(occurrence) else { return nil }
            return matches[occurrence]
        }
        return matches.count == 1 ? matches[0] : nil
    }
}

public struct PolishRequest: Codable, Equatable, Sendable {
    public var requestID: UUID
    public var source: SourceSnapshot
    public var writingPreferences: String
    public var customVocabulary: [PolishVocabularyEntry]
    public var personalTerms: [PersonalTermHint]
    public var terminologyEvidence: [TerminologyEvidence]
    public var historyExamples: [PolishHistoryExample]

    public init(
        requestID: UUID = UUID(),
        source: SourceSnapshot,
        writingPreferences: String = "",
        customVocabulary: [PolishVocabularyEntry] = [],
        personalTerms: [PersonalTermHint] = [],
        terminologyEvidence: [TerminologyEvidence] = [],
        historyExamples: [PolishHistoryExample] = []
    ) {
        self.requestID = requestID
        self.source = source
        self.writingPreferences = String(
            writingPreferences.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2_000)
        )
        self.customVocabulary = PolishVocabularyEntry.sanitized(customVocabulary)
        self.personalTerms = personalTerms
        self.terminologyEvidence = terminologyEvidence
        self.historyExamples = historyExamples
    }
}

public struct TerminologyEvidence: Codable, Equatable, Sendable {
    public var observedForm: String
    public var canonicalForm: String
    public var source: TerminologyEvidenceSource
    public var confidence: TerminologyEvidenceConfidence

    public init(
        observedForm: String,
        canonicalForm: String,
        source: TerminologyEvidenceSource,
        confidence: TerminologyEvidenceConfidence
    ) {
        self.observedForm = observedForm
        self.canonicalForm = canonicalForm
        self.source = source
        self.confidence = confidence
    }
}

public enum TerminologyEvidenceSource: String, Codable, Equatable, Sendable {
    case learnedTerm
}

public enum TerminologyEvidenceConfidence: String, Codable, Equatable, Sendable {
    case high
    case medium
}

public struct PersonalTermHint: Codable, Equatable, Sendable {
    public var observedForm: String
    public var canonicalForm: String
    public var evidenceCount: Int

    public init(observedForm: String, canonicalForm: String, evidenceCount: Int) {
        self.observedForm = observedForm
        self.canonicalForm = canonicalForm
        self.evidenceCount = evidenceCount
    }
}

public struct PolishHistoryExample: Codable, Equatable, Sendable {
    public var sourceText: String
    public var finalText: String

    public init(sourceText: String, finalText: String) {
        self.sourceText = sourceText
        self.finalText = finalText
    }
}

public struct PolishResult: Equatable, Sendable {
    public var requestID: UUID
    public var polishedText: String

    public init(
        requestID: UUID,
        polishedText: String
    ) {
        self.requestID = requestID
        self.polishedText = polishedText
    }
}
