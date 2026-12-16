import AppKit
import ZDraftCore

/// Translation settings and actions shared by the inline result and the writing window.
@MainActor
final class TranslationDocumentControls: NSView {
    let sectionLabel = NSTextField(labelWithString: "Translation")
    let languageButton: NSButton = TranslationHoverButton(title: "English")
    let previousCandidateButton: NSButton = TranslationHoverButton(title: "")
    let candidatePositionLabel = NSTextField(labelWithString: "")
    let nextCandidateButton: NSButton = TranslationHoverButton(title: "")
    let statusButton: NSButton = TranslationHoverButton(title: "", usesAccentTint: true)
    let copyButton: NSButton = TranslationHoverButton(title: "")
    let collapseButton: NSButton = TranslationHoverButton(title: "")
    let statusLabel = NSTextField(wrappingLabelWithString: "")
    let progressIndicator = NSProgressIndicator()
    // The retained controls move between the session and writing window.
    var usesWritingLayout = false {
        didSet {
            guard usesWritingLayout != oldValue else { return }
            updateLayoutPresentation()
            updateStatus()
            if bounds.width > 0 { _ = arrange(width: bounds.width) }
            enclosingScrollView?.needsLayout = true
        }
    }

    private weak var viewModel: EditorViewModel?
    private var lastCopyFeedbackTrigger: Int?
    private var copyFeedbackTask: Task<Void, Never>?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        sectionLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        sectionLabel.textColor = ZDraftTheme.Palette.appKitTextPrimary

        for button in [
            languageButton,
            previousCandidateButton,
            nextCandidateButton,
            statusButton,
            copyButton,
            collapseButton,
        ] {
            button.isBordered = false
            button.bezelStyle = .inline
            button.font = .systemFont(ofSize: 12)
            button.contentTintColor = ZDraftTheme.Palette.appKitTextSecondary
            button.symbolConfiguration = .init(pointSize: 12, weight: .medium)
            button.target = self
        }
        let menuChevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        languageButton.symbolConfiguration = .init(pointSize: 8, weight: .semibold)
        languageButton.image = menuChevron
        languageButton.imagePosition = .imageTrailing
        languageButton.action = #selector(showLanguageMenu)
        languageButton.setAccessibilityRole(.popUpButton)
        previousCandidateButton.image = NSImage(
            systemSymbolName: "chevron.left",
            accessibilityDescription: nil
        )
        previousCandidateButton.action = #selector(selectPreviousCandidate)
        previousCandidateButton.toolTip = "Previous translation"
        previousCandidateButton.setAccessibilityLabel("Previous translation")
        nextCandidateButton.image = NSImage(
            systemSymbolName: "chevron.right",
            accessibilityDescription: nil
        )
        nextCandidateButton.action = #selector(selectNextCandidate)
        nextCandidateButton.toolTip = "Next translation"
        nextCandidateButton.setAccessibilityLabel("Next translation")
        candidatePositionLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        candidatePositionLabel.alignment = .center
        candidatePositionLabel.textColor = ZDraftTheme.Palette.appKitTextSecondary
        copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copyButton.imagePosition = .imageOnly
        copyButton.action = #selector(copyTranslation)
        copyButton.toolTip = "Copy translation"
        copyButton.setAccessibilityLabel("Copy translation")
        collapseButton.image = NSImage(systemSymbolName: "chevron.up", accessibilityDescription: nil)
        collapseButton.imagePosition = .imageOnly
        collapseButton.action = #selector(collapseTranslation)
        collapseButton.toolTip = "Collapse translation"
        collapseButton.setAccessibilityLabel("Collapse translation")
        statusButton.action = #selector(performPrimaryAction)
        statusButton.contentTintColor = ZDraftTheme.Palette.appKitAccent
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = ZDraftTheme.Palette.appKitTextSecondary
        statusLabel.maximumNumberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail
        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isDisplayedWhenStopped = false

