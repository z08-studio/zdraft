import Foundation
#if os(macOS)
import Carbon
#endif

public struct KeyboardShortcutConfiguration: Codable, Equatable, Sendable {
    public static let shiftModifierFlag: UInt = 1 << 17
    public static let controlModifierFlag: UInt = 1 << 18
    public static let optionModifierFlag: UInt = 1 << 19
    public static let commandModifierFlag: UInt = 1 << 20

    public static let aKeyCode: UInt16 = 0
    public static let dKeyCode: UInt16 = 2
    public static let cKeyCode: UInt16 = 8
    public static let pKeyCode: UInt16 = 35
    public static let tKeyCode: UInt16 = 17
    public static let kKeyCode: UInt16 = 40
    public static let zeroKeyCode: UInt16 = 29
    public static let returnKeyCode: UInt16 = 36
    public static let tabKeyCode: UInt16 = 48
    public static let spaceKeyCode: UInt16 = 49
    public static let leftArrowKeyCode: UInt16 = 123
    public static let rightArrowKeyCode: UInt16 = 124

    public static let unassigned = KeyboardShortcutConfiguration(keyCode: nil, modifierFlags: 0)

    public static let defaultResetWindowShortcut = KeyboardShortcutConfiguration(
        keyCode: zeroKeyCode,
        modifierFlags: commandModifierFlag | optionModifierFlag
    )

    public static let defaultTranslateShortcut = KeyboardShortcutConfiguration(
        keyCode: tKeyCode,
        modifierFlags: commandModifierFlag
    )

    static let legacyDefaultTranslateShortcut = KeyboardShortcutConfiguration(
        keyCode: tKeyCode,
        modifierFlags: controlModifierFlag
    )

    public static let fallbackTranslateShortcut = KeyboardShortcutConfiguration(
        keyCode: tKeyCode,
        modifierFlags: controlModifierFlag | shiftModifierFlag
    )

    public static let defaultPolishInputShortcut = KeyboardShortcutConfiguration(
        keyCode: pKeyCode,
        modifierFlags: commandModifierFlag
    )

    public static let fallbackPolishInputShortcut = KeyboardShortcutConfiguration(
        keyCode: pKeyCode,
        modifierFlags: commandModifierFlag | optionModifierFlag
    )

    public static let defaultNewDraftShortcut = KeyboardShortcutConfiguration(
        keyCode: 45, modifierFlags: commandModifierFlag
    )

    public static let defaultQuickSwitcherShortcut = KeyboardShortcutConfiguration(
        keyCode: kKeyCode, modifierFlags: commandModifierFlag
    )

    public static let defaultToggleToDoShortcut = KeyboardShortcutConfiguration(
        keyCode: dKeyCode, modifierFlags: commandModifierFlag
    )

    public static let findShortcut = KeyboardShortcutConfiguration(
        keyCode: 3, modifierFlags: commandModifierFlag
    )

    public var isReservedTextEditingShortcut: Bool {
        self == Self.findShortcut
            || modifierFlags == Self.commandModifierFlag && [0, 6, 7, 8, 9, 12, 51].contains(keyCode)
            || modifierFlags == Self.commandModifierFlag | Self.shiftModifierFlag && keyCode == 6
    }

    /// Window and app switching remain owned by macOS and the standard menus.
    public var isReservedWindowShortcut: Bool {
        modifierFlags == Self.commandModifierFlag && [13, 46, 48, 50].contains(keyCode)
            || modifierFlags == Self.commandModifierFlag | Self.shiftModifierFlag && [48, 50].contains(keyCode)
    }

    /// Custom writing commands must not replace standard editing or window commands.
    public var isReservedApplicationShortcut: Bool {
        isReservedTextEditingShortcut || isReservedWindowShortcut || isReservedZoomShortcut
            || modifierFlags == Self.commandModifierFlag && [4, 43].contains(keyCode)
            || modifierFlags == Self.commandModifierFlag | Self.optionModifierFlag && keyCode == 4
    }

    /// Content zoom owns plus/equal, minus, and zero, including keypad equivalents.
    public var isReservedZoomShortcut: Bool {
        modifierFlags == Self.commandModifierFlag && [24, 27, 29, 69, 78, 81, 82].contains(keyCode)
            || modifierFlags == Self.commandModifierFlag | Self.shiftModifierFlag && [24, 69, 81].contains(keyCode)
    }

