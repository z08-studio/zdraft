import AppKit
import SwiftUI

/// Two independent text values in the active message, so translation never becomes source input.
struct DraftDocumentEditor: NSViewRepresentable {
    @ObservedObject var viewModel: EditorViewModel
    // Refresh TextKit in place when the user changes appearance or editor zoom.
    @ObservedObject private var appearance = ZDraftAppearance.shared
    @Binding var isSourceFocused: Bool
    let sourcePlaceholder: String
    let documentState: DraftDocumentState
    let scrollState: DraftSessionScrollState?
    let writingMode: WritingEditorMode?
    let showsSecondaryPane: Bool
    let isSuspended: Bool
    // A row can remain mounted briefly after selection changes. Its cached native
    // editor must stay bound to that row until SwiftUI finishes removing it.
    let boundDraftID: UUID?

    private var matchesSelectedDraft: Bool {
        boundDraftID == nil || boundDraftID == viewModel.selectedSourceDraftID
    }

    init(
        viewModel: EditorViewModel,
        isSourceFocused: Binding<Bool>,
        sourcePlaceholder: String,
        documentState: DraftDocumentState = DraftDocumentState(),
        scrollState: DraftSessionScrollState? = nil,
        writingMode: WritingEditorMode? = nil,
        showsSecondaryPane: Bool = true,
        isSuspended: Bool = false,
        draftID: UUID? = nil
    ) {
        self.viewModel = viewModel
        _isSourceFocused = isSourceFocused
        self.sourcePlaceholder = sourcePlaceholder
        self.documentState = documentState
        self.scrollState = scrollState
        self.writingMode = writingMode
        self.showsSecondaryPane = showsSecondaryPane
        self.isSuspended = isSuspended
        boundDraftID = draftID
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> DraftDocumentView {
        let documentView = DraftDocumentView()
        documentView.isSuspended = isSuspended || !matchesSelectedDraft
        context.coordinator.documentView = documentView
        documentView.scrollState = scrollState
        let draftID = boundDraftID ?? viewModel.selectedSourceDraftID
        if let draftID {
            documentView.sections = documentState.sections(for: draftID)
        }
        context.coordinator.draftID = draftID
        guard !documentView.isSuspended else {
            if !matchesSelectedDraft { context.coordinator.deactivateInlineInput() }
            return documentView
        }
        documentView.claimEditors(writingMode: writingMode)
        context.coordinator.configure(documentView.sections)
        guard draftID != nil else {
            documentView.sections.sourceEditor.isEditable = false
            return documentView
        }
        context.coordinator.installEditingHooks()
        return documentView
    }

    func updateNSView(_ documentView: DraftDocumentView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        documentView.isSuspended = isSuspended || !matchesSelectedDraft
        guard !documentView.isSuspended else {
            if !matchesSelectedDraft { coordinator.deactivateInlineInput() }
            return
        }
        let openIDs = Set(viewModel.sourceDrafts.map(\.id))
        documentState.retain(openIDs: openIDs)
        guard let selectedID = viewModel.selectedSourceDraftID else {
            coordinator.draftID = nil
            documentView.sections = DraftDocumentSections()
            documentView.sections.sourceEditor.isEditable = false
            documentView.wantsSourceFocus = false
            return
        }
        if documentView.sections.owner !== documentView || !coordinator.isAttached {
            documentView.claimEditors(writingMode: writingMode)
            coordinator.configure(documentView.sections)
        }
        if coordinator.draftID != selectedID {
            if let previousID = coordinator.draftID, openIDs.contains(previousID) {
                documentState.remember(
                    documentView.sections,
                    for: previousID
                )
            }
            documentView.sections = documentState.sections(for: selectedID)
            documentView.claimEditors(writingMode: writingMode)
            coordinator.configure(documentView.sections)
            coordinator.draftID = selectedID
        }
        // SwiftUI can reuse this native view when rapid empty/selected transitions coalesce.
        // Restore hooks cleared by the empty state even if makeNSView did not run again.
        coordinator.installEditingHooks()
        let sections = documentView.sections
        sections.applyTheme()
        let wasTranslationVisible = sections.showsTranslation
        sections.sourceEditor.setText(viewModel.inputText)
        sections.sourceEditor.showReview(viewModel)
        sections.sourceEditor.isEditable = true
        sections.sourceEditor.isSelectable = true
        sections.translationEditor.setText(viewModel.outputText)
        sections.sourceEditor.placeholder = sourcePlaceholder
        sections.translationEditor.placeholder = "Your \(viewModel.selectedTargetLanguage.displayName) translation will appear here"
        sections.showsTranslation = viewModel.isTranslationVisible
        sections.showsTranslationEditor = viewModel.isTranslationVisible && !viewModel.outputText.isEmpty
        // Keep the retained result selectable and copyable while regeneration runs,
        // but do not let in-flight completion silently overwrite a concurrent edit.
        sections.translationEditor.isEditable = sections.showsTranslationEditor && !viewModel.isLoading
        sections.translationEditor.isSelectable = sections.showsTranslationEditor
        sections.translationControls.update(viewModel: viewModel)
        documentView.configureWriting(
            mode: writingMode, showsSecondaryPane: showsSecondaryPane
        )
        documentView.wantsSourceFocus = coordinator.wantsSourceFocus
        documentView.invalidateContentSize()
        if writingMode == nil, !wasTranslationVisible, sections.showsTranslation {
            // Reveal the entry point once. Results arriving later must not interrupt
            // a reader who has since scrolled away or continued editing Source.
            documentView.revealTranslationAfterLayout = true
        }
        documentView.focusSourceIfRequested()
        coordinator.scheduleInlineStateUpdate()
    }

    static func dismantleNSView(_ documentView: DraftDocumentView, coordinator: Coordinator) {
        documentView.saveWritingPositions()
        coordinator.deactivateInlineInput()
        let openIDs = Set(coordinator.parent.viewModel.sourceDrafts.map(\.id))
        coordinator.parent.documentState.retain(openIDs: openIDs)
        guard let draftID = coordinator.draftID, openIDs.contains(draftID) else { return }
        coordinator.parent.documentState.remember(
            documentView.sections,
            for: draftID
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DraftDocumentView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        if writingMode != nil {
            return CGSize(width: width, height: proposal.height ?? 600)
        }
        if nsView.isSuspended || nsView.sections.owner !== nsView {
            return CGSize(width: width, height: nsView.retainedSessionHeight)
        }
        return CGSize(width: width, height: nsView.sections.naturalContentHeight(for: width))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: DraftDocumentEditor
        var draftID: UUID? {
            didSet { if oldValue != draftID { pendingSourceFocus = nil } }
        }
        weak var documentView: DraftDocumentView?
        private var inlineStateUpdateScheduled = false
        private(set) var isAttached = true
        private var pendingSourceFocus: (draftID: UUID, isFocused: Bool, revision: UUID)?

        var wantsSourceFocus: Bool {
            if parent.viewModel.polishReview != nil { return false }
            if parent.writingMode == nil, parent.viewModel.sessionRenameTarget != nil { return false }
            if let pendingSourceFocus, pendingSourceFocus.draftID == draftID {
                return pendingSourceFocus.isFocused
            }
            return parent.isSourceFocused
        }

        func installEditingHooks() {
            guard isAttached, let draftID, draftID == parent.viewModel.selectedSourceDraftID,
                  let documentView, documentView.sections.owner === documentView else { return }
            let source = documentView.sections.sourceEditor
            parent.viewModel.commitDraftEditing = { [weak self] in
                self?.commitEditing() ?? true
            }
            parent.viewModel.isSourceEditorReady = { [weak self] draftID in
                guard let self, self.isAttached, self.draftID == draftID,
                      self.parent.viewModel.selectedSourceDraftID == draftID,
                      let documentView = self.documentView, !documentView.isSuspended,
                      documentView.sections.owner === documentView else { return false }
                let source = documentView.sections.sourceEditor
                return source.window != nil && source.string == self.parent.viewModel.inputText
            }
            // Collapsing a Message releases this coordinator, but its cached text view
            // still owns the native undo history. Complete valid Polish work there too.
            parent.viewModel.applyPolishedText = { [weak source, weak viewModel = parent.viewModel] requestedID, original, replacement in
                guard requestedID == draftID else { return false }
                return Self.editCachedSource(source, draftID: draftID, viewModel: viewModel) {
                    $0.applyPolishedText(replacement, replacing: original)
                }
            }
            parent.viewModel.undoPolishedText = { [weak source, weak viewModel = parent.viewModel] requestedID, polished, original in
                guard requestedID == draftID else { return false }
                return Self.editCachedSource(source, draftID: draftID, viewModel: viewModel) {
                    $0.undoPolishedText(polished, restoring: original)
                }
            }
        }

        func configure(_ sections: DraftDocumentSections) {
            isAttached = true
            sections.sourceEditor.delegate = self
            sections.translationEditor.delegate = self
            sections.sourceEditor.onFocus = { [weak self] in self?.setSourceFocus(true) }
            sections.translationEditor.onFocus = { [weak self] in self?.setSourceFocus(false) }
            sections.sourceEditor.onStateChange = { [weak self] _ in self?.scheduleInlineStateUpdate() }
        }

        func commitEditing() -> Bool {
            guard isAttached, let draftID, let documentView, !documentView.isSuspended,
                  documentView.sections.owner === documentView,
                  draftID == parent.viewModel.selectedSourceDraftID else { return true }
            let sections = documentView.sections
            for editor in [sections.sourceEditor, sections.translationEditor] where editor.hasMarkedText() {
                editor.unmarkText()
                guard !editor.hasMarkedText() else { return false }
                // Ordinary edits already arrive through the delegate. Only flush composition here,
                // so a not-yet-rendered programmatic edit is never replaced by an older view value.
                if editor === sections.sourceEditor {
                    parent.viewModel.inputText = editor.string
                } else {
                    parent.viewModel.outputText = editor.string
                }
            }
            return true
        }

        private static func editCachedSource(
            _ source: DocumentSectionTextView?,
            draftID: UUID,
            viewModel: EditorViewModel?,
            edit: (DocumentSectionTextView) -> Bool
        ) -> Bool {
            guard let source, let viewModel,
                  viewModel.selectedSourceDraftID == draftID,
                  viewModel.sourceDrafts.contains(where: { $0.id == draftID }),
                  source.string == viewModel.inputText,
                  edit(source),
                  viewModel.selectedSourceDraftID == draftID else { return false }
            // A mounted editor publishes through its delegate. A collapsed editor has
            // no coordinator, so publish the same native transaction explicitly.
            if viewModel.inputText != source.string { viewModel.inputText = source.string }
            return true
        }

        init(_ parent: DraftDocumentEditor) { self.parent = parent }

        func undoManager(for view: NSTextView) -> UndoManager? { view.undoManager }

        func textViewDidChangeSelection(_ notification: Notification) {
            scheduleInlineStateUpdate()
        }

        func scheduleInlineStateUpdate() {
            guard isAttached, !inlineStateUpdateScheduled else { return }
            inlineStateUpdateScheduled = true
            // Selection and focus can change inside SwiftUI's update pass.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inlineStateUpdateScheduled = false
                self.updateInlineState()
            }
        }

        func updateInlineState() {
            guard isAttached, let draftID, draftID == parent.viewModel.selectedSourceDraftID,
                  let documentView, !documentView.isSuspended,
                  documentView.sections.owner === documentView else { return }
            let source = documentView.sections.sourceEditor
            guard source.delegate === self else { return }
            source.needsDisplay = true
            documentView.invalidateContentSize()
        }

        func deactivateInlineInput() {
            isAttached = false
            pendingSourceFocus = nil
        }

        func setSourceFocus(_ isFocused: Bool) {
            guard isAttached, let draftID else { return }
            let revision = UUID()
            pendingSourceFocus = (draftID, isFocused, revision)
            documentView?.wantsSourceFocus = wantsSourceFocus
            // Native focus changes before SwiftUI receives its binding update. Retain the
            // latest intent so an intervening refresh cannot pull focus back into Source.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isAttached, !self.parent.isSuspended,
                      self.documentView?.sections.sourceEditor.delegate === self,
                      self.parent.viewModel.selectedSourceDraftID == draftID,
                      self.pendingSourceFocus?.revision == revision else { return }
                self.pendingSourceFocus = nil
                if self.parent.isSourceFocused != isFocused {
                    self.parent.isSourceFocused = isFocused
                }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let draftID, draftID == parent.viewModel.selectedSourceDraftID,
                  let editor = notification.object as? NSTextView, let documentView,
                  documentView.sections.owner === documentView else { return }
            if editor === documentView.sections.sourceEditor {
                parent.viewModel.inputText = editor.string
                updateInlineState()
            } else if editor === documentView.sections.translationEditor {
                parent.viewModel.outputText = editor.string
            }
            documentView.invalidateContentSize()
            if let editor = editor as? DocumentSectionTextView, !editor.preservesReadingPosition {
                documentView.revealCaretAfterLayout = editor
            }
        }
    }
}

/// Retains each open message's native editor so selection changes preserve undo and IME state.
@MainActor
final class DraftDocumentState: ObservableObject {
    private var sessions: [UUID: DraftDocumentSections] = [:]

