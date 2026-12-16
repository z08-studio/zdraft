import Foundation
import ZDraftCore

func testSessionRecencyAndDraftReordering() throws {
    try testSessionOrderingUsesRecencyAndStableTies()
    testSessionActivityAndSelectionHaveDistinctRecency()
    testNamedSessionCreationPreservesLegacyDefaults()
    try testDraftReorderingPreservesContentAndSelection()
    try testEmptyWorkspacePersistsWithoutCreatingDrafts()
    try testEmptySessionSelectionAndExplicitCreation()
    try testLegacyWorkspaceRecoveryPreservesContent()
    try testFinalSessionArchivesAtomically()
    try testStaleEmptySessionArchivePreservesNewMessages()
}

private func date(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: seconds)
}

private struct SessionFixture {
    let first = UUID()
    let second = UUID()
    let pinned = UUID()
    let messages: [SourceDraft]
    let collection: SourceDraftCollection

    init() {
        messages = [
            SourceDraft(sessionID: first, text: "First", createdAt: date(1), updatedAt: date(10)),
            SourceDraft(sessionID: first, text: "Selected", createdAt: date(2), updatedAt: date(9), customTitle: "Keep this title"),
            SourceDraft(sessionID: first, text: "Last", createdAt: date(3), updatedAt: date(8)),
            SourceDraft(sessionID: second, text: "Other session", createdAt: date(4), updatedAt: date(20)),
            SourceDraft(sessionID: pinned, text: "Pinned session", createdAt: date(5), updatedAt: date(5))
        ]
        collection = SourceDraftCollection(
            selectedDraftID: messages[1].id,
            drafts: messages,
            sessions: [
                DraftSession(id: first, createdAt: date(1), updatedAt: date(10), selectedDraftID: messages[1].id),
                DraftSession(id: second, createdAt: date(4), updatedAt: date(20), selectedDraftID: messages[3].id),
                DraftSession(id: pinned, createdAt: date(5), updatedAt: date(5), pinnedAt: date(6), selectedDraftID: messages[4].id)
            ]
        )
    }
}

private func testSessionOrderingUsesRecencyAndStableTies() throws {
    let messages = (0..<5).map { _ in SourceDraft(createdAt: date(1), updatedAt: date(1)) }
    let dates: [TimeInterval] = [10, 20, 10, 20, 5]
    let sessions = messages.enumerated().map { index, message in
        DraftSession(
            id: message.sessionID,
            createdAt: date(1),
            updatedAt: date(dates[index]),
            pinnedAt: index == 2 || index == 4 ? date(1) : nil,
            selectedDraftID: message.id
        )
    }
    var collection = SourceDraftCollection(selectedDraftID: messages[0].id, drafts: messages, sessions: sessions)
    let expected = [2, 4, 1, 3, 0].map { sessions[$0].id }
    precondition(collection.sessions.map(\.id) == expected)
    precondition(collection.selectedDraftID == messages[0].id)

    // Equal edit timestamps retain the current order, including after decoding.
    collection.updateSelectedDraftText("A real edit", now: date(20))
    precondition(collection.sessions.map(\.id) == expected)
    let restored = try JSONDecoder().decode(SourceDraftCollection.self, from: JSONEncoder().encode(collection))
    precondition(restored == collection)

    precondition(collection.setSessionPinned(id: sessions[0].id, isPinned: true, now: date(30)))
    precondition(collection.sessions.map(\.id) == [0, 2, 4, 1, 3].map { sessions[$0].id })
    precondition(collection.setSessionPinned(id: sessions[2].id, isPinned: false, now: date(40)))
    precondition(collection.sessions.map(\.id) == [0, 4, 2, 1, 3].map { sessions[$0].id })
}

