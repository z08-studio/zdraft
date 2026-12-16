import AppKit
import SwiftUI

/// One scroll owner for summaries, native text, and translation. Positions are
/// anchored to a message, so changing an earlier row's height does not move the reader.
@MainActor
final class DraftSessionScrollState: NSObject, ObservableObject {
    struct Anchor {
        let messageID: UUID
        let offset: CGFloat
    }

    private final class Marker {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    private(set) weak var scrollView: DraftSessionScrollView?
    private weak var pinnedHeader: NSView?
    private var markers: [UUID: Marker] = [:]
    private var frames: [UUID: NSRect] = [:]
    private var sessionAnchors: [UUID: Anchor] = [:]
    private var sessionID: UUID?
    private var firstMessageID: UUID?
    private var selectedID: UUID?
    private var requestedMessageID: UUID?
    private var reorderRevision: UUID?
    private var anchor: Anchor?
    private var navigationScrollLimit: CGFloat?
    private weak var revealView: NSView?
    private var revealRect: NSRect?
    private var layoutDepth = 0
    private var resolutionScheduled = false
    private var isResolving = false

    func attach(_ scrollView: DraftSessionScrollView, pinnedHeader: NSView) {
        guard self.scrollView !== scrollView else { return }
        NotificationCenter.default.removeObserver(self)
        self.scrollView = scrollView
        self.pinnedHeader = pinnedHeader
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(userWillScroll),
            name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
    }

    func register(_ view: NSView, for id: UUID) { markers[id] = Marker(view) }

    // Two rows can trade the same amount of height. Track the selected editor's
    // position as well as the document height to keep the reading anchor stable.
    func contentGeometryDidChange() { scrollView?.superview?.needsLayout = true }

    func disclosureDidSettle(for id: UUID) {
        guard id == selectedID, navigationScrollLimit != nil else { return }
        navigationScrollLimit = nil
        scheduleResolution()
    }

    /// A To Do opens its original row even when this session has a saved reading position.
    func requestNavigation(to id: UUID) { requestedMessageID = id }

    func prepare(sessionID: UUID?, firstMessageID: UUID?, selectedID: UUID?, reorderRevision: UUID) {
        if self.selectedID != selectedID { revealView = nil; revealRect = nil }
        let previousAnchor = readingAnchor()
        if self.sessionID != sessionID, let previousSession = self.sessionID, let previousAnchor {
            sessionAnchors[previousSession] = previousAnchor
        }
        if let requestedMessageID, requestedMessageID == selectedID {
            navigationScrollLimit = nil
            anchor = Anchor(messageID: requestedMessageID, offset: 12)
            self.requestedMessageID = nil
            revealView = nil
            revealRect = nil
        } else if self.sessionID != sessionID {
            navigationScrollLimit = nil
            anchor = sessionID.flatMap { sessionAnchors[$0] }
                ?? selectedID.map { Anchor(messageID: $0, offset: 12) }
        } else if self.selectedID != selectedID || self.reorderRevision != reorderRevision {
            anchor = selectedID.map { navigationAnchor(for: $0) }
        } else if let firstMessageID, firstMessageID != self.firstMessageID,
                  let scrollView, scrollView.contentView.bounds.minY <= 0.5 {
            // At the top, keep the newly leading row visible when a flag changes the order.
            anchor = Anchor(messageID: firstMessageID, offset: MessageEditorLayout.messageSpacing)
        } else {
            anchor = anchor ?? previousAnchor
        }
        self.sessionID = sessionID
        self.firstMessageID = firstMessageID
        self.selectedID = selectedID
        self.reorderRevision = reorderRevision
    }

    private func navigationAnchor(for id: UUID) -> Anchor {
        navigationScrollLimit = nil
        guard let scrollView, let frame = frames[id] else { return Anchor(messageID: id, offset: 12) }
        let viewport = scrollView.contentView.bounds
        let offset = frame.minY - viewport.minY
        // A click can land during elastic scrolling. Keep that visible offset until
        // the opening row fills the viewport, then resume the ordinary scroll limit.
        navigationScrollLimit = viewport.maxY > (scrollView.documentView?.bounds.height ?? 0)
            ? viewport.minY : nil
        // Keep a visible clicked header in place, with enough room to begin reading.
        let readingStartHeight = MessageEditorLayout.summaryHeight + MessageEditorLayout.minimumBodyHeight
        return Anchor(messageID: id, offset: min(max(12, offset), max(12, viewport.height - readingStartHeight)))
    }