    public static let defaultNextDraftShortcut = KeyboardShortcutConfiguration(
        keyCode: tabKeyCode,
        modifierFlags: controlModifierFlag
    )

    public static let fallbackNextDraftShortcut = KeyboardShortcutConfiguration(
        keyCode: rightArrowKeyCode,
        modifierFlags: controlModifierFlag | optionModifierFlag
    )

    public static let defaultPreviousDraftShortcut = KeyboardShortcutConfiguration(
        keyCode: tabKeyCode,
        modifierFlags: controlModifierFlag | shiftModifierFlag
    )

    public static let fallbackPreviousDraftShortcut = KeyboardShortcutConfiguration(
        keyCode: leftArrowKeyCode,
        modifierFlags: controlModifierFlag | optionModifierFlag
    )

    static let legacyDefaultPolishInputShortcuts = [
        KeyboardShortcutConfiguration(
            keyCode: pKeyCode,
            modifierFlags: controlModifierFlag
        ),
        KeyboardShortcutConfiguration(
            keyCode: pKeyCode,
            modifierFlags: commandModifierFlag | shiftModifierFlag
        ),
    ]

    public var keyCode: UInt16?
    public var modifierFlags: UInt

    public init(keyCode: UInt16?, modifierFlags: UInt) {
        self.keyCode = keyCode
        self.modifierFlags = modifierFlags & Self.supportedModifierMask
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedKeyCode = try container.decodeIfPresent(UInt16.self, forKey: .keyCode)
        let decodedModifierFlags = try container.decodeIfPresent(UInt.self, forKey: .modifierFlags) ?? 0
        self.init(keyCode: decodedKeyCode, modifierFlags: decodedModifierFlags)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(keyCode, forKey: .keyCode)
        try container.encode(modifierFlags, forKey: .modifierFlags)
    }

    public var isValid: Bool {
        keyCode != nil && modifierFlags & Self.supportedModifierMask != 0
    }

    public var isAssigned: Bool { keyCode != nil }

    /// Ordinary Shift-modified typing must remain available in text fields.
    public var isValidCommandShortcut: Bool {
        isValid && modifierFlags & (Self.controlModifierFlag | Self.optionModifierFlag | Self.commandModifierFlag) != 0
    }

    public func conflicts(with other: KeyboardShortcutConfiguration) -> Bool {
        isValid && other.isValid && self == other
    }

    private enum CodingKeys: String, CodingKey {
        case keyCode
        case modifierFlags
    }

    public var displayString: String {
        guard let keyCode else { return "Not assigned" }

        let modifierDisplay = Self.modifierDisplayString(modifierFlags)
        let keyDisplay = Self.keyDisplayString(for: keyCode)
        guard !modifierDisplay.isEmpty else { return keyDisplay }
        return modifierDisplay + keyDisplay
    }

    public var menuKeyEquivalent: String? {
        guard isValid, let keyCode else { return nil }
        return Self.layoutCharacter(for: keyCode)?.lowercased() ?? Self.menuKeyEquivalentNames[keyCode]
    }

    public var menuModifierFlags: UInt? {
        guard isValid, menuKeyEquivalent != nil else { return nil }
        return modifierFlags
    }

    public static let supportedModifierMask = shiftModifierFlag
        | controlModifierFlag
        | optionModifierFlag
        | commandModifierFlag

    private static func modifierDisplayString(_ flags: UInt) -> String {
        var display = ""
        if flags & controlModifierFlag != 0 { display += "⌃" }
        if flags & optionModifierFlag != 0 { display += "⌥" }
        if flags & shiftModifierFlag != 0 { display += "⇧" }
        if flags & commandModifierFlag != 0 { display += "⌘" }
        return display
    }

    private static func keyDisplayString(for keyCode: UInt16) -> String {
        layoutCharacter(for: keyCode)?.uppercased() ?? keyDisplayNames[keyCode] ?? "Key \(keyCode)"
    }