private func testSessionActivityAndSelectionHaveDistinctRecency() {
    let fixture = SessionFixture()
    var collection = fixture.collection
    let originalOrder = collection.sessions.map(\.id)
    let originalDates = collection.sessions.map(\.updatedAt)
    collection.selectSession(id: fixture.second)
    collection.selectDraft(id: fixture.messages[0].id)
    collection.selectSession(id: fixture.second)
    collection.selectSession(id: fixture.first)
    precondition(collection.selectedDraftID == fixture.messages[0].id)
    precondition(collection.sessions.map(\.id) == originalOrder)
    precondition(collection.sessions.map(\.updatedAt) == originalDates)

    let beforeNoOps = collection
    collection.selectDraft(id: UUID())
    collection.selectSession(id: UUID())
    collection.updateSelectedDraftText("First", now: date(99))
    precondition(!collection.renameSession(id: fixture.first, customTitle: " \n", now: date(99)))
    precondition(!collection.renameSession(id: UUID(), customTitle: "Unknown", now: date(99)))
    precondition(!collection.setSessionPinned(id: fixture.pinned, isPinned: true, now: date(99)))
    precondition(collection.archiveDraft(id: UUID(), now: date(99)) == nil)
    precondition(collection.archiveSession(id: UUID(), now: date(99)) == nil)
    precondition(collection == beforeNoOps)

    collection.updateSelectedDraftText("Edited", now: date(30))
    precondition(collection.sessions.map(\.id) == [fixture.pinned, fixture.first, fixture.second])
    precondition(collection.selectedDraft?.updatedAt == date(30))
    precondition(collection.selectedSession?.updatedAt == date(30))
    precondition(collection.renameSession(id: fixture.second, customTitle: "Renamed", now: date(40)))
    precondition(collection.sessions.map(\.id) == [fixture.pinned, fixture.second, fixture.first])
    let newDraft = collection.createDraft(now: date(50))!
    precondition(collection.selectedDraftID == newDraft)
    precondition(collection.sessions.map(\.id) == [fixture.pinned, fixture.first, fixture.second])
    precondition(collection.selectedSession?.updatedAt == date(50))

    precondition(collection.archiveDraft(id: fixture.messages[3].id, now: date(60)) == fixture.messages[3])
    precondition(collection.sessions.map(\.id) == [fixture.pinned, fixture.second, fixture.first])
    precondition(collection.sessions.first { $0.id == fixture.second }?.updatedAt == date(60))
    precondition(collection.selectedDraftID == newDraft)
    collection.selectSession(id: fixture.second)
    let remainingSessions = collection.sessions.filter { $0.id != fixture.second }
    precondition(collection.archiveSession(id: fixture.second, now: date(70)) != nil)
    precondition(collection.sessions == remainingSessions)

    let single = SourceDraft(text: "Archive the final session", createdAt: date(1), updatedAt: date(2))
    var finalSession = SourceDraftCollection(selectedDraftID: single.id, drafts: [single])
    precondition(finalSession.archiveSession(id: single.sessionID, now: date(80)) == [single])
    precondition(finalSession.sessions.isEmpty && finalSession.drafts.isEmpty)
    precondition(finalSession.selectedSessionID == nil && finalSession.selectedDraftID == nil)
    let empty = finalSession
    precondition(finalSession.archiveSession(id: single.sessionID, now: date(90)) == nil)
    precondition(finalSession == empty)
}

private func testNamedSessionCreationPreservesLegacyDefaults() {
    let fixture = SessionFixture()
    var collection = fixture.collection
    let named = collection.createSession(customTitle: " \nProject notes\t", now: date(30))
    precondition(collection.selectedSessionID == named)
    precondition(collection.selectedSession?.customTitle == "Project notes")
    precondition(collection.title(forSession: named) == "Project notes")
    precondition(collection.sessions.map(\.id) == [fixture.pinned, named, fixture.second, fixture.first])

    let longTitle = String(repeating: "界", count: 40)
    let truncated = collection.createSession(customTitle: longTitle, now: date(40))
    precondition(collection.sessions.first { $0.id == truncated }?.customTitle == String(longTitle.prefix(32)))
    let legacy = collection.createSession(now: date(50))
    precondition(collection.sessions.first { $0.id == legacy }?.customTitle == nil)
    let blank = collection.createSession(customTitle: " \n\t", now: date(60))
    precondition(collection.sessions.first { $0.id == blank }?.customTitle == nil)
}

