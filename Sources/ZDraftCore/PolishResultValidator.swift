import Foundation

public enum PolishResultValidationError: LocalizedError, Equatable {
    case requestMismatch
    case emptyPolishedText

    public var errorDescription: String? {
        switch self {
        case .requestMismatch: "This result belongs to a different draft. Your original is unchanged."
        case .emptyPolishedText: "Polish returned no text. Your original is unchanged."
        }
    }
}

public enum PolishResultValidator {
    public static func validate(_ result: PolishResult, for request: PolishRequest) throws -> PolishResult {
        guard result.requestID == request.requestID else { throw PolishResultValidationError.requestMismatch }
        guard !result.polishedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PolishResultValidationError.emptyPolishedText
        }
        // Text comparisons cannot distinguish useful rewriting from changed meaning.
        // Completion and request identity are checked before applying; the stream client
        // rejects actual truncation, while optional content cues remain visible afterward.
        return result
    }

    /// Optional review cues never block copying or adopting a completed result. They are not
    /// semantic validation: removing an explicitly corrected URL can legitimately trigger a cue.
    public static func reviewWarning(original: String, polished: String) -> String? {
        if MarkdownCodeFences.scan(polished).hasUnclosedFence {
            return "Code block formatting may be incomplete. Check the result before using it."
        }
        let literals = SourceAnalyzer.protectedSpans(in: original).compactMap(reviewLiteral)
        if Set(literals).contains(where: { !$0.isEmpty && !polished.contains($0) }) {
            return "Code, links, paths, or placeholders changed. Check these details before using the result."
        }
        if original.count >= 80, polished.count < original.count / 5 {
            return "Much shorter than the original. Check that all important details are still here."
        }
        if polished.count > max(original.count * 4, original.count + 500) {
            return "Much longer than the original. Check for details you did not provide."
        }
        return nil
    }

    private static func reviewLiteral(_ span: ProtectedSpan) -> String? {
        let text = span.anchor.exactText
        switch span.kind {
        case .inlineCode:
            // Removing Markdown decoration alone is not a content change.
            return String(text.dropFirst().dropLast())
        case .codeBlock:
            var lines = text.components(separatedBy: "\n")
            lines.removeFirst()
            if !MarkdownCodeFences.scan(text).hasUnclosedFence, !lines.isEmpty { lines.removeLast() }
            return lines.joined(separator: "\n")
        case .url, .filePath, .placeholder:
            return text
        case .command, .identifier:
            // The source analyzer also labels ordinary Markdown quotes as commands.
            // Do not turn that broad classification into warnings about prose rewrites.
            return nil
        }
    }
}

enum MarkdownCodeFences {
    static func scan(_ text: String) -> (ranges: [Range<String.Index>], hasUnclosedFence: Bool) {
        var ranges: [Range<String.Index>] = []
        var opening: (start: String.Index, marker: Character, length: Int)?
        var cursor = text.startIndex
        while cursor < text.endIndex {
            let end = text[cursor...].firstIndex(of: "\n") ?? text.endIndex
            let line = text[cursor..<end]
            let indentation = line.prefix(while: { $0 == " " }).count
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if indentation <= 3, let marker = trimmed.first, marker == "`" || marker == "~" {
                let count = trimmed.prefix(while: { $0 == marker }).count
                if let current = opening {
                    if marker == current.marker, count >= current.length,
                       trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty {
                        ranges.append(current.start..<end)
                        opening = nil
                    }
                } else if count >= 3 {
                    opening = (cursor, marker, count)
                }
            }
            cursor = end == text.endIndex ? end : text.index(after: end)
        }
        if let opening { ranges.append(opening.start..<text.endIndex) }
        return (ranges, opening != nil)
    }
}
