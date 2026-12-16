import AppKit
import Combine
import ZDraftCore
import SwiftUI

@MainActor
final class MainWindowController {
    let window: MainWindow
    private let configStore: ConfigStore
    private let resizeDelegate = MainWindowFrameDelegate()
    private let placementStore: WindowPlacementStore
    private var updateAccessory: NSTitlebarAccessoryViewController?
    private var cancellables = Set<AnyCancellable>()
    private var hasAppliedInitialPlacement = false
    private var isResettingFrame = false
    private var isApplyingFrame = false
    private var hasUserFrameChange = false
    private var resetAfterExitingFullScreen = false
    private var settledMoveTask: Task<Void, Never>?
    private var presentedDisplayID: String?

    var isKeyWindow: Bool {
        window.isKeyWindow
    }

    init<Content: View, TitlebarAccessory: View>(
        rootView: Content,
        titlebarAccessoryView: TitlebarAccessory,
        configStore: ConfigStore,
        placementStore: WindowPlacementStore = WindowPlacementStore(),
        updates: ApplicationUpdater? = nil
    ) {
        self.configStore = configStore
        self.placementStore = placementStore

        let initialSize = Self.contentSize(
            preference: configStore.configuration.panelSizePreference,
            visibleFrame: NSScreen.main?.visibleFrame
        )

        window = MainWindow(contentRect: NSRect(origin: .zero, size: initialSize))

        window.title = MainPanelTitleView.windowTitle
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // A native unified toolbar gives the traffic lights and both accessories one
        // shared vertical center, without repositioning AppKit's window controls.
        let toolbar = NSToolbar(identifier: "MainWindowToolbar")
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        if #available(macOS 15.0, *) { toolbar.allowsDisplayModeCustomization = false }
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.toolbar = toolbar
        ZDraftAppearance.shared.registerCanvasWindow(window)
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(
            width: PanelPresentation.minimumContentWidth,
            height: PanelPresentation.minimumContentHeight
        )
        window.delegate = resizeDelegate
        window.contentView = NSHostingView(rootView: rootView)

        // AppKit supplies the native toolbar height; each accessory expands vertically
        // while its visible contents keep their own intrinsic height.
        let titlebarAccessoryController = NSTitlebarAccessoryViewController()
        titlebarAccessoryController.layoutAttribute = .right
        let titlebarHostingView = NSHostingView(rootView: titlebarAccessoryView)
        titlebarHostingView.setFrameSize(NSSize(width: titlebarHostingView.fittingSize.width, height: 32))
        titlebarAccessoryController.view = titlebarHostingView
        window.addTitlebarAccessoryViewController(titlebarAccessoryController)

        let leftTitleController = NSTitlebarAccessoryViewController()
        leftTitleController.layoutAttribute = .left
        let leftTitleView = NSHostingView(
            rootView: MainPanelTitleView()
        )
        leftTitleView.frame = NSRect(x: 0, y: 0, width: 146, height: 32)
        leftTitleController.view = leftTitleView
        window.addTitlebarAccessoryViewController(leftTitleController)
        window.setContentSize(initialSize)

        if let updates {
            updates.$prepared
                .sink { [weak self] prepared in
                    self?.showUpdateReminder(prepared, updates: updates)
                }
                .store(in: &cancellables)
        }

        resizeDelegate.onWillMove = { [weak self] in
            guard let self, !self.isApplyingFrame, NSEvent.pressedMouseButtons & 1 != 0 else { return }
            self.hasUserFrameChange = true
        }
        resizeDelegate.onDidMove = { [weak self] in self?.scheduleSettledMove() }
        resizeDelegate.onEndLiveResize = { [weak self] in self?.finishUserFrameChange(persistSize: true) }
        resizeDelegate.onDidExitFullScreen = { [weak self] in
            guard let self else { return }
            if self.resetAfterExitingFullScreen {
                self.resetAfterExitingFullScreen = false
                self.resetPlacementAndSize()
            } else {
                self.resizeToPreferredContentSize(animated: false)
            }
        }
        observeConfigurationChanges()
        observeWindowLevel()
        observeScreenChanges()
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.flushPendingUserMove() }
            .store(in: &cancellables)
    }

    private func showUpdateReminder(_ prepared: ApplicationUpdater.PreparedUpdate?, updates: ApplicationUpdater) {
        updateAccessory?.removeFromParent()
        updateAccessory = nil
        guard let prepared, !prepared.deferred else { return }
        let host = NSHostingView(rootView: UpdateReminder(version: prepared.version, updates: updates))
        host.setFrameSize(NSSize(width: host.fittingSize.width, height: 32))
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .right
        accessory.view = host
        window.addTitlebarAccessoryViewController(accessory)
        updateAccessory = accessory
    }

    func show() {
        // App switching and Dock activation must not move an existing window to the mouse.
        show(on: hasAppliedInitialPlacement ? currentDisplay() ?? targetDisplay() : targetDisplay())
    }

    func hide() {
        flushPendingUserMove()
        window.orderOut(nil)
    }

    private func show(on display: WindowDisplay?) {
        flushPendingUserMove()
        if let display, !window.styleMask.contains(.fullScreen) {
            if !hasAppliedInitialPlacement || window.screen?.stableDisplayID != display.id {
                applyPreferredPlacement(on: display, restoreSavedPosition: true, animated: false)
            } else {
                resizeToPreferredContentSize(animated: false)
            }
            hasAppliedInitialPlacement = true
            presentedDisplayID = display.id
            placementStore.recordDisplayUse(display.id)
        }
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func resetPlacementAndSize() {
        if window.styleMask.contains(.fullScreen) {
            resetAfterExitingFullScreen = true
            window.toggleFullScreen(nil)
            return
        }
        flushPendingUserMove()
        isResettingFrame = true
        defer { isResettingFrame = false }

        if configStore.configuration.panelSizePreference != PanelPresentation.defaultSizePreference {
            configStore.configuration.panelSizePreference = PanelPresentation.defaultSizePreference
            configStore.save()
        }

        guard let display = currentDisplay() ?? targetDisplay() else { return }
        let resetFrame = applyPreferredPlacement(on: display, restoreSavedPosition: false, animated: window.isVisible)
        placementStore.recordSettledFrame(resetFrame, on: display)
        presentedDisplayID = display.id
        hasAppliedInitialPlacement = true
    }

    private func targetDisplay() -> WindowDisplay? {
        let displays = WindowDisplay.connected
        let targetID = WindowDisplayRouting.targetDisplayID(
            displays: displays,
            mouseLocation: NSEvent.mouseLocation,
            lastUsedDisplayID: placementStore.lastUsedDisplayID,
            mainDisplayID: NSScreen.main?.stableDisplayID
        )
        return displays.first { $0.id == targetID }
    }

    private func currentDisplay() -> WindowDisplay? {
        WindowDisplay.connected.first { $0.id == window.screen?.stableDisplayID }
    }

    private func observeConfigurationChanges() {
        configStore.$configuration
            .map(\.panelSizePreference)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] preference in
                guard let self, !self.isResettingFrame else { return }
                self.resizeToPreferredContentSize(
                    preference: preference,
                    animated: false
                )
                if self.hasAppliedInitialPlacement, !self.hasUserFrameChange,
                   !self.window.inLiveResize, let display = self.currentDisplay() {
                    self.placementStore.recordSettledFrame(self.window.frame, on: display)
                }
            }
            .store(in: &cancellables)
    }

    private func observeWindowLevel() {
        let notifications = NotificationCenter.default
        // A focused Settings window or modal must stay reachable in front of a pinned workspace.
        let canFloat = notifications.publisher(for: NSWindow.didBecomeKeyNotification)
            .map { [weak window] in ($0.object as? NSWindow) === window }
            .merge(with: notifications.publisher(for: NSApplication.didResignActiveNotification).map { _ in true })
            .prepend(!NSApp.isActive || NSApp.keyWindow == nil || NSApp.keyWindow === window)
            .removeDuplicates()
        configStore.$configuration.map(\.mainWindowFloatsAboveOthers).removeDuplicates()
            .combineLatest(canFloat, resizeDelegate.$isPresentingFullScreen)
            .sink { [weak window] requested, canFloat, fullScreen in
                guard let window else { return }
                let pinned = requested && !fullScreen
                // Stage Manager needs the pin to join other apps' sets on this Space.
                let behavior = pinned ? window.collectionBehavior.union(.canJoinAllApplications)
                    : window.collectionBehavior.subtracting(.canJoinAllApplications)
                if window.collectionBehavior != behavior { window.collectionBehavior = behavior }
                let level: NSWindow.Level = pinned && canFloat ? .floating : .normal
                if window.level != level { window.level = level }
            }
            .store(in: &cancellables)
    }

    private func observeScreenChanges() {
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                guard let self, self.hasAppliedInitialPlacement, !self.hasUserFrameChange else { return }
                let displays = WindowDisplay.connected
                if let display = displays.first(where: { $0.id == self.presentedDisplayID }) {
                    // Display changes must not move an editor still on a connected screen.
                    self.resizeToPreferredContentSize(on: display, animated: false)
                } else if let fallback = self.targetDisplay() {
                    self.applyPreferredPlacement(on: fallback, restoreSavedPosition: true, animated: false)
                    self.presentedDisplayID = fallback.id
                }
            }
            .store(in: &cancellables)
    }

    @discardableResult
    private func applyPreferredPlacement(on display: WindowDisplay, restoreSavedPosition: Bool, animated: Bool) -> NSRect {
        let contentSize = Self.contentSize(
            preference: configStore.configuration.panelSizePreference,
            visibleFrame: display.visibleFrame
        )
        let frameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize)).size
        let savedFrame = restoreSavedPosition
            ? placementStore.position(for: display.id)?.frame(size: frameSize, visibleFrame: display.visibleFrame)
            : nil
        let preferredFrame = savedFrame ?? PanelPlacement.frame(
            frameSize: frameSize,
            screenFrame: display.frame,
            visibleFrame: display.visibleFrame
        )
        let targetFrame = PanelPlacement.constrainedFrame(
            preferredFrame,
            screenFrame: display.frame,
            visibleFrame: display.visibleFrame
        )
        setFrame(targetFrame, animated: animated)
        return targetFrame
    }

    private func setFrame(_ frame: NSRect, animated: Bool) {
        // Delegate notifications also fire for our own placement and display recovery.
        // Only a subsequent user drag or live resize may save a new position.
        isApplyingFrame = true
        defer { isApplyingFrame = false }
        window.setFrame(frame, display: true, animate: animated)
    }

    private func flushPendingUserMove() {
        guard hasUserFrameChange else { return }
        finishUserFrameChange(persistSize: false)
    }

    private func scheduleSettledMove() {
        guard hasUserFrameChange, !isApplyingFrame else { return }
        settledMoveTask?.cancel()
        settledMoveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            guard let self else { return }
            if NSEvent.pressedMouseButtons & 1 != 0 {
                self.scheduleSettledMove()
            } else {
                self.finishUserFrameChange(persistSize: false)
            }
        }
    }

    private func finishUserFrameChange(persistSize: Bool) {
        guard !isApplyingFrame, !window.styleMask.contains(.fullScreen),
              let display = currentDisplay() else { return }
        settledMoveTask?.cancel()
        settledMoveTask = nil
        hasUserFrameChange = false
        presentedDisplayID = display.id
        if persistSize {
            let contentSize = window.contentRect(forFrameRect: window.frame).size
            let available = PanelPresentation.availableContentArea(
                visibleWidth: Int(display.visibleFrame.width.rounded()),
                visibleHeight: Int(display.visibleFrame.height.rounded())
            )
            let preference = PanelPresentation.sizePreference(
                contentSize: PanelContentSize(width: Int(contentSize.width.rounded()), height: Int(contentSize.height.rounded())),
                availableWidth: available.width,
                availableHeight: available.height
            )
            if configStore.configuration.panelSizePreference != preference {
                configStore.configuration.panelSizePreference = preference
                configStore.save()
            }
        } else {
            // A completed drag onto another display adopts its percentage-based size.
            resizeToPreferredContentSize(on: display, animated: false)
        }
        placementStore.recordSettledFrame(window.frame, on: display)
    }

    private func resizeToPreferredContentSize(
        preference: PanelSizePreference? = nil,
        on display: WindowDisplay? = nil,
        animated: Bool
    ) {
        guard !window.styleMask.contains(.fullScreen),
              let display = display ?? currentDisplay() else { return }

        let contentSize = Self.contentSize(
            preference: preference ?? configStore.configuration.panelSizePreference,
            visibleFrame: display.visibleFrame
        )
        let targetFrameSize = window.frameRect(
            forContentRect: NSRect(origin: .zero, size: contentSize)
        ).size
        let currentFrame = window.frame
        let framePreservingTopLeadingCorner = PanelPlacement.framePreservingTopLeadingCorner(
            currentFrame,
            newSize: targetFrameSize
        )
        let targetFrame = PanelPlacement.constrainedFrame(
            framePreservingTopLeadingCorner,
            screenFrame: display.frame,
            visibleFrame: display.visibleFrame
        )

        guard !Self.framesAreEffectivelyEqual(currentFrame, targetFrame) else { return }
        setFrame(targetFrame, animated: animated)
    }

    private static func framesAreEffectivelyEqual(_ lhs: NSRect, _ rhs: NSRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 0.5
            && abs(lhs.minY - rhs.minY) < 0.5
            && abs(lhs.width - rhs.width) < 0.5
            && abs(lhs.height - rhs.height) < 0.5
    }

    private static func contentSize(
        preference: PanelSizePreference,
        visibleFrame: NSRect?
    ) -> NSSize {
        let availableContentArea = availableContentArea(visibleFrame: visibleFrame)
        let preferredSize = PanelPresentation.contentSize(
            preference: preference,
            availableWidth: availableContentArea?.width,
            availableHeight: availableContentArea?.height
        )

        return NSSize(
            width: preferredSize.width,
            height: preferredSize.height
        )
    }

    private static func availableContentArea(visibleFrame: NSRect?) -> PanelContentSize? {
        visibleFrame.map {
            PanelPresentation.availableContentArea(
                visibleWidth: Int($0.width.rounded()),
                visibleHeight: Int($0.height.rounded())
            )
        }
    }
}

