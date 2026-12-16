import XCTest
import AppKit
import Combine
@testable import ZDraft

@MainActor
final class DraftReorderingTests: XCTestCase {
    private let sessionID = UUID()
    private let ids = [UUID(), UUID(), UUID(), UUID()]

    func testHoverOnlyPreviewsInsertionAndDropCommitsOnce() {
        let state = DraftReorderingState()
        state.begin(DraftOrderItem(sessionID: sessionID, draftID: ids[0]))
        var moves: [(UUID, UUID?)] = []

        XCTAssertTrue(state.update(draftID: ids[2], edge: .before, sessionID: sessionID, orderedDraftIDs: ids))
        XCTAssertEqual(state.placement, DraftReorderPlacement(draftID: ids[2], edge: .before))
        XCTAssertTrue(state.update(draftID: ids[2], edge: .after, sessionID: sessionID, orderedDraftIDs: ids))
        XCTAssertTrue(moves.isEmpty)
        XCTAssertTrue(state.finish(sessionID: sessionID, orderedDraftIDs: ids) { source, before in
            moves.append((source, before))
            return true
        })
        XCTAssertEqual(moves.count, 1)
        XCTAssertEqual(moves.first?.0, ids[0])
        XCTAssertEqual(moves.first?.1, ids[3])
        XCTAssertNil(state.item)
        XCTAssertNil(state.placement)
        XCTAssertEqual(state.landedDraftID, ids[0])
    }

    func testMoveToEndProducesNilDestination() {
        let state = DraftReorderingState()
        state.begin(DraftOrderItem(sessionID: sessionID, draftID: ids[0]))
        XCTAssertTrue(state.update(draftID: ids[3], edge: .after, sessionID: sessionID, orderedDraftIDs: ids))
        XCTAssertTrue(state.finish(sessionID: sessionID, orderedDraftIDs: ids) { source, before in
            XCTAssertEqual(source, self.ids[0])
            XCTAssertNil(before)
            return true
        })
    }

    func testMoveToBeginningProducesFirstDestination() {
        let state = DraftReorderingState()
        state.begin(DraftOrderItem(sessionID: sessionID, draftID: ids[3]))
        XCTAssertTrue(state.update(draftID: ids[0], edge: .before, sessionID: sessionID, orderedDraftIDs: ids))
        XCTAssertTrue(state.finish(sessionID: sessionID, orderedDraftIDs: ids) { source, before in
            XCTAssertEqual(source, self.ids[3])
            XCTAssertEqual(before, self.ids[0])
            return true
        })
    }

    func testAdjacentAndSourceBoundariesDoNotShowFalseInsertionOrWrite() {
        let state = DraftReorderingState()
        state.begin(DraftOrderItem(sessionID: sessionID, draftID: ids[1]))
        for (id, edge) in [
            (ids[0], DraftReorderPlacement.Edge.after),
            (ids[1], .before),
            (ids[1], .after),
            (ids[2], .before)
        ] {
            XCTAssertFalse(state.update(draftID: id, edge: edge, sessionID: sessionID, orderedDraftIDs: ids))
            XCTAssertNil(state.placement)
        }
        XCTAssertFalse(state.finish(sessionID: sessionID, orderedDraftIDs: ids) { _, _ in
            XCTFail("A no-op drop must not persist or disturb the current editor")
            return true
        })
    }

    func testCancellationAndOutsideDropClearPreviewWithoutCommitting() {
        let state = DraftReorderingState()
        state.begin(DraftOrderItem(sessionID: sessionID, draftID: ids[0]))
        state.update(draftID: ids[2], edge: .after, sessionID: sessionID, orderedDraftIDs: ids)
        state.end()
        XCTAssertNil(state.item)
        XCTAssertNil(state.placement)
        XCTAssertFalse(state.finish(sessionID: sessionID, orderedDraftIDs: ids) { _, _ in
            XCTFail("A cancelled drag must never mutate draft order")
            return true
        })
    }

    func testLeavingOldTargetDoesNotClearNewTarget() {
        let state = DraftReorderingState()
        state.begin(DraftOrderItem(sessionID: sessionID, draftID: ids[0]))
        state.update(draftID: ids[1], edge: .after, sessionID: sessionID, orderedDraftIDs: ids)
        state.update(draftID: ids[2], edge: .after, sessionID: sessionID, orderedDraftIDs: ids)
        state.leave(draftID: ids[1])
        XCTAssertEqual(state.placement?.draftID, ids[2])
        state.leave(draftID: ids[2])
        XCTAssertNil(state.placement)
        XCTAssertEqual(state.item?.draftID, ids[0])
    }