    public var accessibilityDescription: String {
        guard let keyCode else { return "Not assigned" }
        var names: [String] = []
        if modifierFlags & Self.controlModifierFlag != 0 { names.append("Control") }
        if modifierFlags & Self.optionModifierFlag != 0 { names.append("Option") }
        if modifierFlags & Self.shiftModifierFlag != 0 { names.append("Shift") }
        if modifierFlags & Self.commandModifierFlag != 0 { names.append("Command") }
        let arrows: [UInt16: String] = [123: "Left arrow", 124: "Right arrow", 125: "Down arrow", 126: "Up arrow"]
        names.append(arrows[keyCode] ?? Self.keyDisplayString(for: keyCode))
        return names.joined(separator: " + ")
    }

    private static func layoutCharacter(for keyCode: UInt16) -> String? {
        // Named control keys stay readable; printable keys follow the active keyboard layout.
        guard keyCode < 51, ![36, 48, 49].contains(keyCode) else { return nil }
        #if os(macOS)
        guard Thread.isMainThread,
              let copiedSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource() else { return nil }
        let source = copiedSource.takeRetainedValue()
        guard let rawData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(rawData).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKey: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0,
                                    UInt32(LMGetKbdType()), OptionBits(1 << kUCKeyTranslateNoDeadKeysBit),
                                    &deadKey, characters.count, &length, &characters)
        guard status == noErr, length > 0 else { return nil }
        let result = String(utf16CodeUnits: characters, count: length)
        return result.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } ? result : nil
        #else
        return nil
        #endif
    }

    private static let keyDisplayNames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2",
        20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8",
        29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "Return", 37: "L",
        38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M",
        47: ".", 48: "Tab", 49: "Space", 50: "`", 51: "Delete", 53: "Esc", 65: ".", 67: "*",
        69: "+", 71: "Clear", 75: "/", 76: "Enter", 78: "-", 81: "=", 82: "0", 83: "1", 84: "2",
        85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9", 96: "F5", 97: "F6",
        98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11", 105: "F13", 107: "F14",
        109: "F10", 111: "F12", 113: "F15", 114: "Help", 115: "Home", 116: "Page Up",
        117: "Forward Delete", 118: "F4", 119: "End", 120: "F2", 121: "Page Down", 122: "F1",
        123: "←", 124: "→", 125: "↓", 126: "↑"
    ]

    private static let menuKeyEquivalentNames: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v",
        11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t", 18: "1", 19: "2",
        20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8",
        29: "0", 30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p", 36: "\r", 37: "l",
        38: "j", 39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "n", 46: "m",
        47: ".", 48: "\t", 49: " ", 50: "`", 51: "\u{8}", 53: "\u{1b}", 65: ".", 67: "*",
        69: "+", 71: "\u{3}", 75: "/", 76: "\r", 78: "-", 81: "=", 82: "0", 83: "1", 84: "2",
        85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9",
        96: functionKeyEquivalent(0xF708), 97: functionKeyEquivalent(0xF709),
        98: functionKeyEquivalent(0xF70A), 99: functionKeyEquivalent(0xF706),
        100: functionKeyEquivalent(0xF70B), 101: functionKeyEquivalent(0xF70C),
        103: functionKeyEquivalent(0xF70E), 105: functionKeyEquivalent(0xF710),
        107: functionKeyEquivalent(0xF711), 109: functionKeyEquivalent(0xF70D),
        111: functionKeyEquivalent(0xF70F), 113: functionKeyEquivalent(0xF712),
        114: functionKeyEquivalent(0xF746), 115: functionKeyEquivalent(0xF729),
        116: functionKeyEquivalent(0xF72C), 117: functionKeyEquivalent(0xF728),
        118: functionKeyEquivalent(0xF707), 119: functionKeyEquivalent(0xF72B),
        120: functionKeyEquivalent(0xF705), 121: functionKeyEquivalent(0xF72D),
        122: functionKeyEquivalent(0xF704), 123: functionKeyEquivalent(0xF702),
        124: functionKeyEquivalent(0xF703), 125: functionKeyEquivalent(0xF701),
        126: functionKeyEquivalent(0xF700)
    ]

    private static func functionKeyEquivalent(_ scalar: UInt32) -> String {
        String(UnicodeScalar(scalar)!)
    }
}
