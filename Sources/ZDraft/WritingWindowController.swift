import AppKit
import Combine
import SwiftUI
import ZDraftCore

@MainActor
final class WritingWindowState: ObservableObject {
    @Published var isPresented = false
    @Published var mode: WritingEditorMode = .source
    @Published var showsSecondaryPane = true
    @Published var sessionTitle = "Writing"
}

/// Transfers the retained editor between the session and one regular writing window.
@MainActor
final class WritingWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let viewModel: EditorViewModel
    private let documentState: DraftDocumentState
    private let writingWindowState: WritingWindowState
    private let onHideMain: () -> Void
    private let onReturnToMain: () -> Void
    private let openProviderSettings: () -> Void
    private var handoffRevision = UUID()
    private var isContentMounted = false
    private var titleSubscription: AnyCancellable?

    var isKeyWindow: Bool { window.isKeyWindow }

    init(
        viewModel: EditorViewModel,
        documentState: DraftDocumentState,
        writingWindowState: WritingWindowState,
        onHideMain: @escaping () -> Void,
        onReturnToMain: @escaping () -> Void,
        openProviderSettings: @escaping () -> Void,
        frameAutosaveName: String = "\(ApplicationEnvironment.current.bundleIdentifier).WritingWindow"
    ) {
        self.viewModel = viewModel
        self.documentState = documentState
        self.writingWindowState = writingWindowState
        self.onHideMain = onHideMain
        self.onReturnToMain = onReturnToMain
        self.openProviderSettings = openProviderSettings
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.level = .normal
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentMinSize = NSSize(width: 620, height: 440)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
        configureToolbar()
        ZDraftAppearance.shared.registerCanvasWindow(window)
        window.setFrameAutosaveName(frameAutosaveName)
        if !window.setFrameUsingName(frameAutosaveName) { window.center() }
        constrainFrameToVisibleScreen()
        titleSubscription = viewModel.$sourceSessions
            .combineLatest(viewModel.$selectedSourceSessionID)
            .map { sessions, selectedID in
                // Unnamed sessions normally derive their title from message content.
                // Writing chrome deliberately stays independent of that text.
                sessions.first { $0.id == selectedID }?.customTitle ?? "Writing"
            }
            .removeDuplicates()
            .sink { [weak self] title in
                self?.writingWindowState.sessionTitle = title
                self?.window.title = title + " — " + ApplicationEnvironment.current.displayName
            }
    }

    @discardableResult
    func open(draftID: UUID) -> Bool {
        if writingWindowState.isPresented {
            show()
            return viewModel.selectedSourceDraftID == draftID
        }
        guard viewModel.prepareSourceDraftAction(draftID),
              viewModel.selectedSourceDraftID == draftID else { return false }
        handoffRevision = UUID()
        let revision = handoffRevision
        writingWindowState.mode = viewModel.isTranslationVisible ? .translation : .source
        writingWindowState.showsSecondaryPane = true
        writingWindowState.isPresented = true
        onHideMain()
        // Let the session editor relinquish ownership before mounting the same
        // cached text views here, preserving selection and native undo history.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.writingWindowState.isPresented,
                  self.handoffRevision == revision else { return }
            self.window.contentView = NSHostingView(rootView: WritingWindowView(
                viewModel: self.viewModel,
                draftID: draftID,
                documentState: self.documentState,
                writingState: self.writingWindowState,
                openProviderSettings: self.openProviderSettings
            ))
            self.isContentMounted = true
            self.show()
        }
        return true
    }

    func show() {
        guard writingWindowState.isPresented, isContentMounted else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if !window.styleMask.contains(.fullScreen) { constrainFrameToVisibleScreen() }
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func returnToMain() {
        guard writingWindowState.isPresented else { return }
        window.performClose(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // A declined IME commit keeps the current editor in place, just like a
        // message-selection change in the session window.
        viewModel.commitDraftEditing?() != false
    }

    func windowWillClose(_ notification: Notification) {
        guard writingWindowState.isPresented else { return }
        handoffRevision = UUID()
        let revision = handoffRevision
        window.makeFirstResponder(nil)
        window.contentView = nil
        isContentMounted = false
        DispatchQueue.main.async { [weak self] in
            guard let self, self.handoffRevision == revision else { return }
            self.writingWindowState.isPresented = false
            self.onReturnToMain()
        }
    }

    private func configureToolbar() {
        // Match the session window's native unified chrome so AppKit owns traffic
        // light placement, the drag region, and fullscreen transitions.
        let toolbar = NSToolbar(identifier: "WritingWindowToolbar")
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        if #available(macOS 15.0, *) { toolbar.allowsDisplayModeCustomization = false }
        window.toolbarStyle = .unified
        window.toolbar = toolbar

        let title = NSTitlebarAccessoryViewController()
        title.layoutAttribute = .left
        let titleView = NSHostingView(rootView: WritingWindowTitleView(
            state: writingWindowState, onBack: { [weak self] in self?.returnToMain() }
        ))
        titleView.frame = NSRect(x: 0, y: 0, width: 290, height: 38)
        title.view = titleView
        window.addTitlebarAccessoryViewController(title)

        let actions = NSTitlebarAccessoryViewController()
        actions.layoutAttribute = .right
        let actionsView = NSHostingView(rootView: WritingWindowActionsView(
            viewModel: viewModel, state: writingWindowState
        ))
        actionsView.frame = NSRect(x: 0, y: 0, width: 244, height: 38)
        actions.view = actionsView
        window.addTitlebarAccessoryViewController(actions)
        updateTitleWidth()
    }

    func windowDidResize(_ notification: Notification) { updateTitleWidth() }

    private func updateTitleWidth() {
        guard let title = window.titlebarAccessoryViewControllers.first(where: { $0.layoutAttribute == .left }) else { return }
        // Leave space for native window controls, the action group, and a drag gap.
        title.view.setFrameSize(NSSize(width: min(360, max(140, window.frame.width - 380)),
                                       height: title.view.frame.height))
    }

    private func constrainFrameToVisibleScreen() {
        guard let screen = window.screen ?? NSScreen.main else { return }
        window.setFrame(Self.constrainedFrame(window.frame, visibleFrame: screen.visibleFrame), display: false)
    }

    static func constrainedFrame(_ frame: NSRect, visibleFrame: NSRect) -> NSRect {
        let size = NSSize(width: min(frame.width, visibleFrame.width),
                          height: min(frame.height, visibleFrame.height))
        return NSRect(
            x: min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - size.width),
            y: min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - size.height),
            width: size.width,
            height: size.height
        )
    }
}