    func testSessionSwitchRejectsHoverAndDrop() {
        let state = DraftReorderingState()
        state.begin(DraftOrderItem(sessionID: sessionID, draftID: ids[0]))
        let otherSession = UUID()
        XCTAssertFalse(state.update(draftID: ids[2], edge: .after, sessionID: otherSession, orderedDraftIDs: ids))
        XCTAssertFalse(state.finish(sessionID: otherSession, orderedDraftIDs: ids) { _, _ in
            XCTFail("Drafts cannot move between sessions through a reorder drag")
            return true
        })
        XCTAssertNil(state.item)
    }

    func testDeletedSourceOrTargetIsRevalidatedAtDrop() {
        for removedID in [ids[0], ids[2]] {
            let state = DraftReorderingState()
            state.begin(DraftOrderItem(sessionID: sessionID, draftID: ids[0]))
            state.update(draftID: ids[2], edge: .before, sessionID: sessionID, orderedDraftIDs: ids)
            XCTAssertFalse(state.finish(sessionID: sessionID, orderedDraftIDs: ids.filter { $0 != removedID }) { _, _ in
                XCTFail("A stale source or destination must not be committed")
                return true
            })
            XCTAssertNil(state.item)
            XCTAssertNil(state.placement)
        }
    }

    func testFailedPersistenceEndsDragWithoutAssumingSuccess() {
        let state = DraftReorderingState()
        state.begin(DraftOrderItem(sessionID: sessionID, draftID: ids[0]))
        state.update(draftID: ids[2], edge: .after, sessionID: sessionID, orderedDraftIDs: ids)
        XCTAssertFalse(state.finish(sessionID: sessionID, orderedDraftIDs: ids) { _, _ in false })
        XCTAssertNil(state.item)
        XCTAssertNil(state.placement)
        XCTAssertNil(state.landedDraftID)
    }

    func testSuccessfulLandingFeedbackExpiresWithoutChangingDragState() async {
        let state = DraftReorderingState(landingFeedbackDuration: .milliseconds(20))
        state.begin(DraftOrderItem(sessionID: sessionID, draftID: ids[0]))
        state.update(draftID: ids[2], edge: .after, sessionID: sessionID, orderedDraftIDs: ids)
        XCTAssertTrue(state.finish(sessionID: sessionID, orderedDraftIDs: ids) { _, _ in true })
        XCTAssertEqual(state.landedDraftID, ids[0])
        XCTAssertNil(state.item, "The source must regain full opacity immediately after drop")
        let feedbackCleared = XCTestExpectation(description: "Landing feedback expires")
        let observation = state.$landedDraftID.dropFirst().filter { $0 == nil }.sink { _ in
            feedbackCleared.fulfill()
        }
        defer { observation.cancel() }
        await fulfillment(of: [feedbackCleared], timeout: 2)
        XCTAssertNil(state.landedDraftID)
        XCTAssertNil(state.item)
        XCTAssertNil(state.placement)
    }

    func testStartingAnotherDragClearsLandingFeedbackAndCancellationRestoresEverything() {
        let state = DraftReorderingState()
        state.begin(DraftOrderItem(sessionID: sessionID, draftID: ids[0]))
        state.update(draftID: ids[2], edge: .after, sessionID: sessionID, orderedDraftIDs: ids)
        XCTAssertTrue(state.finish(sessionID: sessionID, orderedDraftIDs: ids) { _, _ in true })
        XCTAssertEqual(state.landedDraftID, ids[0])

        let second = DraftOrderItem(sessionID: sessionID, draftID: ids[1])
        state.begin(second)
        XCTAssertEqual(state.item, second)
        XCTAssertNil(state.landedDraftID)
        state.update(draftID: ids[3], edge: .after, sessionID: sessionID, orderedDraftIDs: ids)
        state.end()
        XCTAssertNil(state.item)
        XCTAssertNil(state.placement)
        XCTAssertNil(state.landedDraftID)
    }

