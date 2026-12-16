import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DraftOrderItem: Codable, Equatable {
    let sessionID: UUID
    let draftID: UUID

    static let contentType = UTType(exportedAs: "com.bearwang.zdraft.draft-order", conformingTo: .data)
}

struct DraftReorderPlacement: Equatable {
    enum Edge: Equatable { case before, after }

    let draftID: UUID
    let edge: Edge
}

@MainActor
final class DraftReorderingState: ObservableObject {
    @Published private(set) var item: DraftOrderItem?
    @Published private(set) var placement: DraftReorderPlacement?
    @Published private(set) var landedDraftID: UUID?
    private let landingFeedbackDuration: Duration
    private var landingFeedbackTask: Task<Void, Never>?

    init(landingFeedbackDuration: Duration = .milliseconds(700)) {
        self.landingFeedbackDuration = landingFeedbackDuration
    }

    deinit { landingFeedbackTask?.cancel() }

    func begin(_ item: DraftOrderItem) {
        clearLandingFeedback()
        self.item = item
        placement = nil
    }

    func accepts(sessionID: UUID, orderedDraftIDs: [UUID]) -> Bool {
        guard let item else { return false }
        return item.sessionID == sessionID && orderedDraftIDs.contains(item.draftID)
    }

    @discardableResult
    func update(
        draftID: UUID,
        edge: DraftReorderPlacement.Edge,
        sessionID: UUID,
        orderedDraftIDs: [UUID]
    ) -> Bool {
        guard accepts(sessionID: sessionID, orderedDraftIDs: orderedDraftIDs),
              let item, let destination = orderedDraftIDs.firstIndex(of: draftID),
              let source = orderedDraftIDs.firstIndex(of: item.draftID) else {
            if placement != nil { placement = nil }
            return false
        }
        let insertionIndex = destination + (edge == .after ? 1 : 0)
        // Dropping beside the source leaves its order unchanged. Avoid a false
        // insertion cue and an unnecessary write for those two boundaries.
        guard insertionIndex != source, insertionIndex != source + 1 else {
            if placement != nil { placement = nil }
            return false
        }
        let next = DraftReorderPlacement(draftID: draftID, edge: edge)
        if placement != next { placement = next }
        return true
    }

    func leave(draftID: UUID) {
        if placement?.draftID == draftID { placement = nil }
    }

    func finish(
        sessionID: UUID,
        orderedDraftIDs: [UUID],
        move: (UUID, UUID?) -> Bool
    ) -> Bool {
        guard accepts(sessionID: sessionID, orderedDraftIDs: orderedDraftIDs),
              let item, let placement,
              let index = orderedDraftIDs.firstIndex(of: placement.draftID) else {
            end()
            return false
        }
        let insertionIndex = index + (placement.edge == .after ? 1 : 0)
        guard let source = orderedDraftIDs.firstIndex(of: item.draftID),
              insertionIndex != source, insertionIndex != source + 1 else {
            end()
            return false
        }
        let beforeID = insertionIndex < orderedDraftIDs.count ? orderedDraftIDs[insertionIndex] : nil
        let didMove = move(item.draftID, beforeID)
        end()
        if didMove { showLandingFeedback(for: item.draftID) }
        return didMove
    }

    func end() {
        item = nil
        placement = nil
        clearLandingFeedback()
    }

    private func showLandingFeedback(for draftID: UUID) {
        landedDraftID = draftID
        landingFeedbackTask = Task { @MainActor [weak self, landingFeedbackDuration] in
            do { try await Task.sleep(for: landingFeedbackDuration) } catch { return }
            self?.landedDraftID = nil
            self?.landingFeedbackTask = nil
        }
    }

    private func clearLandingFeedback() {
        landingFeedbackTask?.cancel()
        landingFeedbackTask = nil
        landedDraftID = nil
    }
}

extension View {
    func draftReorderDropTarget(
        draftID: UUID,
        sessionID: UUID,
        orderedDraftIDs: [UUID],
        headerHeight: CGFloat,
        state: DraftReorderingState,
        move: @escaping (UUID, UUID?) -> Bool
    ) -> some View {
        onDrop(of: [DraftOrderItem.contentType], delegate: DraftReorderDropDelegate(
            draftID: draftID,
            sessionID: sessionID,
            orderedDraftIDs: orderedDraftIDs,
            headerHeight: headerHeight,
            state: state,
            move: move
        ))
    }

    func draftReorderInsertionGap(draftID: UUID, state: DraftReorderingState) -> some View {
        modifier(DraftReorderInsertionModifier(draftID: draftID, state: state))
    }
}

