import AppKit
import Carbon
import ZDraftCore

/// These scopes overlap in the main editor, so shared bindings are checked together.
enum ShortcutAction: String, CaseIterable, Identifiable {
    case polish, translate, toggleToDo, newMessage, quickSwitcher, nextMessage, previousMessage, resetWindow

    var id: String { rawValue }
    var title: String {
        switch self {
        case .polish: "Polish input"
        case .translate: "Translate input"
        case .toggleToDo: "Toggle To Do"
        case .newMessage: "New message"
        case .quickSwitcher: "Quick switcher"
        case .nextMessage: "Next message"
        case .previousMessage: "Previous message"
        case .resetWindow: "Reset window"
        }
    }
    var keyPath: WritableKeyPath<AppConfiguration, KeyboardShortcutConfiguration> {
        switch self {
        case .polish: \.polishInputShortcut
        case .translate: \.translateShortcut
        case .toggleToDo: \.toggleToDoShortcut
        case .newMessage: \.newDraftShortcut
        case .quickSwitcher: \.quickSwitcherShortcut
        case .nextMessage: \.nextDraftShortcut
        case .previousMessage: \.previousDraftShortcut
        case .resetWindow: \.resetWindowShortcut
        }
    }
    func defaultShortcut(in environment: ApplicationEnvironment) -> KeyboardShortcutConfiguration {
        switch self {
        case .resetWindow: environment.defaultResetWindowShortcut
        default: AppConfiguration.default[keyPath: keyPath]
        }
    }
}

@MainActor
enum ShortcutValidation {
    static func issues(in candidate: AppConfiguration, systemShortcuts: [KeyboardShortcutConfiguration]) -> [ShortcutAction: String] {
        var result: [ShortcutAction: String] = [:]
        for action in ShortcutAction.allCases {
            let shortcut = candidate[keyPath: action.keyPath]
            guard shortcut.isAssigned else { continue }
            if let other = ShortcutAction.allCases.first(where: {
                $0 != action && candidate[keyPath: $0.keyPath].isAssigned && candidate[keyPath: $0.keyPath] == shortcut
            }) {
                result[action] = "Used by \(other.title) — not saved"
            } else if !shortcut.isValidCommandShortcut {
                result[action] = "Include Control, Option, or Command"
            } else if shortcut.isReservedApplicationShortcut {
                result[action] = "Reserved for standard editing or an app command"
            } else if systemShortcuts.contains(shortcut) {
                result[action] = "Used by an enabled system shortcut"
            }
        }
        return result
    }

    static func enabledSystemShortcuts() -> [KeyboardShortcutConfiguration] {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
              let dictionaries = array?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return dictionaries.compactMap { dictionary in
            guard (dictionary[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                  let key = dictionary[kHISymbolicHotKeyCode as String] as? NSNumber,
                  let modifiers = dictionary[kHISymbolicHotKeyModifiers as String] as? NSNumber else { return nil }
            let carbon = modifiers.uint32Value
            var flags: UInt = 0
            if carbon & UInt32(controlKey) != 0 { flags |= KeyboardShortcutConfiguration.controlModifierFlag }
            if carbon & UInt32(optionKey) != 0 { flags |= KeyboardShortcutConfiguration.optionModifierFlag }
            if carbon & UInt32(shiftKey) != 0 { flags |= KeyboardShortcutConfiguration.shiftModifierFlag }
            if carbon & UInt32(cmdKey) != 0 { flags |= KeyboardShortcutConfiguration.commandModifierFlag }
            return KeyboardShortcutConfiguration(keyCode: key.uint16Value, modifierFlags: flags)
        }
    }
}
