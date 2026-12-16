import Foundation

public struct TextDiff: Equatable, Sendable {
    public var segments: [TextDiffSegment]
    public var hunks: [TextDiffHunk]

    public init(segments: [TextDiffSegment], hunks: [TextDiffHunk]) {
        self.segments = segments
        self.hunks = hunks
    }

    public var originalText: String {
        segments
            .filter { $0.kind != .added }
            .map(\.text)
            .joined()
    }

    public var polishedText: String {
        segments
            .filter { $0.kind != .removed }
            .map(\.text)
            .joined()
    }

    public var hasChanges: Bool {
        segments.contains { $0.kind != .unchanged }
    }
}

public struct TextDiffSegment: Equatable, Sendable {
    public var text: String
    public var kind: TextDiffSegmentKind

    public init(text: String, kind: TextDiffSegmentKind) {
        self.text = text
        self.kind = kind
    }
}

public enum TextDiffSegmentKind: Equatable, Sendable {
    case unchanged
    case removed
    case added
}

public struct TextDiffHunk: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var leadingContext: String
    public var changedSegments: [TextDiffSegment]
    public var trailingContext: String

    public init(
        id: UUID = UUID(),
        leadingContext: String,
        changedSegments: [TextDiffSegment],
        trailingContext: String
    ) {
        self.id = id
        self.leadingContext = leadingContext
        self.changedSegments = changedSegments
        self.trailingContext = trailingContext
    }
}

public enum TextDiffEngine {
    private static let maximumMatrixCellCount = 4_000_000
    private static let hunkContextCharacterCount = 32

    public static func diff(original: String, polished: String) -> TextDiff {
        guard original != polished else {
            return TextDiff(
                segments: [TextDiffSegment(text: original, kind: .unchanged)],
                hunks: []
            )
        }

        let originalTokens = tokenize(original)
        let polishedTokens = tokenize(polished)
        let operations: [TextDiffSegment]
        if matrixCellCount(originalTokens.count, polishedTokens.count) <= maximumMatrixCellCount {
            operations = lcsDiff(original: originalTokens, polished: polishedTokens)
        } else {
            operations = boundedFallback(original: original, polished: polished)
        }

        let segments = coalesce(operations)
        return TextDiff(segments: segments, hunks: makeHunks(from: segments))
    }

    private static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var buffer = ""
        var bufferKind: TokenKind?

        func flush() {
            guard !buffer.isEmpty else { return }
            tokens.append(buffer)
            buffer = ""
            bufferKind = nil
        }

