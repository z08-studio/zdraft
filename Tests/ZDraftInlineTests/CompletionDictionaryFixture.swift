import Foundation
@testable import ZDraft

extension CompletionSpellingGuard.Dictionary {
    static var testEnglish: Self {
        let words = ["please", "the", "review", "revision", "reread", "will", "with"]
        return Self(
            completions: { token in words.filter { $0.hasPrefix(token.lowercased()) } },
            misspelledRange: { word in
                words.contains(word.lowercased())
                    ? NSRange(location: NSNotFound, length: 0)
                    : NSRange(location: 0, length: (word as NSString).length)
            },
            guesses: { token in token == "teh" ? ["the"] : [] }
        )
    }
}
