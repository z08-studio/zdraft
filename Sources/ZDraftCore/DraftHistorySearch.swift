import Foundation

/// Matches every query term against the saved title or full message, in any order.
public struct DraftHistorySearch: Sendable {
    private let terms: [String]

    public init(query: String) {
        terms = Self.normalized(query).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public func matches(_ entry: DraftHistoryEntry) -> Bool {
        matches(fields: [entry.customTitle ?? "", entry.text])
    }

    public func matches(fields: [String]) -> Bool {
        guard !terms.isEmpty else { return true }
        let fields = fields.map(Self.normalized)
        let remaining = terms.filter { term in !fields.contains { $0.contains(term) } }
        guard !remaining.isEmpty else { return true }
        let words = fields.flatMap { $0.split { !$0.isLetter && !$0.isNumber } }
        return remaining.allSatisfy { term in
            guard term.count >= 2, term.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
            return words.contains { Self.matchesAbbreviation(term, in: $0) }
        }
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func matchesAbbreviation(_ term: String, in word: Substring) -> Bool {
        // Keep skipped-character matches inside a reasonably sized word. A few
        // scattered letters across a long message should not produce a match.
        guard word.count <= term.count * 2 else { return false }
        var next = term.startIndex
        for character in word where character == term[next] {
            next = term.index(after: next)
            if next == term.endIndex { return true }
        }
        return false
    }
}