        for view in [
            sectionLabel,
            languageButton,
            previousCandidateButton,
            candidatePositionLabel,
            nextCandidateButton,
            statusButton,
            copyButton,
            collapseButton,
            statusLabel,
            progressIndicator,
        ] {
            addSubview(view)
        }
        setAccessibilityLabel("Translation controls")
        applyTheme()
        updateStatus()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(viewModel: EditorViewModel) {
        self.viewModel = viewModel
        applyTheme()
        copyButton.isEnabled = viewModel.isTranslationVisible && !viewModel.outputText.isEmpty
        languageButton.isEnabled = viewModel.isTranslationVisible && !viewModel.isLoading
        previousCandidateButton.isEnabled = viewModel.canSelectPreviousTranslationVersion
            && !viewModel.isLoading
        nextCandidateButton.isEnabled = viewModel.canSelectNextTranslationVersion
            && !viewModel.isLoading
        collapseButton.isEnabled = viewModel.isTranslationVisible
        if let previous = lastCopyFeedbackTrigger, previous != viewModel.copyFeedbackTrigger {
            showCopyFeedback()
        }
        lastCopyFeedbackTrigger = viewModel.copyFeedbackTrigger
        updateStatus()
        if bounds.width > 0 { _ = arrange(width: bounds.width) }
    }

    func applyTheme() {
        candidatePositionLabel.textColor = ZDraftTheme.Palette.appKitTextSecondary
        let metadataFont = NSFont.systemFont(ofSize: 12)
        languageButton.font = metadataFont
        for button in [
            languageButton,
            previousCandidateButton,
            nextCandidateButton,
            copyButton,
            collapseButton,
            statusButton,
        ] {
            (button as? TranslationHoverButton)?.refreshAppearance()
        }
        needsDisplay = true
    }

    private func updateLayoutPresentation() {
        collapseButton.image = NSImage(
            systemSymbolName: usesWritingLayout ? "xmark" : "chevron.up",
            accessibilityDescription: nil
        )
        let collapseDescription = usesWritingLayout ? "Close translation" : "Collapse translation"
        collapseButton.toolTip = collapseDescription
        collapseButton.setAccessibilityLabel(collapseDescription)
    }

    private func updateStatus() {
        let isLoading = viewModel?.isLoading == true
        let error = viewModel?.errorMessage
        let isStale = viewModel?.isOutputStale == true
        let language = viewModel?.selectedTargetLanguage ?? .default
        let candidateCount = viewModel?.translationVersions.count ?? 0
        let selectedVersionIndex = viewModel?.selectedTranslationVersionIndex ?? 0

        languageButton.title = language.displayName
        languageButton.toolTip = "Target language: \(language.displayName). Choose a language to start a new translation."
        languageButton.setAccessibilityLabel("Translation target language")
        languageButton.setAccessibilityValue(language.displayName)

        statusLabel.stringValue = isLoading ? loadingStatus
            : error ?? viewModel?.translationNotice ?? (isStale ? "Draft or language changed · Translation needs updating" : "")
        statusLabel.toolTip = error
        statusLabel.textColor = error != nil && !isLoading
            ? ZDraftTheme.Palette.appKitDanger : ZDraftTheme.Palette.appKitTextSecondary
        statusLabel.isHidden = statusLabel.stringValue.isEmpty
        let actionTitle: String
        let actionDescription: String
        if isLoading {
            actionTitle = "Cancel"
            actionDescription = "Cancel translation"
        } else if error != nil {
            actionTitle = "Retry"
            actionDescription = "Retry translation"
        } else if isStale {
            actionTitle = "Update"
            actionDescription = "Update translation"
        } else if viewModel?.outputText.isEmpty != false {
            actionTitle = "Translate"
            actionDescription = "Translate to \(language.displayName)"
        } else {
            actionTitle = "Try another"
            actionDescription = "Try another \(language.displayName) translation"
        }
        statusButton.title = actionTitle
        statusButton.toolTip = actionDescription
        statusButton.setAccessibilityLabel(actionDescription)
        statusButton.isHidden = false
        statusButton.isEnabled = isLoading || hasSource
        candidatePositionLabel.stringValue = candidatePositionText
        if candidateCount > 1 {
            candidatePositionLabel.toolTip = nil
            candidatePositionLabel.setAccessibilityLabel(
                "Translation \(selectedVersionIndex + 1) of \(candidateCount)"
            )
        } else {
            candidatePositionLabel.toolTip = nil
            candidatePositionLabel.setAccessibilityLabel(nil)
        }
        let hidesCandidateNavigation = candidateCount < 2
        previousCandidateButton.isHidden = hidesCandidateNavigation
        candidatePositionLabel.isHidden = hidesCandidateNavigation
        nextCandidateButton.isHidden = hidesCandidateNavigation
        if isLoading { progressIndicator.startAnimation(nil) } else { progressIndicator.stopAnimation(nil) }
    }

