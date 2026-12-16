import AppKit
import ZDraftCore

struct WindowDisplay: Identifiable, Equatable {
    let id: String
    let name: String
    let frame: NSRect
    let visibleFrame: NSRect

    @MainActor
    static var connected: [WindowDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.stableDisplayID else { return nil }
            return WindowDisplay(id: id, name: screen.localizedName, frame: screen.frame, visibleFrame: screen.visibleFrame)
        }
    }
}

extension NSScreen {
    var stableDisplayID: String? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

enum WindowDisplayRouting {
    static func targetDisplayID(
        displays: [WindowDisplay],
        mouseLocation: NSPoint,
        lastUsedDisplayID: String?,
        mainDisplayID: String?
    ) -> String? {
        let available = Set(displays.map(\.id))
        if let lastUsedDisplayID, available.contains(lastUsedDisplayID) { return lastUsedDisplayID }
        if let mouseDisplay = displays.first(where: { $0.frame.contains(mouseLocation) }) {
            return mouseDisplay.id
        }
        if let mainDisplayID, available.contains(mainDisplayID) { return mainDisplayID }
        return displays.first?.id
    }
}

struct SavedWindowPosition: Codable, Equatable {
    let horizontalFraction: Double
    let verticalFractionFromTop: Double

    init(frame: NSRect, visibleFrame: NSRect) {
        horizontalFraction = Self.fraction(frame.minX - visibleFrame.minX, over: visibleFrame.width - frame.width)
        verticalFractionFromTop = Self.fraction(visibleFrame.maxY - frame.maxY, over: visibleFrame.height - frame.height)
    }

    func frame(size: NSSize, visibleFrame: NSRect) -> NSRect {
        NSRect(
            x: visibleFrame.minX + max(0, visibleFrame.width - size.width) * Self.clamped(horizontalFraction),
            y: visibleFrame.maxY - size.height - max(0, visibleFrame.height - size.height) * Self.clamped(verticalFractionFromTop),
            width: size.width,
            height: size.height
        )
    }

    private static func fraction(_ value: CGFloat, over total: CGFloat) -> Double {
        guard total > 0 else { return 0 }
        return Double(clamped(Double(value / total)))
    }

    private static func clamped(_ value: Double) -> CGFloat {
        guard value.isFinite else { return 0 }
        return CGFloat(min(max(value, 0), 1))
    }
}

@MainActor
final class WindowPlacementStore {
    private struct State: Codable {
        var lastUsedDisplayID: String?
        var positions: [String: SavedWindowPosition] = [:]
    }

    private let defaults: UserDefaults
    private let key: String
    private var state: State

    init(defaults: UserDefaults = .standard, environment: ApplicationEnvironment = .current) {
        self.defaults = defaults
        key = "\(environment.bundleIdentifier).MainWindow.Placement.v1"
        state = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    var lastUsedDisplayID: String? { state.lastUsedDisplayID }

    func position(for displayID: String) -> SavedWindowPosition? { state.positions[displayID] }

    func recordDisplayUse(_ displayID: String) {
        guard state.lastUsedDisplayID != displayID else { return }
        state.lastUsedDisplayID = displayID
        save()
    }

    func recordSettledFrame(_ frame: NSRect, on display: WindowDisplay) {
        let position = SavedWindowPosition(frame: frame, visibleFrame: display.visibleFrame)
        guard state.positions[display.id] != position || state.lastUsedDisplayID != display.id else { return }
        state.positions[display.id] = position
        state.lastUsedDisplayID = display.id
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: key) }
    }
}
