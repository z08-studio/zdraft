import Foundation

/// Shared output policy for inline completions.
///
/// Generation can still stream freely, but only a short, complete candidate should reach
/// the presentation layer. Keeping this contract in Core makes the in-app editor and
/// Accessibility-based completion use the same length, stability, and type-through rules.
public enum CompletionPolicy {
    public static let targetMinimumLatinWordCount = 2
    public static let maximumLatinWordCount = 4
    public static let maximumCJKCharacterCount = 10

    /// Returns a normalized candidate only when it is safe to publish as stable ghost text.
    /// A completed stream may naturally end after one word; an in-progress stream must end
    /// at an unambiguous boundary and contain at least two words.
    public static func displayableCandidate(
        from rawSuggestion: String,
        prefix: String,
        suffix: String,
        streamIsComplete: Bool,
        insertionMode: CompletionInsertionMode = .nextWords
    ) -> String? {
        let candidate = InlineSuggestion.normalizedWithoutLengthLimit(
            rawSuggestion,
            prefix: prefix,
            suffix: suffix,
            insertionMode: insertionMode
        )
        guard fitsLengthBudget(candidate),
              hasValidInsertionBoundaries(
                  prefix: prefix,
                  candidate: candidate,
                  suffix: suffix,
                  insertionMode: insertionMode
              ),
              isStableForDisplay(candidate, streamIsComplete: streamIsComplete) else {
            return nil
        }
        return candidate
    }

    public static func isStableForDisplay(
        _ candidate: String,
        streamIsComplete: Bool
    ) -> Bool {
        guard !candidate.isEmpty,
              !candidate.contains(where: \Character.isNewline),
              containsSemanticContent(candidate) else {
            return false
        }

        let latinWordCount = spacedWordRanges(in: candidate).count
        let cjkCharacterCount = candidate.filter(\Character.isCJKCompletionCharacter).count
        guard fitsLengthBudget(candidate) else { return false }

        // End-of-stream is itself a word boundary. This permits a natural one-word finish
        // without allowing a transient one-word fragment to flicker into view.
        if streamIsComplete {
            return true
        }

        if cjkCharacterCount > 0 {
            return endsInTerminalPunctuation(candidate)
        }

        if latinWordCount == 1 {
            return endsInTerminalPunctuation(candidate)
        }

        return latinWordCount >= targetMinimumLatinWordCount
            && endsAtTokenBoundary(candidate)
    }

    /// Enforces the hard output budget while preserving leading whitespace and punctuation
    /// attached to the accepted phrase.
    public static func limitedCandidate(_ candidate: String) -> String {
        let wordRanges = spacedWordRanges(in: candidate)
        var cutIndex: String.Index?

        if wordRanges.count > maximumLatinWordCount {
            cutIndex = wordRanges[maximumLatinWordCount].lowerBound
        }

        var cjkCount = 0
        for index in candidate.indices where candidate[index].isCJKCompletionCharacter {
            cjkCount += 1
            guard cjkCount > maximumCJKCharacterCount else { continue }
            cutIndex = earliest(cutIndex, index)
            break
        }

        var budgetEvents = wordRanges.map { (index: $0.lowerBound, cost: 5) }
        budgetEvents.append(contentsOf: candidate.indices.compactMap { index in
            candidate[index].isCJKCompletionCharacter ? (index: index, cost: 2) : nil
        })
        budgetEvents.sort { $0.index < $1.index }
        var usedBudget = 0
        for event in budgetEvents {
            guard usedBudget + event.cost <= 20 else {
                cutIndex = earliest(cutIndex, event.index)
                break
            }
            usedBudget += event.cost
        }

        guard let cutIndex else { return candidate }
        return trimmingTrailingWhitespace(String(candidate[..<cutIndex]))
    }

    /// Latin words and CJK characters share one short-completion budget. This prevents an
    /// intentional language mixture from receiving both full allowances at once.
    public static func fitsLengthBudget(_ candidate: String) -> Bool {
        let latinWordCount = spacedWordRanges(in: candidate).count
        let cjkCharacterCount = candidate.filter(\Character.isCJKCompletionCharacter).count
        return latinWordCount <= maximumLatinWordCount
            && cjkCharacterCount <= maximumCJKCharacterCount
            && latinWordCount * 5 + cjkCharacterCount * 2 <= 20
    }

    /// Next-word suggestions cannot join Latin tokens. A validated word-continuation request
    /// permits only an ASCII letter suffix at the left boundary; the right boundary stays protected.
    public static func hasValidInsertionBoundaries(
        prefix: String,
        candidate: String,
        suffix: String,
        insertionMode: CompletionInsertionMode = .nextWords
    ) -> Bool {
        switch insertionMode {
        case .nextWords:
            if let left = prefix.last,
               let right = candidate.first,
               requiresSeparator(left: left, right: right) {
                return false
            }
        case .wordContinuation:
            guard let token = CompletionTypingHeuristics.trailingLatinToken(in: prefix),
                  CompletionTypingHeuristics.canContinueLatinToken(token),
                  prefix.last?.isASCIICompletionLetter == true,
                  candidate.first?.isASCIICompletionLetter == true else { return false }
        }
        if let left = candidate.last,
           let right = suffix.first,
           requiresSeparator(left: left, right: right) {
            return false
        }
        return true
    }

