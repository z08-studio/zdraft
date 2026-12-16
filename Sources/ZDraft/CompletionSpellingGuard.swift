import AppKit
import Foundation
import ZDraftCore

enum CompletionSpellingGuard {
    // System dictionaries vary with macOS and learned words. Keep that input
    // injectable so policy and coordination tests can use a fixed vocabulary.
    struct Dictionary {
        var completions: (String) -> [String] = { token in
            NSSpellChecker.shared.completions(
                forPartialWordRange: NSRange(location: 0, length: (token as NSString).length),
                in: token, language: "en_US", inSpellDocumentWithTag: 0
            ) ?? []
        }
        var misspelledRange: (String) -> NSRange = { word in
            var wordCount = 0
            return NSSpellChecker.shared.checkSpelling(
                of: word, startingAt: 0, language: "en_US", wrap: false,
                inSpellDocumentWithTag: 0, wordCount: &wordCount
            )
        }
        var guesses: (String) -> [String] = { token in
            NSSpellChecker.shared.guesses(
                forWordRange: NSRange(location: 0, length: (token as NSString).length),
                in: token, language: "en_US", inSpellDocumentWithTag: 0
            ) ?? []
        }
    }

    /// A nil mode abstains from likely misspellings. Only dictionary-backed partial words
    /// bypass the ordinary space boundary; user-known terms always keep next-word behavior.
    static func insertionMode(
        in prefix: String,
        isKnownTerm: (String) -> Bool,
        dictionary: Dictionary = Dictionary()
    ) -> CompletionInsertionMode? {
        guard let token = CompletionTypingHeuristics.trailingLatinToken(in: prefix),
              !isKnownTerm(token) else { return .nextWords }
        if CompletionTypingHeuristics.canContinueLatinToken(token),
           prefix.last?.isLetter == true {
            let completions = dictionary.completions(token)
            if completions.contains(where: { $0.caseInsensitiveCompare(token) == .orderedSame }) {
                return .nextWords
            }
            if CompletionTypingHeuristics.hasUnfinishedLatinToken(token, dictionaryCompletions: completions) {
                return .wordContinuation
            }
        }
        return hasLikelyMisspelledTrailingWord(in: prefix, isKnownTerm: isKnownTerm, dictionary: dictionary) ? nil : .nextWords
    }

    /// Validate the assembled first word, not the model's suffix in isolation. This rejects
    /// an echoed whole word such as rev + review, while retaining valid repeats like re + read.
    static func hasValidCompletedWord(
        in candidate: String,
        prefix: String,
        insertionMode: CompletionInsertionMode,
        isKnownTerm: (String) -> Bool,
        dictionary: Dictionary = Dictionary()
    ) -> Bool {
        guard insertionMode == .wordContinuation else { return true }
        guard let token = CompletionTypingHeuristics.trailingLatinToken(in: prefix),
              CompletionTypingHeuristics.canContinueLatinToken(token) else { return false }
        let missingLetters = candidate.prefix { character in
            character.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.letters.contains($0) }
        }
        guard !missingLetters.isEmpty else { return false }
        let completedWord = token + missingLetters
        if isKnownTerm(completedWord) { return true }

        return dictionary.misspelledRange(completedWord).location == NSNotFound
    }

    static func hasLikelyMisspelledTrailingWord(
        in prefix: String,
        isKnownTerm: (String) -> Bool,
        dictionary: Dictionary = Dictionary()
    ) -> Bool {
        guard let token = CompletionTypingHeuristics.trailingLatinToken(in: prefix),
              CompletionTypingHeuristics.shouldCheckSpelling(of: token),
              !isKnownTerm(token) else {
            return false
        }

        let normalized = token.lowercased()
        if !normalized.contains(where: { "aeiouy".contains($0) }) {
            return true
        }

        let misspelledRange = dictionary.misspelledRange(token)
        guard misspelledRange.location == 0, misspelledRange.length == (token as NSString).length else {
            return false
        }

        let guesses = dictionary.guesses(token)
        return guesses.prefix(8).contains { editDistance(normalized, $0.lowercased()) <= 2 }
    }

    private static func editDistance(_ left: String, _ right: String) -> Int {
        let leftCharacters = Array(left)
        let rightCharacters = Array(right)
        var previous = Array(0...rightCharacters.count)
        for (leftIndex, leftCharacter) in leftCharacters.enumerated() {
            var current = [leftIndex + 1] + Array(repeating: 0, count: rightCharacters.count)
            for (rightIndex, rightCharacter) in rightCharacters.enumerated() {
                current[rightIndex + 1] = min(
                    previous[rightIndex + 1] + 1,
                    current[rightIndex] + 1,
                    previous[rightIndex] + (leftCharacter == rightCharacter ? 0 : 1)
                )
            }
            previous = current
        }
        return previous[rightCharacters.count]
    }
}