    func sections(for draftID: UUID) -> DraftDocumentSections {
        if let sections = sessions[draftID] { return sections }
        let sections = DraftDocumentSections()
        sessions[draftID] = sections
        return sections
    }

    func remember(
        _ sections: DraftDocumentSections,
        for draftID: UUID
    ) {
        sessions[draftID] = sections
    }

    func retain(openIDs: Set<UUID>) {
        sessions = sessions.filter { openIDs.contains($0.key) }
    }
}

/// A naturally sized native document. The session owns scrolling; this view
/// keeps TextKit, composition, selection, and the cached native undo stack intact.
@MainActor
final class DraftDocumentView: NSView {
    var sections = DraftDocumentSections() {
        didSet {
            guard oldValue !== sections else { return }
            guard !isSuspended else { return }
            if oldValue.superview === self { oldValue.removeFromSuperview() }
            addSubview(sections)
            sections.owner = self
            invalidateContentSize()
        }
    }
    var isSuspended = false
    private(set) var writingLayout: WritingDocumentLayout?
    private(set) var retainedSessionHeight = MessageEditorLayout.minimumBodyHeight
    weak var scrollState: DraftSessionScrollState?
    var wantsSourceFocus = false
    var revealTranslationAfterLayout = false
    private var lastIntrinsicSize: NSSize?
    weak var revealCaretAfterLayout: DocumentSectionTextView?
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        addSubview(sections)
        sections.owner = self
        clipsToBounds = true
        setAccessibilityLabel("Active message document")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        if writingLayout != nil { return NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
        if isSuspended || sections.owner !== self {
            return NSSize(width: NSView.noIntrinsicMetric, height: retainedSessionHeight)
        }
        return NSSize(width: NSView.noIntrinsicMetric,
                      height: sections.naturalContentHeight(for: max(1, bounds.width)))
    }

