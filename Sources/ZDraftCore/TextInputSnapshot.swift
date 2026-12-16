import Foundation

public struct TextInputSnapshot: Equatable, Sendable {
    public var bundleIdentifier: String
    public var applicationName: String
    public var text: String
    public var selection: NSRange

    public init(
        bundleIdentifier: String,
        applicationName: String,
        text: String,
        selection: NSRange
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.applicationName = applicationName
        self.text = text
        self.selection = selection
    }

    public var prefix: String {
        String((text as NSString).substring(to: selection.location))
    }

    public var suffix: String {
        String((text as NSString).substring(from: NSMaxRange(selection)))
    }

    public func stillMatches(text currentText: String, selection currentSelection: NSRange) -> Bool {
        text == currentText && selection == currentSelection
    }
}

public enum ExternalWritingDelta {
    public static func authoredText(initial: String, final: String) -> String? {
        guard initial != final else { return nil }
        let initialCharacters = Array(initial)
        let finalCharacters = Array(final)
        var prefixCount = 0
        while prefixCount < min(initialCharacters.count, finalCharacters.count),
              initialCharacters[prefixCount] == finalCharacters[prefixCount] {
            prefixCount += 1
        }
        var suffixCount = 0
        while suffixCount < min(initialCharacters.count - prefixCount, finalCharacters.count - prefixCount),
              initialCharacters[initialCharacters.count - 1 - suffixCount]
                == finalCharacters[finalCharacters.count - 1 - suffixCount] {
            suffixCount += 1
        }
        let end = finalCharacters.count - suffixCount
        guard prefixCount < end else { return nil }
        let text = String(finalCharacters[prefixCount..<end])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 12, text.contains(where: \.isLetter) else { return nil }
        return String(text.prefix(2_000))
    }
}