private struct UpdateReminder: View {
    let version: String
    @ObservedObject var updates: ApplicationUpdater

    var body: some View {
        HStack(spacing: 8) {
            Text("v\(version) ready")
                .font(ZDraftTheme.Typography.helper)
                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
            Button("Later", action: updates.deferRestart)
                .buttonStyle(.plain)
                .help("Install when you quit zdraft")
            Button("Restart to Update", action: updates.performAction)
                .buttonStyle(.borderedProminent)
                .tint(ZDraftTheme.Palette.accent)
                .accessibilityIdentifier("restart-to-update")
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(updates.restarting)
        .padding(.trailing, 10)
    }
}

@MainActor
final class MainWindow: NSWindow {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        collectionBehavior = [.fullScreenPrimary]
        tabbingMode = .disallowed
    }
}

@MainActor
private final class MainWindowFrameDelegate: NSObject, NSWindowDelegate {
    @Published private(set) var isPresentingFullScreen = false
    var onWillMove: (() -> Void)?
    var onDidMove: (() -> Void)?
    var onEndLiveResize: (() -> Void)?
    var onDidExitFullScreen: (() -> Void)?

    func windowWillMove(_ notification: Notification) { onWillMove?() }
    func windowDidMove(_ notification: Notification) { onDidMove?() }
    func windowDidEndLiveResize(_ notification: Notification) { onEndLiveResize?() }
    func windowWillEnterFullScreen(_ notification: Notification) { isPresentingFullScreen = true }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { isPresentingFullScreen = false }
    func windowDidExitFullScreen(_ notification: Notification) {
        isPresentingFullScreen = false
        onDidExitFullScreen?()
    }
}

