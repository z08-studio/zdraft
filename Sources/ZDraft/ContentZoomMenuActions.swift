import AppKit
import ZDraftCore

/// Shared reading size for the workspace and independent writing window.
@MainActor
final class ContentZoomMenuActions: NSObject, NSMenuItemValidation {
    private let configStore: ConfigStore
    private let canZoom: () -> Bool

    init(configStore: ConfigStore, canZoom: @escaping () -> Bool) {
        self.configStore = configStore
        self.canZoom = canZoom
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.addItem(item("Zoom In", action: #selector(zoomIn), key: "+"))
        // Also support the unshifted equal key used by standard Mac content zoom.
        let equal = item("Zoom In", action: #selector(zoomIn), key: "=")
        equal.isHidden = true
        equal.allowsKeyEquivalentWhenHidden = true
        menu.addItem(equal)
        menu.addItem(item("Zoom Out", action: #selector(zoomOut), key: "-"))
        menu.addItem(.separator())
        menu.addItem(item("Actual Size", action: #selector(resetZoom), key: "0"))
        return menu
    }

    private func item(_ title: String, action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = .command
        item.target = self
        return item
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard canZoom() else { return false }
        let percentage = configStore.configuration.editorZoomPercentage
        switch menuItem.action {
        case #selector(zoomIn): return percentage < AppConfiguration.maximumEditorZoomPercentage
        case #selector(zoomOut): return percentage > AppConfiguration.minimumEditorZoomPercentage
        case #selector(resetZoom): return percentage != AppConfiguration.defaultEditorZoomPercentage
        default: return false
        }
    }

    @objc func zoomIn() {
        setZoom(configStore.configuration.editorZoomPercentage + AppConfiguration.editorZoomStep)
    }

    @objc func zoomOut() {
        setZoom(configStore.configuration.editorZoomPercentage - AppConfiguration.editorZoomStep)
    }

    @objc func resetZoom() {
        setZoom(AppConfiguration.defaultEditorZoomPercentage)
    }

    private func setZoom(_ percentage: Int) {
        guard canZoom() else { return }
        let normalized = AppConfiguration.normalizedEditorZoomPercentage(percentage)
        guard normalized != configStore.configuration.editorZoomPercentage else { return }
        configStore.configuration.editorZoomPercentage = normalized
        if !configStore.save() { NSSound.beep() }
    }
}