    /// Returns the untyped suffix when the only edit is insertion of a suggestion prefix at
    /// the previous caret. `NSRange` locations are interpreted as UTF-16 offsets, matching
    /// AppKit and Accessibility selection semantics. An empty string is a valid result when
    /// the user typed the entire suggestion; `nil` means the edit diverged.
    public static func typeThroughRemainder(
        previous: TextInputSnapshot,
        current: TextInputSnapshot,
        suggestion: String
    ) -> String? {
        guard previous.bundleIdentifier == current.bundleIdentifier else { return nil }
        return typeThroughRemainder(
            previousText: previous.text,
            previousSelection: previous.selection,
            currentText: current.text,
            currentSelection: current.selection,
            suggestion: suggestion
        )
    }

    public static func typeThroughRemainder(
        previousText: String,
        previousSelection: NSRange,
        currentText: String,
        currentSelection: NSRange,
        suggestion: String
    ) -> String? {
        guard previousSelection.length == 0,
              currentSelection.length == 0 else {
            return nil
        }

        let previousNSString = previousText as NSString
        let currentNSString = currentText as NSString
        let suggestionNSString = suggestion as NSString
        guard isCharacterBoundary(previousSelection.location, in: previousNSString),
              isCharacterBoundary(previousSelection.location, in: currentNSString),
              isCharacterBoundary(currentSelection.location, in: currentNSString),
              currentNSString.length > previousNSString.length else {
            return nil
        }

        let insertedLength = currentNSString.length - previousNSString.length
        guard currentSelection.location == previousSelection.location + insertedLength,
              isCharacterBoundary(insertedLength, in: suggestionNSString) else {
            return nil
        }

        let previousPrefix = previousNSString.substring(to: previousSelection.location)
        let previousSuffix = previousNSString.substring(from: previousSelection.location)
        guard currentNSString.substring(to: previousSelection.location) == previousPrefix,
              currentNSString.substring(from: currentSelection.location) == previousSuffix else {
            return nil
        }

        let insertedText = currentNSString.substring(
            with: NSRange(location: previousSelection.location, length: insertedLength)
        )
        guard !insertedText.isEmpty,
              suggestionNSString.substring(to: insertedLength) == insertedText else {
            return nil
        }
        return suggestionNSString.substring(from: insertedLength)
    }

    static func isCharacterBoundary(_ offset: Int, in text: NSString) -> Bool {
        guard offset >= 0, offset <= text.length else { return false }
        return offset == text.length || text.rangeOfComposedCharacterSequence(at: offset).location == offset
    }

    /// Accept only complete units that have actually been drawn. A clipped CJK run can
    /// advance by visible graphemes; a clipped Latin word must wait for its real boundary.
    public static func firstAcceptableSegment(in suggestion: String, visiblePrefix: String) -> String {
        guard !visiblePrefix.isEmpty,
              suggestion.prefix(visiblePrefix.count) == visiblePrefix else { return "" }
        let segment = firstAcceptableSegment(in: suggestion)
        guard !segment.isEmpty else { return "" }
        if visiblePrefix.hasPrefix(segment) { return segment }

        guard let contentStart = suggestion.firstIndex(where: {
            $0.isCJKCompletionCharacter || $0.isSpacedCompletionWordCore
        }) else { return "" }
        let visibleEnd = suggestion.index(suggestion.startIndex, offsetBy: visiblePrefix.count)
        guard contentStart < visibleEnd else { return "" }
        if suggestion[contentStart].isCJKCompletionCharacter { return visiblePrefix }

        var wordEnd = suggestion.index(after: contentStart)
        while wordEnd < suggestion.endIndex,
              suggestion[wordEnd].isSpacedCompletionWordCore
                || isInternalWordConnector(suggestion[wordEnd], at: wordEnd, in: suggestion) {
            wordEnd = suggestion.index(after: wordEnd)
        }
        // The word may fit even when its following punctuation or whitespace does not.
        return wordEnd <= visibleEnd ? visiblePrefix : ""
    }