private struct DraftReorderDropDelegate: DropDelegate {
    let draftID: UUID
    let sessionID: UUID
    let orderedDraftIDs: [UUID]
    let headerHeight: CGFloat
    let state: DraftReorderingState
    let move: (UUID, UUID?) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        state.accepts(sessionID: sessionID, orderedDraftIDs: orderedDraftIDs)
            && info.hasItemsConforming(to: [DraftOrderItem.contentType])
    }

    func dropEntered(info: DropInfo) { update(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: update(info) ? .move : .forbidden)
    }

    func dropExited(info: DropInfo) { state.leave(draftID: draftID) }

    func performDrop(info: DropInfo) -> Bool {
        guard update(info) else {
            state.end()
            return false
        }
        return state.finish(sessionID: sessionID, orderedDraftIDs: orderedDraftIDs, move: move)
    }

    @discardableResult
    private func update(_ info: DropInfo) -> Bool {
        state.update(
            draftID: draftID,
            edge: info.location.y < headerHeight / 2 ? .before : .after,
            sessionID: sessionID,
            orderedDraftIDs: orderedDraftIDs
        )
    }
}

private struct DraftReorderInsertionModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let draftID: UUID
    @ObservedObject var state: DraftReorderingState

    func body(content: Content) -> some View {
        let edge = state.placement?.draftID == draftID ? state.placement?.edge : nil
        let isSource = state.item?.draftID == draftID
        let hasLanded = state.landedDraftID == draftID
        content
            .opacity(isSource ? 0.55 : 1)
            .overlay {
                Rectangle()
                    .fill(ZDraftTheme.Palette.accent.opacity(hasLanded ? 0.08 : 0))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .padding(.top, edge == .before ? 8 : 0)
            .padding(.bottom, edge == .after ? 8 : 0)
            .overlay(alignment: edge == .after ? .bottom : .top) {
                if edge != nil {
                    Capsule()
                        .fill(ZDraftTheme.Palette.accent)
                        .frame(height: 2)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 3)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: edge)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isSource)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: hasLanded)
    }
}

struct DraftTitleDragSource: NSViewRepresentable {
    let item: DraftOrderItem
    let preview: String
    let availableWidth: CGFloat
    let state: DraftReorderingState
    let scrollState: DraftSessionScrollState
    let click: () -> Void

    func makeNSView(context: Context) -> DraftReorderSourceView {
        let view = DraftReorderSourceView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: DraftReorderSourceView, context: Context) {
        view.item = item
        view.preview = preview
        view.availableWidth = availableWidth
        view.reordering = state
        view.scrollState = scrollState
        view.click = click
    }
}

final class DraftReorderSourceView: NSView, NSDraggingSource {
    static let hoverDelay: Duration = .milliseconds(600)
    private static let dragThreshold: CGFloat = 4
    var item: DraftOrderItem? {
        didSet {
            if item != oldValue { resetInteraction() }
        }
    }
    var preview = ""
    var availableWidth: CGFloat = 560
    var reordering: DraftReorderingState?
    weak var scrollState: DraftSessionScrollState?
    var click: (() -> Void)?
    private(set) var isReadyToDrag = false
    private var hoverTask: Task<Void, Never>?
    private var press: (origin: NSPoint, canDrag: Bool)?
    private var draggedItem: DraftOrderItem?
    private var autoscrollTask: Task<Void, Never>?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        setAccessibilityElement(false)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        hoverTask?.cancel()
        autoscrollTask?.cancel()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The surrounding SwiftUI header owns the context menu, including Control-click.
        if let event = NSApp.currentEvent, event.type == .rightMouseDown || event.modifierFlags.contains(.control) {
            return nil
        }
        return super.hitTest(point)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { resetInteraction() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isReadyToDrag { addCursorRect(visibleRect, cursor: .openHand) }
    }

    override func mouseEntered(with event: NSEvent) { beginHover() }
    override func mouseExited(with event: NSEvent) { cancelHover() }

