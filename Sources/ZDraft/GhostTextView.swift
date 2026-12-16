import AppKit
import ZDraftCore

class GhostTextView: NSTextView {
    private let textUndoManager = UndoManager()
    override var undoManager: UndoManager? { textUndoManager }
    var suggestion = "" { didSet { if oldValue != suggestion { needsDisplay = true } } }
    var suggestionSnapshot: TextInputSnapshot?
    var shortcuts = InlineShortcutConfiguration.default
    var onStateChange: ((GhostTextView) -> Void)?
    var onDismiss: (() -> Bool)?
    var onAccept: ((String, String, TextInputSnapshot) -> Void)?
    private var cachedGhostLayout: (key: GhostTextLayoutKey, layout: GhostTextLayout)?

    var snapshot: TextInputSnapshot {
        TextInputSnapshot(bundleIdentifier: ApplicationEnvironment.current.bundleIdentifier,
                          applicationName: ApplicationEnvironment.productName, text: string, selection: selectedRange())
    }

    // The source and translation share a scroll view. Reserve preview space in the
    // source section so wrapped ghost text cannot overlap the translation below it.
    var ghostTextExtraHeight: CGFloat {
        guard !suggestion.isEmpty, snapshot == suggestionSnapshot, snapshot.suffix.isEmpty,
              selectedRange().length == 0, !hasMarkedText(), isEditable,
              window?.isKeyWindow == true, window?.firstResponder === self,
              let layoutManager, let font else { return 0 }
        return 2 * layoutManager.defaultLineHeight(for: font)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(focusChanged), name: name, object: window)
            }
        }
    }

    @objc private func focusChanged() {
        onStateChange?(self)
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.focusChanged()
        }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.focusChanged()
        }
        return result
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        suggestion = ""
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onStateChange?(self)
    }

    override func unmarkText() {
        super.unmarkText()
        onStateChange?(self)
    }

    private func ghostLayout() -> (GhostTextLayout, CGPoint)? {
        guard !suggestion.isEmpty, !hasMarkedText(), isEditable,
              window?.isKeyWindow == true, window?.firstResponder === self,
              snapshot == suggestionSnapshot, selectedRange().length == 0,
              InlinePresentation.hasRoomAfterCursor(suffix: snapshot.suffix),
              let window, let font = typingAttributes[.font] as? NSFont ?? font else { return nil }
        let screenCaret = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
        let caret = convert(window.convertFromScreen(screenCaret), from: nil)
        let left = textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 5)
        let right = bounds.width - left
        guard caret.height > 0, caret.minY >= visibleRect.minY,
              caret.maxY <= visibleRect.maxY, caret.minX >= left, caret.minX < right - 4 else { return nil }
        let height = min(visibleRect.maxY - caret.minY, snapshot.suffix.isEmpty ? caret.height * 3 : caret.height)
        let color = GhostTextAppearance.color(foreground: typingAttributes[.foregroundColor] as? NSColor ?? textColor,
                                              background: drawsBackground ? backgroundColor : nil)
        let baseline = (typingAttributes[.baselineOffset] as? NSNumber).map { CGFloat(truncating: $0) } ?? 0
        let key = GhostTextLayoutKey(text: suggestion, font: font, color: color,
                                    size: CGSize(width: right - left, height: height),
                                    firstLineIndent: caret.minX - left, lineHeight: caret.height,
                                    baselineOffset: baseline)
        let layout: GhostTextLayout
        if let cachedGhostLayout, cachedGhostLayout.key == key {
            layout = cachedGhostLayout.layout
        } else {
            layout = GhostTextLayout(text: suggestion, font: font, color: color, size: key.size,
                                     firstLineIndent: key.firstLineIndent, lineHeight: caret.height,
                                     baselineOffset: baseline)
            cachedGhostLayout = (key, layout)
        }
        guard !InlineSuggestion.firstAcceptableSegment(
            in: suggestion, visiblePrefix: layout.visibleText
        ).isEmpty else { return nil }
        return (layout, CGPoint(x: left, y: caret.minY))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let (layout, origin) = ghostLayout() { layout.draw(at: origin) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleSuggestionKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if handleSuggestionKey(event) { return }
        if !canTypeThrough(event) { suggestion = "" }
        super.keyDown(with: event)
        onStateChange?(self)
    }

    private func canTypeThrough(_ event: NSEvent) -> Bool {
        guard !suggestion.isEmpty, suggestionSnapshot == snapshot,
              let characters = event.characters, !characters.isEmpty else { return false }
        let blockedModifiers: NSEvent.ModifierFlags = [.command, .control, .function]
        guard event.modifierFlags.intersection(blockedModifiers).isEmpty,
              !characters.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            return false
        }
        return suggestion.hasPrefix(characters)
    }

    private func handleSuggestionKey(_ event: NSEvent) -> Bool {
        if shortcuts.action(keyCode: event.keyCode, modifierFlags: event.modifierFlags.rawValue) == .dismiss,
           !hasMarkedText(), isEditable, window?.firstResponder === self, onDismiss?() == true {
            suggestion = ""
            return true
        }
        if let action = shortcuts.action(keyCode: event.keyCode, modifierFlags: event.modifierFlags.rawValue),
           let (layout, _) = ghostLayout(), !layout.visibleText.isEmpty {
            if action == .dismiss {
                suggestion = ""
                _ = onDismiss?()
                return true
            }
            let accepted = InlineSuggestion.firstAcceptableSegment(in: suggestion, visiblePrefix: layout.visibleText)
            guard !accepted.isEmpty else { return false }
            let before = snapshot
            let remaining = String(suggestion.dropFirst(accepted.count))
            // NSTextView insertion participates in native undo, selection, and text-change notifications.
            breakUndoCoalescing()
            insertText(accepted, replacementRange: selectedRange())
            breakUndoCoalescing()
            onAccept?(accepted, remaining, before)
            return true
        }
        return false
    }

    deinit { NotificationCenter.default.removeObserver(self) }
}
