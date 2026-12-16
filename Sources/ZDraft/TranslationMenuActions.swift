import AppKit
import ZDraftCore

@MainActor
final class TranslationMenuActions: NSObject, NSMenuItemValidation {
    private let canTranslate: () -> Bool
    private let translateHandler: () -> Void

    init(
        canTranslate: @escaping () -> Bool,
        translateHandler: @escaping () -> Void
    ) {
        self.canTranslate = canTranslate
        self.translateHandler = translateHandler
    }

    func makeTranslateMenuItem(shortcut: KeyboardShortcutConfiguration) -> NSMenuItem {
        let item = NSMenuItem(title: "Translate", action: #selector(translate), keyEquivalent: "")
        item.target = self
        apply(shortcut, to: item)
        return item
    }

    func apply(_ shortcut: KeyboardShortcutConfiguration, to item: NSMenuItem) {
        item.keyEquivalent = shortcut.menuKeyEquivalent ?? ""
        item.keyEquivalentModifierMask = shortcut.menuModifierFlags
            .map(NSEvent.ModifierFlags.init(rawValue:)) ?? []
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(translate) {
            return canTranslate()
        }
        return true
    }

    @objc func translate() {
        guard canTranslate() else { return }
        translateHandler()
    }
}
