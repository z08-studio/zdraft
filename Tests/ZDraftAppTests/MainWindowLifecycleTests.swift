import AppKit
import SwiftUI
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class MainWindowLifecycleTests: XCTestCase {
    func testOpeningAgainAndReopeningAfterCloseKeepTheWindowContentAndPlacement() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appending(path: "main-window-\(UUID())")
        let suite = "MainWindowLifecycleTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        let controller = MainWindowController(
            rootView: Text("Retained workspace").frame(maxWidth: .infinity, maxHeight: .infinity),
            titlebarAccessoryView: EmptyView(),
            configStore: config,
            placementStore: WindowPlacementStore(defaults: defaults)
        )
        let window = controller.window
        defer { window.close() }
        controller.show()
        let content = try XCTUnwrap(window.contentView)
        let originalFrame = window.frame
        window.setFrameOrigin(NSPoint(x: originalFrame.minX + 20, y: originalFrame.minY + 20))
        let placedFrame = window.frame

        controller.show()
        XCTAssertTrue(window.isVisible, "Opening the focused window must never hide it")
        XCTAssertEqual(window.frame, placedFrame)
        XCTAssertTrue(window.contentView === content)

        window.performClose(nil)
        XCTAssertFalse(window.isVisible)
        controller.show()
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.frame, placedFrame)
        XCTAssertTrue(window.contentView === content, "Closing and reopening must retain the workspace")
        XCTAssertTrue(window.canBecomeMain)
    }

    func testClosingTheLastWindowKeepsTheApplicationRunning() {
        let application = NSApplication.shared
        XCTAssertFalse(AppDelegate().applicationShouldTerminateAfterLastWindowClosed(application))
    }

    func testLaunchRestoresPersistedDisplayAndPosition() throws {
        _ = NSApplication.shared
        let displays = WindowDisplay.connected
        let display = try XCTUnwrap(
            displays.first { !$0.frame.contains(NSEvent.mouseLocation) } ?? displays.first
        )
        let directory = FileManager.default.temporaryDirectory.appending(path: "main-window-\(UUID())")
        let suite = "MainWindowLifecycleTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        // Keep this visible-window test clear of Stage Manager's reserved screen edge.
        // Edge clamping is covered separately with synthetic display geometry.
        let storedFrame = NSRect(
            x: display.visibleFrame.minX + max(0, display.visibleFrame.width - 800) * 0.6,
            y: display.visibleFrame.minY + max(0, display.visibleFrame.height - 500) * 0.4,
            width: 800, height: 500
        )
        let previousPlacement = WindowPlacementStore(defaults: defaults)
        previousPlacement.recordSettledFrame(storedFrame, on: display)
        let restoredPlacement = WindowPlacementStore(defaults: defaults)
        let controller = MainWindowController(
            rootView: Text("Restored workspace").frame(maxWidth: .infinity, maxHeight: .infinity),
            titlebarAccessoryView: EmptyView(),
            configStore: config,
            placementStore: restoredPlacement
        )
        defer { controller.window.close() }

        controller.show()

        XCTAssertEqual(controller.window.screen?.stableDisplayID, display.id)
        let position = try XCTUnwrap(restoredPlacement.position(for: display.id))
        let expected = position.frame(size: controller.window.frame.size, visibleFrame: display.visibleFrame)
        XCTAssertEqual(controller.window.frame.minX, expected.minX, accuracy: 1)
        XCTAssertEqual(controller.window.frame.minY, expected.minY, accuracy: 1)
    }
}