    func claimEditors(writingMode: WritingEditorMode?) {
        sections.owner?.saveWritingPositions()
        sections.owner = self
        if writingMode != nil {
            if writingLayout == nil {
                let layout = WritingDocumentLayout(sections: sections)
                writingLayout = layout
                addSubview(layout)
            }
            sections.removeFromSuperview()
        } else {
            addSubview(sections)
            sections.restoreSessionEditors()
        }
        for editor in [sections.sourceEditor, sections.translationEditor] {
            editor.usesWritingTypography = writingMode != nil
        }
        sections.translationControls.usesWritingLayout = writingMode != nil
        needsLayout = true
    }

    func configureWriting(mode: WritingEditorMode?, showsSecondaryPane: Bool) {
        guard let mode, let writingLayout else { return }
        writingLayout.configure(mode: mode, showsSecondaryPane: showsSecondaryPane)
    }

    func saveWritingPositions() {
        guard sections.owner === self else { return }
        writingLayout?.savePositions()
    }

    func invalidateContentSize() {
        guard !isSuspended, sections.owner === self else { return }
        if let writingLayout {
            writingLayout.needsLayout = true
            needsLayout = true
            return
        }
        guard bounds.width > 0 else { return }
        let size = NSSize(width: bounds.width, height: sections.naturalContentHeight(for: bounds.width))
        retainedSessionHeight = size.height
        guard lastIntrinsicSize != size else { return }
        lastIntrinsicSize = size
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard !isSuspended, sections.owner === self else { return }
        if let writingLayout {
            writingLayout.frame = bounds
            writingLayout.needsLayout = true
            writingLayout.layoutSubtreeIfNeeded()
        } else {
            sections.arrange(in: bounds.size)
            retainedSessionHeight = sections.frame.height
        }
        if revealTranslationAfterLayout, sections.showsTranslation {
            revealTranslationAfterLayout = false
            // Queue the intent on the sole scroll owner; it resolves only after
            // the hosting document has finished arranging all message rows.
            scrollState?.requestReveal(sections.translationControls.bounds,
                                       in: sections.translationControls)
        }
        if let editor = revealCaretAfterLayout {
            revealCaretAfterLayout = nil
            if window?.firstResponder === editor { editor.scrollRangeToVisible(editor.selectedRange()) }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusSourceIfRequested()
    }

    func focusSourceIfRequested() {
        guard !isSuspended, sections.owner === self,
              wantsSourceFocus, sections.sourceEditor.isEditable,
              !sections.sourceEditor.isHidden, !sections.sourceEditor.isHiddenOrHasHiddenAncestor,
              let window, sections.sourceEditor.window === window,
              window.firstResponder !== sections.sourceEditor else { return }
        _ = sections.sourceEditor.keepingReadingPosition {
            window.makeFirstResponder(sections.sourceEditor)
        }
    }
}

@MainActor
final class DraftDocumentSections: NSView {
    weak var owner: DraftDocumentView?
    var writingScrollPositions: [String: NSPoint] = [:]
    let sourceEditor = DocumentSectionTextView(label: "Message")
    let translationEditor = DocumentSectionTextView(label: "Translation")
    let translationControls = TranslationDocumentControls()
    var showsTranslation = false
    var showsTranslationEditor = false

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        translationEditor.textColor = ZDraftTheme.Palette.appKitTranslationText
        translationEditor.insertionPointColor = ZDraftTheme.Palette.appKitTranslationText
        addSubview(sourceEditor)
        addSubview(translationControls)
        addSubview(translationEditor)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func restoreSessionEditors() {
        for view in [sourceEditor, translationControls, translationEditor] {
            if view.superview !== self { addSubview(view) }
        }
        sourceEditor.isHidden = false
    }