enum PanelPlacement {
    static func framePreservingTopLeadingCorner(
        _ currentFrame: NSRect,
        newSize: NSSize
    ) -> NSRect {
        NSRect(
            x: currentFrame.minX,
            y: currentFrame.maxY - newSize.height,
            width: newSize.width,
            height: newSize.height
        )
    }

    static func frame(
        frameSize: NSSize,
        screenFrame: NSRect,
        visibleFrame: NSRect,
        dockConfiguration: DockConfiguration = .current
    ) -> NSRect {
        let safeFrame = safeFrame(
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            dockConfiguration: dockConfiguration
        )

        let size = NSSize(
            width: min(frameSize.width, safeFrame.width),
            height: min(frameSize.height, safeFrame.height)
        )
        let preferredX = safeFrame.midX - size.width / 2
        let x = clamped(preferredX, lowerBound: safeFrame.minX, upperBound: safeFrame.maxX - size.width)

        // Center the whole window in the usable area, with clearance for the Dock.
        let preferredY = safeFrame.maxY
            - safeFrame.height * CGFloat(PanelPresentation.defaultVerticalCenterFractionFromTop)
            - size.height / 2
        let y = clamped(
            preferredY,
            lowerBound: safeFrame.minY,
            upperBound: safeFrame.maxY - size.height
        )

        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }

