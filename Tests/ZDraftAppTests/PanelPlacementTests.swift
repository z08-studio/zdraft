import AppKit
import XCTest
@testable import ZDraft

final class PanelPlacementTests: XCTestCase {
    func testDefaultWindowCentersInUsableAreaAboveVisibleDock() {
        let frame = PanelPlacement.frame(
            frameSize: NSSize(width: 850, height: 385.5),
            screenFrame: NSRect(x: 0, y: 0, width: 1_440, height: 900),
            visibleFrame: NSRect(x: 0, y: 80, width: 1_440, height: 795),
            dockConfiguration: DockConfiguration(orientation: .bottom, tileSize: 64)
        )
        let safeFrame = NSRect(x: 12, y: 92, width: 1_416, height: 771)

        XCTAssertEqual(frame.minX, 295, accuracy: 0.001)
        XCTAssertEqual(frame.minY, 284.75, accuracy: 0.001)
        XCTAssertEqual(frame.midX, safeFrame.midX, accuracy: 0.001)
        XCTAssertEqual(frame.midY, safeFrame.midY, accuracy: 0.001)
        XCTAssertEqual(safeFrame.maxY - frame.maxY, frame.minY - safeFrame.minY, accuracy: 0.001)
        XCTAssertTrue(safeFrame.contains(frame))
    }

    func testDefaultPlacementRespectsHiddenAndSideDockClearance() {
        let screenFrame = NSRect(x: 0, y: 0, width: 1_440, height: 900)
        let cases: [(name: String, orientation: DockOrientation, visibleFrame: NSRect, safeFrame: NSRect)] = [
            (
                "hidden bottom",
                .bottom,
                NSRect(x: 0, y: 0, width: 1_440, height: 875),
                NSRect(x: 12, y: 96, width: 1_416, height: 767)
            ),
            (
                "hidden left",
                .left,
                NSRect(x: 0, y: 0, width: 1_440, height: 875),
                NSRect(x: 96, y: 12, width: 1_332, height: 851)
            ),
            (
                "hidden right",
                .right,
                NSRect(x: 0, y: 0, width: 1_440, height: 875),
                NSRect(x: 12, y: 12, width: 1_332, height: 851)
            ),
            (
                "visible left",
                .left,
                NSRect(x: 80, y: 0, width: 1_360, height: 875),
                NSRect(x: 92, y: 12, width: 1_336, height: 851)
            ),
            (
                "visible right",
                .right,
                NSRect(x: 0, y: 0, width: 1_360, height: 875),
                NSRect(x: 12, y: 12, width: 1_336, height: 851)
            ),
        ]

        for fixture in cases {
            let frame = PanelPlacement.frame(
                frameSize: NSSize(width: 850, height: 400),
                screenFrame: screenFrame,
                visibleFrame: fixture.visibleFrame,
                dockConfiguration: DockConfiguration(orientation: fixture.orientation, tileSize: 64)
            )

            XCTAssertEqual(frame.size, NSSize(width: 850, height: 400), fixture.name)
            XCTAssertEqual(frame.midX, fixture.safeFrame.midX, accuracy: 0.001, fixture.name)
            XCTAssertEqual(frame.midY, fixture.safeFrame.midY, accuracy: 0.001, fixture.name)
            XCTAssertTrue(fixture.safeFrame.contains(frame), fixture.name)
        }
    }

    func testDefaultPlacementUsesSecondaryDisplayCoordinates() {
        let frame = PanelPlacement.frame(
            frameSize: NSSize(width: 850, height: 385.5),
            screenFrame: NSRect(x: -1_920, y: -450, width: 1_440, height: 900),
            visibleFrame: NSRect(x: -1_920, y: -370, width: 1_440, height: 795),
            dockConfiguration: DockConfiguration(orientation: .bottom, tileSize: 64)
        )

        XCTAssertEqual(frame.minX, -1_625, accuracy: 0.001)
        XCTAssertEqual(frame.minY, -165.25, accuracy: 0.001)
        XCTAssertEqual(frame.size, NSSize(width: 850, height: 385.5))
        XCTAssertTrue(NSRect(x: -1_908, y: -358, width: 1_416, height: 771).contains(frame))
    }

    func testTallAndOversizedWindowsFitInsideTheSafeDisplayArea() {
        let cases: [(requestedSize: NSSize, expectedFrame: NSRect)] = [
            (
                NSSize(width: 850, height: 740),
                NSRect(x: 295, y: 107.5, width: 850, height: 740)
            ),
            (
                NSSize(width: 1_600, height: 1_000),
                NSRect(x: 12, y: 92, width: 1_416, height: 771)
            ),
        ]

        for fixture in cases {
            let frame = PanelPlacement.frame(
                frameSize: fixture.requestedSize,
                screenFrame: NSRect(x: 0, y: 0, width: 1_440, height: 900),
                visibleFrame: NSRect(x: 0, y: 80, width: 1_440, height: 795),
                dockConfiguration: DockConfiguration(orientation: .bottom, tileSize: 64)
            )

            XCTAssertEqual(frame, fixture.expectedFrame)
        }
    }

    func testSmallDisplayKeepsTheWholeWindowAboveTheHiddenDock() {
        let frame = PanelPlacement.frame(
            frameSize: NSSize(width: 720, height: 360),
            screenFrame: NSRect(x: 0, y: 0, width: 500, height: 400),
            visibleFrame: NSRect(x: 0, y: 0, width: 500, height: 387),
            dockConfiguration: DockConfiguration(orientation: .bottom, tileSize: 64)
        )

        XCTAssertEqual(frame, NSRect(x: 12, y: 96, width: 476, height: 279))
    }
}