    func applyTheme() {
        sourceEditor.applyTheme(textColor: ZDraftTheme.Palette.appKitTextPrimary)
        translationEditor.applyTheme(textColor: ZDraftTheme.Palette.appKitTranslationText)
        translationControls.applyTheme()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsTranslation, !translationControls.isHidden else { return }
        let controls = translationControls.frame
        let dividerY = controls.minY - MessageEditorLayout.translationSectionSpacing / 2
        ZDraftTheme.Palette.appKitBorder.setFill()
        NSRect(x: controls.minX, y: dividerY, width: controls.width, height: 1).fill()
    }

    func arrange(in viewport: NSSize) {
        guard viewport.width > 0 else { return }
        let width = viewport.width
        sourceEditor.frame = NSRect(x: 0, y: MessageEditorLayout.bodyVerticalInset, width: width,
                                    height: sourceEditor.contentHeight(for: width))
        translationControls.isHidden = !showsTranslation
        translationEditor.isHidden = !showsTranslationEditor
        var bottom = sourceEditor.frame.maxY
        if showsTranslation {
            let inset = MessageEditorLayout.textHorizontalInset
            let controlsWidth = max(1, width - 2 * inset)
            let controlsHeight = translationControls.arrange(width: controlsWidth)
            translationControls.frame = NSRect(x: inset, y: bottom + MessageEditorLayout.translationSectionSpacing,
                width: controlsWidth, height: controlsHeight)
            bottom = translationControls.frame.maxY
            if showsTranslationEditor {
                translationEditor.frame = NSRect(x: 0, y: bottom + MessageEditorLayout.translationTextSpacing, width: width,
                    height: translationEditor.contentHeight(for: width))
                bottom = translationEditor.frame.maxY
            }
        }
        setFrameSize(NSSize(width: width, height: ceil(bottom + MessageEditorLayout.bodyBottomInset)))
    }

