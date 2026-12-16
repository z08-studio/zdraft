import Foundation

public enum InlineSuggestionAction: CaseIterable, Sendable {
    case acceptWord, dismiss
}

/// These are conditional editor keys, not global hotkeys. Bare typing keys remain reserved for typing.
public struct InlineShortcutConfiguration: Codable, Equatable, Sendable {
    public var acceptWord: KeyboardShortcutConfiguration
    public var dismiss: KeyboardShortcutConfiguration

    public init(
        acceptWord: KeyboardShortcutConfiguration = .init(keyCode: 48, modifierFlags: 0),
        dismiss: KeyboardShortcutConfiguration = .init(keyCode: 53, modifierFlags: 0)
    ) {
        self.acceptWord = acceptWord
        self.dismiss = dismiss
    }

    public static let `default` = InlineShortcutConfiguration()
    public var shortcuts: [KeyboardShortcutConfiguration] { [acceptWord, dismiss] }

    public static func allows(_ shortcut: KeyboardShortcutConfiguration) -> Bool {
        guard let code = shortcut.keyCode else { return true }
        if shortcut.modifierFlags == 0 { return [48, 53, 123, 124].contains(code) }
        let command = KeyboardShortcutConfiguration.commandModifierFlag
        if shortcut.modifierFlags == command || shortcut.modifierFlags == command | KeyboardShortcutConfiguration.shiftModifierFlag,
           [0, 6, 7, 8, 9, 12, 13, 43].contains(code) { return false }
        // Shift + a letter is ordinary typing; do not intercept it as a completion command.
        return shortcut.modifierFlags != KeyboardShortcutConfiguration.shiftModifierFlag
            || [48, 53, 123, 124].contains(code)
    }

    public func isValid(avoiding reserved: [KeyboardShortcutConfiguration] = []) -> Bool {
        shortcuts.allSatisfy(Self.allows)
            && shortcuts.enumerated().allSatisfy { index, shortcut in
                !shortcut.isAssigned || !shortcuts.dropFirst(index + 1).contains(shortcut)
            }
            && !shortcuts.contains { $0.isAssigned && reserved.contains($0) }
    }

    public func action(keyCode: UInt16, modifierFlags: UInt) -> InlineSuggestionAction? {
        guard isValid() else { return nil }
        let key = KeyboardShortcutConfiguration(keyCode: keyCode, modifierFlags: modifierFlags)
        if key == acceptWord { return .acceptWord }
        if key == dismiss { return .dismiss }
        return nil
    }
}
