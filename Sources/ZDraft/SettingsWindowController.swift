import AppKit
import ZDraftCore
import SwiftUI

@MainActor
final class SettingsWindowController {
    private let window: NSWindow

    init<Content: View>(rootView: Content) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        window.title = "\(ApplicationEnvironment.current.displayName) Settings"
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        ZDraftAppearance.shared.registerCanvasWindow(window)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 840, height: 560)
        window.setFrameAutosaveName(ApplicationEnvironment.current.settingsWindowAutosaveName)
        window.center()
        window.contentView = NSHostingView(rootView: rootView)
    }

    func close() { window.close() }

    func show() {
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}