    func naturalContentHeight(for viewportWidth: CGFloat) -> CGFloat {
        let width = max(1, viewportWidth)
        var height = MessageEditorLayout.bodyVerticalInset + sourceEditor.contentHeight(for: width)
            + MessageEditorLayout.bodyBottomInset
        if showsTranslation {
            height += MessageEditorLayout.translationSectionSpacing
                + translationControls.naturalHeight(for: max(1, width - 2 * MessageEditorLayout.textHorizontalInset))
            if showsTranslationEditor {
                height += MessageEditorLayout.translationTextSpacing + translationEditor.contentHeight(for: width)
            }
        }
        return ceil(height)
    }
}

@MainActor
final class DocumentSectionTextView: GhostTextView {
    private weak var reviewEditor: EditorViewModel?
    private var reviewRanges: [NSRange] = []

    func showReview(_ editor: EditorViewModel) {
        let review = editor.polishReview?.review
        reviewEditor = review == nil ? nil : editor
        let ranges = review?.items.map(\.range) ?? []
        guard ranges != reviewRanges, let layoutManager else { return }
        let bounds = NSRange(location: 0, length: (string as NSString).length)
        for range in reviewRanges {
            let intersection = NSIntersectionRange(range, bounds)
            guard intersection.length > 0 else { continue }
            layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: intersection)
            layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: intersection)
        }
        reviewRanges = []
        guard review?.source.text == string, !hasMarkedText() else { return }
        reviewRanges = ranges
        for range in ranges {
            layoutManager.addTemporaryAttributes([
                .underlineColor: NSColor.systemOrange,
                .underlineStyle: NSUnderlineStyle.single.union(.patternDash).rawValue
            ], forCharacterRange: range)
        }
    }

    override func keyDown(with event: NSEvent) {
        if let reviewEditor, let review = reviewEditor.polishReview, !hasMarkedText(),
           event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty {
            if event.keyCode == 53 { reviewEditor.cancelPolish(); return }
            if event.keyCode == 36 || event.keyCode == 76 {
                reviewEditor.confirmPolishReview(id: review.id)
                return
            }
        }
        super.keyDown(with: event)
    }