private func testDraftReorderingPreservesContentAndSelection() throws {
    let fixture = SessionFixture()
    var collection = fixture.collection
    let ids = fixture.messages.map(\.id)
    let invalidMoves: [(UUID, UUID?)] = [
        (UUID(), ids[0]), (ids[0], UUID()), (ids[0], ids[3]),
        (ids[0], ids[0]), (ids[0], ids[1]), (ids[2], nil), (ids[3], nil)
    ]
    for (source, target) in invalidMoves {
        let previous = collection
        precondition(!collection.moveDraft(id: source, before: target, now: date(99)))
        precondition(collection == previous)
    }

    let selections = Dictionary(uniqueKeysWithValues: collection.sessions.map { ($0.id, $0.selectedDraftID) })
    let contents = Dictionary(uniqueKeysWithValues: collection.drafts.map { ($0.id, $0) })
    precondition(collection.moveDraft(id: ids[2], before: ids[0], now: date(30)))
    precondition(collection.drafts(inSession: fixture.first).map(\.id) == [ids[2], ids[0], ids[1]])
    precondition(collection.sessions.map(\.id) == [fixture.pinned, fixture.first, fixture.second])
    precondition(collection.selectedSession?.updatedAt == date(30))
    precondition(collection.selectedDraftID == ids[1])
    precondition(collection.draftID(offsetFromSelectionBy: 1) == ids[2])
    precondition(collection.moveDraft(id: ids[2], before: ids[1], now: date(40)))
    precondition(collection.drafts(inSession: fixture.first).map(\.id) == [ids[0], ids[2], ids[1]])
    precondition(collection.moveDraft(id: ids[0], before: nil, now: date(50)))
    precondition(collection.drafts(inSession: fixture.first).map(\.id) == [ids[2], ids[1], ids[0]])
    precondition(Dictionary(uniqueKeysWithValues: collection.drafts.map { ($0.id, $0) }) == contents)
    precondition(Dictionary(uniqueKeysWithValues: collection.sessions.map { ($0.id, $0.selectedDraftID) }) == selections)

    // Moving an inactive Session's Message must not switch the editor to it.
    collection.selectSession(id: fixture.second)
    precondition(collection.moveDraft(id: ids[0], before: ids[2], now: date(60)))
    precondition(collection.selectedDraftID == ids[3])
    precondition(collection.sessions.first { $0.id == fixture.first }?.selectedDraftID == ids[1])
    precondition(collection.drafts(inSession: fixture.first).map(\.id) == [ids[0], ids[2], ids[1]])

    let restored = try JSONDecoder().decode(SourceDraftCollection.self, from: JSONEncoder().encode(collection))
    precondition(restored == collection)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = LocalDatabase(fileURL: directory.appending(path: "draft-order.sqlite"))
    try database.saveSourceDraftCollection(collection)
    let persisted = try database.loadSourceDraftCollection()
    precondition(persisted == collection)
}

