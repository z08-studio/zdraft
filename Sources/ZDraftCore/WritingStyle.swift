import Foundation

public enum WritingStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case natural
    case spoken
    case formal
    case concise
    case academic
    case literary

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)

        switch value {
        case Self.natural.rawValue:
            self = .natural
        case Self.spoken.rawValue, "polite", "casual":
            self = .spoken
        case Self.formal.rawValue, "professional":
            self = .formal
        case Self.concise.rawValue:
            self = .concise
        case Self.academic.rawValue:
            self = .academic
        case Self.literary.rawValue, "creative":
            self = .literary
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown writing style: \(value)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var label: String {
        switch self {
        case .natural:
            "Natural"
        case .spoken:
            "Spoken"
        case .formal:
            "Formal"
        case .concise:
            "Concise"
        case .academic:
            "Academic"
        case .literary:
            "Literary"
        }
    }

    public var instruction: String {
        styleInstruction(languageName: "English")
    }

    private func styleInstruction(languageName: String) -> String {
        let spokenContrast = languageName == "English"
            ? "When meaning is unchanged, prefer conversational constructions such as ‘I don’t think we should…’ over ‘I do not recommend…’. Prefer familiar verbs such as ‘try’, ‘check’, and ‘get’ over document-like alternatives such as ‘conduct’, ‘assess’, and ‘obtain’."
            : "When meaning is unchanged, recast formal stances into the natural conversational constructions and familiar verbs of \(languageName)."
        let formalContrast = languageName == "English"
            ? "Do not use contractions. Prefer controlled forms such as ‘I do not recommend’ and ‘We should’ when the source supports them; avoid casual forms such as ‘I don’t think’, ‘let’s’, and ‘works for now’."
            : "Use the language-specific forms of \(languageName) that clearly distinguish professional writing from casual speech."

        return switch self {
        case .natural:
            """
            Style: Natural \(languageName).
            Write fluent, unmarked contemporary \(languageName) that feels originally composed in \(languageName), not translated from the source language.
            Preserve the source's existing tone, register, politeness, emphasis, and level of detail instead of making it more conversational, formal, compressed, academic, or decorative.
            Prefer native collocations and information flow, and restructure clauses or sentences when \(languageName) requires it.
            Avoid literal calques, translationese, embellishment, summaries, explanations, and added familiarity.
            """
        case .spoken:
            """
            Style: Spoken \(languageName).
            Write as if speaking directly to a colleague, not drafting a document. Use familiar vocabulary, direct personal phrasing, shorter relaxed clauses, and language-appropriate contractions or particles.
            \(spokenContrast)
            Preserve the source's seriousness and boundaries. Do not invent slang, jokes, emojis, enthusiasm, or familiarity that is absent from the source.
            The result must sound comfortable aloud while remaining clear and complete rather than artificially casual, abrupt, or simplified.
            """
        case .formal:
            """
            Style: Formal \(languageName).
            Use composed professional \(languageName), precise familiar terminology, complete sentences, a controlled tone, and explicit logical connections.
            \(formalContrast)
            Preserve the source's level of politeness and commitment. Do not add greetings, sign-offs, apologies, gratitude, action items, or promises that are absent from the source.
            Avoid slang, casual phrasing, bureaucratic wording, corporate jargon, inflated vocabulary, ceremonial language, and unnecessary wordiness.
            """
        case .concise:
            """
            Style: Concise \(languageName).
            Produce the shortest complete translation that retains every material detail. Remove framing, repeated timing words, verbal padding, duplicated ideas, and needless transitions.
            Preserve every material fact, condition, qualification, request, and useful detail; concise does not mean incomplete or abrupt.
            Combine compatible clauses, prefer strong verbs and economical syntax, and aim for materially fewer words or characters than a neutral translation.
            Do not turn uncertainty into certainty, omit context, use choppy fragments, or introduce a summary that replaces the source.
            """
        case .academic:
            """
            Style: Academic \(languageName).
            Use objective, rigorous prose suitable for research notes, analysis, and technical discussion.
            Prefer disciplined terminology, explicit logical relationships, measured claims, and complete sentences.
            Preserve uncertainty, evidence boundaries, definitions, and domain-specific terms exactly as the source supports them.
            Do not add citations, evidence, jargon, claims, headings, or conclusions that are absent from the source.
            """
        case .literary:
            """
            Style: Literary \(languageName).
            Use expressive, polished prose that preserves the source's imagery, rhythm, emotional texture, and deliberate ambiguity.
            Adapt idioms and figurative language by their intended effect instead of translating their surface wording mechanically.
            Keep the same narrative perspective, intensity, pacing, and factual content even when sentence structure changes.
            Do not invent metaphors, decoration, plot details, sentiment, or interpretation that is absent from the source.
            """
        }
    }
}
