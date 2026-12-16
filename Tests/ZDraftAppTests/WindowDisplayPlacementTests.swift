import AppKit
import XCTest
import ZDraftCore
@testable import ZDraft

final class WindowDisplayPlacementTests: XCTestCase {
    private let primary = WindowDisplay(
        id: "primary", name: "Main display",
        frame: NSRect(x: 0, y: 0, width: 1_440, height: 900),
        visibleFrame: NSRect(x: 0, y: 80, width: 1_440, height: 795)
    )
    private let secondary = WindowDisplay(
        id: "secondary", name: "External display",
        frame: NSRect(x: -1_920, y: -300, width: 1_920, height: 1_080),
        visibleFrame: NSRect(x: -1_920, y: -220, width: 1_920, height: 975)
    )

    func testFirstLaunchUsesMouseDisplayIncludingDockArea() {
        XCTAssertEqual(target(mouse: NSPoint(x: -1_000, y: -280)), "secondary")
        XCTAssertEqual(target(mouse: NSPoint(x: 400, y: 800)), "primary")
    }

    func testLastUsedDisplayTakesPriorityOverMouseInEitherDirection() {
        XCTAssertEqual(target(mouse: NSPoint(x: 400, y: 400), lastUsed: "secondary"), "secondary")
        XCTAssertEqual(target(mouse: NSPoint(x: -1_000, y: 0), lastUsed: "primary"), "primary")
    }

    func testUnavailableLastDisplayFallsBackToMouseThenMainThenAnyAvailableDisplay() {
        XCTAssertEqual(target(mouse: NSPoint(x: -50, y: 0), lastUsed: "offline"), "secondary")
        XCTAssertEqual(target(mouse: NSPoint(x: 10_000, y: 10_000), lastUsed: "offline"), "primary")
        XCTAssertEqual(WindowDisplayRouting.targetDisplayID(
            displays: [secondary], mouseLocation: NSPoint(x: 10_000, y: 10_000),
            lastUsedDisplayID: "offline", mainDisplayID: "primary"
        ), "secondary")
        XCTAssertNil(WindowDisplayRouting.targetDisplayID(
            displays: [], mouseLocation: .zero,
            lastUsedDisplayID: "offline", mainDisplayID: "primary"
        ))
    }

    func testSavedPositionAdaptsToDisplayRearrangementAndWindowSize() {
        let originalFrame = NSRect(x: -1_750, y: 55, width: 900, height: 500)
        let position = SavedWindowPosition(frame: originalFrame, visibleFrame: secondary.visibleFrame)
        XCTAssertEqual(position.frame(size: originalFrame.size, visibleFrame: secondary.visibleFrame), originalFrame)
        let rearrangedVisibleFrame = NSRect(x: 1_440, y: 80, width: 1_600, height: 900)
        let restored = position.frame(size: NSSize(width: 800, height: 450), visibleFrame: rearrangedVisibleFrame)
        XCTAssertEqual((restored.minX - rearrangedVisibleFrame.minX) / 800, 170.0 / 1020, accuracy: 0.001)
        XCTAssertEqual((rearrangedVisibleFrame.maxY - restored.maxY) / 450, 200.0 / 475, accuracy: 0.001)
        XCTAssertTrue(rearrangedVisibleFrame.contains(restored))
    }

    func testSavedPositionHandlesOversizedAndOffscreenFrames() {
        let saved = SavedWindowPosition(
            frame: NSRect(x: -9_000, y: 9_000, width: 2_000, height: 1_200),
            visibleFrame: primary.visibleFrame
        )
        let restored = saved.frame(size: NSSize(width: 800, height: 400), visibleFrame: primary.visibleFrame)
        XCTAssertEqual(restored.minX, primary.visibleFrame.minX)
        XCTAssertEqual(restored.maxY, primary.visibleFrame.maxY)
    }

    @MainActor
    func testPositionsSurviveRelaunchStayPerDisplayAndIsolateBuildChannels() throws {
        let suite = "WindowDisplayPlacementTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let development = ApplicationEnvironment(infoDictionary: [:])
        let production = ApplicationEnvironment(infoDictionary: ["ZDraftBuildChannel": "production"])
        let first = WindowPlacementStore(defaults: defaults, environment: development)
        let frame = NSRect(x: 100, y: 150, width: 850, height: 400)
        first.recordSettledFrame(frame, on: primary)
        first.recordDisplayUse(secondary.id)
        XCTAssertNil(first.position(for: secondary.id), "Showing a display must not save a transient frame")
        let secondaryFrame = NSRect(x: -1_800, y: -100, width: 1_000, height: 500)
        first.recordSettledFrame(secondaryFrame, on: secondary)
        let reopened = WindowPlacementStore(defaults: defaults, environment: development)
        XCTAssertEqual(reopened.lastUsedDisplayID, secondary.id)
        XCTAssertEqual(target(lastUsed: reopened.lastUsedDisplayID), secondary.id)
        XCTAssertEqual(reopened.position(for: primary.id)?.frame(size: frame.size, visibleFrame: primary.visibleFrame), frame)
        XCTAssertEqual(reopened.position(for: secondary.id)?.frame(size: secondaryFrame.size, visibleFrame: secondary.visibleFrame), secondaryFrame)
        let productionStore = WindowPlacementStore(defaults: defaults, environment: production)
        XCTAssertNil(productionStore.lastUsedDisplayID)
        XCTAssertNil(productionStore.position(for: primary.id))
    }

    private func target(
        mouse: NSPoint = NSPoint(x: 400, y: 400),
        lastUsed: String? = nil
    ) -> String? {
        WindowDisplayRouting.targetDisplayID(
            displays: [primary, secondary], mouseLocation: mouse,
            lastUsedDisplayID: lastUsed, mainDisplayID: primary.id
        )
    }
}
