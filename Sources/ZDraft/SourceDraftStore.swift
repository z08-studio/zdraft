import Combine
import Foundation
import ZDraftCore

@MainActor
final class SourceDraftStore: ObservableObject {
    @Published private(set) var collection: SourceDraftCollection
    @Published private(set) var archivedMessageCount: Int?
    @Published private(set) var lastError: String?

    private let database: LocalDatabase
    private var loadedSuccessfully = false
    private var lastSavedCollection: SourceDraftCollection?
    private var saveTask: Task<Void, Never>?
    private let polishHistory = PolishHistoryIndex()
    private var historyUpdate: Task<Void, Never>?
    private var embeddingTask: Task<Void, Never>?
    private var indexedCount = 0

    deinit {
        historyUpdate?.cancel()
        embeddingTask?.cancel()
    }

    init(
        database: LocalDatabase,
        legacyFileURL: URL = SourceDraftStore.defaultDraftsURL()
    ) {
        self.database = database
        collection = .default
        do {
            let storedCollection = try database.loadSourceDraftCollection()
            var loaded = try storedCollection ?? Self.loadLegacyCollection(from: legacyFileURL) ?? .default
            try database.saveSourceDraftCollection(loaded, replacing: storedCollection)
            let beforeMigration = loaded
            let legacyHiddenDrafts = loaded.archiveLegacyHiddenDrafts()
            if loaded != beforeMigration {
                try database.archiveSourceDrafts(
                    legacyHiddenDrafts,
                    remaining: loaded,
                    learn: false,
                    replacing: beforeMigration
                )
            }
            lastSavedCollection = loaded
            collection = loaded
            loadedSuccessfully = true
            lastError = database.lastError
        } catch {
            lastError = error.localizedDescription
        }
        refreshArchivedMessageCount()
    }

    var drafts: [SourceDraft] {
        collection.drafts
    }

    var sessions: [DraftSession] {
        collection.sessions
    }

    var selectedDraftID: UUID? {
        collection.selectedDraftID
    }

    var selectedDraft: SourceDraft? {
        collection.selectedDraft
    }

    var selectedSessionID: UUID? {
        collection.selectedSessionID
    }

    var selectedSession: DraftSession? {
        collection.selectedSession
    }

    var draftsInSelectedSession: [SourceDraft] {
        guard let selectedSessionID else { return [] }
        return collection.drafts(inSession: selectedSessionID)
    }

    @discardableResult
    func selectDraft(id: UUID) -> Bool {
        guard collection.drafts.contains(where: { $0.id == id }) else { return false }
        guard collection.selectedDraftID != id else { return true }
        var next = collection
        next.selectDraft(id: id)
        return commit(next)
    }

    @discardableResult
    func selectSession(id: UUID) -> Bool {
        guard collection.sessions.contains(where: { $0.id == id }) else { return false }
        guard collection.selectedSessionID != id else { return true }
        var next = collection
        next.selectSession(id: id)
        return commit(next)
    }

    func updateSelectedDraftText(_ text: String) {
        guard let selectedDraft = collection.selectedDraft, selectedDraft.text != text else { return }
        collection.updateSelectedDraftText(text)
        saveDebounced()
    }

    @discardableResult
    func renameSession(id: UUID, customTitle: String?) -> Bool {
        guard collection.sessions.contains(where: { $0.id == id }) else { return false }
        var next = collection
        guard next.renameSession(id: id, customTitle: customTitle) else { return true }
        return commit(next)
    }

    @discardableResult
    func setSessionPinned(id: UUID, isPinned: Bool) -> Bool {
        guard collection.sessions.contains(where: { $0.id == id }) else { return false }
        var next = collection
        guard next.setSessionPinned(id: id, isPinned: isPinned) else { return true }
        return commit(next)
    }

    @discardableResult
    func setToDoMarkedAt(_ timestamp: TimeInterval?, for id: UUID) -> Bool {
        guard let index = collection.drafts.firstIndex(where: { $0.id == id }) else { return false }
        guard collection.drafts[index].toDoMarkedAt != timestamp else { return true }
        var next = collection
        next.drafts[index].toDoMarkedAt = timestamp
        return commit(next)
    }

    @discardableResult
    func createDraft(text: String = "") -> Bool {
        var next = collection
        guard next.createDraft() != nil else { return false }
        next.updateSelectedDraftText(text)
        return commit(next)
    }

    @discardableResult
    func createSession(customTitle: String? = nil) -> Bool {
        var next = collection
        next.createSession(customTitle: customTitle)
        return commit(next)
    }

    @discardableResult
    func moveDraft(id: UUID, before targetID: UUID?, toDosFirst: Bool = false) -> Bool {
        var next = collection
        guard next.moveDraft(id: id, before: targetID, toDosFirst: toDosFirst) else { return false }
        return commit(next)
    }

    @discardableResult
    func insertRestoredDraft(_ draft: SourceDraft, before targetID: UUID?, select: Bool) -> Bool {
        var next = collection
        guard next.insertRestoredDraft(draft, before: targetID, select: select) else { return false }
        return commit(next)
    }

