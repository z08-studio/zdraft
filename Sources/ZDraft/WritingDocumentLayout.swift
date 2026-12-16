import AppKit

enum WritingEditorMode: Equatable {
    case source
    case translation
}

/// Each text view keeps its own native undo manager; only its scroll container changes.
@MainActor
final class WritingDocumentLayout: NSView {
    static let paperInset: CGFloat = 12
    // The two-pane breakpoint is measured at the window, before the paper margins.
    static let minimumTwoColumnWidth: CGFloat = 900 - 2 * paperInset

    let sections: DraftDocumentSections
    let sourcePane: WritingTextPane
    let translationPane: WritingTextPane
    private let sourceLabel = NSTextField(labelWithString: "Source")
    private let translationBackground = NSBox()
    private let divider = NSBox()
    private var mode: WritingEditorMode = .source
    private var showsSecondaryPane = true
    private var hasLaidOut = false

    override var isFlipped: Bool { true }

    init(sections: DraftDocumentSections) {
        self.sections = sections
        sourcePane = WritingTextPane(editor: sections.sourceEditor)
        translationPane = WritingTextPane(editor: sections.translationEditor)
        super.init(frame: .zero)
        translationBackground.boxType = .custom
        translationBackground.borderWidth = 0
        translationBackground.titlePosition = .noTitle
        translationBackground.isTransparent = false
        addSubview(translationBackground)
        for pane in [sourcePane, translationPane] { addSubview(pane) }
        sourceLabel.font = .systemFont(ofSize: 12, weight: .medium)
        addSubview(sourceLabel)
        addSubview(sections.translationControls)
        divider.boxType = .custom
        divider.borderWidth = 0
        divider.isTransparent = false
        addSubview(divider)
        sourcePane.savedOrigin = sections.writingScrollPositions["source"] ?? .zero
        translationPane.savedOrigin = sections.writingScrollPositions["translation"] ?? .zero
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(mode: WritingEditorMode, showsSecondaryPane: Bool) {
        self.mode = mode
        self.showsSecondaryPane = showsSecondaryPane
        sourceLabel.textColor = ZDraftTheme.Palette.appKitTextSecondary
        // AppKit resolves this dynamic color when the window's effective appearance changes.
        translationBackground.fillColor = ZDraftTheme.Palette.appKitSurfaceSubtle
        divider.fillColor = ZDraftTheme.Palette.appKitBorder
        needsLayout = true
    }

    func savePositions() {
        guard hasLaidOut else { return }
        sections.writingScrollPositions = [
            "source": sourcePane.readingPosition,
            "translation": translationPane.readingPosition,
        ]
    }

    override func layout() {
        super.layout()
        guard sections.owner?.writingLayout === self, bounds.width > 0, bounds.height > 0 else { return }
        // AppKit can clear firstResponder as soon as its ancestor is hidden.
        let focusedEditor = window?.firstResponder as? DocumentSectionTextView
        let comparing = mode == .translation
        let twoColumns = comparing && bounds.width >= Self.minimumTwoColumnWidth
        let columnWidth = twoColumns ? (bounds.width - 1) / 2 : bounds.width
        let headerHeight = comparing
            ? max(44, sections.translationControls.naturalHeight(for: max(1, columnWidth - 28)) + 20) : 0
        let body = NSRect(x: 0, y: headerHeight, width: columnWidth,
                          height: max(0, bounds.height - headerHeight))
        let sourceVisible = mode == .source || twoColumns || !showsSecondaryPane
        let translationVisible = mode == .translation && (twoColumns || showsSecondaryPane)

        sourcePane.isHidden = !sourceVisible
        translationPane.isHidden = !translationVisible
        translationBackground.isHidden = !translationVisible
        sourceLabel.isHidden = !sourceVisible || !comparing
        sections.translationControls.isHidden = !translationVisible
        sections.sourceEditor.isHidden = false
        sections.translationEditor.isHidden = false
        divider.isHidden = !twoColumns
        divider.frame = NSRect(x: columnWidth, y: 0, width: 1, height: bounds.height)

        if sourceVisible {
            sourcePane.topPadding = comparing ? 12 : 60
            sourcePane.frame = body
            sourceLabel.frame = NSRect(x: 27, y: 14, width: max(0, columnWidth - 54), height: 20)
            sourcePane.layoutPage()
        }
        if translationVisible {
            let x = twoColumns ? columnWidth + 1 : 0
            translationBackground.frame = NSRect(x: x, y: 0, width: columnWidth, height: bounds.height)
            translationPane.frame = body.offsetBy(dx: x, dy: 0)
            sections.translationControls.frame = NSRect(x: x + 14, y: 10,
                width: max(1, columnWidth - 28), height: headerHeight - 20)
            _ = sections.translationControls.arrange(width: max(1, columnWidth - 28))
            translationPane.layoutPage()
        }
        if let focused = focusedEditor,
           [sections.sourceEditor, sections.translationEditor].contains(where: { $0 === focused }),
           focused.isHiddenOrHasHiddenAncestor {
            let visibleEditor = sourceVisible ? sections.sourceEditor : sections.translationEditor
            _ = visibleEditor.keepingReadingPosition { window?.makeFirstResponder(visibleEditor) }
        }
        hasLaidOut = true
    }
}

@MainActor
final class WritingTextPane: NSView {
    private final class Page: NSView { override var isFlipped: Bool { true } }
    let scrollView = NSScrollView()
    let editor: DocumentSectionTextView
    private let page = Page()
    var topPadding: CGFloat = 12
    var savedOrigin = NSPoint.zero
    private var hasLaidOut = false
    var readingPosition: NSPoint { hasLaidOut ? scrollView.contentView.bounds.origin : savedOrigin }
    override var isFlipped: Bool { true }

    init(editor: DocumentSectionTextView) {
        self.editor = editor
        super.init(frame: .zero)
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.horizontalScrollElasticity = .none
        scrollView.findBarPosition = .aboveContent
        scrollView.documentView = page
        page.addSubview(editor)
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        layoutPage()
    }

    func layoutPage() {
        guard editor.superview === page, bounds.width > 0, bounds.height > 0 else { return }
        let oldOrigin = readingPosition
        scrollView.frame = bounds
        scrollView.tile()
        let viewport = scrollView.contentSize
        // NSTextView includes both container insets and line padding in its frame width.
        let horizontalInset = editor.textContainerInset.width + (editor.textContainer?.lineFragmentPadding ?? 0)
        let width = max(1, min(680 + 2 * horizontalInset, viewport.width - 30))
        let height = editor.contentHeight(for: width)
        editor.frame = NSRect(x: max(15, (viewport.width - width) / 2), y: topPadding, width: width, height: height)
        page.frame = NSRect(x: 0, y: 0, width: viewport.width,
                            height: max(viewport.height, topPadding + height + 44))
        let origin = NSPoint(x: 0, y: min(max(0, oldOrigin.y), max(0, page.bounds.height - viewport.height)))
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        hasLaidOut = true
    }
}
