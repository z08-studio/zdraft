import AppKit
import ZDraftCore
import SwiftUI

struct KeyboardShortcutRecorder: NSViewRepresentable {
    @Binding var shortcut: KeyboardShortcutConfiguration
    var allowsInlineKeys = false
    var recordingRequested = false
    var onRecordingChange: (Bool) -> Void = { _ in }
    var accessibilityLabel = "Keyboard shortcut"
    var accessibilityHelp = "Click, then press a keyboard shortcut with at least one modifier key"

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> ShortcutRecorderField {
        let field = ShortcutRecorderField()
        field.isEditable = false
        field.isSelectable = false
        field.isBezeled = false
        field.drawsBackground = true
        field.alignment = .center
        field.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        field.placeholderString = "Click and press shortcut"
        field.focusRingType = .none
        field.allowsInlineKeys = allowsInlineKeys
        field.configureAccessibility(label: accessibilityLabel, help: accessibilityHelp)
        field.onRecordingChange = { context.coordinator.parent.onRecordingChange($0) }
        field.onShortcutChange = { shortcut in
            context.coordinator.parent.shortcut = shortcut
        }
        field.updateShortcut(displayString: shortcut.displayString, accessibilityValue: shortcut.accessibilityDescription, isValid: !shortcut.isAssigned || (allowsInlineKeys ? InlineShortcutConfiguration.allows(shortcut) : shortcut.isValidCommandShortcut))
        return field
    }

    func updateNSView(_ nsView: ShortcutRecorderField, context: Context) {
        context.coordinator.parent = self
        nsView.allowsInlineKeys = allowsInlineKeys
        nsView.configureAccessibility(label: accessibilityLabel, help: accessibilityHelp)
        nsView.updateShortcut(displayString: shortcut.displayString, accessibilityValue: shortcut.accessibilityDescription, isValid: !shortcut.isAssigned || (allowsInlineKeys ? InlineShortcutConfiguration.allows(shortcut) : shortcut.isValidCommandShortcut))
        if recordingRequested != nsView.isRecording {
            if recordingRequested { nsView.startRecording() }
            else { nsView.cancelRecording() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ShortcutRecorderField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 146, height: max(28, proposal.height ?? 28))
    }

    final class Coordinator {
        var parent: KeyboardShortcutRecorder

        init(_ parent: KeyboardShortcutRecorder) {
            self.parent = parent
        }
    }
}

final class ShortcutRecorderField: NSTextField {
    private enum VisualState {
        case idle
        case focused
        case recording
        case invalid
    }

