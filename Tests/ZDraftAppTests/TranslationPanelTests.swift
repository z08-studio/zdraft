import XCTest
import AppKit
import SwiftUI
import ZDraftCore
@testable import ZDraft

@MainActor
final class TranslationPanelTests: XCTestCase {
    func testChangingProviderAccessRejectsPreviousProvidersLateTranslation() async throws {
        let fixture = try Fixture()
        fixture.editor.inputText = "请翻译这条消息"
        fixture.editor.translate()
        try await fixture.engine.waitForRequests(1)
        fixture.editor.refreshProviderAccess(canPolish: false, canTranslate: false)
        XCTAssertFalse(fixture.editor.isLoading)
        await fixture.engine.finishRequest(at: 0, text: "Old model result")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(fixture.editor.outputText.isEmpty)
        XCTAssertTrue(fixture.clipboard.writes.isEmpty)
    }

    func testNewMessageCommandStopsAtPerSessionLimitAndResumesAfterArchiving() throws {
        let fixture = try Fixture()
        XCTAssertTrue(fixture.editor.canCreateSourceDraft)
        for _ in 0..<(SourceDraftCollection.maximumMessageCountPerSession + 5) {
            fixture.editor.createSourceDraft()
        }
        XCTAssertEqual(
            fixture.editor.messagesInSelectedSession.count,
            SourceDraftCollection.maximumMessageCountPerSession
        )
        XCTAssertFalse(fixture.editor.canCreateSourceDraft)
        let selected = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        fixture.editor.inputText = "Keep current editing state"
        var commitCount = 0
        fixture.editor.commitDraftEditing = { commitCount += 1; return true }
        fixture.editor.createSourceDraft()
        XCTAssertEqual(commitCount, 0)
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, selected)
        XCTAssertEqual(fixture.editor.inputText, "Keep current editing state")

