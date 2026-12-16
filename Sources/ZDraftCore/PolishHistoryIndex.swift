import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Evidence is scoped to one edit. A spelling seen in history is a hypothesis, never a saved alias.
public struct PolishContext: Equatable, Sendable {
    public struct Spelling: Encodable, Equatable, Sendable {
        public let original: String
        public let candidate: String
        public let archiveCount: Int
        public let sameDraft: Bool
    }

    public var spellings: [Spelling] = []
    public var earlierWording: [String] = []
    public var relatedMessages: [String] = []
    public var styleExamples: [String]

    public init(styleExamples: [String] = []) {
        self.styleExamples = styleExamples
    }
}

/// Rebuilt from append-only Archive History in this workspace. No second persistent copy of writing.
public actor PolishHistoryIndex {
    private struct Document {
        let text: String
        let terms: Set<String>
        let date: Date
        let chinese: Bool
        var vector: [Double]?
    }

    private var documents: [Document] = []
    private var seen = Set<String>()
    private var frequencies: [String: Int] = [:]
    private var names: [String: String] = [:]
    #if canImport(NaturalLanguage)
    private lazy var chineseModel = NLEmbedding.sentenceEmbedding(for: .simplifiedChinese)
    private lazy var englishModel = NLEmbedding.sentenceEmbedding(for: .english)
    #endif

    public init() {}

    public func add(_ entries: [DraftHistoryEntry]) {
        for entry in entries {
            guard Self.suitable(entry.text) else { continue }
            let text = String(entry.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1_200))
            guard text.count >= 3, seen.insert(text).inserted else { continue }
            var terms = SourceAnalyzer.retrievalTerms(in: text)
            for (word, _) in Self.words(in: text) {
                let key = word.lowercased()
                terms.insert(key)
                if word.contains(where: \.isUppercase), names[key] == nil { names[key] = word }
            }
            for term in terms { frequencies[term, default: 0] += 1 }
            documents.append(Document(text: text, terms: terms, date: entry.closedAt, chinese: Self.isChinese(text)))
        }
    }

    /// Yield between embeddings so the first Polish can use the lexical index immediately.
    public func prepareVectors() async {
        for index in documents.indices where documents[index].vector == nil {
            guard !Task.isCancelled else { return }
            let doc = documents[index]
            documents[index].vector = vector(doc.text, chinese: doc.chinese)
            await Task.yield()
        }
    }

    public func context(for source: SourceSnapshot, snapshots: [DraftSnapshot],
                        vocabulary: [PolishVocabularyEntry]) -> PolishContext {
        var context = PolishContext()
        let text = source.text
        let query = SourceAnalyzer.retrievalTerms(in: text)
        guard !query.isEmpty else { return context }
        let recent = Self.earlierVersions(of: source, matching: query, in: snapshots)
        let alternatives = Self.alternatives(in: source, earlier: recent, names: names,
                                              frequencies: frequencies, vocabulary: vocabulary)
        context.spellings = alternatives
        context.earlierWording = recent.map { Self.excerpt($0, near: alternatives.map(\.candidate)) }

        guard !documents.isEmpty else { return context }
        let candidates = Set(alternatives.map { $0.candidate.lowercased() })
        let ranked = rankedDocuments(for: text, terms: query, candidates: candidates)
        for index in ranked {
            let doc = documents[index]
            if context.relatedMessages.count < 3 {
                let focus = alternatives.map(\.candidate) + query.intersection(doc.terms).sorted { $0.count > $1.count }
                let snippet = Self.excerpt(doc.text, near: focus)
                if !context.relatedMessages.contains(snippet) { context.relatedMessages.append(snippet) }
            }
            // Prefer complete examples that resemble the author's current format and length.
            if context.styleExamples.count < 2, (12...200).contains(doc.text.count),
               doc.text.count <= max(60, text.count * 3),
               doc.text.contains("\n") == text.contains("\n"),
               doc.text.last.map({ "。！？.!?".contains($0) }) == true,
               candidates.isDisjoint(with: doc.terms) {
                context.styleExamples.append(doc.text)
            }
            if context.relatedMessages.count == 3 && context.styleExamples.count == 2 { break }
        }
        return context
    }

    private static func earlierVersions(of source: SourceSnapshot, matching query: Set<String>,
                                        in snapshots: [DraftSnapshot]) -> [String] {
        let text = source.text
        var recent: [String] = []
        for snapshot in snapshots.reversed() where snapshot.draftID == source.draftID {
            let prior = snapshot.text
            // Re-polishing an applied result should not offer to undo the author's decision.
            if prior == text && snapshot.reason == .afterPolishApply { break }
            guard prior != text, !recent.contains(prior), Self.suitable(prior) else { continue }
            let overlap = query.intersection(SourceAnalyzer.retrievalTerms(in: prior)).count
            guard overlap >= max(1, query.count / 3) else { continue }
            recent.append(prior)
            if recent.count == 2 { break }
        }
        return recent
    }

    private func rankedDocuments(for text: String, terms query: Set<String>, candidates: Set<String>) -> [Int] {
        let chinese = Self.isChinese(text)
        let queryVector = vector(text, chinese: chinese)
        var ranked: [(index: Int, score: Double)] = []
        for (index, doc) in documents.enumerated() where doc.chinese == chinese && doc.text != text {
            if Task.isCancelled { return [] }
            let shared = query.intersection(doc.terms)
            let hasAlternative = !candidates.isDisjoint(with: doc.terms)
            let lexical = shared.reduce(0.0) { score, term in
                score + log(1 + Double(documents.count) / Double(frequencies[term, default: 1]))
            } / sqrt(Double(max(1, query.count * doc.terms.count)))
            var similarity = 0.0
            if let queryVector, let vector = doc.vector {
                similarity = zip(queryVector, vector).reduce(0.0) { $0 + $1.0 * $1.1 }
            }
            let distinctive = shared.filter { frequencies[$0, default: 0] <= max(2, documents.count / 12) }
            // A strong literal overlap also works during startup and on Macs without an embedding model.
            let literalMatch = (queryVector == nil || doc.vector == nil)
                && shared.count >= 4 && shared.count * 4 >= min(query.count, doc.terms.count)
            guard hasAlternative || literalMatch || distinctive.count >= 2 || similarity >= 0.78 ||
                    (!distinctive.isEmpty && similarity > 0.55) else { continue }
            let score = lexical + similarity + (hasAlternative ? 2 : 0)
            ranked.append((index, score))
        }
        ranked.sort {
            $0.score == $1.score ? documents[$0.index].date > documents[$1.index].date : $0.score > $1.score
        }
        return ranked.map(\.index)
    }

    private func vector(_ text: String, chinese: Bool) -> [Double]? {
        #if canImport(NaturalLanguage)
        let model = chinese ? chineseModel : englishModel
        guard let v = model?.vector(for: String(text.prefix(240))) else { return nil }
        let length = sqrt(v.reduce(0) { $0 + $1 * $1 })
        if length > 0 { return v.map { $0 / length } }
        #endif
        return nil
    }

    private static func suitable(_ text: String) -> Bool {
        guard text.utf8.count < 32_768, !WritingMemoryStore.containsObviousCredential(text),
              !text.contains("@"), !text.contains("://"), !text.contains("`"),
              !text.contains("-----BEGIN"), !text.contains("0x"),
              SourceAnalyzer.protectedSpans(in: text).isEmpty else { return false }
        // Sign-in messages often put the code before the label or omit the colon.
        // Exclude the whole entry before extracting names, excerpts or style examples.
        let codeLabel = #"(?i)验证码|校验码|动态码|密码|口令|\b(?:otp|pin|passcode|password|(?:verification|security|login|sign[ -]?in|one[ -]?time|access|auth(?:entication)?)\s+code)\b"#
        if text.range(of: codeLabel, options: .regularExpression) != nil { return false }
        return text.range(of: #"[a-zA-Z0-9_-]{32,}|\d{8,}"#, options: .regularExpression) == nil
    }

    private static func isChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
    }

    private static func excerpt(_ text: String, near words: [String]) -> String {
        let focus = words.lazy.compactMap { text.range(of: $0, options: .caseInsensitive) }.first
        let start = focus.flatMap { text.index($0.lowerBound, offsetBy: -64, limitedBy: text.startIndex) }
            ?? text.startIndex
        return String(text[start...].prefix(180))
    }

    private static func words(in text: String) -> [(String, Range<String.Index>)] {
        text.matches(of: /[a-zA-Z0-9_]+/).compactMap { match in
            let word = match.output
            guard (3...30).contains(word.count), word.first?.isLetter == true, !word.contains("_") else { return nil }
            return (String(word), match.range)
        }
    }

    private static func alternatives(in source: SourceSnapshot, earlier: [String], names: [String: String],
                                     frequencies: [String: Int], vocabulary: [PolishVocabularyEntry]) -> [PolishContext.Spelling] {
        let text = source.text
        var candidates = names
        let vocabularyTerms = Set(vocabulary.map(\.term))
        for entry in vocabulary { candidates[entry.term.lowercased()] = entry.term }
        for prior in earlier {
            for (word, _) in words(in: prior) where word.contains(where: \.isUppercase) {
                candidates[word.lowercased()] = word
            }
        }
        let protected = source.protectedSpans.compactMap { $0.anchor.range(in: text) }
        let mixed = isChinese(text)
        var result: [PolishContext.Spelling] = []
        var visited = Set<String>()
        for (word, range) in words(in: text) where visited.count < 40 {
            guard !protected.contains(where: { $0.overlaps(range) }), visited.insert(word).inserted,
                  word.contains(where: \.isUppercase) || mixed else { continue }
            let key = word.lowercased()
            let sound = phoneticKey(key)
            let left = String(text[..<range.lowerBound].suffix(5))
            let right = String(text[range.upperBound...].prefix(5))
            for (candidate, spelling) in candidates {
                guard key != candidate, abs(key.count - candidate.count) <= 3 else { continue }
                let soundsSimilar = sound.count >= 2 && sound == phoneticKey(candidate)
                guard key.first == candidate.first || soundsSimilar else { continue }
                let distance = editDistance(key, candidate)
                guard distance == 1 || (soundsSimilar && distance <= 3) else { continue }
                let aligned = earlier.contains {
                    (left.count >= 3 && $0.contains(left + spelling)) ||
                    (right.count >= 3 && $0.contains(spelling + right))
                }
                let count = frequencies[candidate, default: 0]
                let known = vocabularyTerms.contains(spelling)
                guard aligned || known || (count >= 2 && word.count >= 4) else { continue }
                result.append(.init(original: word, candidate: spelling, archiveCount: count, sameDraft: aligned))
            }
        }
        return Array(result.sorted {
            if $0.sameDraft != $1.sameDraft { return $0.sameDraft }
            if $0.archiveCount != $1.archiveCount { return $0.archiveCount > $1.archiveCount }
            return $0.candidate < $1.candidate
        }.prefix(8))
    }

    // Approximate dictation confusions independently of spelling distance.
    private static func phoneticKey(_ word: String) -> String {
        var key = ""
        for letter in word.replacingOccurrences(of: "ph", with: "f") {
            let code: Character
            switch letter {
            case "a", "e", "i", "o", "u", "h", "y": continue
            case "c", "k", "q": code = "k"
            case "s", "z": code = "s"
            case "t", "d": code = "t"
            case "v", "f": code = "f"
            default: code = letter
            }
            if key.last != code { key.append(code) }
        }
        return key
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var next = [i + 1]
            for (j, y) in b.enumerated() {
                next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (x == y ? 0 : 1)))
            }
            row = next
        }
        return row.last!
    }
}