private func testEmptyWorkspacePersistsWithoutCreatingDrafts() throws {
    var collection = SourceDraftCollection.default
    precondition(collection.version == SourceDraftCollection.currentVersion)
    precondition(collection.sessions.isEmpty && collection.drafts.isEmpty)
    precondition(collection.selectedSessionID == nil && collection.selectedDraftID == nil)
    precondition(collection.canCreateDraft)
    let original = collection
    collection.selectDraft(id: UUID())
    collection.selectSession(id: UUID())
    collection.updateSelectedDraftText("A stale editor must not create a Message")
    precondition(collection.draftID(offsetFromSelectionBy: 1) == nil)
    precondition(collection == original)

    let encoded = try JSONEncoder().encode(collection)
    let restored = try JSONDecoder().decode(SourceDraftCollection.self, from: encoded)
    precondition(restored == collection)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appending(path: "empty.sqlite")
    try LocalDatabase(fileURL: fileURL).saveSourceDraftCollection(collection)
    let reloaded = try LocalDatabase(fileURL: fileURL).loadSourceDraftCollection()
    precondition(reloaded == collection)

    // Missing or stale selections are metadata errors, not permission to create content.
    let repaired = SourceDraftCollection(
        selectedDraftID: UUID(), drafts: [], sessions: [], selectedSessionID: UUID()
    )
    precondition(repaired == collection)
    let legacyEmpty = try JSONDecoder().decode(
        SourceDraftCollection.self, from: Data(#"{"version":5,"drafts":[],"sessions":[]}"#.utf8)
    )
    precondition(legacyEmpty == collection)
    do {
        _ = try JSONDecoder().decode(
            SourceDraftCollection.self, from: Data(#"{"version":\#(SourceDraftCollection.currentVersion + 1),"drafts":[],"sessions":[]}"#.utf8)
        )
        preconditionFailure("A newer workspace must not be reset by an older app")
    } catch DecodingError.dataCorrupted {}
}

private func testEmptySessionSelectionAndExplicitCreation() throws {
    var collection = SourceDraftCollection.default
    let firstDraftID = collection.createDraft(now: date(1))!
    let firstSessionID = collection.selectedSessionID!
    precondition(collection.sessions.count == 1 && collection.drafts.count == 1)
    precondition(collection.selectedDraftID == firstDraftID)
    precondition(collection.archiveDraft(id: firstDraftID, now: date(2))?.id == firstDraftID)
    precondition(collection.drafts.isEmpty && collection.sessions.count == 1)
    precondition(collection.selectedSessionID == firstSessionID && collection.selectedDraftID == nil)
    precondition(collection.selectedSession?.selectedDraftID == nil)
    precondition(collection.draftID(offsetFromSelectionBy: -1) == nil)

    let secondSessionID = collection.createSession(customTitle: "Second", now: date(3))
    let secondDraftID = collection.selectedDraftID!
    collection.updateSelectedDraftText("Keep second session content", now: date(4))
    collection.selectSession(id: firstSessionID)
    precondition(collection.selectedSessionID == firstSessionID && collection.selectedDraftID == nil)
    let restored = try JSONDecoder().decode(SourceDraftCollection.self, from: JSONEncoder().encode(collection))
    precondition(restored == collection)
    precondition(restored.selectedSessionID == firstSessionID && restored.selectedDraftID == nil)

    let replacement = collection.createDraft(now: date(5))!
    precondition(collection.selectedDraftID == replacement && collection.selectedSessionID == firstSessionID)
    precondition(collection.sessions.count == 2 && collection.drafts.count == 2)
    precondition(collection.drafts.first { $0.id == secondDraftID }?.text == "Keep second session content")
    collection.selectSession(id: secondSessionID)
    precondition(collection.selectedDraftID == secondDraftID)
    precondition(collection.archiveDraft(id: replacement, now: date(6))?.id == replacement)
    precondition(collection.selectedSessionID == secondSessionID && collection.selectedDraftID == secondDraftID)
    precondition(collection.sessions.first { $0.id == firstSessionID }?.selectedDraftID == nil)
    precondition(collection.archiveSession(id: secondSessionID, now: date(7))?.map(\.id) == [secondDraftID])
    precondition(collection.selectedSessionID == firstSessionID && collection.selectedDraftID == nil)
    precondition(collection.archiveSession(id: firstSessionID, now: date(8)) == [])
    precondition(collection == .default)
}

private func testLegacyWorkspaceRecoveryPreservesContent() throws {
    let firstID = UUID()
    let first = SourceDraft(sessionID: firstID, text: "First legacy Message", createdAt: date(1), updatedAt: date(4))
    let second = SourceDraft(sessionID: firstID, text: "Second legacy Message", createdAt: date(2), updatedAt: date(5))
    let orphan = SourceDraft(text: "Preserve an orphaned Message", createdAt: date(3), updatedAt: date(3))
    let empty = DraftSession(createdAt: date(1), updatedAt: date(1), customTitle: "Empty session", selectedDraftID: UUID())
    let known = DraftSession(id: firstID, createdAt: date(1), updatedAt: date(5), customTitle: "Named", selectedDraftID: UUID())
    let migrated = SourceDraftCollection(
        version: 5, selectedDraftID: second.id,
        drafts: [first, second, orphan, first], sessions: [known, empty, known]
    )
    precondition(migrated.drafts == [first, second, orphan])
    precondition(migrated.sessions.count == 3)
    precondition(migrated.selectedDraftID == second.id && migrated.selectedSessionID == firstID)
    precondition(migrated.sessions.first { $0.id == firstID }?.customTitle == "Named")
    precondition(migrated.sessions.first { $0.id == empty.id }?.selectedDraftID == nil)
    precondition(migrated.drafts(inSession: empty.id).isEmpty)
    let restored = try JSONDecoder().decode(SourceDraftCollection.self, from: JSONEncoder().encode(migrated))
    precondition(restored == migrated)

    // Version 5 did not store the current Session independently from its Message.
    var legacyObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(migrated)) as! [String: Any]
    legacyObject["version"] = 5
    legacyObject.removeValue(forKey: "selectedSessionID")
    let decoded = try JSONDecoder().decode(
        SourceDraftCollection.self, from: JSONSerialization.data(withJSONObject: legacyObject)
    )
    precondition(decoded == migrated)

    let selectedEmpty = SourceDraftCollection(
        selectedDraftID: second.id, drafts: migrated.drafts, sessions: migrated.sessions,
        selectedSessionID: empty.id
    )
    precondition(selectedEmpty.selectedSessionID == empty.id && selectedEmpty.selectedDraftID == nil)
    precondition(selectedEmpty.drafts == migrated.drafts)
    var hidden = SourceDraftCollection(
        selectedDraftID: first.id,
        drafts: [SourceDraft(id: first.id, sessionID: firstID, isHidden: true)]
    )
    precondition(hidden.archiveLegacyHiddenDrafts(now: date(6)).map(\.id) == [first.id])
    precondition(hidden.drafts.isEmpty && hidden.selectedSessionID == firstID && hidden.selectedDraftID == nil)
}

private func testFinalSessionArchivesAtomically() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appending(path: "archive.sqlite")
    let database = LocalDatabase(fileURL: fileURL)
    var collection = SourceDraftCollection.default
    let sessionID = collection.createSession(now: date(1))
    let draftID = collection.selectedDraftID!
    try database.saveSourceDraftCollection(collection)
    let blank = collection.archiveDraft(id: draftID, now: date(2))!
    try database.archiveSourceDraft(blank, remaining: collection, learn: true)
    let emptySession = try database.loadSourceDraftCollection()
    precondition(emptySession == collection)
    precondition(emptySession?.selectedSessionID == sessionID && emptySession?.selectedDraftID == nil)
    let historyAfterBlank = try database.loadDraftHistory()
    precondition(historyAfterBlank.isEmpty)

    let archived = collection.archiveSession(id: sessionID, now: date(3))!
    precondition(archived.isEmpty)
    try database.archiveSourceSession(archived, sessionID: sessionID, remaining: collection, learn: true)
    let reloaded = try LocalDatabase(fileURL: fileURL).loadSourceDraftCollection()
    precondition(reloaded == .default)
    let historyAfterEmptySession = try database.loadDraftHistory()
    precondition(historyAfterEmptySession.isEmpty)

    let populated = collection.createSession(now: date(4))
    collection.updateSelectedDraftText("Archive all actual content", now: date(5))
    try database.saveSourceDraftCollection(collection)
    let messages = collection.archiveSession(id: populated, now: date(6))!
    try database.archiveSourceSession(messages, sessionID: populated, remaining: collection, learn: false)
    let contentHistory = try database.loadDraftHistory()
    let finalWorkspace = try database.loadSourceDraftCollection()
    precondition(contentHistory.map(\.text) == ["Archive all actual content"])
    precondition(finalWorkspace == .default)
}