    private func readingAnchor() -> Anchor? {
        refreshFrames()
        guard let scrollView else { return anchor }
        let top = scrollView.contentView.bounds.minY
        let visible = frames.filter { $0.value.maxY > top + 0.5 }.min { $0.value.minY < $1.value.minY }
        return visible.map { Anchor(messageID: $0.key, offset: $0.value.minY - top) }
    }

    func beginLayout() { layoutDepth += 1 }

    func endLayout() {
        layoutDepth -= 1
        guard layoutDepth == 0 else { return }
        resolveLayout()
    }

    private func scheduleResolution() {
        guard !isResolving, !resolutionScheduled else { return }
        guard scrollView?.window != nil else { resolveLayout(); return }
        resolutionScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resolutionScheduled = false
            self.resolveLayout()
        }
    }

    private func resolveLayout() {
        guard !isResolving else { return }
        isResolving = true
        defer { isResolving = false }
        refreshFrames()
        if let anchor, let frame = frames[anchor.messageID] {
            let lastReadingPosition = max(frame.minY, frame.maxY - 100)
            let target = anchor.offset < -frame.height
                ? lastReadingPosition : frame.minY - anchor.offset
            scroll(to: target)
        }
        if let view = revealView, let rect = revealRect {
            revealView = nil
            revealRect = nil
            reveal(rect, in: view)
        }
        updatePinnedHeader()
    }

    private func refreshFrames() {
        guard let document = scrollView?.documentView else { return }
        frames = markers.reduce(into: [:]) { result, entry in
            guard let view = entry.value.view, view.isDescendant(of: document), view.bounds.height > 0 else { return }
            result[entry.key] = view.convert(view.bounds, to: document)
        }
        markers = markers.filter { $0.value.view != nil }
    }

    func userDidScroll() {
        anchor = nil
        navigationScrollLimit = nil
        revealView = nil
        revealRect = nil
    }
    @objc private func userWillScroll() { userDidScroll() }

    @objc private func boundsChanged() {
        updatePinnedHeader()
    }

    /// Native caret and translation reveals use the same viewport and leave room
    /// for the pinned message header and the last line's reading margin.
    func requestReveal(_ rect: NSRect, in view: NSView) {
        revealView = view
        revealRect = rect
        scheduleResolution()
    }

    func reveal(_ rect: NSRect, in view: NSView) {
        guard let scrollView, let document = scrollView.documentView,
              view.isDescendant(of: document) else { return }
        let target = view.convert(rect, to: document)
        let viewport = scrollView.contentView.bounds
        let topInset = MessageEditorLayout.summaryHeight + 8
        let bottomInset = MessageEditorLayout.caretBottomClearance
        var origin = viewport.minY
        if target.minY < origin + topInset {
            origin = target.minY - topInset
        } else if target.maxY > viewport.maxY - bottomInset {
            origin = target.maxY - viewport.height + bottomInset
        }
        anchor = nil
        scroll(to: origin)
        anchor = readingAnchor()
    }

    private func scroll(to y: CGFloat) {
        guard let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let contentLimit = max(0, document.bounds.height - clip.bounds.height)
        if let limit = navigationScrollLimit, contentLimit >= limit { navigationScrollLimit = nil }
        let position = min(max(0, y), max(contentLimit, navigationScrollLimit ?? 0))
        guard abs(clip.bounds.minY - position) > 0.5 else { return }
        clip.scroll(to: NSPoint(x: 0, y: position))
        scrollView.reflectScrolledClipView(clip)
    }

    private func updatePinnedHeader() {
        guard let scrollView, let pinnedHeader, let id = selectedID, let frame = frames[id] else {
            pinnedHeader?.isHidden = true
            return
        }
        let top = scrollView.contentView.bounds.minY
        let height = MessageEditorLayout.summaryHeight
        let hidden = frame.minY >= top - 0.5 || frame.maxY <= top + height
        if pinnedHeader.isHidden != hidden { pinnedHeader.isHidden = hidden }
        guard !hidden else { return }
        let headerFrame = NSRect(x: frame.minX, y: min(0, frame.maxY - top - height),
                                 width: frame.width, height: height)
        if pinnedHeader.frame != headerFrame { pinnedHeader.frame = headerFrame }
    }

