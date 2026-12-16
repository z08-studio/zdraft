import Foundation
import SQLite3
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class ArchiveHistorySearchTests: XCTestCase {
    func testSearchUsesCustomTitleAndFullBodyWithKeywordsInAnyOrder() {
        let entry = DraftHistoryEntry(draft: SourceDraft(
            text: String(repeating: "Earlier paragraph. ", count: 80) + "\n跨链功能已经恢复",
            customTitle: "Darwinia Bridge"
        ))
        XCTAssertTrue(DraftHistorySearch(query: "恢复 darwinia").matches(entry))
        XCTAssertTrue(DraftHistorySearch(query: "  BRIDGE\n跨链  ").matches(entry))
        XCTAssertFalse(DraftHistorySearch(query: "darwinia missing").matches(entry))
    }

    func testSearchFoldsCaseAccentsAndFullWidthCharacters() {
        let entry = DraftHistoryEntry(draft: SourceDraft(text: "Café ＺＳＰＯＲＴＳ résumé"))
        XCTAssertTrue(DraftHistorySearch(query: "CAFE zsports resume").matches(entry))
        XCTAssertTrue(DraftHistorySearch(query: "ｃａｆｅ").matches(entry))
    }

    func testAbbreviationsStayWithinBoundedWords() {
        let entry = DraftHistoryEntry(draft: SourceDraft(text: "Darwinia Bridge 归档历史"))
        XCTAssertTrue(DraftHistorySearch(query: "drwn brdg").matches(entry))
        XCTAssertTrue(DraftHistorySearch(query: "档史").matches(entry))
        XCTAssertFalse(DraftHistorySearch(query: "dwnr").matches(entry))
        XCTAssertFalse(DraftHistorySearch(query: "db").matches(entry))
        XCTAssertFalse(DraftHistorySearch(query: "da").matches(
            DraftHistoryEntry(draft: SourceDraft(text: "development archive"))))
    }

    func testPunctuationIsLiteralAndBlankQueriesMatchAllEntries() {
        let entry = DraftHistoryEntry(draft: SourceDraft(text: "O'Reilly: 50% /release_notes 🦢"))
        XCTAssertTrue(DraftHistorySearch(query: "O'Reilly % _ 🦢").matches(entry))
        XCTAssertFalse(DraftHistorySearch(query: "* OR 1=1").matches(entry))
        XCTAssertFalse(DraftHistorySearch(query: "%").matches(
            DraftHistoryEntry(draft: SourceDraft(text: "No percentage here"))))
        XCTAssertTrue(DraftHistorySearch(query: "\n \t").matches(entry))
    }

    func testSearchFindsHistoryBeyondLoadedPagesWithoutChangingWorkspace() async throws {
        let fixture = try Fixture(texts: ["Old Darwinia Bridge 恢复记录"] +
            (0..<120).map { "Unrelated message \($0)" })
        defer { fixture.cleanup() }
        let editor = fixture.makeEditor()
        defer { editor.stop() }
        let savedWorkspace = try fixture.database.loadSourceDraftCollection()
        let savedHistory = try fixture.database.loadDraftHistory(limit: 200)
        XCTAssertEqual(editor.archivedMessageCount, 121)
        XCTAssertTrue(editor.draftHistory.isEmpty)
        editor.reloadDraftHistory()
        XCTAssertEqual(editor.draftHistory.count, 50)
        XCTAssertFalse(editor.draftHistory.contains { $0.text.contains("Darwinia") })

        editor.draftHistoryQuery = "drwn 恢复"
        try await waitForSearch(editor)
        XCTAssertEqual(editor.draftHistory.map(\.text), ["Old Darwinia Bridge 恢复记录"])
        XCTAssertEqual(editor.archivedMessageCount, 121)
        XCTAssertFalse(editor.hasMoreDraftHistory)
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection(), savedWorkspace)
        XCTAssertEqual(try fixture.database.loadDraftHistory(limit: 200), savedHistory)

        editor.draftHistoryQuery = ""
        XCTAssertEqual(editor.draftHistory, Array(savedHistory.prefix(50)))
        XCTAssertTrue(editor.hasMoreDraftHistory)
    }

    func testPaginationCountsMatchesAndKeepsNewestFirstWithoutDuplicates() async throws {
        let fixture = try Fixture(texts: (0..<130).map { $0.isMultiple(of: 2) ? "Needle \($0)" : "Other \($0)" })
        defer { fixture.cleanup() }
        let editor = fixture.makeEditor()
        defer { editor.stop() }
        let expected = try fixture.database.loadDraftHistory(limit: 200).filter { $0.text.hasPrefix("Needle") }

        editor.draftHistoryQuery = "needle"
        try await waitForSearch(editor)
        XCTAssertEqual(editor.draftHistory, Array(expected.prefix(50)))
        XCTAssertTrue(editor.hasMoreDraftHistory)
        editor.loadMoreDraftHistory()
        editor.loadMoreDraftHistory()
        try await waitForSearch(editor)
        XCTAssertEqual(editor.draftHistory, expected)
        XCTAssertEqual(Set(editor.draftHistory.map(\.id)).count, 65)
        XCTAssertFalse(editor.hasMoreDraftHistory)

        editor.draftHistoryQuery = "other"
        try await waitForSearch(editor)
        XCTAssertEqual(editor.draftHistory.count, 50)
        XCTAssertTrue(editor.draftHistory.allSatisfy { $0.text.hasPrefix("Other") })
    }

    func testExactlyOnePageHasNoOlderPageForFilteredOrUnfilteredHistory() async throws {
        let fixture = try Fixture(texts: (0..<50).map { "Needle \($0)" })
        defer { fixture.cleanup() }
        let editor = fixture.makeEditor()
        defer { editor.stop() }
        editor.reloadDraftHistory()
        XCTAssertEqual(editor.draftHistory.count, 50)
        XCTAssertFalse(editor.hasMoreDraftHistory)
        editor.draftHistoryQuery = "needle"
        try await waitForSearch(editor)
        XCTAssertEqual(editor.draftHistory.count, 50)
        XCTAssertFalse(editor.hasMoreDraftHistory)
    }

    func testChangingOrClearingQueryDiscardsCancelledSearchResults() async throws {
        let fixture = try Fixture(texts: (0..<220).map { "History \($0)" } + ["Unique target"])
        defer { fixture.cleanup() }
        let editor = fixture.makeEditor()
        defer { editor.stop() }
        editor.draftHistoryQuery = "missing"
        editor.reloadDraftHistory()
        await Task.yield()
        editor.draftHistoryQuery = "unique"
        try await waitForSearch(editor)
        XCTAssertEqual(editor.draftHistory.map(\.text), ["Unique target"])
        XCTAssertNil(editor.draftHistoryError)

        editor.draftHistoryQuery = "missing"
        editor.reloadDraftHistory()
        await Task.yield()
        editor.draftHistoryQuery = " \n "
        let unfiltered = editor.draftHistory
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(editor.draftHistory, unfiltered)
        XCTAssertEqual(editor.draftHistory.count, 50)
        XCTAssertFalse(editor.isSearchingDraftHistory)
        XCTAssertFalse(editor.isFilteringDraftHistory)
        XCTAssertNil(editor.draftHistoryError)
    }

    func testNoResultsAndNewArchivesKeepTheActiveQuery() async throws {
        let fixture = try Fixture(texts: ["Existing history"])
        defer { fixture.cleanup() }
        let editor = fixture.makeEditor()
        defer { editor.stop() }
        editor.draftHistoryQuery = "needle"
        try await waitForSearch(editor)
        XCTAssertTrue(editor.draftHistory.isEmpty)
        XCTAssertEqual(editor.archivedMessageCount, 1)
        XCTAssertFalse(editor.hasMoreDraftHistory)
        XCTAssertNil(editor.draftHistoryError)

        XCTAssertTrue(editor.createSourceSession())
        editor.inputText = "A new needle message"
        editor.archiveSourceDraft(try XCTUnwrap(editor.selectedSourceDraftID))
        XCTAssertEqual(editor.archivedMessageCount, 2)
        try await waitForSearch(editor)
        XCTAssertEqual(editor.draftHistoryQuery, "needle")
        XCTAssertEqual(editor.draftHistory.map(\.text), ["A new needle message"])
        editor.reloadDraftHistory()
        try await waitForSearch(editor)
        XCTAssertEqual(editor.draftHistory.map(\.text), ["A new needle message"])
    }

    func testSearchFailureCanBeRetriedWithoutLosingTheQuery() async throws {
        let fixture = try Fixture(texts: ["Needle in history"])
        defer { fixture.cleanup() }
        let editor = fixture.makeEditor()
        defer { editor.stop() }
        try fixture.execute("ALTER TABLE draft_history RENAME TO unavailable_history;")
        editor.draftHistoryQuery = "needle"
        try await waitForSearch(editor)
        XCTAssertNotNil(editor.draftHistoryError)
        XCTAssertTrue(editor.draftHistory.isEmpty)

        try fixture.execute("ALTER TABLE unavailable_history RENAME TO draft_history;")
        editor.loadMoreDraftHistory()
        try await waitForSearch(editor)
        XCTAssertNil(editor.draftHistoryError)
        XCTAssertEqual(editor.draftHistoryQuery, "needle")
        XCTAssertEqual(editor.draftHistory.map(\.text), ["Needle in history"])
    }

    private func waitForSearch(_ editor: EditorViewModel) async throws {
        for _ in 0..<400 where editor.isSearchingDraftHistory {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(editor.isSearchingDraftHistory, "Archive search did not finish")
    }

    @MainActor
    private final class Fixture {
        let directory = FileManager.default.temporaryDirectory.appending(path: "archive-search-\(UUID())")
        let database: LocalDatabase
        let store: SourceDraftStore

        init(texts: [String]) throws {
            database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
            let drafts = texts.enumerated().map { index, text in
                SourceDraft(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!, text: text)
            }
            try database.saveSourceDraftCollection(SourceDraftCollection(drafts: drafts))
            try database.archiveSourceDrafts(drafts, remaining: SourceDraftCollection(drafts: []), learn: false)
            store = SourceDraftStore(database: database, legacyFileURL: directory.appending(path: "missing.json"))
        }

        func makeEditor() -> EditorViewModel {
            let configuration = ConfigStore(fileURL: directory.appending(path: "config.json"))
            let engine = UnavailableProviderEngine()
            return EditorViewModel(configStore: configuration, sourceDraftStore: store,
                polishEngine: engine, translationEngine: engine, clipboardWriter: { _ in })
        }

        func execute(_ sql: String) throws {
            var connection: OpaquePointer?
            XCTAssertEqual(sqlite3_open(directory.appending(path: "state.sqlite").path, &connection), SQLITE_OK)
            defer { sqlite3_close(connection) }
            guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "ArchiveSearchTests", code: 1)
            }
        }

        func cleanup() {
            store.save()
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