    func testPreviewWidthRespectsMessageColumnAndStaysReadable() {
        for columnWidth in [CGFloat(300), 380, 420, 500, 700, 1200] {
            let layout = DraftReorderPreviewLayout(availableWidth: columnWidth)
            XCTAssertLessThanOrEqual(layout.size.width, columnWidth)
            XCTAssertLessThanOrEqual(layout.size.width, 560)
            XCTAssertGreaterThanOrEqual(layout.size.width, min(420, columnWidth))
            XCTAssertGreaterThanOrEqual(layout.size.height, 64)
            XCTAssertLessThanOrEqual(layout.size.height, 88)
            XCTAssertTrue(layout.cardFrame.contains(layout.textFrame))
        }
    }

    func testPreviewLeavesPointerAndInsertionBoundaryExposedInBothCoordinateSystems() {
        let layout = DraftReorderPreviewLayout(availableWidth: 900)
        let pointer = NSPoint(x: 80, y: 120)
        let bottomUp = layout.draggingFrame(at: pointer, isFlipped: false)
        let topDown = layout.draggingFrame(at: pointer, isFlipped: true)
        XCTAssertFalse(bottomUp.contains(pointer))
        XCTAssertFalse(topDown.contains(pointer))
        XCTAssertGreaterThanOrEqual(bottomUp.minX - pointer.x, 18)
        XCTAssertGreaterThanOrEqual(pointer.y - bottomUp.maxY, 14)
        XCTAssertGreaterThanOrEqual(topDown.minY - pointer.y, 14)
    }

    func testPreviewUsesOriginalWordsAcrossLinesAndHandlesEmptyDrafts() throws {
        let original = "第一条消息保留原文。\n第二行还有重要内容。\nPlease keep the exact words."
        XCTAssertEqual(DraftReorderPreviewRenderer.excerpt(from: original),
                       "第一条消息保留原文。 第二行还有重要内容。 Please keep the exact words.")
        XCTAssertEqual(DraftReorderPreviewRenderer.excerpt(from: " \n\t "), "Empty draft")

        let layout = DraftReorderPreviewLayout(availableWidth: 560)
        let storage = DraftReorderPreviewRenderer.textStorage(
            source: String(repeating: original + " ", count: 10), layout: layout
        )
        let manager = try XCTUnwrap(storage.layoutManagers.first)
        let container = try XCTUnwrap(manager.textContainers.first)
        var lines: [NSRect] = []
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, usedRect, _, _, _ in
            lines.append(usedRect)
        }
        XCTAssertEqual(lines.count, 2, "Long source text should show two readable lines, then truncate")
        XCTAssertLessThanOrEqual(try XCTUnwrap(lines.last).maxY, layout.textFrame.height)
        let font = try XCTUnwrap(storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(font.pointSize, 14)
    }

    func testPreviewRendersLightAndDarkCardsWithTransparentOutsideCorners() throws {
        let source = "我们继续打磨 main window 的细节，让拖动时能够清楚地看到整条消息的摘要。\nThe original message remains unchanged after cancelling the drag."
        var backgroundBrightness: [CGFloat] = []
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            for width in [CGFloat(380), 900] {
                let layout = DraftReorderPreviewLayout(availableWidth: width)
                let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
                let image = DraftReorderPreviewRenderer.image(source: source, layout: layout, appearance: appearance)
                XCTAssertEqual(image.size, layout.size)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                XCTAssertGreaterThan(bitmap.pixelsWide, 0)
                let scaleX = CGFloat(bitmap.pixelsWide) / image.size.width
                let scaleY = CGFloat(bitmap.pixelsHigh) / image.size.height
                let corner = try XCTUnwrap(bitmap.colorAt(x: 0, y: 0))
                XCTAssertLessThan(corner.alphaComponent, 0.1)
                if width == 900 {
                    let background = try XCTUnwrap(bitmap.colorAt(x: Int(100 * scaleX), y: Int(70 * scaleY))?.usingColorSpace(.deviceRGB))
                    backgroundBrightness.append((background.redComponent + background.greenComponent + background.blueComponent) / 3)
                }
                if let directory = ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"] {
                    let folder = URL(filePath: directory)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                        to: folder.appending(path: "draft-drag-\(appearanceName.rawValue)-\(Int(width)).png")
                    )
                }
            }
        }
        XCTAssertEqual(backgroundBrightness.count, 2)
        XCTAssertGreaterThan(backgroundBrightness[0], backgroundBrightness[1] + 0.3,
                             "The preview must resolve its surface colors for the source window's appearance")
    }

}
