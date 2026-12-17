import Foundation
import ZDraftCore

@MainActor
struct WorkspaceTransfer {
    let database: LocalDatabase
    let drafts: SourceDraftStore
    let config: ConfigStore
    let usage: UsageStatisticsStore
    let commitEditing: () -> Bool
    let checkpoint: () -> Void
    let didReplace: () -> Void

    func capture() throws -> WorkspaceArchive {
        try flushEdits()
        checkpoint()
        if let error = config.lastError ?? usage.lastError {
            throw LocalDatabaseError.operationFailed(error)
        }
        return try database.workspaceArchive(settings: config.configuration, expecting: drafts.collection)
    }

    func replace(with archive: WorkspaceArchive) throws {
        try flushEdits()
        try config.importSettings(archive.settings) { persist in
            try database.replaceWorkspace(with: archive, replacing: drafts.collection, persistSettings: persist)
        }
        drafts.retireAfterImport()
        usage.didImport(archive.activity)
        didReplace()
    }

    private func flushEdits() throws {
        guard commitEditing() else {
            throw LocalDatabaseError.operationFailed("Finish editing the current message and try again.")
        }
        guard drafts.save() else {
            throw LocalDatabaseError.operationFailed(drafts.lastError ?? "Couldn’t save the current workspace.")
        }
    }
}