    var usesWritingTypography = false
    var onFocus: (() -> Void)?
    var placeholder = "" { didSet { needsDisplay = true } }
    private var bodyFont = MessageEditorLayout.bodyFont
    private var bodyParagraphStyle = MessageEditorLayout.bodyParagraphStyle
    private var pendingThemeTextColor: NSColor?
    private var isKeepingReadingPosition = false
    private var isUndoingPolish = false
    var preservesReadingPosition: Bool { isKeepingReadingPosition || isUndoingPolish }
    private var measuredHeight: (text: String, width: CGFloat, ghostHeight: CGFloat, height: CGFloat)?
    private let measurementStorage = NSTextStorage()
    private let measurementManager = NSLayoutManager()
    private let measurementContainer = NSTextContainer(size: .zero)
    private let placeholderStorage = NSTextStorage()
    private let placeholderLayoutManager = NSLayoutManager()
    private let placeholderContainer = NSTextContainer(size: .zero)

    override var ghostTextExtraHeight: CGFloat {
        guard super.ghostTextExtraHeight > 0 else { return 0 }
        // The document's paragraph spacing also applies to the inline preview. Reserve
        // its complete two extra lines so the translation cannot overlap the suggestion.
        return 2 * max(bodyParagraphStyle.minimumLineHeight,
                       layoutManager?.defaultLineHeight(for: bodyFont) ?? 0)
    }

