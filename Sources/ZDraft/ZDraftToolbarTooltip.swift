import AppKit
import Combine
import SwiftUI

struct ZDraftToolbarTooltip: Equatable {
    let title: String
    var detail: String?
    var shortcut: String?

    init(_ title: String, detail: String? = nil, shortcut: String? = nil) {
        self.title = title
        self.detail = detail
        self.shortcut = shortcut
    }
}

enum ZDraftTooltipPlacement {
    static let gap: CGFloat = 6
    static let screenMargin: CGFloat = 8

    static func frame(
        anchorRect: NSRect,
        tooltipSize: NSSize,
        visibleFrame: NSRect
    ) -> NSRect {
        let safeFrame = visibleFrame.insetBy(dx: screenMargin, dy: screenMargin)
        let centeredX = anchorRect.midX - tooltipSize.width / 2
        let x = min(
            max(centeredX, safeFrame.minX),
            max(safeFrame.minX, safeFrame.maxX - tooltipSize.width)
        )

        let aboveY = anchorRect.maxY + gap
        let belowY = anchorRect.minY - tooltipSize.height - gap
        let y: CGFloat
        if aboveY + tooltipSize.height <= safeFrame.maxY {
            y = aboveY
        } else if belowY >= safeFrame.minY {
            y = belowY
        } else {
            y = min(
                max(aboveY, safeFrame.minY),
                max(safeFrame.minY, safeFrame.maxY - tooltipSize.height)
            )
        }

        return NSRect(origin: NSPoint(x: x, y: y), size: tooltipSize)
    }
}

@MainActor
final class ZDraftToolbarTooltipPresenter: ObservableObject {
    static let initialDelay = Duration.milliseconds(400)
    static let transitionDelay = Duration.milliseconds(100)

    private var panel: NSPanel?
    private var transitionTask: Task<Void, Never>?
    private var hoveredElementID: UUID?
    private weak var ownerWindow: NSWindow?
    private var ownerWindowObservers = Set<AnyCancellable>()

    func pointerEntered(
        elementID: UUID,
        tooltip: ZDraftToolbarTooltip,
        anchorRect: NSRect,
        ownerWindow: NSWindow
    ) {
        hoveredElementID = elementID
        transitionTask?.cancel()

        let delay = panel?.parent != nil ? Self.transitionDelay : Self.initialDelay
        transitionTask = Task { @MainActor [weak self, weak ownerWindow] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }

            guard let self,
                  let ownerWindow,
                  self.hoveredElementID == elementID else {
                return
            }
            self.show(tooltip, anchorRect: anchorRect, ownerWindow: ownerWindow)
        }
    }

    func pointerExited(elementID: UUID) {
        guard hoveredElementID == elementID else { return }
        hoveredElementID = nil
        transitionTask?.cancel()
        transitionTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.transitionDelay)
            } catch {
                return
            }
            guard self?.hoveredElementID == nil else { return }
            self?.hidePanel()
        }
    }

    func hideImmediately() {
        hoveredElementID = nil
        transitionTask?.cancel()
        transitionTask = nil
        hidePanel()
    }

    func hideImmediately(elementID: UUID) {
        guard hoveredElementID == elementID else { return }
        hideImmediately()
    }

    private func show(
        _ tooltip: ZDraftToolbarTooltip,
        anchorRect: NSRect,
        ownerWindow: NSWindow
    ) {
        observeOwnerWindow(ownerWindow)

        let hostingView = NSHostingView(
            rootView: ZDraftToolbarTooltipBubble(tooltip: tooltip)
        )
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layoutSubtreeIfNeeded()

        let tooltipSize = NSSize(
            width: ceil(hostingView.fittingSize.width),
            height: ceil(hostingView.fittingSize.height)
        )
        hostingView.frame = NSRect(origin: .zero, size: tooltipSize)

        let panel = panel ?? makePanel()
        self.panel = panel
        panel.appearance = ownerWindow.appearance
        panel.backgroundColor = .clear
        panel.contentView = hostingView
        panel.setContentSize(tooltipSize)

        if panel.parent !== ownerWindow {
            panel.parent?.removeChildWindow(panel)
            ownerWindow.addChildWindow(panel, ordered: .above)
        }

        let visibleFrame = ownerWindow.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? ownerWindow.frame
        panel.setFrame(
            ZDraftTooltipPlacement.frame(
                anchorRect: anchorRect,
                tooltipSize: tooltipSize,
                visibleFrame: visibleFrame
            ),
            display: true
        )
        if ownerWindow.isVisible {
            panel.orderFront(nil)
        }
    }

    private func makePanel() -> NSPanel {
        // A nonactivating child panel stays above the AppKit editor without stealing focus.
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        return panel
    }

    private func observeOwnerWindow(_ window: NSWindow) {
        guard ownerWindow !== window else { return }
        ownerWindow = window
        ownerWindowObservers.removeAll()

        let notifications: [Notification.Name] = [
            NSWindow.didResignKeyNotification,
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.willCloseNotification,
        ]
        for notification in notifications {
            NotificationCenter.default.publisher(for: notification, object: window)
                .sink { [weak self] _ in
                    self?.hideImmediately()
                }
                .store(in: &ownerWindowObservers)
        }
    }

    private func hidePanel() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

