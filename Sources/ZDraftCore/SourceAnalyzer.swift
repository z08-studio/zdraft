import Foundation

public enum SourceAnalyzer {
    public static func protectedSpans(in text: String) -> [ProtectedSpan] {
        let nsText = text as NSString
        let codeRanges = MarkdownCodeFences.scan(text).ranges
        var occupiedRanges: [NSRange] = codeRanges.map { NSRange($0, in: text) }
        var spans: [ProtectedSpan] = codeRanges.map {
            ProtectedSpan(anchor: anchor(for: $0, in: text), kind: .codeBlock)
        }

        for rule in protectionRules {
            guard let expression = try? NSRegularExpression(
                pattern: rule.pattern,
                options: rule.options
            ) else {
                continue
            }

            let fullRange = NSRange(location: 0, length: nsText.length)
            for match in expression.matches(in: text, range: fullRange) {
                let range = match.range
                guard range.location != NSNotFound,
                      range.length > 0,
                      !occupiedRanges.contains(where: { NSIntersectionRange($0, range).length > 0 }),
                      let swiftRange = Range(range, in: text) else {
                    continue
                }

                occupiedRanges.append(range)
                spans.append(
                    ProtectedSpan(
                        anchor: anchor(for: swiftRange, in: text),
                        kind: rule.kind
                    )
                )
            }
        }

        return spans.sorted { left, right in
            guard let leftRange = left.anchor.range(in: text),
                  let rightRange = right.anchor.range(in: text) else {
                return left.anchor.exactText < right.anchor.exactText
            }
            return leftRange.lowerBound < rightRange.lowerBound
        }
    }

    public static func retrievalTerms(in text: String) -> Set<String> {
        var terms = Set<String>()
        let normalized = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        )

        if let expression = try? NSRegularExpression(
            pattern: #"[A-Za-z][A-Za-z0-9_+.#-]{1,}"#
        ) {
            let range = NSRange(location: 0, length: (normalized as NSString).length)
            for match in expression.matches(in: normalized, range: range) {
                guard let swiftRange = Range(match.range, in: normalized) else { continue }
                terms.insert(String(normalized[swiftRange]).lowercased())
            }
        }

        let cjkRuns = normalized.split { character in
            !character.isCJKUnifiedIdeograph
        }
        for runSlice in cjkRuns {
            let run = Array(runSlice)
            for size in [2, 3] where run.count >= size {
                for start in 0...(run.count - size) {
                    terms.insert(String(run[start..<(start + size)]))
                }
            }
        }

        return terms
    }

    public static func anchor(
        for range: Range<String.Index>,
        in text: String,
        contextLength: Int = 16
    ) -> TextAnchor {
        let exactText = String(text[range])
        let prefixStart = text.index(
            range.lowerBound,
            offsetBy: -min(contextLength, text.distance(from: text.startIndex, to: range.lowerBound))
        )
        let suffixEnd = text.index(
            range.upperBound,
            offsetBy: min(contextLength, text.distance(from: range.upperBound, to: text.endIndex))
        )
        let prefix = String(text[prefixStart..<range.lowerBound])
        let suffix = String(text[range.upperBound..<suffixEnd])

        return TextAnchor(
            exactText: exactText,
            prefix: prefix.isEmpty ? nil : prefix,
            suffix: suffix.isEmpty ? nil : suffix
        )
    }

    private struct ProtectionRule {
        var pattern: String
        var options: NSRegularExpression.Options = []
        var kind: ProtectedSpanKind
    }

    private static let protectionRules: [ProtectionRule] = [
        ProtectionRule(
            pattern: #"`[^`\n]+`"#,
            kind: .inlineCode
        ),
        ProtectionRule(
            pattern: #"https?://[^\s<>()\[\]{}]*[A-Za-z0-9/#=_~%+\-]"#,
            options: [.caseInsensitive],
            kind: .url
        ),
        ProtectionRule(
            pattern: #"(?:~/|/|\./|\.\./)(?:[A-Za-z0-9_.@%+\-]+(?:[ \t]+[A-Za-z0-9_.@%+\-]+)*/)+[A-Za-z0-9_.@%+\-]+"#,
            kind: .filePath
        ),
        ProtectionRule(
            pattern: #"\{\{[^{}\n]+\}\}|\$\{[^{}\n]+\}|<#[^#\n]+#>"#,
            kind: .placeholder
        ),
        ProtectionRule(
            pattern: #"(?m)^\s*(?:\$|>)\s+\S[^\n]*$"#,
            kind: .command
        )
    ]
}

private extension Character {
    var isCJKUnifiedIdeograph: Bool {
        unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 0x3400...0x4DBF,
                 0x4E00...0x9FFF,
                 0xF900...0xFAFF,
                 0x20000...0x2FA1F:
                true
            default:
                false
            }
        }
    }
}
