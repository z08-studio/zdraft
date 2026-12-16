import CoreGraphics
import Foundation

public enum CompletionInputSurface: String, Codable, Equatable, Sendable {
    case writing
    case searchField
    case codeEditor
}

public struct CompletionSurfaceMetadata: Equatable, Sendable {
    public var bundleIdentifier: String
    public var role: String
    public var subrole: String?
    public var identifier: String?
    public var title: String?
    public var description: String?
    public var placeholder: String?
    public var roleDescription: String?
    public var frameSize: CGSize?

    public init(
        bundleIdentifier: String,
        role: String,
        subrole: String? = nil,
        identifier: String? = nil,
        title: String? = nil,
        description: String? = nil,
        placeholder: String? = nil,
        roleDescription: String? = nil,
        frameSize: CGSize? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.role = role
        self.subrole = subrole
        self.identifier = identifier
        self.title = title
        self.description = description
        self.placeholder = placeholder
        self.roleDescription = roleDescription
        self.frameSize = frameSize
    }
}

/// Classifies the focused control before its value is read. Search fields and source-code
/// editors stay outside completion and writing-memory capture, while chat/prompt inputs inside
/// developer tools remain eligible.
public enum CompletionSurfaceClassifier {
    public static func classify(_ metadata: CompletionSurfaceMetadata) -> CompletionInputSurface {
        let subrole = normalize(metadata.subrole)
        let identifier = normalize(metadata.identifier)
        let title = normalize(metadata.title)
        let description = normalize(metadata.description)
        let placeholder = normalize(metadata.placeholder)
        let roleDescription = normalize(metadata.roleDescription)
        let descriptors = [identifier, title, description, placeholder, roleDescription]
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        if subrole == "axsearchfield"
            || roleDescription.contains("search field")
            || hasSearchIntent(in: [identifier, title, placeholder, description]) {
            return .searchField
        }

        let hasWritingMarker = writingMarkers.contains { descriptors.contains($0) }
        let hasStrongCodeMarker = strongCodeMarkers.contains { descriptors.contains($0) }
        if hasStrongCodeMarker, !hasWritingMarker {
            return .codeEditor
        }

        let normalizedBundleIdentifier = metadata.bundleIdentifier.lowercased()
        let isKnownCodeApplication = codeApplicationBundlePrefixes.contains {
            normalizedBundleIdentifier.hasPrefix($0)
        }
        if isKnownCodeApplication,
           metadata.role == "AXTextArea",
           metadata.frameSize?.height ?? 0 >= 140,
           !hasWritingMarker {
            return .codeEditor
        }

        return .writing
    }

    private static let strongCodeMarkers = [
        "source editor", "source code", "code editor", "editor content",
        "monaco editor", "codemirror", "ace editor", "textmate editor"
    ]

    private static let writingMarkers = [
        "chat input", "message input", "comment input", "prompt input",
        "ask ai", "ask copilot", "ask codex", "conversation input", "reply"
    ]

    private static let codeApplicationBundlePrefixes = [
        "com.apple.dt.xcode",
        "com.microsoft.vscode",
        "com.microsoft.vscodeinsiders",
        "com.vscodium",
        "com.todesktop.230313mzl4w4u92",
        "com.exafunction.windsurf",
        "dev.zed.zed",
        "com.jetbrains.",
        "com.sublimetext.",
        "com.panic.nova",
        "com.barebones.bbedit",
        "com.macromates.textmate",
        "org.vim.macvim"
    ]

    private static func hasSearchIntent(in values: [String]) -> Bool {
        values.contains { value in
            let words = value.split { !$0.isLetter && !$0.isNumber }
            guard let first = words.first else { return false }
            return first == "search" || first == "find" || first == "filter"
        }
    }

    private static func normalize(_ value: String?) -> String {
        value?
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: nil
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
    }
}

public enum CompletionRequestDecision: Equatable, Sendable {
    case request
    case insufficientContext
    case searchField
    case codeEditor
    case likelyMisspelledTrailingWord
}

public enum CompletionRequestPolicy {
    public static func decision(
        surface: CompletionInputSurface,
        prefix: String,
        hasLikelyMisspelledTrailingWord: Bool
    ) -> CompletionRequestDecision {
        switch surface {
        case .searchField:
            return .searchField
        case .codeEditor:
            return .codeEditor
        case .writing:
            break
        }
        guard prefix.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 else {
            return .insufficientContext
        }
        return hasLikelyMisspelledTrailingWord ? .likelyMisspelledTrailingWord : .request
    }
}

public enum CompletionTypingHeuristics {
    public static func canContinueLatinToken(_ token: String) -> Bool {
        (2...24).contains(token.count)
            && token.allSatisfy(\.isASCIICompletionLetter)
            && !token.dropFirst().contains(where: \.isUppercase)
            && !token.allSatisfy(\.isUppercase)
    }

    /// Dictionary expansions distinguish unfinished input from both complete words and
    /// misspellings. Exact matches retain their word boundary, even if longer words exist.
    public static func hasUnfinishedLatinToken(
        _ token: String,
        dictionaryCompletions: [String]
    ) -> Bool {
        guard canContinueLatinToken(token) else { return false }
        let normalized = token.lowercased()
        let words = dictionaryCompletions.map { $0.lowercased() }
        guard !words.contains(normalized) else { return false }
        return words.contains {
            $0.count > normalized.count && $0.hasPrefix(normalized)
                && $0.allSatisfy(\.isASCIICompletionLetter)
        }
    }

    public static func trailingLatinToken(in prefix: String) -> String? {
        guard let last = prefix.last, isLatinWordCharacter(last) else { return nil }
        var start = prefix.index(before: prefix.endIndex)
        while start > prefix.startIndex {
            let previous = prefix.index(before: start)
            guard isLatinWordCharacter(prefix[previous]) else { break }
            start = previous
        }
        let token = String(prefix[start...])
            .trimmingCharacters(in: CharacterSet(charactersIn: "-'’"))
        return token.isEmpty ? nil : token
    }

    public static func shouldCheckSpelling(of token: String) -> Bool {
        let letters = token.filter(\.isLetter)
        guard (3...24).contains(letters.count),
              token.unicodeScalars.allSatisfy({ scalar in
                  (scalar.value < 128 && (CharacterSet.letters.contains(scalar)
                      || scalar.value == 0x27 || scalar.value == 0x2D))
                      || scalar.value == 0x2019
              }),
              !letters.dropFirst().contains(where: \.isUppercase),
              !letters.allSatisfy(\.isUppercase) else {
            return false
        }
        return true
    }

    private static func isLatinWordCharacter(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { scalar in
            (scalar.value < 128 && (CharacterSet.letters.contains(scalar)
                || scalar.value == 0x27 || scalar.value == 0x2D))
                || scalar.value == 0x2019
        }
    }
}