    private var loadingStatus: String { "Translating…" }

    private struct Layout {
        var frames: [NSView: NSRect] = [:]
        var height: CGFloat = 24
    }

    func naturalHeight(for width: CGFloat) -> CGFloat { measuredLayout(width: width).height }

    /// Measurement is side-effect free: SwiftUI probes zero and very large widths
    /// before choosing a size, which must never reposition the live controls.
    private func measuredLayout(width: CGFloat) -> Layout {
        let rowHeight: CGFloat = 24
        let gap: CGFloat = 4
        let languageWidth = ceil(languageButton.intrinsicContentSize.width) + 6
        let titleWidth = ceil(sectionLabel.intrinsicContentSize.width)
        let iconWidth: CGFloat = 26
        let actionWidth = max(44, ceil(statusButton.intrinsicContentSize.width) + 8)
        let collapseX = width - iconWidth
        let copyX = collapseX - gap - iconWidth
        let actionX = copyX - gap - actionWidth
        let hasCandidates = !previousCandidateButton.isHidden
        let countWidth = max(30, ceil(candidatePositionLabel.intrinsicContentSize.width))
        let navigationWidth = hasCandidates ? 2 * rowHeight + countWidth + 8 : 0
        let pickerWidth = languageWidth
        let available = actionX - navigationWidth - 12
        let wraps = pickerWidth > available
        let showsTitle = !usesWritingLayout && titleWidth + 12 + pickerWidth <= (wraps ? width : available)
        let languageX = showsTitle ? titleWidth + 12 : 0
        let language = NSRect(x: languageX, y: 0, width: languageWidth, height: rowHeight)
        let actionY = wraps ? rowHeight + gap : 0

        var layout = Layout()
        layout.frames[languageButton] = language
        if showsTitle {
            layout.frames[sectionLabel] = NSRect(x: 0, y: 4, width: titleWidth, height: 16)
        }
        if hasCandidates {
            let x = wraps ? 0 : actionX - navigationWidth
            layout.frames[previousCandidateButton] = NSRect(x: x, y: actionY, width: rowHeight, height: rowHeight)
            layout.frames[candidatePositionLabel] = NSRect(x: x + rowHeight, y: actionY + 4, width: countWidth, height: 16)
            layout.frames[nextCandidateButton] = NSRect(x: x + rowHeight + countWidth, y: actionY, width: rowHeight, height: rowHeight)
        }
        layout.frames[statusButton] = NSRect(x: actionX, y: actionY, width: actionWidth, height: rowHeight)
        layout.frames[copyButton] = NSRect(x: copyX, y: actionY, width: iconWidth, height: rowHeight)
        layout.frames[collapseButton] = NSRect(x: collapseX, y: actionY, width: iconWidth, height: rowHeight)
        layout.height = actionY + rowHeight
        guard !statusLabel.isHidden else { return layout }
        let labelX: CGFloat = viewModel?.isLoading == true ? 22 : 0
        let labelWidth = max(1, width - labelX)
        let measuredHeight = (statusLabel.stringValue as NSString).boundingRect(
            with: NSSize(width: labelWidth, height: 32),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: statusLabel.font ?? NSFont.systemFont(ofSize: 11)]
        ).height
        let height = min(32, max(16, ceil(measuredHeight)))
        let statusY = layout.height + 4
        layout.frames[statusLabel] = NSRect(x: labelX, y: statusY, width: labelWidth, height: height)
        layout.frames[progressIndicator] = NSRect(x: 0, y: statusY, width: 16, height: 16)
        layout.height = statusY + height
        return layout
    }

    func arrange(width: CGFloat) -> CGFloat {
        let layout = measuredLayout(width: width)
        sectionLabel.isHidden = layout.frames[sectionLabel] == nil
        for (view, frame) in layout.frames { view.frame = frame }
        return layout.height
    }

    private var candidatePositionText: String {
        guard let viewModel, viewModel.translationVersions.count > 1 else { return "" }
        return "\(viewModel.selectedTranslationVersionIndex + 1) / \(viewModel.translationVersions.count)"
    }

    func makeLanguageMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for language in TranslationLanguage.allCases {
            let item = NSMenuItem(
                title: language.displayName,
                action: #selector(selectLanguageAndRegenerate(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = language.rawValue
            item.state = viewModel?.selectedTargetLanguage == language ? .on : .off
            item.isEnabled = viewModel?.isLoading != true
            menu.addItem(item)
        }
        return menu
    }

    private var hasSource: Bool {
        viewModel?.hasDraftContent == true
    }

    @objc private func copyTranslation() { viewModel?.copyOutput() }
    @objc private func performPrimaryAction() {
        if viewModel?.isLoading == true {
            viewModel?.cancelTranslationRequest()
        } else {
            viewModel?.translate()
        }
    }
    @objc private func collapseTranslation() { viewModel?.collapseTranslation() }
    @objc private func selectPreviousCandidate() { viewModel?.selectPreviousTranslationVersion() }
    @objc private func selectNextCandidate() { viewModel?.selectNextTranslationVersion() }
    @objc private func selectLanguageAndRegenerate(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let language = TranslationLanguage(rawValue: rawValue) else { return }
        viewModel?.selectTargetLanguage(language)
    }
    @objc private func showLanguageMenu() {
        makeLanguageMenu().popUp(
            positioning: nil,
            at: NSPoint(x: languageButton.frame.minX, y: 26),
            in: self
        )
    }

    private func showCopyFeedback() {
        copyButton.toolTip = "Copied"
        copyButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        (copyButton as? TranslationHoverButton)?.isShowingSuccessFeedback = true
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
            guard let self else { return }
            copyButton.toolTip = "Copy translation"
            copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
            (copyButton as? TranslationHoverButton)?.isShowingSuccessFeedback = false
        }
    }
}