        for character in text {
            let kind = tokenKind(for: character)
            if kind == .cjk || kind == .punctuation {
                flush()
                tokens.append(String(character))
            } else if bufferKind == kind {
                buffer.append(character)
            } else {
                flush()
                buffer = String(character)
                bufferKind = kind
            }
        }
        flush()
        return tokens
    }

    private enum TokenKind {
        case word
        case whitespace
        case cjk
        case punctuation
    }

    private static func tokenKind(for character: Character) -> TokenKind {
        if character.isWhitespace {
            return .whitespace
        }
        if character.isCJKForDiff {
            return .cjk
        }
        if character.isLetter || character.isNumber || character == "_" {
            return .word
        }
        return .punctuation
    }

    private static func lcsDiff(
        original: [String],
        polished: [String]
    ) -> [TextDiffSegment] {
        let rowWidth = polished.count + 1
        var table = [Int32](
            repeating: 0,
            count: (original.count + 1) * rowWidth
        )

        if !original.isEmpty, !polished.isEmpty {
            for originalIndex in stride(from: original.count - 1, through: 0, by: -1) {
                for polishedIndex in stride(from: polished.count - 1, through: 0, by: -1) {
                    let index = originalIndex * rowWidth + polishedIndex
                    if original[originalIndex] == polished[polishedIndex] {
                        table[index] = table[(originalIndex + 1) * rowWidth + polishedIndex + 1] + 1
                    } else {
                        table[index] = max(
                            table[(originalIndex + 1) * rowWidth + polishedIndex],
                            table[originalIndex * rowWidth + polishedIndex + 1]
                        )
                    }
                }
            }
        }

        var result: [TextDiffSegment] = []
        var originalIndex = 0
        var polishedIndex = 0
        while originalIndex < original.count || polishedIndex < polished.count {
            if originalIndex < original.count,
               polishedIndex < polished.count,
               original[originalIndex] == polished[polishedIndex] {
                result.append(
                    TextDiffSegment(text: original[originalIndex], kind: .unchanged)
                )
                originalIndex += 1
                polishedIndex += 1
            } else if polishedIndex < polished.count,
                      originalIndex == original.count
                        || table[originalIndex * rowWidth + polishedIndex + 1]
                            >= table[(originalIndex + 1) * rowWidth + polishedIndex] {
                result.append(
                    TextDiffSegment(text: polished[polishedIndex], kind: .added)
                )
                polishedIndex += 1
            } else if originalIndex < original.count {
                result.append(
                    TextDiffSegment(text: original[originalIndex], kind: .removed)
                )
                originalIndex += 1
            }
        }
        return result
    }

    private static func boundedFallback(
        original: String,
        polished: String
    ) -> [TextDiffSegment] {
        let originalCharacters = Array(original)
        let polishedCharacters = Array(polished)
        let commonPrefix = commonPrefixCount(originalCharacters, polishedCharacters)
        let commonSuffix = commonSuffixCount(
            originalCharacters,
            polishedCharacters,
            excludingPrefix: commonPrefix
        )
        let originalMiddleEnd = originalCharacters.count - commonSuffix
        let polishedMiddleEnd = polishedCharacters.count - commonSuffix

        return [
            TextDiffSegment(
                text: String(originalCharacters.prefix(commonPrefix)),
                kind: .unchanged
            ),
            TextDiffSegment(
                text: String(originalCharacters[commonPrefix..<originalMiddleEnd]),
                kind: .removed
            ),
            TextDiffSegment(
                text: String(polishedCharacters[commonPrefix..<polishedMiddleEnd]),
                kind: .added
            ),
            TextDiffSegment(
                text: commonSuffix > 0
                    ? String(polishedCharacters.suffix(commonSuffix))
                    : "",
                kind: .unchanged
            )
        ]
    }

    private static func coalesce(_ segments: [TextDiffSegment]) -> [TextDiffSegment] {
        var result: [TextDiffSegment] = []
        for segment in segments where !segment.text.isEmpty {
            if result.last?.kind == segment.kind {
                result[result.count - 1].text += segment.text
            } else {
                result.append(segment)
            }
        }
        return result
    }

    private static func makeHunks(from segments: [TextDiffSegment]) -> [TextDiffHunk] {
        var hunks: [TextDiffHunk] = []
        var index = 0

        while index < segments.count {
            guard segments[index].kind != .unchanged else {
                index += 1
                continue
            }

            let start = index
            while index < segments.count, segments[index].kind != .unchanged {
                index += 1
            }
            let end = index

            let leading = start > 0
                ? String(segments[start - 1].text.suffix(hunkContextCharacterCount))
                : ""
            let trailing = end < segments.count
                ? String(segments[end].text.prefix(hunkContextCharacterCount))
                : ""
            hunks.append(
                TextDiffHunk(
                    leadingContext: leading,
                    changedSegments: Array(segments[start..<end]),
                    trailingContext: trailing
                )
            )
        }
        return hunks
    }

    private static func matrixCellCount(_ left: Int, _ right: Int) -> Int {
        let (product, overflow) = (left + 1).multipliedReportingOverflow(by: right + 1)
        return overflow ? Int.max : product
    }

    private static func commonPrefixCount(
        _ left: [Character],
        _ right: [Character]
    ) -> Int {
        var count = 0
        while count < min(left.count, right.count), left[count] == right[count] {
            count += 1
        }
        return count
    }

    private static func commonSuffixCount(
        _ left: [Character],
        _ right: [Character],
        excludingPrefix prefix: Int
    ) -> Int {
        let limit = min(left.count, right.count) - prefix
        var count = 0
        while count < limit,
              left[left.count - count - 1] == right[right.count - count - 1] {
            count += 1
        }
        return count
    }
}

private extension Character {
    var isCJKForDiff: Bool {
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
