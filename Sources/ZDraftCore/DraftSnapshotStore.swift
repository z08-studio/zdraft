import Foundation
import Observation

@Observable

public final class DraftSnapshotStore {
    public private(set) var lastError: String?

    private let database: LocalDatabase
    private let legacyFileURL: URL?
    private var snapshots: [DraftSnapshot] = []
    private var lastTextByDraft: [UUID: String] = [:]
    public static let retainedCount = 500
    private static let legacyMigrationIdentifier = "draft-snapshots-jsonl-v1"

    public init(database: LocalDatabase, legacyFileURL: URL? = nil) {
        self.database = database
        self.legacyFileURL = legacyFileURL
        do {
            var loadedSnapshots = try database.loadDraftSnapshots(limit: Self.retainedCount)
            if try !database.isMigrationComplete(Self.legacyMigrationIdentifier) {
                if let legacyFileURL {
                    for snapshot in Self.loadLegacySnapshots(from: legacyFileURL) {
                        try database.appendDraftSnapshot(
                            snapshot,
                            retainedCount: Self.retainedCount
                        )
                    }
                    loadedSnapshots = try database.loadDraftSnapshots(limit: Self.retainedCount)
                }
                try database.markMigrationComplete(Self.legacyMigrationIdentifier)
            }
            snapshots = loadedSnapshots
            lastError = database.lastError
        } catch {
            snapshots = []
            lastError = error.localizedDescription
        }
        for snapshot in snapshots {
            lastTextByDraft[snapshot.draftID] = snapshot.text
        }
    }

    public func record(draftID: UUID, text: String, reason: DraftSnapshotReason) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              lastTextByDraft[draftID] != text else { return }
        let snapshot = DraftSnapshot(draftID: draftID, text: text, reason: reason)
        do {
            try database.appendDraftSnapshot(snapshot, retainedCount: Self.retainedCount)
            snapshots.append(snapshot)
            lastTextByDraft[draftID] = text
            if snapshots.count > Self.retainedCount {
                let removed = snapshots.removeFirst()
                if !snapshots.contains(where: { $0.draftID == removed.draftID }) {
                    lastTextByDraft.removeValue(forKey: removed.draftID)
                }
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func loadSnapshots() -> [DraftSnapshot] { snapshots }

    public func clear() {
        do {
            guard try database.isMigrationComplete(Self.legacyMigrationIdentifier) else {
                throw LocalDatabaseError.operationFailed("Finish importing recovery snapshots before deleting them.")
            }
            try database.clearDraftSnapshots()
            snapshots = []
            lastTextByDraft = [:]
            do {
                try LegacyDataFile.remove(legacyFileURL) { data in
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    for line in data.split(separator: 0x0A) {
                        _ = try decoder.decode(DraftSnapshot.self, from: Data(line))
                    }
                }
                lastError = nil
            } catch {
                lastError = "Snapshots cleared from the database. The old snapshot file was kept. " + error.localizedDescription
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private static func loadLegacySnapshots(from fileURL: URL) -> [DraftSnapshot] {
        guard let data = try? Data(contentsOf: fileURL),
              let content = String(data: data, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return content.split(separator: "\n").compactMap {
            try? decoder.decode(DraftSnapshot.self, from: Data($0.utf8))
        }.suffix(retainedCount).map { $0 }
    }
}