@MainActor
private final class TranslationHoverButton: NSButton {
    let usesAccentTint: Bool
    var isShowingSuccessFeedback = false {
        didSet { refreshAppearance() }
    }
    private var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            refreshAppearance()
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(title: String, usesAccentTint: Bool = false) {
        self.usesAccentTint = usesAccentTint
        super.init(frame: .zero)
        self.title = title
        wantsLayer = true
        layer?.cornerRadius = 4
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool {
        didSet { refreshAppearance() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
    }

    func refreshAppearance() {
        if isShowingSuccessFeedback {
            contentTintColor = NSColor(ZDraftTheme.Palette.success)
            layer?.backgroundColor = NSColor(ZDraftTheme.Palette.success).withAlphaComponent(0.12).cgColor
        } else if isHovered && isEnabled {
            contentTintColor = usesAccentTint
                ? ZDraftTheme.Palette.appKitAccent
                : ZDraftTheme.Palette.appKitTextPrimary
            layer?.backgroundColor = ZDraftTheme.Palette.appKitSurfaceSubtle.cgColor
        } else {
            contentTintColor = usesAccentTint
                ? ZDraftTheme.Palette.appKitAccent
                : ZDraftTheme.Palette.appKitTextSecondary
            layer?.backgroundColor = NSColor.clear.cgColor
        }
        needsDisplay = true
    }
}
