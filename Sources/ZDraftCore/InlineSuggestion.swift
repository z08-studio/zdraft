import Foundation

public enum InlineSuggestion {
    public static func normalized(
        _ rawSuggestion: String,
        prefix: String,
        suffix: String,
        insertionMode: CompletionInsertionMode = .nextWords
    ) -> String {
        CompletionPolicy.limitedCandidate(
            normalizedWithoutLengthLimit(
                rawSuggestion,
                prefix: prefix,
                suffix: suffix,
                insertionMode: insertionMode
            )
        )
    }

    static func normalizedWithoutLengthLimit(
        _ rawSuggestion: String,
        prefix: String,
        suffix: String,
        insertionMode: CompletionInsertionMode = .nextWords
    ) -> String {
        var suggestion = stripMarkdownWrapper(
            rawSuggestion
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .trimmingCharacters(in: .newlines)
        )
        if suggestion.hasPrefix(prefix) {
            suggestion.removeFirst(prefix.count)
        }
        if prefix.last == " " || prefix.last == "\t" {
            suggestion = String(suggestion.drop { $0 == " " || $0 == "\t" })
        }
        if !suffix.isEmpty, suggestion.hasSuffix(suffix) {
            suggestion.removeLast(suffix.count)
        } else {
            let suffixWithoutLeadingWhitespace = String(suffix.drop(while: \Character.isWhitespace))
            if !suffixWithoutLeadingWhitespace.isEmpty,
               suggestion.hasSuffix(suffixWithoutLeadingWhitespace) {
                suggestion.removeLast(suffixWithoutLeadingWhitespace.count)
            }
        }

        suggestion = firstLine(of: suggestion)
        suggestion = stripMarkdownWrapper(suggestion)
        suggestion = stripOutputLabel(from: suggestion, prefix: prefix, insertionMode: insertionMode)
        guard !looksExplanatory(suggestion) else { return "" }
        suggestion = removingEchoedCJKContext(from: suggestion, prefix: prefix)
        if insertionMode == .wordContinuation {
            // This mode explicitly asks for the missing letters, so whitespace from a model
            // wrapper must not turn a fragment into a new word. Token content stays untouched.
            return String(suggestion.drop(while: \.isWhitespace))
        }
        return repairingLeadingBoundary(in: suggestion, prefix: prefix)
    }

    public static func firstAcceptableSegment(in suggestion: String) -> String {
        CompletionPolicy.firstAcceptableSegment(in: suggestion)
    }

    public static func firstAcceptableSegment(in suggestion: String, visiblePrefix: String) -> String {
        CompletionPolicy.firstAcceptableSegment(in: suggestion, visiblePrefix: visiblePrefix)
    }

    private static func firstLine(of suggestion: String) -> String {
        guard let newline = suggestion.firstIndex(where: \.isNewline) else { return suggestion }
        return String(suggestion[..<newline])
    }

    private static func stripMarkdownWrapper(_ suggestion: String) -> String {
        var result = suggestion
        let lines = result.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > 1,
           let first = lines.first?.trimmingCharacters(in: .whitespaces),
           first.hasPrefix("```") || first.hasPrefix("~~~") {
            result = lines.dropFirst().joined(separator: "\n")
            let remainingLines = result.split(separator: "\n", omittingEmptySubsequences: false)
            if let last = remainingLines.last?.trimmingCharacters(in: .whitespaces),
               last == "```" || last == "~~~" {
                result = remainingLines.dropLast().joined(separator: "\n")
            }
            result = result.trimmingCharacters(in: .newlines)
        }

        let wrappers = [("```", "```"), ("~~~", "~~~"), ("`", "`"), ("**", "**")]
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        let leadingWhitespace = result.prefix(while: \Character.isWhitespace)
        for (opening, closing) in wrappers
        where trimmed.hasPrefix(opening)
            && trimmed.hasSuffix(closing)
            && trimmed.count >= opening.count + closing.count {
            let contentStart = trimmed.index(trimmed.startIndex, offsetBy: opening.count)
            let contentEnd = trimmed.index(trimmed.endIndex, offsetBy: -closing.count)
            return String(leadingWhitespace) + trimmed[contentStart..<contentEnd]
        }
        return result
    }

    private static func stripOutputLabel(
        from suggestion: String,
        prefix: String,
        insertionMode: CompletionInsertionMode
    ) -> String {
        let leadingWhitespace = suggestion.prefix(while: \Character.isWhitespace)
        var body = String(suggestion.dropFirst(leadingWhitespace.count))
        let labels = ["completion:", "suggestion:", "inline completion:", "补全：", "建议："]
        let lowercased = body.lowercased()
        guard let label = labels.first(where: { lowercased.hasPrefix($0) }) else {
            return suggestion
        }
        body.removeFirst(label.count)
        body = String(body.drop(while: \Character.isWhitespace))
        if insertionMode == .nextWords, leadingWhitespace.isEmpty,
           prefix.last?.isLetter == true || prefix.last?.isNumber == true,
           body.first?.isLetter == true || body.first?.isNumber == true,
           prefix.last?.isCJKCompletionCharacter != true,
           body.first?.isCJKCompletionCharacter != true {
            return " " + body
        }
        return String(leadingWhitespace) + body
    }

    private static func looksExplanatory(_ suggestion: String) -> Bool {
        let text = suggestion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefixes = [
            "here is the completion", "here's the completion", "the completion is",
            "i would continue", "as an ai", "以下是", "补全内容", "可以补全为", "续写如下"
        ]
        return prefixes.contains(where: text.hasPrefix)
    }

    /// Models sometimes rewrite the final Chinese phrase instead of returning only
    /// the insertion. Recover the new tail when a substantial suffix of the existing prefix is
    /// echoed near the start; short or later matches are left untouched to avoid semantic edits.
    private static func removingEchoedCJKContext(
        from suggestion: String,
        prefix: String
    ) -> String {
        let trailingCJK = Array(prefix.reversed().prefix(while: \.isCJKCompletionCharacter).reversed())
        guard trailingCJK.count >= 2 else { return suggestion }

        let leadingWhitespace = suggestion.prefix(while: \.isWhitespace)
        let body = String(suggestion.dropFirst(leadingWhitespace.count))
        let candidate = Array(body)
        guard candidate.count >= 3 else { return suggestion }

        for overlapCount in stride(from: min(trailingCJK.count, candidate.count), through: 2, by: -1) {
            let overlap = Array(trailingCJK.suffix(overlapCount))
            let maximumLeadCount = overlapCount >= 3 ? min(2, candidate.count - overlapCount) : 0
            for leadCount in 0...maximumLeadCount {
                guard candidate[0..<leadCount].allSatisfy(\.isCJKCompletionCharacter),
                      Array(candidate[leadCount..<(leadCount + overlapCount)]) == overlap else {
                    continue
                }
                let remainder = String(candidate.dropFirst(leadCount + overlapCount))
                guard remainder.contains(where: {
                    $0.isCJKCompletionCharacter || $0.isSpacedCompletionWordCore
                }) else { return "" }
                return remainder
            }
        }
        return suggestion
    }

    /// Models may omit the leading space even when instructed to return the
    /// exact insertion. Repairing this mechanical boundary is deterministic and avoids
    /// discarding an otherwise useful prediction; semantic content is left untouched.
    private static func repairingLeadingBoundary(
        in suggestion: String,
        prefix: String
    ) -> String {
        guard let left = prefix.last,
              let right = suggestion.first,
              left.isSpacedCompletionWordCore,
              right.isSpacedCompletionWordCore else {
            return suggestion
        }
        return " " + suggestion
    }
}