    private func beginHover() {
        guard hoverTask == nil, !isReadyToDrag, press == nil, draggedItem == nil else { return }
        hoverTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: Self.hoverDelay) } catch { return }
            guard let self else { return }
            hoverTask = nil
            guard let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor,
                  !visibleRect.isEmpty, NSEvent.pressedMouseButtons == 0 else { return }
            isReadyToDrag = true
            window.invalidateCursorRects(for: self)
            if visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                NSCursor.openHand.set()
            }
        }
    }

    private func cancelHover() {
        hoverTask?.cancel()
        hoverTask = nil
        guard isReadyToDrag else { return }
        isReadyToDrag = false
        window?.invalidateCursorRects(for: self)
    }

    private func resetInteraction() {
        cancelHover()
        press = nil
    }

    override func mouseDown(with event: NSEvent) {
        press = (event.locationInWindow, isReadyToDrag)
        hoverTask?.cancel()
        hoverTask = nil
    }

    override func mouseUp(with event: NSEvent) {
        let origin = press?.origin
        press = nil
        let point = event.locationInWindow
        guard draggedItem == nil, visibleRect.contains(convert(point, from: nil)) else { return }
        if let origin, hypot(point.x - origin.x, point.y - origin.y) < Self.dragThreshold { click?() }
        beginHover()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, hypot(event.locationInWindow.x - press.origin.x,
                              event.locationInWindow.y - press.origin.y) >= Self.dragThreshold else { return }
        self.press = nil
        guard press.canDrag, draggedItem == nil, let item, let data = try? JSONEncoder().encode(item) else { return }
        cancelHover()
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setData(data, forType: NSPasteboard.PasteboardType(DraftOrderItem.contentType.identifier))
        let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        let layout = DraftReorderPreviewLayout(availableWidth: availableWidth)
        let image = DraftReorderPreviewRenderer.image(source: preview, layout: layout, appearance: effectiveAppearance)
        let point = convert(event.locationInWindow, from: nil)
        draggingItem.setDraggingFrame(layout.draggingFrame(at: point, isFlipped: isFlipped), contents: image)
        draggedItem = item
        reordering?.begin(item)
        let session = beginDraggingSession(with: [draggingItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        autoscrollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.autoscrollAtPointer()
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        autoscrollTask?.cancel()
        autoscrollTask = nil
        // SwiftUI dropExited is not guaranteed on Escape or a drop outside the
        // window. Native source completion owns the final cleanup in every case.
        if reordering?.item == draggedItem { reordering?.end() }
        draggedItem = nil
        if let window, visibleRect.contains(convert(window.convertPoint(fromScreen: screenPoint), from: nil)) {
            beginHover()
        }
    }

    private func autoscrollAtPointer() {
        guard reordering?.item == draggedItem, draggedItem != nil,
              let window, let scrollView = scrollState?.scrollView ?? enclosingScrollView,
              let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let point = clip.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let visible = clip.bounds
        guard visible.contains(point) else { return }
        let delta: CGFloat
        if point.y < visible.minY + 28 { delta = -12 }
        else if point.y > visible.maxY - 28 { delta = 12 }
        else { return }
        let maximum = max(document.bounds.minY, document.bounds.maxY - visible.height)
        let y = min(maximum, max(document.bounds.minY, visible.minY + delta))
        clip.scroll(to: NSPoint(x: visible.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

}

struct DraftReorderPreviewLayout {
    let size: NSSize

    init(availableWidth: CGFloat) {
        let available = availableWidth.isFinite ? max(1, availableWidth) : 560
        let preferred = min(560, max(420, available * 0.7))
        size = NSSize(width: min(available, preferred), height: 80)
    }

    var cardFrame: NSRect { NSRect(origin: .zero, size: size).insetBy(dx: 6, dy: 6) }
    var textFrame: NSRect { NSRect(x: 20, y: 20, width: max(1, size.width - 40), height: 40) }

    func draggingFrame(at pointer: NSPoint, isFlipped: Bool) -> NSRect {
        // Keep the pointer and nearby insertion cue exposed while the card follows the drag.
        NSRect(x: pointer.x + 18, y: isFlipped ? pointer.y + 14 : pointer.y - 14 - size.height,
               width: size.width, height: size.height)
    }
}

@MainActor
enum DraftReorderPreviewRenderer {
    static func excerpt(from source: String) -> String {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Empty draft" }
        // Use the original words across line breaks; the text container supplies the two-line truncation.
        return text.prefix(2000).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func textStorage(source: String, layout: DraftReorderPreviewLayout) -> NSTextStorage {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 3
        let storage = NSTextStorage(string: excerpt(from: source), attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: ZDraftTheme.Palette.appKitTextPrimary,
            .paragraphStyle: paragraph
        ])
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: layout.textFrame.size)
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 2
        container.lineBreakMode = .byTruncatingTail
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return storage
    }

    static func image(source: String, layout: DraftReorderPreviewLayout, appearance: NSAppearance) -> NSImage {
        let storage = textStorage(source: source, layout: layout)
        return NSImage(size: layout.size, flipped: true) { _ in
            appearance.performAsCurrentDrawingAppearance {
                let shape = NSBezierPath(roundedRect: layout.cardFrame, xRadius: 10, yRadius: 10)
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
                shadow.shadowBlurRadius = 5
                shadow.shadowOffset = NSSize(width: 0, height: -2)
                shadow.set()
                ZDraftTheme.Palette.appKitSurface.setFill()
                shape.fill()
                NSGraphicsContext.restoreGraphicsState()
                ZDraftTheme.Palette.appKitBorder.setStroke()
                shape.lineWidth = 1
                shape.stroke()

                if let manager = storage.layoutManagers.first, let container = manager.textContainers.first {
                    manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: layout.textFrame.origin)
                }
            }
            return true
        }
    }
}