    static func constrainedFrame(
        _ frame: NSRect,
        screenFrame: NSRect,
        visibleFrame: NSRect,
        dockConfiguration: DockConfiguration = .current
    ) -> NSRect {
        let safeFrame = safeFrame(
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            dockConfiguration: dockConfiguration
        )
        let size = NSSize(
            width: min(frame.width, safeFrame.width),
            height: min(frame.height, safeFrame.height)
        )
        let x = clamped(
            frame.minX,
            lowerBound: safeFrame.minX,
            upperBound: safeFrame.maxX - size.width
        )
        let y = clamped(
            frame.minY,
            lowerBound: safeFrame.minY,
            upperBound: safeFrame.maxY - size.height
        )
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }

    private static func safeFrame(
        screenFrame: NSRect,
        visibleFrame: NSRect,
        dockConfiguration: DockConfiguration
    ) -> NSRect {
        let margin = CGFloat(PanelPresentation.screenMargin)
        return dockAwareFrame(
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            dockConfiguration: dockConfiguration
        ).insetBy(dx: margin, dy: margin)
    }

    private static func dockAwareFrame(
        screenFrame: NSRect,
        visibleFrame: NSRect,
        dockConfiguration: DockConfiguration
    ) -> NSRect {
        var frame = visibleFrame
        let hiddenDockClearance = dockConfiguration.hiddenDockClearance

        switch dockConfiguration.orientation {
        case .bottom:
            // visibleFrame excludes a visible Dock. When auto-hide is enabled AppKit reports almost
            // no inset, so reserve a small strip to avoid placing the panel on top of the Dock reveal zone.
            let visibleDockInset = max(0, visibleFrame.minY - screenFrame.minY)
            let bottomInset = visibleDockInset > 1 ? visibleDockInset : hiddenDockClearance
            frame.origin.y = screenFrame.minY + bottomInset
            frame.size.height = max(0, visibleFrame.maxY - frame.minY)
        case .left:
            // A real left/right Dock already shrinks visibleFrame; only synthesize clearance when
            // the inset is effectively zero, which indicates an auto-hidden Dock.
            let visibleDockInset = max(0, visibleFrame.minX - screenFrame.minX)
            guard visibleDockInset <= 1 else { break }
            frame.origin.x = screenFrame.minX + hiddenDockClearance
            frame.size.width = max(0, visibleFrame.maxX - frame.minX)
        case .right:
            // Keep the right edge away from the hidden Dock without moving the origin, so centered
            // placement continues to use the same coordinate base.
            let visibleDockInset = max(0, screenFrame.maxX - visibleFrame.maxX)
            guard visibleDockInset <= 1 else { break }
            frame.size.width = max(0, screenFrame.maxX - hiddenDockClearance - frame.minX)
        }

        return frame
    }

    private static func clamped(_ value: CGFloat, lowerBound: CGFloat, upperBound: CGFloat) -> CGFloat {
        guard upperBound >= lowerBound else { return lowerBound }
        return min(max(value, lowerBound), upperBound)
    }
}

struct DockConfiguration {
    let orientation: DockOrientation
    let tileSize: CGFloat

    static var current: DockConfiguration {
        let defaults = UserDefaults(suiteName: "com.apple.dock")
        let orientation = DockOrientation(rawValue: defaults?.string(forKey: "orientation") ?? "") ?? .bottom
        let configuredTileSize = defaults?.double(forKey: "tilesize") ?? 0
        let tileSize = configuredTileSize > 0 ? configuredTileSize : 64

        return DockConfiguration(orientation: orientation, tileSize: CGFloat(tileSize))
    }

    var hiddenDockClearance: CGFloat {
        // The Dock can reveal beyond its configured tile size because of padding and magnification.
        // Bound the reserve so tiny and very large Dock settings still produce usable panel space.
        min(max(tileSize + 20, 56), 128)
    }
}

enum DockOrientation: String {
    case bottom
    case left
    case right
}