    deinit { NotificationCenter.default.removeObserver(self) }
}

@MainActor
final class DraftSessionScrollView: NSScrollView {
    weak var positionState: DraftSessionScrollState?

    override func layout() {
        if scrollerStyle != .overlay { scrollerStyle = .overlay }
        super.layout()
    }

    override func scrollWheel(with event: NSEvent) {
        positionState?.userDidScroll()
        super.scrollWheel(with: event)
    }
}

struct DraftSessionViewport<Content: View, Header: View>: NSViewRepresentable {
    let state: DraftSessionScrollState
    let sessionID: UUID?
    let firstMessageID: UUID?
    let selectedID: UUID?
    let reorderRevision: UUID
    @ViewBuilder var content: () -> Content
    @ViewBuilder var header: () -> Header

    func makeNSView(context: Context) -> Viewport {
        let view = Viewport(content: content(), header: header(), state: state)
        state.prepare(sessionID: sessionID, firstMessageID: firstMessageID, selectedID: selectedID, reorderRevision: reorderRevision)
        return view
    }

    func updateNSView(_ view: Viewport, context: Context) {
        state.prepare(sessionID: sessionID, firstMessageID: firstMessageID, selectedID: selectedID, reorderRevision: reorderRevision)
        state.beginLayout()
        view.document.rootView = content()
        view.pinnedHeader.rootView = header()
        view.document.fit(width: view.bounds.width)
        state.endLayout()
        view.needsLayout = true
    }

    final class Document: NSView {
        let controller: NSHostingController<Content>
        override var isFlipped: Bool { true }
        var rootView: Content {
            get { controller.rootView }
            set { controller.rootView = newValue }
        }

        init(rootView: Content) {
            controller = NSHostingController(rootView: rootView)
            super.init(frame: .zero)
            controller.sizingOptions = []
            if let host = controller.view as? NSHostingView<Content> {
                host.sizingOptions = []
                host.safeAreaRegions = []
            }
            addSubview(controller.view)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func fit(width: CGFloat) {
            guard width > 0 else { return }
            // Keep the hosting view out of Auto Layout's intrinsic-height feedback
            // loop. Measure with the final width, then commit native child geometry
            // before restoring the session's reading anchor. The second measurement
            // includes representable updates delivered during the first child layout.
            for _ in 0..<2 {
                let size = controller.sizeThatFits(in: NSSize(width: width, height: .greatestFiniteMagnitude))
                let documentSize = NSSize(width: width, height: ceil(size.height))
                if frame.size != documentSize { setFrameSize(documentSize) }
                if controller.view.frame != bounds { controller.view.frame = bounds }
                controller.view.layoutSubtreeIfNeeded()
            }
        }
    }

    final class Viewport: NSView {
        let scrollView = DraftSessionScrollView()
        let document: Document
        let pinnedHeader: NSHostingView<Header>
        override var isFlipped: Bool { true }

        init(content: Content, header: Header, state: DraftSessionScrollState) {
            document = Document(rootView: content)
            pinnedHeader = NSHostingView(rootView: header)
            super.init(frame: .zero)
            scrollView.drawsBackground = false
            scrollView.borderType = .noBorder
            scrollView.hasVerticalScroller = true
            scrollView.hasHorizontalScroller = false
            scrollView.autohidesScrollers = true
            scrollView.scrollerStyle = .overlay
            scrollView.positionState = state
            scrollView.setAccessibilityLabel("Session messages")
            scrollView.documentView = document
            addSubview(scrollView)
            pinnedHeader.isHidden = true
            pinnedHeader.setAccessibilityIdentifier("active-message-toolbar")
            addSubview(pinnedHeader)
            state.attach(scrollView, pinnedHeader: pinnedHeader)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layout() {
            scrollView.positionState?.beginLayout()
            super.layout()
            scrollView.frame = bounds
            document.fit(width: bounds.width)
            scrollView.positionState?.endLayout()
        }
    }
}

struct DraftMessageAnchor: NSViewRepresentable {
    let id: UUID
    let state: DraftSessionScrollState

    func makeNSView(context: Context) -> MarkerView {
        let view = MarkerView()
        view.identifier = NSUserInterfaceItemIdentifier("draft-message-" + id.uuidString)
        state.register(view, for: id)
        return view
    }
    func updateNSView(_ view: MarkerView, context: Context) { state.register(view, for: id) }

    final class MarkerView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