    private static let recordingPrompt = "Press shortcut…"
    var allowsInlineKeys = false
    var onRecordingChange: (Bool) -> Void = { _ in }
    var isRecording: Bool { visualState == .recording }
    var onShortcutChange: ((KeyboardShortcutConfiguration) -> Void)?
    private var recordedDisplayString = ""
    private var recordedAccessibilityValue = "Not assigned"
    private var shortcutIsValid = true
    private var visualState: VisualState = .idle
    private var baseAccessibilityLabel = ""
    private var baseAccessibilityHelp = ""
    private var lastAccessibilityLabel = ""

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 146, height: 28) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureAppearance()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureAppearance()
    }

    func configureAccessibility(label: String, help: String) {
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        baseAccessibilityLabel = label
        baseAccessibilityHelp = help
        synchronizeAccessibilityDescription()
    }

    func updateShortcut(displayString: String, accessibilityValue: String = "", isValid: Bool) {
        recordedDisplayString = displayString
        recordedAccessibilityValue = accessibilityValue.isEmpty ? displayString : accessibilityValue
        shortcutIsValid = isValid

        if visualState != .recording {
            stringValue = displayString
            visualState = isValid
                ? (window?.firstResponder === self ? .focused : .idle)
                : .invalid
        }

        applyVisualStyle()
        synchronizeAccessibilityDescription()
    }

    override func becomeFirstResponder() -> Bool {
        let didBecomeFirstResponder = super.becomeFirstResponder()
        if didBecomeFirstResponder {
            visualState = .focused
            applyVisualStyle()
            synchronizeAccessibilityDescription()
        }
        return didBecomeFirstResponder
    }

    override func resignFirstResponder() -> Bool {
        let didResignFirstResponder = super.resignFirstResponder()
        if didResignFirstResponder {
            if visualState == .recording { cancelRecording() }
            visualState = shortcutIsValid ? .idle : .invalid
            applyVisualStyle()
            synchronizeAccessibilityDescription()
        }
        return didResignFirstResponder
    }

    override func mouseDown(with event: NSEvent) { startRecording() }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 48, flags.isEmpty || flags == .shift {
            cancelRecording()
            if flags == .shift { window?.selectPreviousKeyView(self) }
            else { window?.selectNextKeyView(self) }
            return
        }
        if !isRecording {
            if flags.isEmpty, [UInt16(36), 49].contains(event.keyCode) { startRecording() }
            else { super.keyDown(with: event) }
            return
        }
        if event.keyCode == 53, flags.isEmpty { cancelRecording(); return }
        captureShortcut(KeyboardShortcutConfiguration(keyCode: event.keyCode, modifierFlags: flags.rawValue))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    func captureShortcut(_ shortcut: KeyboardShortcutConfiguration) {
        guard isRecording else { return }
        recordedDisplayString = shortcut.displayString
        recordedAccessibilityValue = shortcut.accessibilityDescription
        stringValue = shortcut.displayString
        shortcutIsValid = allowsInlineKeys ? InlineShortcutConfiguration.allows(shortcut) : shortcut.isValidCommandShortcut
        visualState = shortcutIsValid ? .focused : .invalid
        onRecordingChange(false)
        onShortcutChange?(shortcut)
        applyVisualStyle()
        synchronizeAccessibilityDescription()
    }

    func startRecording() {
        guard let window, window.makeFirstResponder(self) else { return }
        beginRecording()
    }

    func cancelRecording() {
        let wasRecording = isRecording
        stringValue = recordedDisplayString
        visualState = window?.firstResponder === self ? .focused : .idle
        if wasRecording { onRecordingChange(false) }
        applyVisualStyle()
        synchronizeAccessibilityDescription()
    }

    override func accessibilityPerformPress() -> Bool {
        guard window != nil else { return false }
        startRecording()
        return isRecording
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyVisualStyle()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()

        let notificationCenter = NotificationCenter.default
        notificationCenter.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        notificationCenter.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)

        if let window {
            notificationCenter.addObserver(
                self,
                selector: #selector(windowKeyStatusDidChange(_:)),
                name: NSWindow.didBecomeKeyNotification,
                object: window
            )
            notificationCenter.addObserver(
                self,
                selector: #selector(windowKeyStatusDidChange(_:)),
                name: NSWindow.didResignKeyNotification,
                object: window
            )
        }

        applyVisualStyle()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func configureAppearance() {
        cell = CenteredShortcutRecorderCell(textCell: "")
        wantsLayer = true
        layer?.cornerRadius = ZDraftTheme.Radius.compact
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        applyVisualStyle()
    }

    private func beginRecording() {
        visualState = .recording
        onRecordingChange(true)
        stringValue = Self.recordingPrompt
        applyVisualStyle()
        synchronizeAccessibilityDescription()
    }

    @objc private func windowKeyStatusDidChange(_ notification: Notification) {
        if window?.isKeyWindow != true { cancelRecording() }
        applyVisualStyle()
    }

    private func applyVisualStyle() {
        let palette = ZDraftTheme.Palette.self
        let backgroundColor: NSColor
        let borderColor: NSColor
        let foregroundColor: NSColor
        let borderWidth: CGFloat
        let activeVisualState: VisualState

        if window?.isKeyWindow == true {
            activeVisualState = visualState
        } else {
            switch visualState {
            case .focused, .recording:
                activeVisualState = .idle
            case .idle, .invalid:
                activeVisualState = visualState
            }
        }

        switch activeVisualState {
        case .idle:
            backgroundColor = palette.appKitSurface
            borderColor = palette.appKitBorder
            foregroundColor = palette.appKitTextPrimary
            borderWidth = ZDraftTheme.Stroke.regular
        case .focused:
            backgroundColor = palette.appKitSurface
            borderColor = palette.appKitAccent
            foregroundColor = palette.appKitTextPrimary
            borderWidth = ZDraftTheme.Stroke.focus
        case .recording:
            backgroundColor = palette.appKitAccent.withAlphaComponent(0.10)
            borderColor = palette.appKitAccent
            foregroundColor = palette.appKitAccent
            borderWidth = ZDraftTheme.Stroke.focus
        case .invalid:
            backgroundColor = palette.appKitDanger.withAlphaComponent(0.09)
            borderColor = palette.appKitDanger
            foregroundColor = palette.appKitDanger
            borderWidth = window?.isKeyWindow == true && window?.firstResponder === self
                ? ZDraftTheme.Stroke.focus
                : ZDraftTheme.Stroke.regular
        }

        self.backgroundColor = backgroundColor
        textColor = foregroundColor
        // CALayer retains a concrete CGColor, so resolve the adaptive border for the active appearance.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = borderColor.cgColor
        }
        layer?.borderWidth = borderWidth
    }

    private func synchronizeAccessibilityDescription() {
        let stateDescription: String
        switch visualState {
        case .recording:
            stateDescription = "Recording. Press a shortcut, or Escape to cancel."
        case .invalid:
            stateDescription = "Invalid shortcut. Choose a different key combination."
        case .idle, .focused:
            stateDescription = recordedDisplayString.isEmpty
                ? "No shortcut configured."
                : "Current shortcut: \(recordedAccessibilityValue). Press Return or Space to record."
        }

        let accessibilityLabel = "\(baseAccessibilityLabel). \(stateDescription)"
        setAccessibilityLabel(accessibilityLabel)
        setAccessibilityHelp(baseAccessibilityHelp)

        guard accessibilityLabel != lastAccessibilityLabel else { return }
        lastAccessibilityLabel = accessibilityLabel
        guard window != nil else { return }
        NSAccessibility.post(element: self, notification: .titleChanged)
    }
}

private final class CenteredShortcutRecorderCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var content = super.drawingRect(forBounds: rect)
        let textHeight = min(cellSize(forBounds: rect).height, content.height)
        content.origin.y += (content.height - textHeight) / 2
        content.size.height = textHeight
        return content
    }
}