    @discardableResult
    func archiveDraft(id: UUID, learn: Bool = false,
                      retainedMemoryCount: Int = WritingMemoryStore.defaultMaximumRecordCount,
                      toDosFirst: Bool = false) -> Bool {
        guard loadedSuccessfully else { return false }
        var next = collection
        guard let draft = next.archiveDraft(id: id, toDosFirst: toDosFirst) else { return false }
        saveTask?.cancel()
        do {
            try database.archiveSourceDraft(
                draft,
                remaining: next,
                learn: learn,
                retainedMemoryCount: retainedMemoryCount,
                replacing: lastSavedCollection
            )
            refreshArchivedMessageCount()
            lastSavedCollection = next
            collection = next
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func archiveSession(id: UUID, learn: Bool = false,
                        retainedMemoryCount: Int = WritingMemoryStore.defaultMaximumRecordCount) -> Bool {
        guard loadedSuccessfully else { return false }
        var next = collection
        guard let drafts = next.archiveSession(id: id) else { return false }
        saveTask?.cancel()
        do {
            try database.archiveSourceSession(
                drafts,
                sessionID: id,
                remaining: next,
                learn: learn,
                retainedMemoryCount: retainedMemoryCount,
                replacing: lastSavedCollection
            )
            refreshArchivedMessageCount()
            lastSavedCollection = next
            collection = next
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func refreshArchivedMessageCount() {
        let count = try? database.countArchivedMessages()
        if count != archivedMessageCount { archivedMessageCount = count }
        guard let count, count > indexedCount else { return }
        // Only committed rows enter the index. Keep vector preparation off the critical path.
        historyUpdate?.cancel()
        embeddingTask?.cancel()
        historyUpdate = Task { [weak self, polishHistory] in
            while let self, !Task.isCancelled, self.indexedCount < count {
                let size = min(128, count - self.indexedCount)
                guard let entries = try? self.loadHistory(limit: size, offset: count - self.indexedCount - size),
                      entries.count == size else { return }
                await polishHistory.add(entries)
                guard !Task.isCancelled else { return }
                self.indexedCount += size
            }
            guard !Task.isCancelled else { return }
            self?.embeddingTask = Task(priority: .utility) { await polishHistory.prepareVectors() }
        }
    }

    func polishContext(for source: SourceSnapshot, snapshots: [DraftSnapshot],
                       vocabulary: [PolishVocabularyEntry]) async -> PolishContext {
        await historyUpdate?.value
        guard !Task.isCancelled else { return PolishContext() }
        return await polishHistory.context(for: source, snapshots: snapshots, vocabulary: vocabulary)
    }

    func loadHistory(limit: Int = 50, offset: Int = 0) throws -> [DraftHistoryEntry] {
        try database.loadDraftHistory(limit: limit, offset: offset)
    }

    func searchHistory(query: String, limit: Int = 50, offset: Int = 0) async throws -> [DraftHistoryEntry] {
        guard limit > 0 else { return [] }
        let search = DraftHistorySearch(query: query)
        let batchSize = 100
        var scannedCount = 0
        var matchedCount = 0
        var results: [DraftHistoryEntry] = []
        while true {
            // Share the store's actor and connection, but yield between batches
            // so typing can cancel a search without loading the archive into memory.
            await Task.yield()
            try Task.checkCancellation()
            let batch = try database.loadDraftHistory(limit: batchSize, offset: scannedCount)
            for entry in batch {
                try Task.checkCancellation()
                guard search.matches(entry) else { continue }
                if matchedCount >= max(0, offset) { results.append(entry) }
                matchedCount += 1
                if results.count == limit { return results }
            }
            if batch.count < batchSize { return results }
            scannedCount += batch.count
        }
    }

    private func commit(_ next: SourceDraftCollection) -> Bool {
        saveTask?.cancel()
        guard loadedSuccessfully else { return false }
        do {
            try database.saveSourceDraftCollection(next, replacing: lastSavedCollection)
            lastSavedCollection = next
            collection = next
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func save() -> Bool {
        saveTask?.cancel()
        guard loadedSuccessfully else { return false }
        // An unchanged workspace needs no write, even if another instance has since
        // saved new work. Only our own pending edits can prevent the app from quitting.
        guard collection != lastSavedCollection else {
            // Clear an earlier failed action as well: callers use a successful save
            // to retire its retry, even when the current workspace is already saved.
            lastError = nil
            return true
        }

        do {
            try database.saveSourceDraftCollection(collection, replacing: lastSavedCollection)
            lastSavedCollection = collection
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Detached native editors may deliver a final edit after the imported workspace opens.
    func retireAfterImport() {
        loadedSuccessfully = false
        saveTask?.cancel()
        historyUpdate?.cancel()
        embeddingTask?.cancel()
    }

    private func saveDebounced() {
        saveTask?.cancel()

        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    private static func loadLegacyCollection(from fileURL: URL) throws -> SourceDraftCollection? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SourceDraftCollection.self, from: data)
    }

    private static func defaultDraftsURL() -> URL {
        ApplicationEnvironment.current.applicationSupportDirectoryURL
            .appending(path: "source-drafts.json")
    }
}
