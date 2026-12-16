import Foundation

/// Builds bounded spelling evidence before Polish so the model can restore
/// dictated names without being encouraged to guess unsupported terminology.
public enum TerminologyEvidenceResolver {
    public static let maximumEvidenceCount = 12

    public static func resolve(
        personalTerms: [PersonalTermHint]
    ) -> [TerminologyEvidence] {
        let evidence = personalTerms.map {
            TerminologyEvidence(
                observedForm: $0.observedForm,
                canonicalForm: $0.canonicalForm,
                source: .learnedTerm,
                confidence: .high
            )
        }

        var seen = Set<String>()
        return evidence
            .filter { item in
                let key = compact(item.observedForm) + "\u{0}" + compact(item.canonicalForm)
                return !key.isEmpty && seen.insert(key).inserted
            }
            .prefix(maximumEvidenceCount)
            .map { $0 }
    }

    static func latinVariants(in text: String, maximumWordCount: Int = 4) -> Set<String> {
        Set(latinPhrases(in: text, maximumWordCount: maximumWordCount, limit: 240).map(compact))
    }

    private static func latinPhrases(
        in text: String,
        maximumWordCount: Int,
        limit: Int
    ) -> [String] {
        guard let expression = try? NSRegularExpression(
            pattern: #"[A-Za-z][A-Za-z0-9+.#-]*"#
        ) else {
            return []
        }
        let nsText = text as NSString
        let matches = expression.matches(
            in: text,
            range: NSRange(location: 0, length: nsText.length)
        ).filter { $0.range.location != NSNotFound }

        var phrases: [String] = []
        for start in matches.indices {
            var words: [String] = []
            for end in start..<min(start + maximumWordCount, matches.count) {
                if end > start {
                    let separatorStart = NSMaxRange(matches[end - 1].range)
                    let separatorLength = matches[end].range.location - separatorStart
                    guard separatorLength >= 0 else { break }
                    let separator = nsText.substring(
                        with: NSRange(location: separatorStart, length: separatorLength)
                    )
                    guard separator.allSatisfy({ $0.isWhitespace || $0 == "-" }) else {
                        break
                    }
                }
                words.append(nsText.substring(with: matches[end].range))
                phrases.append(words.joined(separator: " "))
                if phrases.count >= limit { return phrases }
            }
        }
        return phrases
    }

    private static func compact(_ text: String) -> String {
        text.lowercased().unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }
}
