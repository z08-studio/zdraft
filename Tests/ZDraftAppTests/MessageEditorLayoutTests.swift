import AppKit
import SwiftUI
import XCTest
@testable import ZDraft

@MainActor
final class MessageEditorLayoutTests: XCTestCase {
    func testReducedMotionDisclosureUsesItsFinalHeightImmediately() {
        let headerHeight = MessageEditorLayout.summaryHeight
        func row(expanded: Bool) -> some View {
            VStack(spacing: 0) {
                Color.clear.frame(height: headerHeight)
                MessageDisclosureBody(isExpanded: expanded, animation: nil, onSettled: {}) {
                    Text("A short message").frame(height: 40)
                }
            }
        }
        let controller = NSHostingController(rootView: row(expanded: false))
        let size = NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
        for expanded in [false, true, false] {
            controller.rootView = row(expanded: expanded)
            XCTAssertEqual(controller.sizeThatFits(in: size).height, headerHeight + (expanded ? 40 : 0), accuracy: 1)
        }
    }

    func testSelectingVisibleMessagePreservesHeaderPositionWhenEarlierMessageCollapses() {
        let fixture = ScrollFixture()
        fixture.setHeight(400, at: 0)
        fixture.select(0)
        fixture.userScroll(to: 450)
        let clickedPosition = fixture.rows[5].frame.minY - fixture.scroll.contentView.bounds.minY
        fixture.prepareSelection(5)
        fixture.state.beginLayout()
        fixture.setHeight(MessageEditorLayout.summaryHeight, at: 0)
        fixture.setHeight(600, at: 5)
        fixture.state.endLayout()
        XCTAssertEqual(fixture.rows[5].frame.minY - fixture.scroll.contentView.bounds.minY, clickedPosition, accuracy: 1)
        let finalOffset = fixture.scroll.contentView.bounds.minY
        for _ in 0..<5 {
            fixture.state.beginLayout()
            fixture.state.endLayout()
            XCTAssertEqual(fixture.scroll.contentView.bounds.minY, finalOffset, accuracy: 0.5)
        }
    }

    func testContentGrowthKeepsReadingAnchorAndUserScrollingCancelsQueuedReveal() {
        let fixture = ScrollFixture()
        fixture.setHeight(1600, at: 5)
        fixture.select(5)
        fixture.userScroll(to: fixture.rows[5].frame.minY + 500)
        let offset = fixture.scroll.contentView.bounds.minY
        fixture.prepareSelection(5)
        fixture.state.beginLayout()
        fixture.setHeight(2200, at: 5)
        fixture.state.endLayout()
        XCTAssertEqual(fixture.scroll.contentView.bounds.minY, offset, accuracy: 0.5)
        fixture.state.requestReveal(NSRect(x: 0, y: 1800, width: 10, height: 20), in: fixture.rows[5])
        fixture.userScroll(to: offset + 100)
        fixture.state.beginLayout()
        fixture.state.endLayout()
        XCTAssertEqual(fixture.scroll.contentView.bounds.minY, offset + 100, accuracy: 0.5)
    }

    func testSessionReadingPositionRestoresAndLongMessagePinsItsHeader() {
        let fixture = ScrollFixture()
        fixture.setHeight(1600, at: 2)
        fixture.select(2)
        fixture.userScroll(to: 420)
        XCTAssertFalse(fixture.header.isHidden)
        XCTAssertEqual(fixture.header.frame.height, MessageEditorLayout.summaryHeight)
        let originalSession = fixture.sessionID
        fixture.sessionID = UUID()
        fixture.select(0)
        fixture.sessionID = originalSession
        fixture.select(2)
        XCTAssertEqual(fixture.scroll.contentView.bounds.minY, 420, accuracy: 0.5)
        fixture.userScroll(to: 0)
        XCTAssertTrue(fixture.header.isHidden)
    }

    func testCaretRevealUsesOnlyNecessaryMovementAndLeavesBottomMargin() {
        let fixture = ScrollFixture()
        fixture.setHeight(1800, at: 0)
        fixture.select(0)
        fixture.state.reveal(NSRect(x: 0, y: 200, width: 1, height: 20), in: fixture.rows[0])
        XCTAssertEqual(fixture.scroll.contentView.bounds.minY, 0, accuracy: 0.5)
        fixture.state.reveal(NSRect(x: 0, y: 800, width: 1, height: 20), in: fixture.rows[0])
        XCTAssertEqual(fixture.scroll.contentView.bounds.maxY, 844, accuracy: 0.5)
    }

    func testExplicitToDoNavigationOverridesSavedSessionAnchorAndReopensCurrentMessageAtItsHeader() {
        let fixture = ScrollFixture()
        let originalSession = fixture.sessionID
        fixture.select(1)
        fixture.userScroll(to: 220)
        fixture.sessionID = UUID()
        fixture.select(0)
        fixture.sessionID = originalSession
        fixture.state.requestNavigation(to: fixture.ids[25])
        fixture.select(25)
        let expected = fixture.rows[25].frame.minY - 12
        XCTAssertEqual(fixture.scroll.contentView.bounds.minY, expected, accuracy: 0.5)
        fixture.userScroll(to: 40)
        fixture.state.requestNavigation(to: fixture.ids[25])
        fixture.select(25)
        XCTAssertEqual(fixture.scroll.contentView.bounds.minY, expected, accuracy: 0.5)
    }

    func testMarkingAToDoKeepsTheNewLeadingRowVisibleWhenAlreadyAtTheTop() {
        let fixture = ScrollFixture()
        fixture.select(0)
        fixture.state.prepare(sessionID: fixture.sessionID, firstMessageID: fixture.ids[20],
                              selectedID: fixture.ids[0], reorderRevision: fixture.reorderRevision)
        fixture.state.beginLayout()
        let firstOrigin = fixture.rows[0].frame.origin
        for row in fixture.rows.prefix(20) { row.frame.origin.y += fixture.rows[20].frame.height }
        fixture.rows[20].frame.origin = firstOrigin
        fixture.state.endLayout()
        XCTAssertEqual(fixture.scroll.contentView.bounds.minY, 0, accuracy: 0.5)
    }
}

@MainActor
private final class ScrollFixture {
    final class Document: NSView { override var isFlipped: Bool { true } }
    let state = DraftSessionScrollState()
    let scroll = DraftSessionScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 2000))
    let header = NSView()
    let ids = (0..<50).map { _ in UUID() }
    let rows = (0..<50).map { _ in
        Document(frame: NSRect(x: 0, y: 0, width: 640, height: MessageEditorLayout.summaryHeight))
    }
    var sessionID = UUID()
    let reorderRevision = UUID()

    init() {
        scroll.borderType = .noBorder
        scroll.documentView = document
        scroll.positionState = state
        state.attach(scroll, pinnedHeader: header)
        for (id, row) in zip(ids, rows) {
            document.addSubview(row)
            state.register(row, for: id)
        }
        setHeight(MessageEditorLayout.summaryHeight, at: 0)
        state.beginLayout()
        state.endLayout()
    }

    func setHeight(_ height: CGFloat, at index: Int) {
        rows[index].frame.size.height = height
        var y: CGFloat = 0
        for row in rows { row.frame.origin.y = y; y += row.frame.height }
        document.frame.size.height = y
    }

    func prepareSelection(_ index: Int) {
        state.prepare(sessionID: sessionID, firstMessageID: ids.first, selectedID: ids[index], reorderRevision: reorderRevision)
    }
    func select(_ index: Int) {
        prepareSelection(index)
        state.beginLayout()
        state.endLayout()
    }
    func userScroll(to y: CGFloat) {
        state.userDidScroll()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}