    static func firstAcceptableSegment(in suggestion: String) -> String {
        guard !suggestion.isEmpty else { return "" }

        var index = suggestion.startIndex
        var contentKind: CompletionContentKind?
        while index < suggestion.endIndex {
            let character = suggestion[index]
            if character.isCJKCompletionCharacter {
                contentKind = .cjk
                index = suggestion.index(after: index)
                break
            }
            if character.isSpacedCompletionWordCore {
                contentKind = .spacedWord
                index = suggestion.index(after: index)
                break
            }
            index = suggestion.index(after: index)
        }

        guard let contentKind else { return "" }
        var end = index
        while end < suggestion.endIndex {
            let character = suggestion[end]
            switch contentKind {
            case .cjk:
                if character.isCJKCompletionCharacter {
                    end = suggestion.index(after: end)
                    continue
                }
                if character.isWhitespace || character.isPunctuation {
                    end = endIncludingBoundary(from: end, in: suggestion)
                }
                return String(suggestion[..<end])

            case .spacedWord:
                if character.isSpacedCompletionWordCore
                    || isInternalWordConnector(character, at: end, in: suggestion) {
                    end = suggestion.index(after: end)
                    continue
                }
                if character.isWhitespace || character.isPunctuation {
                    end = endIncludingBoundary(from: end, in: suggestion)
                }
                return String(suggestion[..<end])
            }
        }
        return suggestion
    }

    private static func spacedWordRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var wordStart: String.Index?
        var index = text.startIndex

        while index < text.endIndex {
            let character = text[index]
            if character.isSpacedCompletionWordCore {
                if wordStart == nil { wordStart = index }
                index = text.index(after: index)
                continue
            }

            if wordStart != nil, isInternalWordConnector(character, at: index, in: text) {
                index = text.index(after: index)
                continue
            }

            if let start = wordStart {
                ranges.append(start..<index)
                wordStart = nil
            }
            index = text.index(after: index)
        }

        if let wordStart {
            ranges.append(wordStart..<text.endIndex)
        }
        return ranges
    }

    private static func isInternalWordConnector(
        _ character: Character,
        at index: String.Index,
        in text: String
    ) -> Bool {
        guard character == "'" || character == "’" || character == "-" || character == "_" else {
            return false
        }
        let nextIndex = text.index(after: index)
        return nextIndex < text.endIndex && text[nextIndex].isSpacedCompletionWordCore
    }

    private static func containsSemanticContent(_ text: String) -> Bool {
        text.contains { $0.isSpacedCompletionWordCore || $0.isCJKCompletionCharacter }
    }

    private static func requiresSeparator(left: Character, right: Character) -> Bool {
        guard left.isLetter || left.isNumber,
              right.isLetter || right.isNumber else {
            return false
        }
        return !left.isCJKCompletionCharacter && !right.isCJKCompletionCharacter
    }

    private static func endIncludingBoundary(
        from start: String.Index,
        in text: String
    ) -> String.Index {
        var end = start
        while end < text.endIndex, text[end].isPunctuation {
            end = text.index(after: end)
        }
        while end < text.endIndex, text[end].isWhitespace {
            end = text.index(after: end)
        }
        return end
    }

    private static func endsAtTokenBoundary(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return last.isWhitespace || last.isPunctuation
    }

    private static func endsInTerminalPunctuation(_ text: String) -> Bool {
        let closingCharacters: Set<Character> = ["\"", "'", "”", "’", ")", "]", "}", "）", "】", "」", "』"]
        let terminalCharacters: Set<Character> = [".", "!", "?", "…", "。", "！", "？"]
        var index = text.endIndex
        while index > text.startIndex {
            let previous = text.index(before: index)
            let character = text[previous]
            if character.isWhitespace || closingCharacters.contains(character) {
                index = previous
                continue
            }
            return terminalCharacters.contains(character)
        }
        return false
    }

    private static func earliest(
        _ current: String.Index?,
        _ candidate: String.Index
    ) -> String.Index {
        guard let current else { return candidate }
        return current <= candidate ? current : candidate
    }

    private static func trimmingTrailingWhitespace(_ text: String) -> String {
        var result = text
        while result.last?.isWhitespace == true {
            result.removeLast()
        }
        return result
    }
}

private enum CompletionContentKind {
    case spacedWord
    case cjk
}

extension Character {
    var isASCIICompletionLetter: Bool {
        unicodeScalars.count == 1 && unicodeScalars.allSatisfy {
            (0x41...0x5A).contains($0.value) || (0x61...0x7A).contains($0.value)
        }
    }

    var isSpacedCompletionWordCore: Bool {
        (isLetter || isNumber) && !isCJKCompletionCharacter
    }

    var isCJKCompletionCharacter: Bool {
        unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 0x2E80...0x2FDF, // CJK radicals
                 0x3040...0x30FF, // Hiragana and Katakana
                 0x3100...0x312F, // Bopomofo
                 0x31A0...0x31BF, // Bopomofo Extended
                 0x31F0...0x31FF, // Katakana Phonetic Extensions
                 0x3400...0x4DBF, // CJK Unified Ideographs Extension A
                 0x4E00...0x9FFF, // CJK Unified Ideographs
                 0xAC00...0xD7AF, // Hangul syllables
                 0xF900...0xFAFF, // CJK Compatibility Ideographs
                 0xFF66...0xFF9D, // Halfwidth Katakana
                 0x20000...0x2FA1F: // Supplementary CJK ideographs
                true
            default:
                false
            }
        }
    }
}
