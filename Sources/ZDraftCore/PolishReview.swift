import Foundation

/// Only literal, non-overlapping spans from this exact draft can become choices.
public struct PolishReview: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let source: SourceSnapshot
    public let items: [Item]
    public let styleExamples: [String]
    private let corrections: [Correction]

    private struct Correction: Equatable, Sendable {
        let range: NSRange
        let replacement: String
    }

    public struct Item: Identifiable, Equatable, Sendable {
        public var id: Int { range.location }
        public let range: NSRange
        public let original: String
        public let choices: [String]
        public let isPunctuation: Bool

        public func accepts(_ text: String) -> Bool {
            isPunctuation ? PolishReview.sameWords(original, text) : PolishReview.validTerm(text)
        }
    }

    private struct Suggestion: Decodable {
        let original: String
        var choices: [String]
        let context: String?
        let kind: String?

        // When a model quotes an entire phrase, keep the surrounding words editable.
        func focusedOnName() -> Suggestion {
            guard kind != "punctuation", !choices.isEmpty, original.count <= 240 else { return self }
            for word in original.matches(of: /[a-zA-Z][a-zA-Z0-9]*/) where word.output != original {
                let left = original[..<word.range.lowerBound], right = original[word.range.upperBound...]
                let names = choices.compactMap { choice -> String? in
                    guard choice.hasPrefix(left), choice.hasSuffix(right) else { return nil }
                    let name = choice.dropFirst(left.count).dropLast(right.count)
                    guard name.wholeMatch(of: /[a-zA-Z][a-zA-Z0-9]*/) != nil else { return nil }
                    return String(name)
                }
                if names.count == choices.count {
                    return Suggestion(original: String(word.output), choices: names,
                                      context: context ?? original, kind: kind)
                }
            }
            return self
        }
    }

    private struct Analysis: Decodable {
        struct Edit: Decodable {
            let original: String
            let replacement: String
            let context: String?
        }
        let corrections: [Edit]
        let questions: [Suggestion]
    }

    public enum Failure: LocalizedError {
        case invalidReview, changedTerm
        public var errorDescription: String? {
            switch self {
            case .invalidReview: "These corrections could not be matched to the message. Your original is unchanged."
            case .changedTerm: "Polish changed your reviewed wording. Your original is unchanged. Check your choices and try again."
            }
        }
    }

    private static func jsonBody(_ response: String) -> String {
        var text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), text.hasSuffix("```"),
           let firstLine = text.firstIndex(of: "\n") {
            text = String(text[firstLine...].dropLast(3))
        }
        return text
    }

    // Reject a repeated review payload without blocking prose or code that discusses these keys.
    static func isReviewResponse(_ response: String) -> Bool {
        let body = jsonBody(response)
        if body.hasPrefix("ZDRAFT_REVIEW") { return true }
        guard body.first == "{", let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else {
            return false
        }
        return (object["questions"] is [Any] && object["corrections"] is [Any])
            || (object["original"] is String && object["choices"] is [Any])
    }

    /// Resolve all offsets against the unchanged input. The editor continues to show it until
    /// the final rewrite succeeds, including while the writer is choosing between readings.
    public static func analyze(_ response: String, for request: WritingEditRequest) throws -> Self {
        let text = jsonBody(response)
        guard request.reviewedTerms.isEmpty, text.utf8.count <= 65_536,
              let analysis = try? JSONDecoder().decode(Analysis.self, from: Data(text.utf8)),
              analysis.corrections.count <= 64, analysis.questions.count <= 10 else { throw Failure.invalidReview }
        let source = request.source.text
        var occupied = request.source.protectedSpans.compactMap { span -> NSRange? in
            guard let range = span.anchor.range(in: source) else { return nil }
            return NSRange(range, in: source)
        }
        func locate(_ original: String, _ context: String?) -> NSRange? {
            let context = context.flatMap { $0.isEmpty ? nil : $0 } ?? original
            guard !original.isEmpty, !context.isEmpty, context.count <= 240,
                  let area = source.range(of: context),
                  source[area.upperBound...].range(of: context) == nil,
                  let span = source.range(of: original, range: area), isWholeTerm(span, in: source),
                  source[span.upperBound..<area.upperBound].range(of: original) == nil else { return nil }
            let range = NSRange(span, in: source)
            guard !occupied.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { return nil }
            return range
        }
        let (questions, automatic) = classify(analysis, for: request)
        let compounds = source.matches(of: /[A-Z][A-Za-z0-9]+(?:[ \t]+[A-Z][A-Za-z0-9]+){1,3}/).map(\.range)
        var items: [Item] = []
        for question in questions where items.count < 5 {
            let original = question.original
            let punctuation = question.kind == "punctuation"
            guard punctuation ? validPunctuationSpan(original) : validTerm(original),
                  let range = locate(original, question.context) else { continue }
            var choices: [String] = []
            for choice in question.choices where choice != original && !choices.contains(choice) {
                if punctuation {
                    guard sameWords(original, choice),
                          preservesValues(in: source, replacing: range, with: choice) else { continue }
                } else {
                    guard validTerm(choice), supportsName(choice, replacing: original, at: range,
                                                         compounds: compounds, in: request) else { continue }
                }
                choices.append(choice)
                if choices.count == 3 { break }
            }
            guard !choices.isEmpty else { continue }
            items.append(Item(range: range, original: original, choices: choices, isPunctuation: punctuation))
            occupied.append(range)
        }
        var corrections: [Correction] = []
        for edit in automatic {
            guard let range = locate(edit.original, edit.context),
                  safeRepair(edit, at: range, for: request) else { continue }
            occupied.append(range)
            corrections.append(.init(range: range, replacement: edit.replacement))
        }
        return Self(id: request.requestID, source: request.source, items: items.sorted { $0.id < $1.id },
                    styleExamples: request.polishContext.styleExamples, corrections: corrections)
    }

    private static func classify(_ analysis: Analysis, for request: WritingEditRequest)
        -> (questions: [Suggestion], automatic: [Analysis.Edit]) {
        var questions = analysis.questions.map { $0.focusedOnName() }
        // If the model misses an aligned near-homophone in this draft, still offer a choice.
        // Frequency in other drafts alone never forces a review or a replacement.
        for hint in request.polishContext.spellings where hint.sameDraft {
            guard relevantVocabulary(request.customVocabulary, in: hint.original).isEmpty else { continue }
            if let index = questions.firstIndex(where: { $0.original == hint.original && $0.kind != "punctuation" }) {
                questions[index].choices.insert(hint.candidate, at: 0)
            } else {
                questions.append(Suggestion(original: hint.original, choices: [hint.candidate], context: nil, kind: nil))
            }
        }
        var automatic: [Analysis.Edit] = []
        for edit in analysis.corrections where edit.original != edit.replacement {
            let originalNames = latinWords(edit.original)
            let known = request.customVocabulary.contains { entry in
                entry.term == edit.replacement && entry.aliases.contains(edit.original)
            }
            if !originalNames.isEmpty, !known, originalNames != latinWords(edit.replacement),
               validTerm(edit.original), validTerm(edit.replacement) {
                questions.append(Suggestion(original: edit.original, choices: [edit.replacement],
                                            context: edit.context, kind: nil).focusedOnName())
            } else {
                automatic.append(edit)
            }
        }
        return (questions, automatic)
    }

    // A plausible alternative for one word is insufficient to rename a whole product.
    private static func supportsName(_ choice: String, replacing original: String, at range: NSRange,
                                     compounds: [Range<String.Index>], in request: WritingEditRequest) -> Bool {
        let source = request.source.text
        if original.count <= 3 && original.allSatisfy({ $0.isASCII && $0.isUppercase }) {
            let supported = request.polishContext.spellings.contains {
                $0.original == original && $0.candidate == choice && $0.sameDraft
            } || request.customVocabulary.contains { $0.term == choice && $0.aliases.contains(original) }
            guard supported || occurrences(of: choice, in: source, limit: 1) > 0 else { return false }
        }
        guard let span = Range(range, in: source),
              let phrase = compounds.first(where: { $0.lowerBound <= span.lowerBound && $0.upperBound >= span.upperBound })
        else { return true }
        let corrected = String(source[phrase.lowerBound..<span.lowerBound]) + choice
            + String(source[span.upperBound..<phrase.upperBound])
        if corrected.lowercased().filter(\.isLetter) == source[phrase].lowercased().filter(\.isLetter) { return true }
        let evidence = request.polishContext.earlierWording + request.polishContext.relatedMessages
            + request.customVocabulary.map(\.term)
        return occurrences(of: corrected, in: source, limit: 1) > 0 ||
            evidence.contains { occurrences(of: corrected, in: $0, limit: 1) > 0 }
    }

    private static func latinWords(_ text: String) -> [Substring] {
        text.lowercased().matches(of: /[a-z]+/).map(\.output)
    }

    private static func protectedValues(_ text: String) -> [Substring] {
        text.matches(of: /\d+(?:[.,:]\d+)*|(?:周|星期|礼拜)[一二三四五六日天]|今天|明天|昨天|不|没|未|别|禁止|可能|必须/).map(\.output)
    }

    // A model may quote just one side of “1.5” or “10:30”. Include enough context
    // to see a separator and its adjacent digit or the rest of a date marker.
    private static func preservesValues(in text: String, replacing range: NSRange, with replacement: String) -> Bool {
        guard let span = Range(range, in: text) else { return false }
        let left = String(text[..<span.lowerBound].suffix(2))
        let right = String(text[span.upperBound...].prefix(2))
        return protectedValues(left + text[span] + right) == protectedValues(left + replacement + right)
    }

    private static func unpunctuated(_ text: String) -> String {
        text.filter { !$0.isWhitespace && !"。！？；：，、,.!?;:「」『』“”‘’…".contains($0) }
    }

    private static func safeRepair(_ edit: Analysis.Edit, at range: NSRange, for request: WritingEditRequest) -> Bool {
        let from = edit.original, to = edit.replacement
        // A spelling explicitly confirmed by the writer can itself contain digits.
        if request.customVocabulary.contains(where: { $0.term == to && $0.aliases.contains(from) }) { return true }
        guard preservesValues(in: request.source.text, replacing: range, with: to) else { return false }
        if sameWords(from, to) { return true }
        // A provider may anchor just the comma. Never turn a decimal or a time into a sentence break.
        if from.count == 1, from.first?.isPunctuation == true, unpunctuated(from).isEmpty,
           to.count <= 3, unpunctuated(to).isEmpty, to.rangeOfCharacter(from: .controlCharacters) == nil,
           let span = Range(range, in: request.source.text) {
            let before = request.source.text[..<span.lowerBound].last
            let after = request.source.text[span.upperBound...].first
            return before?.isNumber != true || after?.isNumber != true
        }
        guard max(from.count, to.count) <= 40,
              latinWords(from) == latinWords(to), !WritingMemoryStore.containsObviousCredential(to),
              to.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let before = unpunctuated(from), after = unpunctuated(to)
        guard validTerm(before), validTerm(after) else { return false }
        // A typo can share its span with a punctuation repair. Reject a wholesale rewrite.
        return after.difference(from: before).count <= 4
    }

    private static func validPunctuationSpan(_ text: String) -> Bool {
        (1...160).contains(text.count) && text.contains(where: \.isLetter)
            && text.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private static func sameWords(_ original: String, _ candidate: String) -> Bool {
        validPunctuationSpan(candidate) && unpunctuated(original) == unpunctuated(candidate)
            && protectedValues(original) == protectedValues(candidate)
    }

    public static func validTerm(_ term: String) -> Bool {
        guard (1...PolishVocabularyEntry.maximumTermLength).contains(term.count),
              term == term.trimmingCharacters(in: .whitespacesAndNewlines),
              !term.contains("sk-or-v1-"), !term.contains("ZDRAFT_REVIEW"),
              term.contains(where: \.isLetter),
              term.rangeOfCharacter(from: .controlCharacters) == nil,
              term.rangeOfCharacter(from: CharacterSet(charactersIn: ",，;；。！？!?{}[]")) == nil else { return false }
        return term.range(of: #"^(?:(?:周|星期|礼拜)[一二三四五六日天]|今天|明天|昨天|可能|已经决定|不|不要|(?:mon|tues|wednes|thurs|fri|satur|sun)day|\d+[年月日号点分])$"#,
                          options: [.regularExpression, .caseInsensitive]) == nil
    }

    public func applying(_ choices: [String]) throws -> String {
        guard items.count == choices.count else { throw Failure.invalidReview }
        var edits = corrections
        for (item, choice) in zip(items, choices) {
            guard item.accepts(choice),
                  !item.isPunctuation || Self.preservesValues(in: source.text, replacing: item.range, with: choice)
            else { throw Failure.invalidReview }
            edits.append(Correction(range: item.range, replacement: choice))
        }
        let result = NSMutableString(string: source.text)
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            result.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        return result as String
    }

    public static func relevantVocabulary(_ entries: [PolishVocabularyEntry], in text: String) -> [PolishVocabularyEntry] {
        guard !entries.isEmpty else { return [] }
        let normalized = PolishVocabularyEntry.normalizedKey(text)
        return entries.filter { entry in
            ([entry.term] + entry.aliases).contains {
                occurrences(of: PolishVocabularyEntry.normalizedKey($0), in: normalized, limit: 1) > 0
            }
        }
    }

    public static func preservesReviewedTerms(_ terms: [String], from source: String, in result: String) -> Bool {
        Set(terms).allSatisfy { term in
            let expected = occurrences(of: term, in: source)
            return expected > 0 && occurrences(of: term, in: result, limit: expected) == expected
        }
    }

    private static func occurrences(of term: String, in text: String, limit: Int = .max) -> Int {
        guard !term.isEmpty else { return 0 }
        var count = 0
        var start = text.startIndex
        while start < text.endIndex, let range = text.range(of: term, range: start..<text.endIndex) {
            if isWholeTerm(range, in: text) {
                count += 1
                if count == limit { break }
            }
            start = range.upperBound
        }
        return count
    }

    // English names can touch Chinese characters, but "Git" inside "GitHub" is not a match.
    private static func isWholeTerm(_ range: Range<String.Index>, in text: String) -> Bool {
        func joinsWord(_ character: Character) -> Bool {
            character.isASCII && (character.isLetter || character.isNumber || character == "_")
        }
        if range.lowerBound > text.startIndex, joinsWord(text[range.lowerBound]),
           joinsWord(text[text.index(before: range.lowerBound)]) { return false }
        if range.upperBound < text.endIndex, joinsWord(text[text.index(before: range.upperBound)]),
           joinsWord(text[range.upperBound]) { return false }
        return true
    }
}
