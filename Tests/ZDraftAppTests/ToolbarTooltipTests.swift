import AppKit
import SwiftUI
import XCTest
@testable import ZDraft

@MainActor
final class ToolbarTooltipTests: XCTestCase {
    func testTooltipPrefersAboveTheControl() {
        let frame = ZDraftTooltipPlacement.frame(
            anchorRect: NSRect(x: 500, y: 300, width: 28, height: 28),
            tooltipSize: NSSize(width: 220, height: 50),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_200, height: 800)
        )

        XCTAssertEqual(frame.origin.x, 404, accuracy: 0.001)
        XCTAssertEqual(frame.origin.y, 334, accuracy: 0.001)
    }

    func testTooltipMovesBelowWhenTheScreenTopIsConstrained() {
        let frame = ZDraftTooltipPlacement.frame(
            anchorRect: NSRect(x: 500, y: 760, width: 28, height: 28),
            tooltipSize: NSSize(width: 220, height: 50),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_200, height: 800)
        )

        XCTAssertEqual(frame.origin.y, 704, accuracy: 0.001)
    }

    func testTooltipStaysWithinHorizontalScreenBounds() {
        let frame = ZDraftTooltipPlacement.frame(
            anchorRect: NSRect(x: 1_180, y: 300, width: 28, height: 28),
            tooltipSize: NSSize(width: 220, height: 50),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_200, height: 800)
        )

        XCTAssertEqual(frame.maxX, 1_192, accuracy: 0.001)
    }

    func testMessageTimeAndAgeDoNotInstallHoverTargets() throws {
        let reference = try Date("2026-12-03T05:06:00Z", strategy: .iso8601)
        let earlier = try Date("2025-12-03T05:06:00Z", strategy: .iso8601)
        let host = NSHostingView(rootView: VStack {
            MessageTimestamp(updatedAt: reference, referenceDate: reference)
            MessageTimestamp(updatedAt: earlier, referenceDate: reference)
        })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()

        let views = descendants(of: host)
        XCTAssertFalse(views.contains { $0.identifier?.rawValue == "ZDraftToolbarTooltipAnchorView" })
        XCTAssertFalse(views.contains { $0.toolTip != nil })
    }

    func testModifierInstallsWorkingHoverAnchorsForDisabledAndEnabledControls() async throws {
        let presenter = ZDraftToolbarTooltipPresenter()
        let host = NSHostingView(
            rootView: HStack {
                Button("Polish") {}
                    .disabled(true)
                    .zDraftToolbarTooltip(
                        ZDraftToolbarTooltip(
                            "Polish draft",
                            detail: "Uses this draft, writing preferences, and local memory",
                            shortcut: "⌘P"
                        ),
                        presenter: presenter
                    )

                Button("Copy") {}
                    .zDraftToolbarTooltip(
                        ZDraftToolbarTooltip("Copy draft"),
                        presenter: presenter
                    )
            }
            .frame(width: 180, height: 32)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 240, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            presenter.hideImmediately()
            window.close()
        }

        host.layoutSubtreeIfNeeded()
        let anchors = descendants(of: host).filter {
            $0.identifier?.rawValue == "ZDraftToolbarTooltipAnchorView"
        }
        XCTAssertEqual(anchors.count, 2)
        XCTAssertTrue(anchors.allSatisfy { $0.bounds.width > 0 && $0.bounds.height > 0 })
        XCTAssertTrue(anchors.allSatisfy { !$0.trackingAreas.isEmpty })
        XCTAssertTrue(anchors.allSatisfy { $0.hitTest(.zero) == nil })

        let disabledControlAnchor = try XCTUnwrap(anchors.first)
        disabledControlAnchor.mouseEntered(
            with: try pointerEvent(.mouseEntered, window: window)
        )
        try await waitUntil { window.childWindows?.count == 1 }

        XCTAssertEqual(window.childWindows?.count, 1)

        disabledControlAnchor.mouseExited(
            with: try pointerEvent(.mouseExited, window: window)
        )
        try await waitUntil { window.childWindows?.isEmpty ?? true }

        XCTAssertTrue(window.childWindows?.isEmpty ?? true)
    }

    func testPresenterReusesAndDismissesOneWindowLevelTooltip() async throws {
        let presenter = ZDraftToolbarTooltipPresenter()
        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 240, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let firstElementID = UUID()
        let secondElementID = UUID()
        defer {
            presenter.hideImmediately()
            window.close()
        }

        presenter.pointerEntered(
            elementID: firstElementID,
            tooltip: ZDraftToolbarTooltip(
                "Polish draft",
                detail: "Uses this draft, writing preferences, and local memory",
                shortcut: "⌘P"
            ),
            anchorRect: NSRect(x: 240, y: 240, width: 32, height: 32),
            ownerWindow: window
        )
        try await waitUntil { window.childWindows?.count == 1 }

        let firstTooltipWindow = try XCTUnwrap(window.childWindows?.first)
        XCTAssertEqual(window.childWindows?.count, 1)
        XCTAssertGreaterThan(firstTooltipWindow.frame.width, 80)
        XCTAssertGreaterThan(firstTooltipWindow.frame.height, 20)
        let firstTooltipContent = firstTooltipWindow.contentView

        presenter.pointerEntered(
            elementID: secondElementID,
            tooltip: ZDraftToolbarTooltip("Copy draft"),
            anchorRect: NSRect(x: 280, y: 240, width: 32, height: 32),
            ownerWindow: window
        )
        presenter.pointerExited(elementID: firstElementID)
        try await waitUntil { firstTooltipWindow.contentView !== firstTooltipContent }

        let secondTooltipWindow = try XCTUnwrap(window.childWindows?.first)
        XCTAssertEqual(window.childWindows?.count, 1)
        XCTAssertTrue(firstTooltipWindow === secondTooltipWindow)

        presenter.pointerExited(elementID: secondElementID)
        try await waitUntil { window.childWindows?.isEmpty ?? true }

        XCTAssertTrue(window.childWindows?.isEmpty ?? true)
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func waitUntil(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), "Tooltip did not reach the expected state", file: file, line: line)
    }

    private func pointerEvent(_ type: NSEvent.EventType, window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.enterExitEvent(
                with: type,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                trackingNumber: 0,
                userData: nil
            )
        )
    }
}