@MainActor
private struct ZDraftToolbarTooltipModifier: ViewModifier {
    let tooltip: ZDraftToolbarTooltip
    let presenter: ZDraftToolbarTooltipPresenter
    @StateObject private var anchor = ZDraftToolbarTooltipAnchor()

    func body(content: Content) -> some View {
        content
            .overlay {
                ZDraftToolbarTooltipAnchorView(
                    anchor: anchor,
                    tooltip: tooltip,
                    presenter: presenter
                )
            }
            .onHover { isHovering in
                anchor.update(tooltip: tooltip, presenter: presenter)
                anchor.setHovering(isHovering)
            }
            .simultaneousGesture(
                TapGesture().onEnded {
                    anchor.dismissImmediately()
                }
            )
            .onDisappear {
                anchor.dismissImmediately()
            }
    }
}

@MainActor
private final class ZDraftToolbarTooltipAnchor: ObservableObject {
    let elementID = UUID()
    weak var view: NSView?
    private var tooltip: ZDraftToolbarTooltip?
    private weak var presenter: ZDraftToolbarTooltipPresenter?
    weak var activePresenter: ZDraftToolbarTooltipPresenter?
    private var isHovering = false

    func update(
        tooltip: ZDraftToolbarTooltip,
        presenter: ZDraftToolbarTooltipPresenter
    ) {
        self.tooltip = tooltip
        self.presenter = presenter
    }

    func attach(_ view: NSView) {
        self.view = view
    }

    func detach(_ view: NSView) {
        guard self.view === view else { return }
        dismissImmediately()
        self.view = nil
    }

    func setHovering(_ isHovering: Bool) {
        guard self.isHovering != isHovering else { return }
        self.isHovering = isHovering

        if isHovering {
            present()
        } else {
            dismiss()
        }
    }

    private func present() {
        guard let tooltip, let presenter, let view, let window = view.window else {
            isHovering = false
            return
        }
        activePresenter = presenter
        let windowRect = view.convert(view.bounds, to: nil)
        presenter.pointerEntered(
            elementID: elementID,
            tooltip: tooltip,
            anchorRect: window.convertToScreen(windowRect),
            ownerWindow: window
        )
    }

    func dismiss() {
        let presenter = activePresenter
        activePresenter = nil
        presenter?.pointerExited(elementID: elementID)
    }

    func dismissImmediately() {
        isHovering = false
        let presenter = activePresenter
        activePresenter = nil
        presenter?.hideImmediately(elementID: elementID)
    }
}

@MainActor
private struct ZDraftToolbarTooltipAnchorView: NSViewRepresentable {
    let anchor: ZDraftToolbarTooltipAnchor
    let tooltip: ZDraftToolbarTooltip
    let presenter: ZDraftToolbarTooltipPresenter

    func makeNSView(context: Context) -> ZDraftTooltipAnchorNSView {
        let view = ZDraftTooltipAnchorNSView()
        view.anchor = anchor
        anchor.update(tooltip: tooltip, presenter: presenter)
        anchor.attach(view)
        return view
    }

    func updateNSView(_ nsView: ZDraftTooltipAnchorNSView, context: Context) {
        nsView.anchor = anchor
        anchor.update(tooltip: tooltip, presenter: presenter)
        anchor.attach(nsView)
    }

    static func dismantleNSView(_ nsView: ZDraftTooltipAnchorNSView, coordinator: ()) {
        nsView.anchor?.detach(nsView)
        nsView.anchor = nil
    }
}

@MainActor
private final class ZDraftTooltipAnchorNSView: NSView {
    weak var anchor: ZDraftToolbarTooltipAnchor?
    private var hoverTrackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // The tracking area follows visibleRect, which can extend beyond an unclipped NSView.
        clipsToBounds = true
        identifier = NSUserInterfaceItemIdentifier("ZDraftToolbarTooltipAnchorView")
        setAccessibilityElement(false)
        installHoverTrackingArea()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        installHoverTrackingArea()
    }

    private func installHoverTrackingArea() {
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }

        let hoverTrackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(hoverTrackingArea)
        self.hoverTrackingArea = hoverTrackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        anchor?.setHovering(true)
    }

    override func mouseExited(with event: NSEvent) {
        anchor?.setHovering(false)
    }
}

@MainActor
struct ZDraftToolbarTooltipBubble: View {
    let tooltip: ZDraftToolbarTooltip

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                Text(tooltip.title)
                    .font(ZDraftTheme.Typography.controlStrong)
                    .foregroundStyle(ZDraftTheme.Palette.textPrimary)

                if let shortcut = tooltip.shortcut {
                    Text(shortcut)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                }
            }

            if let detail = tooltip.detail {
                Text(detail)
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: 260, alignment: .leading)
        .background(ZDraftTheme.Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: ZDraftTheme.Radius.control))
        .overlay {
            RoundedRectangle(cornerRadius: ZDraftTheme.Radius.control)
                .stroke(ZDraftTheme.Palette.border)
        }
        .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
        .padding(10)
        .fixedSize(horizontal: true, vertical: true)
    }
}

extension View {
    @MainActor
    func zDraftToolbarTooltip(
        _ tooltip: ZDraftToolbarTooltip,
        presenter: ZDraftToolbarTooltipPresenter
    ) -> some View {
        modifier(
            ZDraftToolbarTooltipModifier(
                tooltip: tooltip,
                presenter: presenter
            )
        )
    }
}