        fixture.editor.archiveSourceDraft(selected)
        XCTAssertTrue(fixture.editor.canCreateSourceDraft)
        fixture.editor.createSourceDraft()
        XCTAssertEqual(
            fixture.editor.messagesInSelectedSession.count,
            SourceDraftCollection.maximumMessageCountPerSession
        )
        XCTAssertFalse(fixture.editor.canCreateSourceDraft)
    }

    func testRenameAndPinUpdateSessionNavigationOrder() throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        let first = try XCTUnwrap(editor.selectedSourceSessionID)
        let firstMessage = try XCTUnwrap(editor.selectedSourceDraftID)
        editor.createSourceSession()
        let second = try XCTUnwrap(editor.selectedSourceSessionID)
        editor.createSourceSession()
        let third = try XCTUnwrap(editor.selectedSourceSessionID)

        editor.renameSourceSession(second, customTitle: "Product notes")
        editor.setSourceSessionPinned(third, isPinned: true)
        editor.setSourceSessionPinned(first, isPinned: true)

        XCTAssertEqual(editor.sourceSessions.map(\.id), [first, third, second])
        XCTAssertEqual(editor.sourceSessions.map(\.isPinned), [true, true, false])
        XCTAssertEqual(editor.sourceSessions.first(where: { $0.id == second })?.customTitle, "Product notes")
        editor.selectSourceSession(first)
        XCTAssertEqual(editor.selectedSourceDraftID, firstMessage)
        editor.selectNextSourceDraft()
        XCTAssertNotEqual(editor.selectedSourceDraftID, firstMessage)
        XCTAssertEqual(
            editor.sourceDrafts.first(where: { $0.id == editor.selectedSourceDraftID })?.sessionID,
            first
        )
        editor.selectPreviousSourceDraft()
        XCTAssertEqual(editor.selectedSourceDraftID, firstMessage)
    }

    func testDynamicMessageArchiveCommitsCompositionAndHistoryStaysReadOnly() async throws {
        let fixture = try Fixture()
        fixture.editor.inputText = "Existing work stays open"
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 450),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(50))
        let original = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        fixture.editor.createSourceDraft()
        let created = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        XCTAssertNotEqual(created, original)
        try await Task.sleep(for: .milliseconds(40))
        let source = try XCTUnwrap(textEditors(in: host).first)
        source.setMarkedText("关闭的草稿", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        fixture.editor.archiveSourceDraft(created)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertFalse(fixture.editor.sourceDrafts.contains { $0.id == created })
        fixture.editor.reloadDraftHistory()
        XCTAssertEqual(fixture.editor.draftHistory.first?.text, "关闭的草稿")
        let openIDs = fixture.editor.sourceDrafts.map(\.id)
        let selected = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        fixture.editor.reloadDraftHistory()
        XCTAssertEqual(fixture.editor.sourceDrafts.map(\.id), openIDs)
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, selected)
        fixture.editor.createSourceDraft()
        XCTAssertNotEqual(fixture.editor.selectedSourceDraftID, selected, "Settings history must not block draft commands")
        fixture.editor.archiveSourceDraft(try XCTUnwrap(fixture.editor.selectedSourceDraftID))
        fixture.editor.selectSourceDraft(original)
        XCTAssertEqual(fixture.editor.inputText, "Existing work stays open")
        XCTAssertEqual(fixture.editor.sourceDrafts.map(\.id), openIDs)
    }

    func testHistoryPaginationDoesNotCommitOrChangeOpenDrafts() throws {
        let fixture = try Fixture()
        for index in 0..<53 {
            if fixture.editor.selectedSourceDraftID == nil { fixture.editor.createSourceDraft() }
            fixture.editor.inputText = "Archived draft \(index)"
            fixture.editor.archiveSourceDraft(try XCTUnwrap(fixture.editor.selectedSourceDraftID))
        }
        fixture.editor.createSourceDraft()
        let selected = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        fixture.editor.inputText = "Work in progress"
        fixture.editor.commitDraftEditing = { XCTFail("Reading history must not commit the editor"); return false }
        fixture.editor.reloadDraftHistory()
        XCTAssertEqual(fixture.editor.draftHistory.count, 50)
        XCTAssertTrue(fixture.editor.hasMoreDraftHistory)
        fixture.editor.loadMoreDraftHistory()
        XCTAssertEqual(fixture.editor.draftHistory.count, 53)
        XCTAssertEqual(Set(fixture.editor.draftHistory.map(\.id)).count, 53)
        XCTAssertFalse(fixture.editor.hasMoreDraftHistory)
        fixture.editor.reloadDraftHistory()
        XCTAssertEqual(fixture.editor.draftHistory.count, 50)
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, selected)
        XCTAssertEqual(fixture.editor.inputText, "Work in progress")
    }

    func testHistoryAndSessionSidebarRenderInNarrowAndWideWindows() async throws {
        let fixture = try Fixture()
        for index in 0..<12 {
            if fixture.editor.selectedSourceDraftID == nil { fixture.editor.createSourceDraft() }
            fixture.editor.inputText = "Message history example \(index) — 中英文内容"
            fixture.editor.archiveSourceDraft(try XCTUnwrap(fixture.editor.selectedSourceDraftID))
        }
        for _ in 0..<14 { XCTAssertTrue(fixture.editor.createSourceSession()) }
        XCTAssertEqual(fixture.editor.sourceSessions.count, 15)
        for width in [CGFloat(720), 920] {
            let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 460),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            let document = try XCTUnwrap(draftDocument(containing: textEditors(in: host).first))
            let sessionScroll = try XCTUnwrap(enclosingSessionScrollView(of: document))
            let columnWidth = sessionScroll.contentSize.width - 2 * MessageEditorLayout.horizontalMargin
            XCTAssertEqual(document.frame.width, columnWidth - 41 - 14, accuracy: 2,
                           "The editor should use the available column with breathing room on both sides")
            if let directory = ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"],
               let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(
                    to: URL(fileURLWithPath: directory).appending(path: "session-sidebar-\(Int(width)).png"))
            }
        }
        fixture.editor.reloadDraftHistory()
        XCTAssertEqual(fixture.editor.draftHistory.count, 12)
        let historyHost = NSHostingView(rootView: ArchiveHistoryView(viewModel: fixture.editor))
        let historyWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        historyWindow.isReleasedWhenClosed = false
        historyWindow.contentView = historyHost
        defer { historyWindow.close() }
        try await Task.sleep(for: .milliseconds(50))
        historyHost.layoutSubtreeIfNeeded()
        XCTAssertFalse(textEditors(in: historyHost).contains { $0.isEditable })
        if let directory = ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"],
           let bitmap = historyHost.bitmapImageRepForCachingDisplay(in: historyHost.bounds) {
            historyHost.cacheDisplay(in: historyHost.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: directory).appending(path: "draft-history.png"))
        }
    }

    func testDocumentSharesScrollViewAndKeepsDraftEditorWhenToggled() async throws {
        for size in [NSSize(width: 760, height: 450), NSSize(width: 720, height: 360)] {
            let fixture = try Fixture()
            fixture.editor.inputText = "原始内容"
            try await translate(fixture, to: "Translated text")
            let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }

            try await Task.sleep(for: .milliseconds(60))
            host.layoutSubtreeIfNeeded()
            let draft = try XCTUnwrap(textEditors(in: host).first)
            let scrollView = try XCTUnwrap(draftDocument(containing: draft))
            let originalWidth = scrollView.frame.width
            let sessionScroll = try XCTUnwrap(enclosingSessionScrollView(of: scrollView))
            let columnWidth = sessionScroll.contentSize.width - 2 * MessageEditorLayout.horizontalMargin
            XCTAssertEqual(originalWidth, columnWidth - 41 - 14, accuracy: 2,
                           "The shared editor should fill the content column within its text alignment insets")
            draft.setSelectedRange(NSRange(location: 2, length: 0))

            try await Task.sleep(for: .milliseconds(60))
            host.layoutSubtreeIfNeeded()
            let editors = textEditors(in: host)
            XCTAssertEqual(editors.count, 2)
            XCTAssertTrue(editors.contains { $0 === draft })
            let translation = try XCTUnwrap(editors.first { $0 !== draft })
            XCTAssertTrue(translation.enclosingScrollView === sessionScroll)
            XCTAssertEqual(draft.frame.width, scrollView.bounds.size.width, accuracy: 1)
            XCTAssertEqual(translation.frame.width, draft.frame.width, accuracy: 1)
            XCTAssertGreaterThan(translation.frame.minY, draft.frame.maxY)
            let translationControls = scrollView.sections.translationControls
            XCTAssertEqual(translationControls.frame.minY - draft.frame.maxY, 16, accuracy: 1)
            XCTAssertEqual(translation.frame.minY - translationControls.frame.maxY, 6, accuracy: 1,
                           "Translation should follow its controls with a clear, compact gap")
            XCTAssertEqual(draft.selectedRange().location, 2)

            fixture.editor.clearInput()
            try await Task.sleep(for: .milliseconds(40))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(textEditors(in: host).count, 1)
            XCTAssertFalse(translation.isEditable)
            XCTAssertFalse(translation.isSelectable)
            let controls = scrollView.sections.translationControls
            XCTAssertFalse(controls.copyButton.isEnabled)
            XCTAssertFalse(controls.collapseButton.isEnabled)

            fixture.editor.inputText = "原始内容"
            try await Task.sleep(for: .milliseconds(40))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(textEditors(in: host).count, 1)
            XCTAssertFalse(translation.isEditable)
            XCTAssertFalse(controls.copyButton.isEnabled)

            fixture.editor.translate()
            try await fixture.engine.waitForRequests(2)
            await fixture.engine.finishRequest(at: 1, text: "Translated text again")
            try await waitUntil { !fixture.editor.isLoading }
            try await Task.sleep(for: .milliseconds(40))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(textEditors(in: host).count, 2)
            XCTAssertTrue(translation.isEditable)
            XCTAssertTrue(controls.copyButton.isEnabled)

            fixture.editor.collapseTranslation()
            try await Task.sleep(for: .milliseconds(60))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(textEditors(in: host).count, 1)
            XCTAssertTrue(textEditors(in: host).first === draft)
            XCTAssertEqual(scrollView.frame.width, originalWidth, accuracy: 1)
        }
    }

    func testActiveDraftUsesNaturalHeightAndShrinksWithoutReplacingNativeEditor() async throws {
        for size in [NSSize(width: 760, height: 450), NSSize(width: 720, height: 360)] {
            let fixture = try Fixture()
            let originalID = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
            let otherID = try XCTUnwrap(fixture.editor.messagesInSelectedSession.last?.id)
            let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }

            try await settleDraftLayout(host)
            let source = try XCTUnwrap(textEditors(in: host).first)
            let document = try XCTUnwrap(draftDocument(containing: source))
            let sessionScroll = try XCTUnwrap(enclosingSessionScrollView(of: document))
            let emptyHeight = document.frame.height
            XCTAssertEqual(emptyHeight, singleLineBodyHeight, accuracy: 1,
                           "An empty message uses one placeholder line and the same trailing space as a short message")
            XCTAssertLessThan(emptyHeight, sessionScroll.contentSize.height - 80)
            try writeDraftSnapshot(host, named: "draft-empty-\(Int(size.width))x\(Int(size.height))")

            fixture.editor.inputText = "A short draft."
            try await settleDraftLayout(host)
            XCTAssertEqual(document.frame.height, emptyHeight, accuracy: 2)
            fixture.editor.inputText = (1...50).map {
                "Long draft line \($0) — 中英文内容"
            }.joined(separator: "\n")
            try await settleDraftLayout(host)
            let expandedHeight = document.frame.height
            XCTAssertTrue(textEditors(in: host).first === source)
            XCTAssertGreaterThan(expandedHeight, sessionScroll.contentSize.height,
                                 "Long messages participate fully in the session document")
            XCTAssertEqual(document.sections.frame.height, expandedHeight, accuracy: 1)
            XCTAssertEqual(document.sections.bounds.maxY - source.frame.maxY,
                           MessageEditorLayout.bodyVerticalInset + MessageEditorLayout.bodyLineHeight, accuracy: 1)
            XCTAssertTrue(source.enclosingScrollView === sessionScroll)
            XCTAssertNil(sessionScroll.enclosingScrollView, "Only one scroll view may consume message scrolling")
            try writeDraftSnapshot(host, named: "draft-long-\(Int(size.width))x\(Int(size.height))")

            fixture.editor.inputText = "Short again."
            try await settleDraftLayout(host)
            XCTAssertEqual(document.frame.height, emptyHeight, accuracy: 2,
                           "A shorter rewrite must not leave the previous long document's empty space")
            fixture.editor.selectSourceDraft(otherID)
            try await settleDraftLayout(host)
            let otherDocument = try XCTUnwrap(draftDocument(containing: textEditors(in: host).first))
            XCTAssertLessThanOrEqual(otherDocument.frame.height, emptyHeight + 2,
                                     "A different short message must not inherit the previous message's height")
            if size.height > 400 {
                XCTAssertLessThan(otherDocument.frame.height, expandedHeight)
            }
            fixture.editor.selectSourceDraft(originalID)
            try await settleDraftLayout(host)
            let restoredDocument = try XCTUnwrap(draftDocument(containing: textEditors(in: host).first))
            XCTAssertEqual(restoredDocument.frame.height, emptyHeight, accuracy: 2)
            XCTAssertTrue(textEditors(in: host).first === source)
        }
    }

    func testRestoredActiveDraftAndKeyboardNavigationRevealTheSelectedMessage() async throws {
        for size in [NSSize(width: 720, height: 360), NSSize(width: 920, height: 650)] {
            let fixture = try Fixture()
            for index in 0..<11 {
                fixture.editor.inputText = "Earlier draft \(index)"
                fixture.editor.createSourceDraft()
            }
            fixture.editor.inputText = "Current draft — ready to keep writing."
            let selectedID = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
            let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }

            try await waitForDraftScroll(host, text: fixture.editor.inputText, showingHistory: true)
            let document = try XCTUnwrap(draftDocument(containing: textEditors(in: host).first))
            let sessionScroll = try XCTUnwrap(enclosingSessionScrollView(of: document))
            XCTAssertLessThanOrEqual(document.frame.height, singleLineBodyHeight + 2)
            XCTAssertGreaterThan(sessionScroll.contentView.bounds.origin.y, 0,
                                 "Restoring a later active draft must reveal it instead of opening at history")
            XCTAssertGreaterThanOrEqual(document.visibleRect.height, document.bounds.height - 2)
            XCTAssertEqual(fixture.editor.selectedSourceDraftID, selectedID)
            try writeDraftSnapshot(host, named: "draft-history-\(Int(size.width))x\(Int(size.height))")

            let earlierID = try XCTUnwrap(fixture.editor.messagesInSelectedSession.first?.id)
            fixture.editor.selectSourceDraft(earlierID)
            try await waitForDraftScroll(host, text: fixture.editor.inputText, showingHistory: false)
            let earlierDocument = try XCTUnwrap(draftDocument(containing: textEditors(in: host).first))
            XCTAssertGreaterThanOrEqual(earlierDocument.visibleRect.height, earlierDocument.bounds.height - 2)
            XCTAssertLessThan(sessionScroll.contentView.bounds.origin.y, 2)
            fixture.editor.selectSourceDraft(selectedID)
            try await waitForDraftScroll(host, text: fixture.editor.inputText, showingHistory: true)
            let restoredDocument = try XCTUnwrap(draftDocument(containing: textEditors(in: host).first))
            XCTAssertGreaterThanOrEqual(restoredDocument.visibleRect.height, restoredDocument.bounds.height - 2)
        }
    }

    func testVisibleMessageSwitchesStayAtTheClickedPositionAcrossDisplayFrames() async throws {
        for count in [18, 50] {
            let fixture = try Fixture()
            while fixture.editor.messagesInSelectedSession.count < count { fixture.editor.createSourceDraft() }
            let ids = fixture.editor.messagesInSelectedSession.map(\.id)
            for (index, id) in ids.enumerated() {
                fixture.editor.selectSourceDraft(id)
                fixture.editor.inputText = index.isMultiple(of: 4)
                    ? (0..<40).map { "Message \(index), paragraph \($0) — 中英文混排 👋🏼" }.joined(separator: "\n")
                    : "Message \(index) — a short draft"
            }
            fixture.editor.selectSourceDraft(ids[0])
            let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
            let window = InlineTestWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
                                          styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            try await settleDraftLayout(host)
            let scroll = try XCTUnwrap(textEditors(in: host).first?.enclosingScrollView as? DraftSessionScrollView)
            let list = try XCTUnwrap(scroll.documentView)
            for index in [8, 3, 5, 6, count - 2, 7] {
                let marker = try XCTUnwrap(messageMarker(ids[index], in: host))
                let oldFrame = marker.convert(marker.bounds, to: list)
                scroll.positionState?.userDidScroll()
                scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, oldFrame.minY - 100)))
                scroll.reflectScrolledClipView(scroll.contentView)
                let expected = oldFrame.minY - scroll.contentView.bounds.minY
                fixture.editor.selectSourceDraft(ids[index])
                var positions: [CGFloat] = []
                for _ in 0..<16 {
                    try await Task.sleep(for: .milliseconds(16))
                    host.layoutSubtreeIfNeeded()
                    let current = try XCTUnwrap(messageMarker(ids[index], in: host))
                    positions.append(current.convert(current.bounds, to: list).minY - scroll.contentView.bounds.minY)
                }
                XCTAssertTrue(positions.allSatisfy { abs($0 - expected) <= 1 },
                              "Selecting visible message \(index) in \(count) rows moved its header: expected \(expected), frames \(positions)")
                XCTAssertEqual(textEditors(in: host).first?.string, fixture.editor.inputText)
            }
            try writeDraftSnapshot(host, named: "draft-switching-\(count)-messages")
        }
    }

    func testTranslationResultDoesNotPullReaderBackAfterManualScroll() async throws {
        let fixture = try Fixture()
        fixture.editor.inputText = String(repeating: "Source paragraph — keep this reading position.\n", count: 60)
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
        let window = InlineTestWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await settleDraftLayout(host)
        let source = try XCTUnwrap(textEditors(in: host).first)
        let scroll = try XCTUnwrap(source.enclosingScrollView as? DraftSessionScrollView)
        fixture.editor.translate()
        try await fixture.engine.waitForRequests(1)
        try await settleDraftLayout(host)
        scroll.positionState?.userDidScroll()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 250))
        scroll.reflectScrolledClipView(scroll.contentView)
        let position = scroll.contentView.bounds.minY
        await fixture.engine.finishRequest(at: 0, text: String(repeating: "Independent translation.\n", count: 80))
        try await waitUntil { !fixture.editor.isLoading }
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(16))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(scroll.contentView.bounds.minY, position, accuracy: 1)
        }
        XCTAssertTrue(window.firstResponder === source)
        XCTAssertTrue(textEditors(in: host).allSatisfy { $0.enclosingScrollView === scroll })
    }

    func testSessionReturnRestoresReadingSelectionAndExpandedMessages() async throws {
        let fixture = try Fixture()
        let originalSession = try XCTUnwrap(fixture.editor.selectedSourceSessionID)
        let firstID = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        fixture.editor.inputText = String(repeating: "Keep this long message and its selection.\n", count: 50)
        let otherMessage = try XCTUnwrap(fixture.editor.messagesInSelectedSession.last?.id)
        fixture.editor.selectSourceDraft(otherMessage)
        fixture.editor.inputText = "Another expanded message."
        fixture.editor.selectSourceDraft(firstID)
        fixture.editor.createSourceSession()
        let otherSession = try XCTUnwrap(fixture.editor.selectedSourceSessionID)
        fixture.editor.inputText = "Writing in a second session."
        fixture.editor.selectSourceSession(originalSession)
        let expansion = DraftExpansionState()
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor, expansionState: expansion))
        let window = InlineTestWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await settleDraftLayout(host)
        let source = try XCTUnwrap(textEditors(in: host).first)
        let scroll = try XCTUnwrap(source.enclosingScrollView as? DraftSessionScrollView)
        expansion.toggleAll(visibleIDs: Set(fixture.editor.messagesInSelectedSession.map(\.id)),
                            selectedID: fixture.editor.selectedSourceDraftID)
        try await settleDraftLayout(host)
        XCTAssertEqual(try XCTUnwrap(messageMarker(otherMessage, in: host)).bounds.height,
                       MessageEditorLayout.summaryHeight + singleLineBodyHeight, accuracy: 2)
        source.setSelectedRange(NSRange(location: 12, length: 4))
        scroll.positionState?.userDidScroll()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 420))
        scroll.reflectScrolledClipView(scroll.contentView)
        fixture.editor.selectSourceSession(otherSession)
        try await settleDraftLayout(host)
        fixture.editor.selectSourceSession(originalSession)
        try await settleDraftLayout(host)
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, firstID)
        XCTAssertTrue(textEditors(in: host).first === source)
        XCTAssertEqual(source.selectedRange(), NSRange(location: 12, length: 4))
        XCTAssertEqual(scroll.contentView.bounds.minY, 420, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(messageMarker(otherMessage, in: host)).bounds.height,
                       MessageEditorLayout.summaryHeight + singleLineBodyHeight, accuracy: 2)
    }

    func testExpandingFiftyMessagesKeepsOneScrollOwnerAndAccessiblePinnedActions() async throws {
        let fixture = try Fixture()
        while fixture.editor.messagesInSelectedSession.count < 50 { fixture.editor.createSourceDraft() }
        let ids = fixture.editor.messagesInSelectedSession.map(\.id)
        for (index, id) in ids.enumerated() {
            fixture.editor.selectSourceDraft(id)
            fixture.editor.inputText = String(repeating: "Draft \(index) — a paragraph with 中文 and emoji 👋🏼.\n", count: 10)
        }
        fixture.editor.selectSourceDraft(ids[20])
        let expansion = DraftExpansionState()
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor, expansionState: expansion))
        let window = InlineTestWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 650),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        // Restoring the initial session and laying out 50 views can each span
        // several display passes. Observe the layout before toggling it again.
        func waitForExpansion(_ expanded: Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                if expansion.sessionID == fixture.editor.selectedSourceSessionID,
                   let marker = messageMarker(ids[0], in: host),
                   expanded ? marker.bounds.height > 100 : abs(marker.bounds.height - MessageEditorLayout.summaryHeight) <= 1 {
                    return
                }
                try await Task.sleep(for: .milliseconds(16))
            }
            XCTFail("Timed out waiting for the session to finish changing expansion")
        }
        try await waitForExpansion(false)
        expansion.toggleAll(visibleIDs: Set(fixture.editor.messagesInSelectedSession.map(\.id)),
                            selectedID: fixture.editor.selectedSourceDraftID)
        try await waitForExpansion(true)
        for id in ids { XCTAssertGreaterThan(try XCTUnwrap(messageMarker(id, in: host)).bounds.height, 100) }
        let source = try XCTUnwrap(textEditors(in: host).first)
        let scroll = try XCTUnwrap(source.enclosingScrollView as? DraftSessionScrollView)
        let selectedMarker = try XCTUnwrap(messageMarker(ids[20], in: host))
        scroll.positionState?.userDidScroll()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: selectedMarker.convert(selectedMarker.bounds, to: scroll.documentView).minY + 80))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertTrue(textEditors(in: host).allSatisfy { $0.enclosingScrollView === scroll })
        let pinned = try XCTUnwrap(scroll.superview?.subviews.first {
            $0.accessibilityIdentifier() == "active-message-toolbar"
        })
        XCTAssertFalse(pinned.isHidden)
        XCTAssertEqual(pinned.frame.minY, 0, accuracy: 1)
        XCTAssertEqual(pinned.frame.height, MessageEditorLayout.summaryHeight, accuracy: 1)
        try writeDraftSnapshot(host, named: "draft-fifty-messages-expanded")
        expansion.toggleAll(visibleIDs: Set(ids), selectedID: fixture.editor.selectedSourceDraftID)
        try await waitForExpansion(false)
        for id in ids where id != ids[20] {
            XCTAssertEqual(try XCTUnwrap(messageMarker(id, in: host)).bounds.height, MessageEditorLayout.summaryHeight, accuracy: 1)
        }
        try writeDraftSnapshot(host, named: "draft-fifty-messages-pinned-toolbar")
    }

    func testDisclosureFitsEmptyShortAndMultilineMessages() async throws {
        let fixture = try Fixture()
        while fixture.editor.messagesInSelectedSession.count < 4 { fixture.editor.createSourceDraft() }
        let ids = fixture.editor.messagesInSelectedSession.map(\.id)
        let samples = [
            "",
            "Keep the introduction short.",
            "Leave time for questions.\nShare the notes after the meeting.\nSend the recording tomorrow.",
            "整理好笔记后，我们明天继续。",
        ]
        for (id, text) in zip(ids, samples) {
            fixture.editor.selectSourceDraft(id)
            fixture.editor.inputText = text
        }
        let expansion = DraftExpansionState()
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor, expansionState: expansion))
        let window = InlineTestWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 610),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.close() }
        try await settleDraftLayout(host)
        let markers = try ids.map { try XCTUnwrap(messageMarker($0, in: host)) }
        let collapsed = MessageEditorLayout.summaryHeight
        let short = collapsed + singleLineBodyHeight
        for isOpening in [true, false] {
            withAnimation(.easeInOut(duration: 0.18)) {
                expansion.toggleAll(visibleIDs: Set(ids), selectedID: ids.last)
            }
            if ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"] != nil,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                var heights: [CGFloat] = []
                for _ in 0..<23 {
                    try await Task.sleep(for: .milliseconds(12))
                    host.layoutSubtreeIfNeeded()
                    heights.append(markers[2].bounds.height)
                }
                let tallest = try XCTUnwrap(heights.max())
                XCTAssertTrue(heights.contains { $0 > collapsed + 1 && $0 < tallest - 1 },
                              "The disclosure must pass through intermediate heights in both directions")
            } else {
                try await settleDraftLayout(host)
            }
            if isOpening {
                XCTAssertEqual(markers[0].bounds.height, short, accuracy: 2)
                XCTAssertEqual(markers[1].bounds.height, short, accuracy: 2)
                XCTAssertGreaterThan(markers[2].bounds.height, short + MessageEditorLayout.bodyLineHeight)
                try writeDraftSnapshot(host, named: "message-disclosure-expanded")
            } else {
                for marker in markers.dropLast() { XCTAssertEqual(marker.bounds.height, collapsed, accuracy: 1) }
            }
            XCTAssertEqual(markers.last?.bounds.height ?? 0, short, accuracy: 2)
        }
        let selected = try XCTUnwrap(ids.last)
        let source = try XCTUnwrap(textEditors(in: host).first)
        expansion.messageIDs.remove(selected)
        try await Task.sleep(for: .milliseconds(40))
        expansion.messageIDs.insert(selected)
        try await settleDraftLayout(host)
        XCTAssertTrue(textEditors(in: host).first === source, "Reversing a collapse must keep the native editor")
        XCTAssertEqual(markers.last?.bounds.height ?? 0, short, accuracy: 2)
    }

    private func messageMarker(_ id: UUID, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == "draft-message-" + id.uuidString { return view }
        return view.subviews.lazy.compactMap { self.messageMarker(id, in: $0) }.first
    }

    private var singleLineBodyHeight: CGFloat {
        2 * MessageEditorLayout.bodyLineHeight + 2 * MessageEditorLayout.bodyVerticalInset
    }

    func testDayChangeRefreshesExpandedAndCollapsedClocksInTheOpenSession() async throws {
        let fixture = try Fixture()
        let drafts = fixture.editor.messagesInSelectedSession
        XCTAssertEqual(drafts.count, 2)
        let originalDate = try XCTUnwrap(drafts.map(\.updatedAt).max())
        var now = originalDate
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor, currentDate: { now }))
        let window = InlineTestWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 500),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await settleDraftLayout(host)
        let source = try XCTUnwrap(textEditors(in: host).first)

        func renderedTimes() throws -> [Data] {
            try drafts.map { draft in
                let marker = try XCTUnwrap(messageMarker(draft.id, in: host))
                let row = marker.convert(marker.bounds, to: host)
                let halfHeader = MessageEditorLayout.summaryHeight / 2
                let center = host.isFlipped ? row.minY + halfHeader : row.maxY - halfHeader
                let clock = NSRect(x: row.maxX - 127, y: center - 9, width: 85, height: 18).integral
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: clock))
                host.cacheDisplay(in: clock, to: bitmap)
                return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            }
        }

        let sameDay = try renderedTimes()
        now = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: now)?.end)
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        try await settleDraftLayout(host)
        for (before, after) in zip(sameDay, try renderedTimes()) { XCTAssertNotEqual(before, after) }

        now = originalDate
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        try await settleDraftLayout(host)
        XCTAssertEqual(try renderedTimes(), sameDay)
        XCTAssertTrue(textEditors(in: host).first === source)
        XCTAssertEqual(fixture.editor.messagesInSelectedSession, drafts)
    }

    func testLongHeadersKeepOneDividerBesideTheFirstExpandedAction() async throws {
        let fixture = try Fixture()
        let ids = fixture.editor.messagesInSelectedSession.map(\.id)
        let draftID = try XCTUnwrap(ids.first)
        let otherID = try XCTUnwrap(ids.last)
        let text = "周五发布之前，请在 Dev 环境走一遍消息列表、快捷键和翻译流程，也看一下较长的中文标题在宽屏窗口里能显示多少内容。记录遇到的问题时，请注明窗口大小和复现步骤，方便一起确认。"
            + "\r\n\r\n验证结束后，把结果整理到本周的测试记录里。"
        fixture.editor.inputText = text
        let expansion = DraftExpansionState()
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor, expansionState: expansion)
            .environment(\.locale, Locale(identifier: "en_GB")))
        let window = InlineTestWindow(contentRect: NSRect(x: 0, y: 0, width: 1800, height: 600),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await settleDraftLayout(host)

        for (selectedID, expanded) in [(otherID, false), (otherID, true), (draftID, true), (draftID, false)] {
            XCTAssertTrue(fixture.editor.selectSourceDraft(selectedID))
            if expanded { expansion.messageIDs.insert(draftID) } else { expansion.messageIDs.remove(draftID) }
            try await settleDraftLayout(host)
            let marker = try XCTUnwrap(messageMarker(draftID, in: host))
            let row = marker.convert(marker.bounds, to: host)
            let halfHeader = MessageEditorLayout.summaryHeight / 2
            let midY = host.isFlipped ? row.minY + halfHeader : row.maxY - halfHeader
            // The unmarked title begins after the disclosure chevron and flag.
            let left = row.minX + 64
            let band = NSRect(x: left, y: midY - 11, width: row.maxX - 12 - left, height: 22).integral
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: band))
            host.cacheDisplay(in: band, to: bitmap)
            let y = bitmap.pixelsHigh / 2
            let scale = CGFloat(bitmap.pixelsWide) / band.width
            let gap = Int((row.maxX - 250 - band.minX) * scale)
            // The active header changes color horizontally. Sample the clear margin
            // above each column and ignore the gradient's one-level dithering.
            let backgrounds = try (0..<bitmap.pixelsWide).map { x in
                try XCTUnwrap(bitmap.colorAt(x: x, y: 0))
            }
            func hasInk(_ x: Int, _ y: Int) -> Bool {
                guard let pixel = bitmap.colorAt(x: x, y: y) else { return false }
                let base = backgrounds[x]
                return max(abs(pixel.redComponent - base.redComponent),
                           abs(pixel.greenComponent - base.greenComponent),
                           abs(pixel.blueComponent - base.blueComponent)) > 2.0 / 255
            }
            let titleEnd = try XCTUnwrap((0..<gap).last { x in
                (0..<bitmap.pixelsHigh).contains { hasInk(x, $0) }
            })
            XCTAssertEqual(CGFloat(titleEnd + 1) / scale, 672, accuracy: 14,
                           "The title should use the wider allowance and truncate within one glyph of its cap")
            let ink = (gap..<bitmap.pixelsWide).filter { hasInk($0, y) }
            let firstInk = try XCTUnwrap(ink.first)
            // A short vertical rule has a solid stroke over the central 13 pt of the header.
            let halfStroke = Int(6.5 * scale)
            let rule = ink.filter { x in
                let color = bitmap.colorAt(x: x, y: y)
                return ((y - halfStroke)...(y + halfStroke)).allSatisfy { bitmap.colorAt(x: x, y: $0) == color }
            }
            XCTAssertEqual(CGFloat(rule.count) / scale, expanded ? 1 : 0, accuracy: 0.25)
            if expanded {
                let end = try XCTUnwrap(rule.last) + 1
                if selectedID == draftID {
                    XCTAssertEqual(rule.first, firstInk, "The rule should precede the whole toolbar")
                    let glyph = try XCTUnwrap((end..<bitmap.pixelsWide).first { x in
                        (0..<bitmap.pixelsHigh).contains { hasInk(x, $0) }
                    })
                    XCTAssertLessThanOrEqual(CGFloat(glyph - end) / scale, 12, "The first icon should hug the rule")
                } else {
                    let archiveButtonLeft = row.maxX - 12 - 24
                    XCTAssertEqual(archiveButtonLeft - (band.minX + CGFloat(end) / scale), 2, accuracy: 0.5)
                }
            }
            let selection = selectedID == draftID ? "active" : "inactive"
            try writeDraftSnapshot(host, named: "message-header-\(selection)-" + (expanded ? "expanded" : "collapsed"))
        }
        fixture.editor.copySourceDraft(draftID)
        XCTAssertEqual(fixture.clipboard.writes.last, text)
    }

    func testWideWindowBoundsReadingWidthAndPreservesWrappingOnFurtherExpansion() async throws {
        let fixture = try Fixture()
        fixture.editor.inputText = String(repeating: "Comfortable reading width — 中英文内容。", count: 25)
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1800, height: 650),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await settleDraftLayout(host)
        let source = try XCTUnwrap(textEditors(in: host).first)
        let document = try XCTUnwrap(draftDocument(containing: source))
        let width = document.bounds.size.width
        let wrappedHeight = document.sections.naturalContentHeight(for: width)
        XCTAssertEqual(width, 1145, accuracy: 1,
                       "Wide windows should use the expanded 1200-point content column")
        window.setContentSize(NSSize(width: 2100, height: 650))
        try await settleDraftLayout(host)
        XCTAssertEqual(document.bounds.size.width, width, accuracy: 1)
        XCTAssertEqual(document.sections.naturalContentHeight(for: document.bounds.size.width), wrappedHeight, accuracy: 1)
        XCTAssertTrue(textEditors(in: host).first === source)
        try writeDraftSnapshot(host, named: "draft-wide-reading-column")
    }

    func testTranslationUsesContentHeightIndependentOfWindowHeight() async throws {
        for size in [NSSize(width: 920, height: 750), NSSize(width: 920, height: 580),
                     NSSize(width: 720, height: 450), NSSize(width: 720, height: 360)] {
            let fixture = try Fixture()
            for index in 0..<5 {
                fixture.editor.inputText = "Earlier message \(index)"
                fixture.editor.createSourceDraft()
            }
            fixture.editor.inputText = "A short source with a short translation."
            let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            try await settleDraftLayout(host)
            let source = try XCTUnwrap(textEditors(in: host).first)
            let document = try XCTUnwrap(draftDocument(containing: source))
            let compactHeight = document.frame.height

            try await translate(fixture, to: "译文也需要足够的阅读空间。")
            try await settleDraftLayout(host)
            let sessionScroll = try XCTUnwrap(enclosingSessionScrollView(of: document))
            XCTAssertGreaterThan(document.frame.height, compactHeight)
            XCTAssertEqual(document.frame.height,
                           document.sections.naturalContentHeight(for: document.bounds.width), accuracy: 1)
            XCTAssertEqual(document.sections.bounds.maxY - document.sections.translationEditor.frame.maxY,
                           MessageEditorLayout.bodyBottomInset, accuracy: 1)
            XCTAssertTrue(textEditors(in: host).first === source)
            XCTAssertEqual(textEditors(in: host).count, 2)
            XCTAssertTrue(document.sections.translationEditor.enclosingScrollView === sessionScroll)
            try writeDraftSnapshot(host, named: "draft-short-translation-\(Int(size.width))x\(Int(size.height))")
        }
    }

    func testCollapsingLongTranslationRestoresCompactSourceWithoutReplacingEditor() async throws {
        let fixture = try Fixture()
        fixture.editor.inputText = "Keep a short source."
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 650),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await settleDraftLayout(host)
        let source = try XCTUnwrap(textEditors(in: host).first)
        let document = try XCTUnwrap(draftDocument(containing: source))
        let compactHeight = document.frame.height
        source.setSelectedRange(NSRange(location: 5, length: 0))
        try await translate(fixture, to: String(repeating: "Translated paragraph.\n", count: 40))
        try await settleDraftLayout(host)
        XCTAssertGreaterThan(document.frame.height, compactHeight)
        XCTAssertEqual(textEditors(in: host).count, 2)
        try writeDraftSnapshot(host, named: "draft-long-translation")
        fixture.editor.collapseTranslation()
        try await settleDraftLayout(host)
        XCTAssertEqual(document.frame.height, compactHeight, accuracy: 2)
        XCTAssertTrue(textEditors(in: host).first === source)
        XCTAssertEqual(source.selectedRange(), NSRange(location: 5, length: 0))
    }

    func testReorderingActiveDraftPreservesNativeEditorsTranslationFocusAndUndo() async throws {
        let fixture = try Fixture()
        fixture.editor.inputText = "Source draft"
        try await translate(fixture, to: "Translation")
        let selectedID = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
        let window = InlineTestWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 450),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await settleDraftLayout(host)
        let source = try XCTUnwrap(textEditors(in: host).first { $0.string == "Source draft" })
        let translation = try XCTUnwrap(textEditors(in: host).first { $0.string == "Translation" })
        source.setSelectedRange(NSRange(location: 3, length: 0))
        window.makeFirstResponder(translation)
        try await Task.sleep(for: .milliseconds(20))
        translation.insertText(" edited", replacementRange: NSRange(location: 11, length: 0))
        translation.breakUndoCoalescing()
        try await Task.sleep(for: .milliseconds(20))
        let translationSelection = translation.selectedRange()
        XCTAssertTrue(translation.undoManager?.canUndo == true)

        XCTAssertTrue(fixture.editor.moveSourceDraft(selectedID, before: nil))
        try await settleDraftLayout(host)
        XCTAssertEqual(fixture.editor.messagesInSelectedSession.last?.id, selectedID)
        XCTAssertEqual(fixture.editor.selectedSourceDraftID, selectedID)
        let editors = textEditors(in: host)
        XCTAssertTrue(editors.contains { $0 === source })
        XCTAssertTrue(editors.contains { $0 === translation })
        let document = try XCTUnwrap(draftDocument(containing: source))
        let sessionScroll = try XCTUnwrap(enclosingSessionScrollView(of: document))
        XCTAssertGreaterThanOrEqual(document.visibleRect.height, document.bounds.height - 2)
        XCTAssertTrue(document.enclosingScrollView === sessionScroll)
        XCTAssertTrue(window.firstResponder === translation)
        XCTAssertEqual(source.selectedRange(), NSRange(location: 3, length: 0))
        XCTAssertEqual(translation.selectedRange(), translationSelection)
        XCTAssertEqual(fixture.editor.inputText, "Source draft")
        XCTAssertEqual(fixture.editor.outputText, "Translation edited")
        translation.undoManager?.undo()
        XCTAssertEqual(fixture.editor.outputText, "Translation")
        XCTAssertEqual(fixture.editor.inputText, "Source draft")
        try writeDraftSnapshot(host, named: "draft-reordered-translation")
    }

    func testSelfSizingDocumentMeasuresFullTextWithoutAnInnerScrollView() {
        let document = DraftDocumentView()
        document.frame = NSRect(x: 0, y: 0, width: 320, height: 120)
        document.sections.sourceEditor.setText("Short message")
        document.layoutSubtreeIfNeeded()
        let width = document.bounds.width
        let compactHeight = document.intrinsicContentSize.height
        document.sections.sourceEditor.setText(String(repeating: "A long message that wraps across several lines. ", count: 30))
        document.invalidateContentSize()
        document.layoutSubtreeIfNeeded()
        XCTAssertEqual(document.bounds.width, width, accuracy: 0.5)
        XCTAssertGreaterThan(document.intrinsicContentSize.height, 600)
        XCTAssertNil(document.sections.sourceEditor.enclosingScrollView)
        document.sections.sourceEditor.setText("Short again")
        XCTAssertEqual(document.intrinsicContentSize.height, compactHeight, accuracy: 1)
    }

    func testDocumentHeightFollowsWrappedTextAndTrailingNewlines() {
        let document = DraftDocumentSections()
        document.showsTranslation = true
        document.showsTranslationEditor = true
        document.sourceEditor.setText("Short draft")
        document.translationEditor.setText("Translation")
        document.arrange(in: NSSize(width: 500, height: 300))
        let shortHeight = document.sourceEditor.contentHeight(for: 500)
        document.sourceEditor.setText("Short draft\n")
        document.arrange(in: NSSize(width: 500, height: 300))
        XCTAssertGreaterThan(document.sourceEditor.contentHeight(for: 500), shortHeight)

        document.sourceEditor.setText(String(repeating: "较长的中文内容 👋🏼 and wrapped English text. ", count: 40))
        document.arrange(in: NSSize(width: 500, height: 300))
        let wideHeight = document.sourceEditor.frame.height
        document.arrange(in: NSSize(width: 250, height: 300))
        XCTAssertGreaterThan(document.sourceEditor.frame.height, wideHeight)
        XCTAssertGreaterThan(document.frame.height, 300)
        XCTAssertGreaterThan(document.translationControls.frame.minY, document.sourceEditor.frame.maxY)
        XCTAssertGreaterThan(document.translationEditor.frame.minY, document.translationControls.frame.maxY)
        XCTAssertEqual(document.translationControls.frame.minY - document.sourceEditor.frame.maxY, 16, accuracy: 1)
        XCTAssertEqual(document.translationEditor.frame.minY - document.translationControls.frame.maxY, 6, accuracy: 1)
        XCTAssertEqual(document.frame.maxY - document.translationEditor.frame.maxY, MessageEditorLayout.bodyBottomInset, accuracy: 1,
                       "The last translation line must retain bottom breathing room")
    }

    func testFreshTranslationHeaderExposesLanguageAlternativeAndCollapseActions() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "我觉得这个方向不错。我们先做一个简单版本，再根据实际使用体验继续调整。"
        try await translate(fixture, to: "I like this direction. Let’s start with a simple version and refine it based on how it feels to use.")
        let controls = TranslationDocumentControls()
        controls.update(viewModel: editor)

        XCTAssertTrue(controls.statusLabel.isHidden)
        XCTAssertFalse(controls.statusButton.isHidden)
        XCTAssertTrue(controls.statusButton.isEnabled)
        XCTAssertEqual(controls.statusButton.title, "Try another")
        XCTAssertTrue(controls.statusButton.accessibilityLabel()?.contains("Try another") == true)
        XCTAssertNotNil(controls.statusButton.action)
        XCTAssertEqual(controls.languageButton.title, "English")
        XCTAssertEqual(controls.languageButton.accessibilityRole(), .popUpButton)
        XCTAssertEqual(controls.languageButton.accessibilityValue() as? String, "English")
        XCTAssertEqual(controls.sectionLabel.stringValue, "Translation")
        XCTAssertFalse(controls.collapseButton.isHidden)
        XCTAssertTrue(controls.collapseButton.isEnabled)
        XCTAssertNotNil(controls.collapseButton.action)
        XCTAssertTrue(controls.candidatePositionLabel.isHidden)
        XCTAssertFalse(controls.previousCandidateButton.isEnabled)
        XCTAssertFalse(controls.nextCandidateButton.isEnabled)

        controls.copyButton.performClick(nil)
        controls.update(viewModel: editor)
        XCTAssertEqual(fixture.clipboard.writes.last, editor.outputText)
        XCTAssertEqual(controls.copyButton.toolTip, "Copied")

        controls.statusButton.performClick(nil)
        XCTAssertTrue(editor.isLoading)
        try await fixture.engine.waitForRequests(2)
        let alternativeRequest = await fixture.engine.request(at: 1)
        XCTAssertEqual(alternativeRequest.alternative?.previousTranslation, editor.outputText)
        await fixture.engine.finishRequest(at: 1, text: "Start small, then refine it with feedback.")
        try await waitUntil { !editor.isLoading }

        editor.selectPreviousTranslationVersion()
        XCTAssertFalse(editor.isOutputStale)
        editor.selectNextTranslationVersion()
        XCTAssertFalse(editor.isOutputStale)
        controls.update(viewModel: editor)
        XCTAssertEqual(controls.statusButton.title, "Try another")
        XCTAssertTrue(controls.statusButton.accessibilityLabel()?.contains("Try another") == true)
        XCTAssertTrue(NSApp.sendAction(
            try XCTUnwrap(controls.statusButton.action),
            to: controls.statusButton.target,
            from: controls.statusButton
        ))
        try await fixture.engine.waitForRequests(3)
        await fixture.engine.finishRequest(at: 2, text: "Another concise translation")
        try await waitUntil { !editor.isLoading }

        controls.update(viewModel: editor)
        XCTAssertTrue(NSApp.sendAction(
            try XCTUnwrap(controls.collapseButton.action),
            to: controls.collapseButton.target,
            from: controls.collapseButton
        ))
        XCTAssertFalse(editor.isTranslationVisible)
        XCTAssertEqual(editor.outputText, "Another concise translation")
    }

    func testRetainedTranslationIsReadOnlyOnlyWhileRegenerating() async throws {
        let fixture = try Fixture()
        fixture.editor.inputText = "原文"
        try await translate(fixture, to: "Existing translation")
        let host = NSHostingView(rootView: DraftDocumentEditor(
            viewModel: fixture.editor,
            isSourceFocused: .constant(false),
            sourcePlaceholder: "Type in any language"
        ))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 330),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(40))

        fixture.editor.translate()
        try await fixture.engine.waitForRequests(2)
        try await Task.sleep(for: .milliseconds(30))
        host.layoutSubtreeIfNeeded()
        let translation = try XCTUnwrap(textEditors(in: host).last)
        XCTAssertFalse(translation.isEditable)
        XCTAssertTrue(translation.isSelectable)

        fixture.editor.cancelTranslationRequest()
        try await Task.sleep(for: .milliseconds(30))
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(translation.isEditable)
        XCTAssertTrue(translation.isSelectable)
        XCTAssertEqual(fixture.editor.outputText, "Existing translation")
    }

    func testTranslationControlsFitInLightDarkAndNarrowDocuments() async throws {
        let fixture = try Fixture()
        fixture.editor.inputText = "我觉得这个方向不错。我们先做一个简单版本，再根据实际使用体验继续调整。"
        try await translate(fixture, to: "I like this direction. Let’s start with a simple version and refine it based on how it feels to use.")
        try await translate(fixture, to: "Start with a small version and adapt it as we use it.")
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for width in [CGFloat(760), 460, 332, 300] {
                let host = NSHostingView(rootView: DraftDocumentEditor(
                    viewModel: fixture.editor,
                    isSourceFocused: .constant(false),
                    sourcePlaceholder: "Type in any language"
                ).background(ZDraftTheme.Palette.surface))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 330), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: appearance)
                window.contentView = host
                defer { window.close() }
                try await Task.sleep(for: .milliseconds(50))
                host.layoutSubtreeIfNeeded()
                let source = try XCTUnwrap(textEditors(in: host).first)
                let scroll = try XCTUnwrap(draftDocument(containing: source))
                let controls = scroll.sections.translationControls
                XCTAssertTrue(draftDocument(containing: controls) === scroll)
                let buttons = [
                    controls.languageButton,
                    controls.previousCandidateButton, controls.nextCandidateButton,
                    controls.statusButton, controls.copyButton, controls.collapseButton
                ].filter { !$0.isHidden }
                for (index, button) in buttons.enumerated() {
                    XCTAssertGreaterThanOrEqual(button.frame.minX, 0)
                    XCTAssertGreaterThanOrEqual(button.frame.minY, 0)
                    XCTAssertLessThanOrEqual(button.frame.maxX, controls.bounds.maxX)
                    XCTAssertLessThanOrEqual(button.frame.maxY, controls.bounds.maxY)
                    for other in buttons.dropFirst(index + 1) {
                        XCTAssertFalse(button.frame.intersects(other.frame),
                                       "Translation controls must not overlap at \(width)-point editor width")
                    }
                }
                if width >= 332 {
                    if width >= 760 { XCTAssertFalse(controls.sectionLabel.isHidden) }
                    if !controls.sectionLabel.isHidden {
                        XCTAssertLessThan(controls.sectionLabel.frame.maxX, controls.languageButton.frame.minX)
                    }
                    XCTAssertLessThan(controls.languageButton.frame.maxX, controls.previousCandidateButton.frame.minX)
                    XCTAssertLessThan(controls.nextCandidateButton.frame.maxX, controls.statusButton.frame.minX)
                    XCTAssertLessThan(controls.statusButton.frame.maxX, controls.copyButton.frame.minX)
                    XCTAssertLessThan(controls.copyButton.frame.maxX, controls.collapseButton.frame.minX)
                } else {
                    XCTAssertGreaterThan(controls.bounds.height, 24,
                                         "Narrow documents should wrap controls before they overlap")
                }

                if let directory = ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"],
                   let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let url = URL(fileURLWithPath: directory).appending(path: "translation-\(appearance.rawValue)-\(Int(width)).png")
                    try bitmap.representation(using: .png, properties: [:])?.write(to: url)
                }

                fixture.editor.errorMessage = "A longer translation error message should wrap without overlapping the Retry action or the translated text."
                try await Task.sleep(for: .milliseconds(20))
                host.layoutSubtreeIfNeeded()
                XCTAssertFalse(controls.statusLabel.isHidden)
                for button in buttons {
                    XCTAssertFalse(controls.statusLabel.frame.intersects(button.frame),
                                   "A wrapping status message must not cover translation actions")
                }
                XCTAssertLessThanOrEqual(controls.statusLabel.frame.maxY, controls.bounds.maxY)
                XCTAssertGreaterThan(scroll.sections.translationEditor.frame.minY, controls.frame.maxY)
                fixture.editor.errorMessage = nil
            }
        }
        fixture.editor.selectTargetLanguage(.traditionalChinese, regenerate: false)
        let controls = TranslationDocumentControls()
        controls.update(viewModel: fixture.editor)
        let width: CGFloat = 300 - 2 * MessageEditorLayout.textHorizontalInset
        _ = controls.arrange(width: width)
        XCTAssertGreaterThanOrEqual(controls.languageButton.frame.width, controls.languageButton.intrinsicContentSize.width)
        XCTAssertLessThanOrEqual(controls.languageButton.frame.maxX, width)
        XCTAssertGreaterThanOrEqual(controls.previousCandidateButton.frame.minY, controls.languageButton.frame.maxY)
    }

    func testLatestNativeFocusWinsBeforeDeferredBindingsArePublished() async throws {
        let fixture = try Fixture()
        var sourceFocused = false
        let document = DraftDocumentEditor(
            viewModel: fixture.editor,
            isSourceFocused: Binding(get: { sourceFocused }, set: { sourceFocused = $0 }),
            sourcePlaceholder: "Source"
        )
        let coordinator = document.makeCoordinator()
        coordinator.draftID = fixture.editor.selectedSourceDraftID
        coordinator.setSourceFocus(true)
        XCTAssertTrue(coordinator.wantsSourceFocus)
        coordinator.setSourceFocus(false)
        XCTAssertFalse(coordinator.wantsSourceFocus)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(sourceFocused, "A deferred Source focus update must not overwrite a later translation focus")
        XCTAssertFalse(coordinator.wantsSourceFocus)
    }

    func testDraftSwitchInvalidatesDeferredFocusEvenWhenReturningToTheOriginalDraft() async throws {
        let fixture = try Fixture()
        var sourceFocused = false
        let document = DraftDocumentEditor(
            viewModel: fixture.editor,
            isSourceFocused: Binding(get: { sourceFocused }, set: { sourceFocused = $0 }),
            sourcePlaceholder: "Source"
        )
        let coordinator = document.makeCoordinator()
        let originalID = try XCTUnwrap(fixture.editor.selectedSourceDraftID)
        let otherID = try XCTUnwrap(fixture.editor.sourceDrafts.first { $0.id != originalID }?.id)
        coordinator.draftID = originalID
        coordinator.setSourceFocus(true)
        coordinator.draftID = otherID
        coordinator.draftID = originalID
        XCTAssertFalse(coordinator.wantsSourceFocus)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(sourceFocused, "Returning to a draft must not revive an obsolete queued focus request")
        XCTAssertFalse(coordinator.wantsSourceFocus)
    }

    func testNativeEditsAndUndoKeepSourceAndTranslationSeparate() async throws {
        let fixture = try Fixture()
        fixture.editor.inputText = "原文"
        try await translate(fixture, to: "Translation")
        let host = NSHostingView(rootView: MainPanelView(viewModel: fixture.editor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 450), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(60))
        host.layoutSubtreeIfNeeded()
        let editors = textEditors(in: host)
        let source = try XCTUnwrap(editors.first { $0.string == "原文" })
        let translation = try XCTUnwrap(editors.first { $0.string == "Translation" })
        XCTAssertTrue(window.makeFirstResponder(translation), "The translation editor must accept native focus")
        XCTAssertTrue(window.firstResponder === translation, "The translation editor must hold focus immediately")
        try await Task.sleep(for: .milliseconds(20))
        translation.insertText(" edited", replacementRange: NSRange(location: 11, length: 0))
        translation.breakUndoCoalescing()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(fixture.editor.outputText, "Translation edited")
        XCTAssertEqual(fixture.editor.inputText, "原文")
        XCTAssertTrue(window.firstResponder === translation,
                      "After editing, responder is \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"); source focus requested: \((draftDocument(containing: source))?.wantsSourceFocus == true)")
        translation.undoManager?.undo()
        XCTAssertEqual(fixture.editor.outputText, "Translation")
        XCTAssertEqual(fixture.editor.inputText, "原文")
        translation.undoManager?.redo()
        XCTAssertEqual(fixture.editor.outputText, "Translation edited")
        translation.undoManager?.undo()

        window.makeFirstResponder(source)
        source.insertText(" 👋🏼", replacementRange: NSRange(location: 2, length: 0))
        source.breakUndoCoalescing()
        XCTAssertEqual(fixture.editor.inputText, "原文 👋🏼")
        XCTAssertEqual(fixture.editor.outputText, "Translation")
        source.undoManager?.undo()
        XCTAssertEqual(fixture.editor.inputText, "原文")

        source.setSelectedRange(NSRange(location: 2, length: 0))
        source.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        fixture.editor.outputText = "Updated translation"
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(source.hasMarkedText(), "An output update must not interrupt source IME composition")
        source.insertText("拼", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(fixture.editor.inputText, "原文拼")

        fixture.editor.selectSourceDraft(fixture.editor.sourceDrafts[1].id)
        try await Task.sleep(for: .milliseconds(20))
        let nextSource = try XCTUnwrap(textEditors(in: host).first)
        XCTAssertFalse(nextSource === source)
        XCTAssertEqual(nextSource.string, "")
        XCTAssertFalse(nextSource.hasMarkedText())
        XCTAssertFalse(nextSource.undoManager?.canUndo ?? true, "Undo must not restore text from a different draft")
        fixture.editor.selectSourceDraft(fixture.editor.sourceDrafts[0].id)
        try await Task.sleep(for: .milliseconds(20))
        let restoredEditors = textEditors(in: host)
        let restoredSource = try XCTUnwrap(restoredEditors.first { $0.string == "原文拼" })
        let restoredTranslation = try XCTUnwrap(restoredEditors.first { $0.string == "Updated translation" })
        XCTAssertTrue(restoredSource === source)
        XCTAssertTrue(restoredTranslation === translation)
    }

    private func textEditors(in view: NSView) -> [NSTextView] {
        guard !view.isHidden else { return [] }
        return (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap { textEditors(in: $0) }
    }

    private func enclosingSessionScrollView(of document: NSView) -> NSScrollView? {
        var ancestor = document.superview
        while let view = ancestor {
            if let scrollView = view as? NSScrollView { return scrollView }
            ancestor = view.superview
        }
        return nil
    }

    private func settleDraftLayout(_ host: NSView) async throws {
        // A convenience for static appearance checks. Navigation stability is
        // separately sampled on every display interval below.
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()
    }

    private func waitForDraftScroll(
        _ host: NSView,
        text: String,
        showingHistory: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        var observedState = "No selected editor in the session scroll view"
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            if let editor = textEditors(in: host).first,
               editor.string == text,
               let document = draftDocument(containing: editor),
               let sessionScroll = enclosingSessionScrollView(of: document) {
                let offset = sessionScroll.contentView.bounds.origin.y
                let viewport = sessionScroll.contentView.convert(sessionScroll.contentView.bounds, to: nil)
                let editorFrame = document.convert(document.bounds, to: nil)
                let historyHeight = viewport.maxY - editorFrame.maxY
                observedState = "offset=\(offset), history=\(historyHeight), visible=\(document.visibleRect.height)/\(document.bounds.height)"
                if document.visibleRect.height >= document.bounds.height - 2,
                   showingHistory ? offset > 0 : offset < 2 {
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Draft scroll did not settle: \(observedState)", file: file, line: line)
    }

    private func writeDraftSnapshot(_ host: NSView, named name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"] else { return }
        let folder = URL(filePath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: folder.appending(path: name + ".png"))
    }

    func testEmptyDraftCannotActivateTranslationOrQueueGeneration() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        XCTAssertFalse(editor.isTranslationVisible)
        editor.collapseTranslation()
        editor.translate()
        XCTAssertFalse(editor.isTranslationVisible)
        XCTAssertFalse(editor.isLoading)
        XCTAssertEqual(editor.inputText, "")
        editor.inputText = "New draft"
        XCTAssertFalse(editor.isTranslationVisible, "An empty-draft shortcut must not enable translation later")
        let count = await fixture.engine.requestCount
        XCTAssertEqual(count, 0)
    }

    func testTranslationCommandUpdatesStaleDraftAndNeverCollapsesResult() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "第一版"

        editor.translate()
        XCTAssertTrue(editor.isTranslationVisible)
        XCTAssertTrue(editor.isLoading)
        try await fixture.engine.waitForRequests(1)
        await fixture.engine.finishRequest(at: 0, text: "First version")
        try await waitUntil { !editor.isLoading }
        XCTAssertEqual(editor.outputText, "First version")

        editor.inputText = "第二版"
        XCTAssertTrue(editor.isOutputStale)
        editor.translate()
        XCTAssertTrue(editor.isTranslationVisible)
        XCTAssertTrue(editor.isLoading)
        try await fixture.engine.waitForRequests(2)
        await fixture.engine.finishRequest(at: 1, text: "Second version")
        try await waitUntil { !editor.isLoading }
        XCTAssertEqual(editor.outputText, "Second version")

        editor.collapseTranslation()
        XCTAssertFalse(editor.isTranslationVisible)
        editor.translate()
        XCTAssertTrue(editor.isTranslationVisible, "Translate must generate and reveal instead of toggling visibility")
        try await fixture.engine.waitForRequests(3)
        await fixture.engine.finishRequest(at: 2, text: "Second version refreshed")
        try await waitUntil { !editor.isLoading }
        XCTAssertEqual(editor.outputText, "Second version refreshed")
    }

    func testTranslateImmediatelyShowsCloudLoadingAndCanBeCanceled() throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "请翻译这条消息"

        editor.translate()

        XCTAssertTrue(editor.isTranslationVisible)
        XCTAssertTrue(editor.isLoading, "Translation starts directly without model preparation")
        XCTAssertNil(editor.errorMessage)

        let loadingControls = TranslationDocumentControls()
        loadingControls.update(viewModel: editor)
        XCTAssertEqual(loadingControls.statusLabel.stringValue, "Translating…")
        editor.cancelTranslationRequest()

        let controls = TranslationDocumentControls()
        controls.update(viewModel: editor)
        XCTAssertEqual(controls.statusButton.title, "Translate")
    }

    func testAutomaticAndManualClipboardCopyRemainIndependentFromTranslate() async throws {
        let manualFixture = try Fixture(automaticallyCopiesTranslation: false)
        manualFixture.editor.inputText = "不要自动复制"
        try await translate(manualFixture, to: "Do not copy automatically")
        XCTAssertTrue(manualFixture.clipboard.writes.isEmpty)

        manualFixture.editor.collapseTranslation()
        manualFixture.editor.copyOutput()
        XCTAssertEqual(manualFixture.clipboard.writes, ["Do not copy automatically"])
        XCTAssertEqual(manualFixture.todayUsage.translationCompletions, 1)
        XCTAssertEqual(manualFixture.todayUsage.copyActions, 1)

        let automaticFixture = try Fixture(automaticallyCopiesTranslation: true)
        automaticFixture.editor.inputText = "自动复制"
        try await translate(automaticFixture, to: "Copy automatically")
        XCTAssertEqual(automaticFixture.clipboard.writes, ["Copy automatically"])
        XCTAssertEqual(automaticFixture.todayUsage.translationCompletions, 1)
        XCTAssertEqual(
            automaticFixture.todayUsage.copyActions,
            0,
            "Automatic clipboard behavior should not be counted as a user interaction"
        )
    }

    func testAlternativesUseTheViewedModelOutputAndResetWhenLanguageChanges() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "我们明天继续讨论。"
        try await translate(fixture, to: "We’ll continue the discussion tomorrow.")
        XCTAssertEqual(editor.translationVersions.count, 1)
        editor.outputText = "Private hand edit"
        try await translate(fixture, to: "Let’s pick this up again tomorrow.")
        let second = await fixture.engine.request(at: 1)
        XCTAssertEqual(second.alternative?.previousTranslation, "We’ll continue the discussion tomorrow.")
        XCTAssertEqual(editor.selectedTranslationVersionIndex, 1)
        editor.selectPreviousTranslationVersion()
        XCTAssertEqual(editor.outputText, "Private hand edit")
        try await translate(fixture, to: "Tomorrow we can come back to this.")
        let third = await fixture.engine.request(at: 2)
        XCTAssertEqual(third.alternative?.previousTranslation, second.alternative?.previousTranslation)
        XCTAssertNotEqual(third.alternative?.attempt, second.alternative?.attempt)

        let controls = TranslationDocumentControls()
        controls.update(viewModel: editor)
        let japanese = try XCTUnwrap(controls.makeLanguageMenu().items.first { $0.title == "Japanese" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(japanese.action), to: japanese.target, from: japanese))
        try await fixture.engine.waitForRequests(4)
        let switched = await fixture.engine.request(at: 3)
        XCTAssertEqual(switched.targetLanguage, .japanese)
        XCTAssertNil(switched.alternative)
        await fixture.engine.finishRequest(at: 3, text: "明日、引き続き話し合いましょう。")
        try await waitUntil { !editor.isLoading }
        XCTAssertEqual(editor.translationVersions.count, 1)
        XCTAssertEqual(editor.selectedTargetLanguage, .japanese)
    }

    func testTypographicDuplicateKeepsEditsAndAdvancesTheNextApproach() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "请先核对明天的安排，再确认会议。"
        let original = "Please review tomorrow’s schedule before confirming the meeting with everyone involved."
        try await translate(fixture, to: original)
        editor.outputText = "My hand-edited wording."
        try await translate(fixture, to: original.replacingOccurrences(of: "’", with: "'"))
        XCTAssertEqual(editor.translationVersions.count, 1)
        XCTAssertEqual(editor.outputText, "My hand-edited wording.")
        XCTAssertNotNil(editor.translationNotice)
        try await translate(fixture, to: "Before you confirm the meeting, check what’s on for tomorrow.")
        let request = await fixture.engine.request(at: 2)
        XCTAssertEqual(request.alternative?.attempt, 1)
        XCTAssertEqual(request.alternative?.previousTranslation, original)
        XCTAssertEqual(editor.translationVersions.count, 2)
        XCTAssertNil(editor.translationNotice)
    }

    func testTranslateMenuUsesCommandTAndRoutesOnlyTranslation() throws {
        var translationCount = 0
        let actions = TranslationMenuActions(
            canTranslate: { true },
            translateHandler: { translationCount += 1 }
        )
        let translateItem = actions.makeTranslateMenuItem(shortcut: .defaultTranslateShortcut)

        XCTAssertEqual(translateItem.keyEquivalent, "t")
        XCTAssertEqual(translateItem.keyEquivalentModifierMask, .command)
        XCTAssertEqual(translateItem.action, #selector(TranslationMenuActions.translate))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(translateItem.action), to: translateItem.target, from: translateItem))
        XCTAssertEqual(translationCount, 1)
    }

    func testClearingKeepsRetainedTranslationCollapsedWhenContentReturns() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "原文"
        try await translate(fixture, to: "Original text")
        XCTAssertTrue(editor.isTranslationVisible)
        editor.clearInput()
        XCTAssertFalse(editor.isTranslationVisible)
        editor.inputText = " \n\t　"
        XCTAssertFalse(editor.hasDraftContent)
        XCTAssertFalse(editor.isTranslationVisible)
        editor.inputText = "新原文"
        XCTAssertFalse(editor.isTranslationVisible, "Refilling a cleared draft must not reopen an old translation")
        XCTAssertEqual(editor.outputText, "Original text")
        XCTAssertTrue(editor.isOutputStale)

        editor.translate()
        XCTAssertTrue(editor.isTranslationVisible)
        try await fixture.engine.waitForRequests(2)
        await fixture.engine.finishRequest(at: 1, text: "New original text")
        try await waitUntil { !editor.isLoading }
        XCTAssertEqual(editor.outputText, "New original text")
        XCTAssertFalse(editor.isOutputStale)
        editor.clearInput()
        editor.inputText = "再次输入"
        XCTAssertFalse(editor.isTranslationVisible)
        let count = await fixture.engine.requestCount
        XCTAssertEqual(count, 2, "Refilling a draft must not update a retained translation automatically")
    }

    func testTranslationActivationBelongsToEachDraft() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        let firstID = try XCTUnwrap(editor.selectedSourceDraftID)
        let secondID = editor.sourceDrafts[1].id
        editor.inputText = "第一条"
        try await translate(fixture, to: "First")
        editor.selectSourceDraft(secondID)
        XCTAssertFalse(editor.isTranslationVisible)
        editor.inputText = "第二条"
        XCTAssertFalse(editor.isTranslationVisible)
        try await translate(fixture, to: "Second")
        editor.collapseTranslation()
        editor.selectSourceDraft(firstID)
        XCTAssertTrue(editor.isTranslationVisible)
        editor.selectSourceDraft(secondID)
        XCTAssertFalse(editor.isTranslationVisible)
    }

    func testClearingDuringTranslationRejectsLateResult() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "旧原文"
        try await translate(fixture, to: "Existing translation")
        editor.translate()
        try await fixture.engine.waitForRequests(2)
        editor.clearInput()
        XCTAssertFalse(editor.isLoading)
        XCTAssertFalse(editor.isTranslationVisible)
        await fixture.engine.finishRequest(at: 1, text: "Late result")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(editor.outputText, "Existing translation")
        XCTAssertFalse(editor.isTranslationVisible)
        editor.inputText = "新原文"
        XCTAssertFalse(editor.isTranslationVisible)
        XCTAssertEqual(editor.outputText, "Existing translation")
    }

    func testTranslationCommandReplacesCollapsedStaleOutput() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "明天下午评审"
        try await translate(fixture, to: "Review tomorrow afternoon.")
        editor.outputText = "Let's review tomorrow afternoon."
        editor.collapseTranslation()
        editor.inputText = "后天下午评审"
        XCTAssertTrue(editor.isOutputStale)
        editor.translate()
        XCTAssertTrue(editor.isTranslationVisible)
        XCTAssertTrue(editor.isLoading)
        XCTAssertEqual(editor.outputText, "Let's review tomorrow afternoon.")
        XCTAssertTrue(editor.isOutputStale)
        try await fixture.engine.waitForRequests(2)
        await fixture.engine.finishRequest(at: 1, text: "Review the day after tomorrow afternoon.")
        try await waitUntil { !editor.isLoading }
        XCTAssertEqual(editor.outputText, "Review the day after tomorrow afternoon.")
        XCTAssertFalse(editor.isOutputStale)
        let count = await fixture.engine.requestCount
        XCTAssertEqual(count, 2)
    }

    func testRegenerationCanRestoreBothEditedCandidatesAndRedoWithoutLosingNewEdits() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "原文"
        try await translate(fixture, to: "Original")
        XCTAssertFalse(editor.canRestorePreviousTranslation)
        editor.outputText = "First candidate, edited"
        try await translate(fixture, to: "Original alternative")
        editor.outputText = "Second candidate, edited"

        try await translate(fixture, to: "Regenerated")
        XCTAssertTrue(editor.canRestorePreviousTranslation)
        XCTAssertFalse(editor.isPreviousTranslationRestored)
        editor.outputText = "Regenerated, edited"
        editor.restorePreviousTranslation()
        XCTAssertTrue(editor.isPreviousTranslationRestored)
        XCTAssertEqual(editor.selectedTranslationVersionIndex, 1)
        XCTAssertEqual(editor.outputText, "Second candidate, edited")
        XCTAssertFalse(editor.isOutputStale)
        editor.selectPreviousTranslationVersion()
        XCTAssertEqual(editor.outputText, "First candidate, edited")
        editor.outputText = "First candidate, edited again"

        editor.restorePreviousTranslation()
        XCTAssertFalse(editor.isPreviousTranslationRestored)
        XCTAssertEqual(editor.outputText, "Regenerated, edited")
        XCTAssertFalse(editor.canSelectNextTranslationVersion)
        editor.restorePreviousTranslation()
        XCTAssertEqual(editor.outputText, "First candidate, edited again")
    }

    func testShowingTranslationReopensExistingEditedOutputWithoutGenerating() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "原文"
        editor.showTranslation()
        try await fixture.engine.waitForRequests(1)
        editor.collapseTranslation()
        editor.showTranslation()
        XCTAssertTrue(editor.isTranslationVisible)
        await fixture.engine.finishRequest(at: 0, text: "Original")
        try await waitUntil { !editor.isLoading }
        editor.outputText = "Edited original"
        editor.inputText = "修改后的原文"
        editor.collapseTranslation()
        editor.showTranslation()
        XCTAssertTrue(editor.isTranslationVisible)
        XCTAssertEqual(editor.outputText, "Edited original")
        XCTAssertTrue(editor.isOutputStale)
        XCTAssertFalse(editor.isLoading)
        let count = await fixture.engine.requestCount
        XCTAssertEqual(count, 1, "Reopening the translation must not discard edits or spend another request")
    }

    func testTranslationCommandReopensEditedCandidateOrPendingRequestBeforeRegenerating() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "会议笔记"
        let id = try XCTUnwrap(editor.selectedSourceDraftID)
        XCTAssertTrue(editor.performTranslationCommand())
        try await fixture.engine.waitForRequests(1)
        XCTAssertFalse(editor.canPerformTranslationCommand)
        editor.collapseTranslation()
        XCTAssertTrue(editor.canPerformTranslationCommand)
        XCTAssertTrue(editor.performTranslationCommand())
        XCTAssertTrue(editor.isTranslationVisible)
        await fixture.engine.finishRequest(at: 0, text: "Meeting notes")
        try await waitUntil { !editor.isLoading }
        try await translate(fixture, to: "Meeting minutes")
        editor.outputText = "Notes from our meeting"
        editor.collapseTranslation()
        editor.inputText = "本周的会议笔记"
        XCTAssertTrue(editor.performPreparedSourceDraftAction(.translate, draftID: id))
        XCTAssertEqual(editor.selectedTranslationVersionIndex, 1)
        XCTAssertEqual(editor.outputText, "Notes from our meeting")
        XCTAssertTrue(editor.isOutputStale)
        XCTAssertFalse(editor.isLoading)
        let reopenedCount = await fixture.engine.requestCount
        XCTAssertEqual(reopenedCount, 2)
        XCTAssertTrue(editor.performTranslationCommand())
        try await fixture.engine.waitForRequests(3)
        let newSource = await fixture.engine.request(at: 2)
        XCTAssertNil(newSource.alternative)
        await fixture.engine.finishRequest(at: 2, text: "This week’s meeting notes")
        try await waitUntil { !editor.isLoading }
        XCTAssertEqual(editor.outputText, "This week’s meeting notes")
    }

    func testRestoringTranslationWaitsForCompositionThenCapturesCommittedText() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "原文"
        try await translate(fixture, to: "Original")
        try await translate(fixture, to: "Regenerated")
        editor.commitDraftEditing = { false }
        editor.restorePreviousTranslation()
        XCTAssertEqual(editor.outputText, "Regenerated")
        XCTAssertFalse(editor.isPreviousTranslationRestored)
        editor.commitDraftEditing = { [weak editor] in
            editor?.outputText = "Regenerated with committed composition"
            return true
        }
        editor.restorePreviousTranslation()
        XCTAssertEqual(editor.outputText, "Original")
        XCTAssertTrue(editor.isPreviousTranslationRestored)
        editor.commitDraftEditing = nil
        editor.restorePreviousTranslation()
        XCTAssertEqual(editor.outputText, "Regenerated with committed composition")
    }

    func testPreviousTranslationRecoveryBelongsToItsDraftAndPreservesSourceProvenance() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        let firstID = try XCTUnwrap(editor.selectedSourceDraftID)
        let secondID = editor.sourceDrafts[1].id
        editor.inputText = "旧消息"
        try await translate(fixture, to: "Old message")
        editor.outputText = "Old message, edited"
        editor.inputText = "新消息"
        try await translate(fixture, to: "New message")
        editor.restorePreviousTranslation()
        XCTAssertTrue(editor.isOutputStale)
        editor.selectSourceDraft(secondID)
        XCTAssertFalse(editor.canRestorePreviousTranslation)
        XCTAssertFalse(editor.isPreviousTranslationRestored)
        editor.restorePreviousTranslation()
        XCTAssertEqual(editor.outputText, "")
        editor.selectSourceDraft(firstID)
        XCTAssertTrue(editor.canRestorePreviousTranslation)
        XCTAssertTrue(editor.isPreviousTranslationRestored)
        XCTAssertEqual(editor.outputText, "Old message, edited")
        XCTAssertTrue(editor.isOutputStale)
        editor.restorePreviousTranslation()
        XCTAssertEqual(editor.outputText, "New message")
        XCTAssertFalse(editor.isOutputStale)
    }

    func testFailedAndCanceledRegenerationKeepRecoveryAndLateResultCannotReplaceRestoration() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "消息"
        editor.outputText = "Manually entered translation"
        try await translate(fixture, to: "Generated translation")
        editor.restorePreviousTranslation()
        XCTAssertEqual(editor.outputText, "Manually entered translation")
        XCTAssertTrue(editor.isPreviousTranslationRestored)

        editor.translate()
        try await fixture.engine.waitForRequests(2)
        await fixture.engine.failRequest(at: 1)
        try await waitUntil { !editor.isLoading }
        XCTAssertTrue(editor.isPreviousTranslationRestored)
        XCTAssertEqual(editor.outputText, "Manually entered translation")
        editor.translate()
        try await fixture.engine.waitForRequests(3)
        editor.restorePreviousTranslation()
        XCTAssertFalse(editor.isLoading)
        XCTAssertFalse(editor.isPreviousTranslationRestored)
        XCTAssertEqual(editor.outputText, "Generated translation")
        await fixture.engine.finishRequest(at: 2, text: "Late regeneration")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(editor.outputText, "Generated translation")

        editor.restorePreviousTranslation()
        try await translate(fixture, to: "Newest generation")
        XCTAssertFalse(editor.isPreviousTranslationRestored)
        editor.restorePreviousTranslation()
        XCTAssertEqual(editor.outputText, "Manually entered translation")
    }

    func testDraftSwitchKeepsEachSourceAndItsEditedTranslation() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        let firstID = try XCTUnwrap(editor.selectedSourceDraftID)
        let secondID = editor.sourceDrafts[1].id
        editor.inputText = "第一条消息"
        try await translate(fixture, to: "First message")
        editor.outputText = "First message, edited"
        editor.selectSourceDraft(secondID)
        XCTAssertEqual(editor.inputText, "")
        XCTAssertEqual(editor.outputText, "")
        editor.inputText = "第二条消息"
        try await translate(fixture, to: "Second message")
        editor.selectSourceDraft(firstID)
        XCTAssertEqual(editor.inputText, "第一条消息")
        XCTAssertEqual(editor.outputText, "First message, edited")
        XCTAssertFalse(editor.isOutputStale)
        editor.selectSourceDraft(secondID)
        XCTAssertEqual(editor.inputText, "第二条消息")
        XCTAssertEqual(editor.outputText, "Second message")
    }

    func testDraftSwitchPreservesManuallyEnteredTranslationWithoutGeneratedResult() throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        let firstID = try XCTUnwrap(editor.selectedSourceDraftID)
        editor.inputText = "原文"
        editor.outputText = "Manually entered English"
        editor.selectSourceDraft(editor.sourceDrafts[1].id)
        editor.selectSourceDraft(firstID)
        XCTAssertEqual(editor.inputText, "原文")
        XCTAssertEqual(editor.outputText, "Manually entered English")
    }

    func testSourceAndLanguageChangesCancelTranslationAndRejectLateResults() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "旧消息"
        editor.translate()
        try await fixture.engine.waitForRequests(1)
        editor.inputText = "新消息"
        XCTAssertFalse(editor.isLoading)
        await fixture.engine.finishRequest(at: 0, text: "Old message")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(editor.outputText, "", "A result for an obsolete source must be discarded")

        editor.translate()
        try await fixture.engine.waitForRequests(2)
        editor.selectTargetLanguage(.japanese, regenerate: false)
        XCTAssertFalse(editor.isLoading)
        await fixture.engine.finishRequest(at: 1, text: "New message")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(editor.outputText, "", "A result for an obsolete language must be discarded")
        XCTAssertNil(editor.errorMessage)
    }

    func testLateResultFromAnotherDraftCannotOverwriteCurrentTranslation() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "第一条"
        editor.translate()
        try await fixture.engine.waitForRequests(1)
        editor.selectSourceDraft(editor.sourceDrafts[1].id)
        editor.inputText = "第二条"
        editor.translate()
        try await fixture.engine.waitForRequests(2)
        await fixture.engine.finishRequest(at: 1, text: "Second")
        try await waitUntil { !editor.isLoading }
        await fixture.engine.finishRequest(at: 0, text: "Late first")
        // Let the deliberately cancellation-insensitive fake return its obsolete result.
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(editor.outputText, "Second")
        XCTAssertFalse(editor.isOutputStale)
    }

    func testCollapsingDuringTranslationKeepsResultHiddenAndCached() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "消息"
        editor.translate()
        try await fixture.engine.waitForRequests(1)
        editor.collapseTranslation()
        await fixture.engine.finishRequest(at: 0, text: "Message")
        try await waitUntil { !editor.isLoading }
        XCTAssertFalse(editor.isTranslationVisible)
        XCTAssertEqual(editor.outputText, "Message")
        let count = await fixture.engine.requestCount
        XCTAssertEqual(count, 1)
    }

    func testFailurePreservesPreviousTranslationForRetry() async throws {
        let fixture = try Fixture()
        let editor = fixture.editor
        editor.inputText = "消息"
        try await translate(fixture, to: "Message")
        editor.inputText = "改过的消息"
        editor.translate()
        try await fixture.engine.waitForRequests(2)
        await fixture.engine.failRequest(at: 1)
        try await waitUntil { !editor.isLoading }
        XCTAssertNotNil(editor.errorMessage)
        XCTAssertEqual(editor.outputText, "Message")
        XCTAssertTrue(editor.isOutputStale)
        try await translate(fixture, to: "Updated message")
        XCTAssertNil(editor.errorMessage)
        XCTAssertFalse(editor.isOutputStale)
    }

    func testEngineCancellationClearsLoadingState() async throws {
        let fixture = try Fixture()
        fixture.editor.inputText = "消息"
        fixture.editor.translate()
        try await fixture.engine.waitForRequests(1)
        await fixture.engine.cancelRequest(at: 0)
        try await waitUntil { !fixture.editor.isLoading }
        XCTAssertNil(fixture.editor.errorMessage)
    }

    func testCancelPreservesPreviousTranslationWithoutErrorOrAutomaticCopy() async throws {
        let fixture = try Fixture(automaticallyCopiesTranslation: true)
        let editor = fixture.editor
        editor.inputText = "旧消息"
        try await translate(fixture, to: "Existing translation")
        fixture.clipboard.writes.removeAll()

        editor.inputText = "新消息"
        editor.translate()
        try await fixture.engine.waitForRequests(2)
        XCTAssertTrue(editor.isLoading)
        editor.cancelTranslationRequest()

        XCTAssertFalse(editor.isLoading)
        XCTAssertNil(editor.errorMessage)
        XCTAssertTrue(editor.isTranslationVisible)
        XCTAssertEqual(editor.outputText, "Existing translation")

        await fixture.engine.finishRequest(at: 1, text: "Late translation")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(editor.outputText, "Existing translation")
        XCTAssertTrue(fixture.clipboard.writes.isEmpty)
    }

    private func translate(
        _ fixture: Fixture,
        to text: String
    ) async throws {
        let index = await fixture.engine.requestCount
        fixture.editor.translate()
        try await fixture.engine.waitForRequests(index + 1)
        await fixture.engine.finishRequest(at: index, text: text)
        try await waitUntil { !fixture.editor.isLoading }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Translation state did not settle")
        throw TestFailure.timedOut
    }
}