    init(label: String) {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isRichText = false
        allowsUndo = true
        drawsBackground = false
        isHorizontallyResizable = false
        isVerticallyResizable = false
        textContainer?.lineFragmentPadding = 5
        textContainerInset = NSSize(width: MessageEditorLayout.textHorizontalInset - container.lineFragmentPadding, height: 0)
        textContainer?.widthTracksTextView = true
        font = bodyFont
        defaultParagraphStyle = bodyParagraphStyle
        textColor = ZDraftTheme.Palette.appKitTextPrimary
        insertionPointColor = ZDraftTheme.Palette.appKitTextPrimary
        resetTypingAttributes()
        measurementStorage.addLayoutManager(measurementManager)
        measurementManager.addTextContainer(measurementContainer)
        placeholderStorage.addLayoutManager(placeholderLayoutManager)
        placeholderLayoutManager.addTextContainer(placeholderContainer)
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyTheme(textColor: NSColor, forceTypography: Bool = false) {
        // Restyling a marked range can disturb an input method's attributes and candidate state.
        // Keep the existing typography until composition commits, then refresh in place.
        guard !hasMarkedText() else {
            pendingThemeTextColor = textColor
            return
        }
        pendingThemeTextColor = nil
        let newFont = MessageEditorLayout.font(forWriting: usesWritingTypography)
        let newParagraph = MessageEditorLayout.bodyParagraphStyle.mutableCopy() as! NSMutableParagraphStyle
        if usesWritingTypography {
            newParagraph.minimumLineHeight = ceil(NSLayoutManager().defaultLineHeight(for: newFont)) + MessageEditorLayout.writingLineSpacing
        }
        let typographyChanged = !bodyFont.isEqual(newFont) || !bodyParagraphStyle.isEqual(newParagraph)
        let selection = selectedRanges
        let recordsUndo = undoManager?.isUndoRegistrationEnabled == true
        if recordsUndo { undoManager?.disableUndoRegistration() }
        defer { if recordsUndo { undoManager?.enableUndoRegistration() } }
        keepingReadingPosition {
            self.textColor = textColor
            insertionPointColor = textColor
            if typographyChanged || forceTypography {
                bodyFont = newFont
                bodyParagraphStyle = newParagraph
                font = newFont
                defaultParagraphStyle = newParagraph
                textStorage?.addAttributes([.font: newFont, .paragraphStyle: newParagraph],
                    range: NSRange(location: 0, length: (string as NSString).length))
                measuredHeight = nil
                if selectedRanges != selection { selectedRanges = selection }
            }
            resetTypingAttributes()
        }
        needsDisplay = true
    }

    private func resetTypingAttributes() {
        typingAttributes = [
            .font: bodyFont,
            .paragraphStyle: bodyParagraphStyle,
            .foregroundColor: textColor ?? ZDraftTheme.Palette.appKitTextPrimary,
        ]
    }

    override func didChangeText() {
        if string.isEmpty, !hasMarkedText() { resetTypingAttributes() }
        if let pendingThemeTextColor, !hasMarkedText() { applyTheme(textColor: pendingThemeTextColor) }
        super.didChangeText()
    }

    override func unmarkText() {
        super.unmarkText()
        if let pendingThemeTextColor, !hasMarkedText() {
            applyTheme(textColor: pendingThemeTextColor)
            onStateChange?(self)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    func setText(_ text: String) {
        guard string != text, !hasMarkedText() else { return }
        let selection = selectedRange()
        keepingReadingPosition {
            resetTypingAttributes()
            string = text
            undoManager?.removeAllActions()
            setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
            resetTypingAttributes()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isSelectable else { return nil }
        return editingMenu(preserving: super.menu(for: event))
    }

    /// Keep AppKit's contextual lookup, spelling and Services items, with editing commands
    /// explicitly targeting this text view instead of whichever editor last had focus.
    func editingMenu(preserving systemMenu: NSMenu?) -> NSMenu {
        let menu = NSMenu()
        let undoTitle = undoManager.flatMap { $0.canUndo ? $0.undoMenuItemTitle : nil } ?? "Undo"
        let redoTitle = undoManager.flatMap { $0.canRedo ? $0.redoMenuItemTitle : nil } ?? "Redo"
        addEditingItem(undoTitle, action: #selector(undoText(_:)), to: menu)
        addEditingItem(redoTitle, action: #selector(redoText(_:)), to: menu)
        menu.addItem(.separator())
        addEditingItem("Cut", action: #selector(NSText.cut(_:)), to: menu)
        addEditingItem("Copy", action: #selector(NSText.copy(_:)), to: menu)
        addEditingItem("Paste", action: #selector(NSText.paste(_:)), to: menu)
        menu.addItem(.separator())
        addEditingItem("Select All", action: #selector(NSText.selectAll(_:)), to: menu)

        let replacedActions: Set<Selector> = [
            NSSelectorFromString("undo:"), NSSelectorFromString("redo:"),
            #selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:)),
            #selector(NSText.selectAll(_:)), #selector(NSTextView.pasteAsPlainText(_:)),
            #selector(NSTextView.pasteAsRichText(_:)),
        ]
        let formattingActions: Set<Selector> = [
            NSSelectorFromString("orderFrontFontPanel:"), NSSelectorFromString("orderFrontColorPanel:"),
            NSSelectorFromString("changeLayoutOrientation:"),
        ]
        // AppKit may reuse its menu across openings. Work on a complete copy so later
        // contextual requests retain all native items and their submenu relationships.
        let preservedMenu = systemMenu?.copy() as? NSMenu
        let preservedItems = preservedMenu?.items.filter { item in
            !(item.action.map { replacedActions.contains($0) } ?? false)
                && !Self.containsAction(in: item, matching: formattingActions)
        } ?? []
        if preservedItems.contains(where: { !$0.isSeparatorItem }) { menu.addItem(.separator()) }
        for item in preservedItems {
            if item.isSeparatorItem, menu.items.last?.isSeparatorItem != false { continue }
            preservedMenu?.removeItem(item)
            menu.addItem(item)
        }
        if let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
        return menu
    }

    private func addEditingItem(_ title: String, action: Selector, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    private static func containsAction(in item: NSMenuItem, matching actions: Set<Selector>) -> Bool {
        if let action = item.action, actions.contains(action) { return true }
        return item.submenu?.items.contains { containsAction(in: $0, matching: actions) } == true
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undoText(_:)): return isEditable && !hasMarkedText() && undoManager?.canUndo == true
        case #selector(redoText(_:)): return isEditable && !hasMarkedText() && undoManager?.canRedo == true
        case #selector(NSText.cut(_:)):
            return isEditable && selectedRange().length > 0 && super.validateUserInterfaceItem(item)
        case #selector(NSText.copy(_:)):
            return isSelectable && selectedRange().length > 0 && super.validateUserInterfaceItem(item)
        default: return super.validateUserInterfaceItem(item)
        }
    }

    @objc private func undoText(_ sender: Any?) {
        guard isEditable, !hasMarkedText() else { return }
        undoManager?.undo()
    }

    @objc private func redoText(_ sender: Any?) {
        guard isEditable, !hasMarkedText() else { return }
        undoManager?.redo()
    }

    func applyPolishedText(_ replacement: String, replacing original: String) -> Bool {
        guard string == original, !hasMarkedText(), isEditable else { return false }
        guard replacement != original else { return true }
        // Use the same native transaction as typing so earlier edits and this whole rewrite
        // remain independently undoable after the transient Polish notification disappears.
        breakUndoCoalescing()
        keepingReadingPosition {
            insertText(replacement, replacementRange: NSRange(location: 0, length: (string as NSString).length))
        }
        breakUndoCoalescing()
        undoManager?.setActionName("Polish")
        return string == replacement
    }

    func undoPolishedText(_ polished: String, restoring original: String) -> Bool {
        guard string == polished, !hasMarkedText(), let undoManager,
              undoManager.canUndo, undoManager.undoActionName == "Polish" else { return false }
        // The explicit button consumes the native action too, keeping its subsequent Redo
        // and ordinary Cmd+Z behavior consistent with the keyboard command.
        keepingReadingPosition { undoManager.undo() }
        return string == original
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // GhostTextView resets observers when cached editors are attached again.
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(willUndo), name: NSNotification.Name.NSUndoManagerWillUndoChange, object: undoManager)
        center.addObserver(self, selector: #selector(willRedo), name: NSNotification.Name.NSUndoManagerWillRedoChange, object: undoManager)
        for name in [NSNotification.Name.NSUndoManagerDidUndoChange, NSNotification.Name.NSUndoManagerDidRedoChange] {
            center.addObserver(self, selector: #selector(didUndoOrRedo), name: name, object: undoManager)
        }
    }

    @objc private func willUndo() { isUndoingPolish = undoManager?.undoActionName == "Polish" }
    @objc private func willRedo() { isUndoingPolish = undoManager?.redoActionName == "Polish" }
    @objc private func didUndoOrRedo() {
        isUndoingPolish = false
        // AppKit restores the attributes captured by the edit too. Preserve the selected
        // theme when undoing an edit originally made with a different typography.
        applyTheme(textColor: textColor ?? ZDraftTheme.Palette.appKitTextPrimary, forceTypography: true)
    }

    func keepingReadingPosition<T>(_ operation: () -> T) -> T {
        let previous = isKeepingReadingPosition
        isKeepingReadingPosition = true
        defer { isKeepingReadingPosition = previous }
        return operation()
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        guard !preservesReadingPosition else { return }
        var ancestor = superview
        while let view = ancestor, !(view is DraftDocumentView) { ancestor = view.superview }
        guard let document = ancestor as? DraftDocumentView else {
            super.scrollRangeToVisible(range)
            return
        }
        if document.writingLayout != nil {
            super.scrollRangeToVisible(range)
            return
        }
        // firstRect uses screen coordinates and covers the insertion point as well
        // as the leading line of a selection, including composed/marked text.
        guard let window else { return }
        let screenRect = firstRect(forCharacterRange: range, actualRange: nil)
        let rect = convert(window.convertFromScreen(screenRect), from: nil)
        document.scrollState?.requestReveal(rect, in: self)
    }

    func contentHeight(for width: CGFloat) -> CGFloat {
        guard let textContainer, let layoutManager, let font else { return 28 }
        let ghostHeight = ghostTextExtraHeight
        let measuredText = string.isEmpty ? placeholder : string
        if let measuredHeight, measuredHeight.text == measuredText,
           measuredHeight.width == width, measuredHeight.ghostHeight == ghostHeight {
            return measuredHeight.height
        }
        measurementStorage.setAttributedString(NSAttributedString(string: measuredText, attributes: [
            .font: bodyFont, .paragraphStyle: bodyParagraphStyle
        ]))
        measurementContainer.lineFragmentPadding = textContainer.lineFragmentPadding
        measurementContainer.containerSize = NSSize(width: max(1, width - 2 * textContainerInset.width),
                                                     height: .greatestFiniteMagnitude)
        measurementManager.ensureLayout(for: measurementContainer)
        let lineHeight = max(layoutManager.defaultLineHeight(for: font), bodyParagraphStyle.minimumLineHeight)
        let usedHeight = measurementManager.usedRect(for: measurementContainer).height
        let trailingLineHeight = measuredText.hasSuffix("\n") ? lineHeight : 0
        let height = ceil(max(usedHeight + trailingLineHeight, lineHeight))
            + 2 * textContainerInset.height + ghostHeight
        measuredHeight = (measuredText, width, ghostHeight, height)
        return height
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        layoutPlaceholder()
        let glyphs = placeholderLayoutManager.glyphRange(for: placeholderContainer)
        placeholderLayoutManager.drawGlyphs(forGlyphRange: glyphs, at: textContainerOrigin)
    }

    // Placeholder and typed text use identical TextKit font, paragraph and container geometry;
    // the native insertion point remains untouched, including IME and accessibility behavior.
    func layoutPlaceholder() {
        placeholderStorage.setAttributedString(NSAttributedString(string: placeholder, attributes: [
            .font: bodyFont,
            .paragraphStyle: bodyParagraphStyle,
            .foregroundColor: ZDraftTheme.Palette.appKitTextTertiary,
        ]))
        placeholderContainer.lineFragmentPadding = textContainer?.lineFragmentPadding ?? 5
        placeholderContainer.containerSize = NSSize(
            width: textContainer?.containerSize.width ?? max(1, bounds.width - 2 * textContainerInset.width),
            height: .greatestFiniteMagnitude
        )
        placeholderLayoutManager.ensureLayout(for: placeholderContainer)
    }

    var placeholderFirstBaseline: NSPoint? {
        layoutPlaceholder()
        guard placeholderLayoutManager.numberOfGlyphs > 0 else { return nil }
        let location = placeholderLayoutManager.location(forGlyphAt: 0)
        return NSPoint(x: textContainerOrigin.x + location.x, y: textContainerOrigin.y + location.y)
    }
}