private func testStaleEmptySessionArchivePreservesNewMessages() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appending(path: "stale-session.sqlite")
    let firstDatabase = LocalDatabase(fileURL: fileURL)
    let secondDatabase = LocalDatabase(fileURL: fileURL)
    var emptySession = SourceDraftCollection.default
    let sessionID = emptySession.createSession(now: date(1))
    _ = emptySession.archiveDraft(id: emptySession.selectedDraftID!, now: date(2))
    try firstDatabase.saveSourceDraftCollection(emptySession)

    var stale = try firstDatabase.loadSourceDraftCollection()!
    var current = try secondDatabase.loadSourceDraftCollection()!
    let addedID = current.createDraft(now: date(3))!
    current.updateSelectedDraftText("Keep the Message added by another window", now: date(4))
    try secondDatabase.saveSourceDraftCollection(current)
    let staleMessages = stale.archiveSession(id: sessionID, now: date(5))!
    precondition(staleMessages.isEmpty)
    do {
        try firstDatabase.archiveSourceSession(
            staleMessages, sessionID: sessionID, remaining: stale, learn: true
        )
        preconditionFailure("A stale empty Session archive must reject newly added Messages")
    } catch LocalDatabaseError.operationFailed {}
    let preserved = try LocalDatabase(fileURL: fileURL).loadSourceDraftCollection()
    let history = try firstDatabase.loadDraftHistory()
    precondition(preserved == current)
    precondition(preserved?.selectedDraftID == addedID)
    precondition(history.isEmpty)
    precondition(WritingMemoryStore(database: firstDatabase).loadRecords().isEmpty)

    let currentMessages = current.archiveSession(id: sessionID, now: date(6))!
    try secondDatabase.archiveSourceSession(
        currentMessages, sessionID: sessionID, remaining: current, learn: false
    )
    do {
        try firstDatabase.archiveSourceSession(
            staleMessages, sessionID: sessionID, remaining: stale, learn: true
        )
        preconditionFailure("An already archived Session must not be archived again")
    } catch LocalDatabaseError.operationFailed {}
    let finalHistory = try firstDatabase.loadDraftHistory()
    let finalWorkspace = try firstDatabase.loadSourceDraftCollection()
    precondition(finalHistory.map(\.id) == [addedID])
    precondition(finalWorkspace == .default)
}