// Exercise native focus-dependent rendering without activating a window over the user's app.
private final class InlineTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

@MainActor
private final class Fixture {
    let engine = ControlledWritingEngine()
    let config: ConfigStore
    let clipboard: ClipboardRecorder
    let usage: UsageStatisticsStore
    let editor: EditorViewModel
    let directory: URL

    var todayUsage: DailyUsageActivity {
        usage.statistics.activity(forLast: 1).last ?? DailyUsageActivity(day: Date())
    }

    init(
        automaticallyCopiesTranslation: Bool = false
    ) throws {
        let clipboard = ClipboardRecorder()
        self.clipboard = clipboard
        directory = FileManager.default.temporaryDirectory.appending(path: "translation-tests-\(UUID())")
        let config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        self.config = config
        config.configuration.copyGeneratedResultToClipboard = automaticallyCopiesTranslation
        let database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
        usage = UsageStatisticsStore(
            database: database,
            legacyFileURL: directory.appending(path: "no-legacy-statistics.json")
        )
        let drafts = SourceDraftStore(
            database: database,
            legacyFileURL: directory.appending(path: "no-legacy-drafts.json")
        )
        XCTAssertTrue(drafts.createSession())
        let firstID = try XCTUnwrap(drafts.selectedDraftID)
        drafts.createDraft()
        drafts.selectDraft(id: firstID)
        editor = EditorViewModel(
            configStore: config,
            sourceDraftStore: drafts,
            polishEngine: engine,
            translationEngine: engine,
            usageStatisticsStore: usage,
            clipboardWriter: { [weak clipboard] text in clipboard?.writes.append(text) }
        )
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

@MainActor
private final class ClipboardRecorder {
    var writes: [String] = []
}

private enum TestFailure: Error { case timedOut, unavailable }

private actor ControlledWritingEngine: WritingEngine, TranslationEngine {
    private var requests: [TranslationRequest] = []
    private var continuations: [Int: CheckedContinuation<TranslationResult, Error>] = [:]
    private var completionResponse: String?
    private(set) var completionRequestCount = 0
    var requestCount: Int { requests.count }

    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        throw TestFailure.unavailable
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        let index = requests.count
        requests.append(request)
        return try await withCheckedThrowingContinuation { continuations[index] = $0 }
    }

    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        completionRequestCount += 1
        let response = completionResponse
        return AsyncThrowingStream { continuation in
            if let response { continuation.yield(response) }
            continuation.finish()
        }
    }

    func setCompletionResponse(_ response: String?) {
        completionResponse = response
    }

    func request(at index: Int) -> TranslationRequest {
        requests[index]
    }

    func finishRequest(at index: Int, text: String) {
        continuations.removeValue(forKey: index)?.resume(
            returning: TranslationResult(
                requestID: requests[index].requestID,
                candidates: [TranslationCandidate(kind: .idiomatic, text: text)]
            )
        )
    }

    func failRequest(at index: Int) {
        continuations.removeValue(forKey: index)?.resume(throwing: TestFailure.unavailable)
    }

    func cancelRequest(at index: Int) {
        continuations.removeValue(forKey: index)?.resume(throwing: CancellationError())
    }

    func waitForRequests(_ count: Int) async throws {
        for _ in 0..<200 {
            if requests.count >= count { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw TestFailure.timedOut
    }
}
