import Foundation
import SQLite3

public final class LocalDatabase {
    public private(set) var lastError: String?
    public private(set) var isPersistent = false

    private let fileURL: URL
    private var database: OpaquePointer?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(fileURL: URL) {
        self.fileURL = fileURL
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        do {
            try open(at: fileURL.path, createsPersistentFile: true)
            isPersistent = true
        } catch {
            lastError = error.localizedDescription
            if let database {
                sqlite3_close(database)
                self.database = nil
            }
            try? open(at: ":memory:", createsPersistentFile: false)
        }
    }

    deinit {
        if let database {
            sqlite3_close(database)
        }
    }

    /// Read every page from the same committed workspace, including edits flushed by the editor.
    public func workspaceArchive(settings: AppConfiguration, expecting expected: SourceDraftCollection) throws -> WorkspaceArchive {
        guard isPersistent else { throw LocalDatabaseError.unavailable }
        return try transaction {
            guard let workspace = try requireUnchangedWorkspace(expected), let activity = try loadUsageStatistics() else {
                throw LocalDatabaseError.unavailable
            }
            return try WorkspaceArchive(workspace: workspace,
                                        history: loadDraftHistory(limit: Int(Int32.max)),
                                        snapshots: loadDraftSnapshots(limit: DraftSnapshotStore.retainedCount),
                                        activity: activity, settings: settings)
        }
    }

    /// Only replace the portable data. Preserve migration markers, legacy files and provider connections.
    public func replaceWorkspace(with archive: WorkspaceArchive, replacing expected: SourceDraftCollection,
                                 persistSettings: () throws -> Void) throws {
        guard isPersistent else { throw LocalDatabaseError.unavailable }
        try transaction {
            try requireUnchangedWorkspace(expected)
            try execute("DELETE FROM draft_history; DELETE FROM draft_snapshots;")
            try saveState(archive.workspace, key: "source-drafts")
            try saveState(archive.activity, key: "usage-statistics")
            for entry in archive.history { try writeHistoryEntry(entry) }
            for snapshot in archive.snapshots { try writeSnapshot(snapshot) }
            // An unwritable settings file must abort the replacement before SQLite commits.
            try persistSettings()
        }
        secureFiles()
    }

    public func loadSourceDraftCollection() throws -> SourceDraftCollection? {
        try loadState(key: "source-drafts", as: SourceDraftCollection.self)
    }

    public func saveSourceDraftCollection(_ collection: SourceDraftCollection) throws {
        guard isPersistent else { throw LocalDatabaseError.unavailable }
        try transaction {
            // A malformed or newer workspace must not be overwritten.
            _ = try loadSourceDraftCollection()
            try saveState(collection, key: "source-drafts")
        }
    }

    /// Compare and save inside one write transaction so another app instance cannot
    /// silently replace newer drafts with the workspace it originally loaded.
    public func saveSourceDraftCollection(
        _ collection: SourceDraftCollection,
        replacing expected: SourceDraftCollection?
    ) throws {
        guard isPersistent else { throw LocalDatabaseError.unavailable }
        try transaction {
            try requireUnchangedWorkspace(expected)
            try saveState(collection, key: "source-drafts")
        }
    }

    @discardableResult
    private func requireUnchangedWorkspace(_ expected: SourceDraftCollection?) throws -> SourceDraftCollection? {
        // Stored ISO-8601 dates have second precision. Compare the persisted forms,
        // not the in-memory timestamps, which may still include fractional seconds.
        let persistedExpected = try expected.map {
            try decoder.decode(SourceDraftCollection.self, from: encoder.encode($0))
        }
        let current = try loadSourceDraftCollection()
        guard current == persistedExpected else {
            throw LocalDatabaseError.operationFailed(
                "The workspace changed in another app instance. Copy any unsaved edits, then reopen zDraft."
            )
        }
        return current
    }

    /// Archive History and the remaining workspace commit together; a failed Archive never loses a Message.
    public func archiveSourceDraft(
        _ draft: SourceDraft,
        remaining: SourceDraftCollection,
        learn: Bool,
        retainedMemoryCount: Int = WritingMemoryStore.defaultMaximumRecordCount,
        replacing expected: SourceDraftCollection? = nil
    ) throws {
        guard isPersistent else { throw LocalDatabaseError.unavailable }
        try transaction {
            if let expected { try requireUnchangedWorkspace(expected) }
            guard let current = try loadSourceDraftCollection(),
                  current.drafts.contains(where: { $0.id == draft.id }) else {
                throw LocalDatabaseError.operationFailed("This message is no longer open.")
            }
            try writeArchivedDraft(
                draft,
                learn: learn,
                retainedMemoryCount: retainedMemoryCount
            )
            try saveState(remaining, key: "source-drafts")
        }
        secureFiles()
    }

    /// Archives several Messages with one workspace update. Also migrates legacy hidden Messages.
    public func archiveSourceDrafts(
        _ drafts: [SourceDraft],
        remaining: SourceDraftCollection,
        learn: Bool,
        retainedMemoryCount: Int = WritingMemoryStore.defaultMaximumRecordCount,
        replacing expected: SourceDraftCollection? = nil
    ) throws {
        guard isPersistent else { throw LocalDatabaseError.unavailable }
        try transaction {
            if let expected { try requireUnchangedWorkspace(expected) }
            guard let current = try loadSourceDraftCollection() else {
                throw LocalDatabaseError.operationFailed("The message workspace is unavailable.")
            }
            let currentIDs = Set(current.drafts.map(\.id))
            guard drafts.allSatisfy({ currentIDs.contains($0.id) }) else {
                throw LocalDatabaseError.operationFailed("A message is no longer open.")
            }
            for draft in drafts {
                try writeArchivedDraft(
                    draft,
                    learn: learn,
                    retainedMemoryCount: retainedMemoryCount
                )
            }
            try saveState(remaining, key: "source-drafts")
        }
        secureFiles()
    }

    /// Removes a Session and records its nonempty Messages in history atomically.
    public func archiveSourceSession(
        _ drafts: [SourceDraft],
        sessionID: UUID,
        remaining: SourceDraftCollection,
        learn: Bool,
        retainedMemoryCount: Int = WritingMemoryStore.defaultMaximumRecordCount,
        replacing expected: SourceDraftCollection? = nil
    ) throws {
        guard isPersistent else { throw LocalDatabaseError.unavailable }
        try transaction {
            if let expected { try requireUnchangedWorkspace(expected) }
            guard let current = try loadSourceDraftCollection(),
                  current.sessions.contains(where: { $0.id == sessionID }) else {
                throw LocalDatabaseError.operationFailed("This session is no longer open.")
            }
            let currentMessages = current.drafts(inSession: sessionID)
            // An empty archive still needs an identity check. A stale window must
            // not remove Messages added to this Session after it loaded the workspace.
            guard currentMessages.count == drafts.count,
                  Set(currentMessages.map(\.id)) == Set(drafts.map(\.id)) else {
                throw LocalDatabaseError.operationFailed("This session changed. Reopen zDraft before archiving it.")
            }
            for draft in drafts {
                try writeArchivedDraft(
                    draft,
                    learn: learn,
                    retainedMemoryCount: retainedMemoryCount
                )
            }
            try saveState(remaining, key: "source-drafts")
        }
        secureFiles()
    }

    public func countArchivedMessages() throws -> Int {
        let statement = try prepare("SELECT COUNT(*) FROM draft_history;")
        defer { sqlite3_finalize(statement) }
        let status = sqlite3_step(statement)
        guard status == SQLITE_ROW else { throw error(status: status, operation: "count archived messages") }
        return Int(sqlite3_column_int64(statement, 0))
    }

    public func loadDraftHistory(limit: Int = 50, offset: Int = 0) throws -> [DraftHistoryEntry] {
        try loadRecords(
            sql: "SELECT payload, closed_at FROM draft_history ORDER BY closed_at DESC, id DESC LIMIT ? OFFSET \(max(0, offset));",
            limit: limit,
            as: DraftHistoryEntry.self, timestamp: \.closedAt
        )
    }

    public func loadUsageStatistics() throws -> UsageStatistics? {
        try loadState(key: "usage-statistics", as: UsageStatistics.self)
    }

    public func saveUsageStatistics(_ statistics: UsageStatistics) throws {
        guard isPersistent else { throw LocalDatabaseError.unavailable }
        try saveState(statistics, key: "usage-statistics")
    }

    public func clearUsageStatistics() throws {
        try saveUsageStatistics(UsageStatistics())
    }

    public func isMigrationComplete(_ identifier: String) throws -> Bool {
        try loadState(key: "migration:\(identifier)", as: Bool.self) ?? false
    }

    public func markMigrationComplete(_ identifier: String) throws {
        try saveState(true, key: "migration:\(identifier)")
    }

    public func loadWritingMemoryRecords(limit: Int) throws -> [WritingMemoryRecord] {
        try loadRecords(
            sql: """
            SELECT payload FROM (
                SELECT payload, created_at
                FROM writing_memory
                ORDER BY created_at DESC
                LIMIT ?
            ) ORDER BY created_at ASC;
            """,
            limit: limit,
            as: WritingMemoryRecord.self
        )
    }

    public func appendWritingMemoryRecord(_ record: WritingMemoryRecord, retainedCount: Int) throws {
        try transaction { try writeWritingMemoryRecord(record, retainedCount: retainedCount) }
        secureFiles()
    }

    private func writeWritingMemoryRecord(_ record: WritingMemoryRecord, retainedCount: Int) throws {
        let statement = try prepare(
            "INSERT OR REPLACE INTO writing_memory (id, created_at, payload) VALUES (?, ?, ?);"
        )
        defer { sqlite3_finalize(statement) }
        try bind(record.id.uuidString, at: 1, in: statement)
        sqlite3_bind_double(statement, 2, record.createdAt.timeIntervalSince1970)
        try bind(try encoder.encode(record), at: 3, in: statement)
        try stepDone(statement)
        try trim(table: "writing_memory", retainedCount: retainedCount)
    }

    private func writeArchivedDraft(
        _ draft: SourceDraft,
        learn: Bool,
        retainedMemoryCount: Int
    ) throws {
        guard draft.hasContent else { return }
        let entry = DraftHistoryEntry(draft: draft)
        try writeHistoryEntry(entry)
        if learn, let record = WritingMemoryStore.archivedDraftRecord(entry) {
            try writeWritingMemoryRecord(record, retainedCount: retainedMemoryCount)
        }
    }

    private func writeHistoryEntry(_ entry: DraftHistoryEntry) throws {
        let statement = try prepare(
            "INSERT INTO draft_history (id, closed_at, payload) VALUES (?, ?, ?);"
        )
        defer { sqlite3_finalize(statement) }
        try bind(entry.id.uuidString, at: 1, in: statement)
        sqlite3_bind_double(statement, 2, entry.closedAt.timeIntervalSince1970)
        try bind(try encoder.encode(entry), at: 3, in: statement)
        try stepDone(statement)
    }

    public func countWritingMemoryRecords() throws -> Int {
        guard isPersistent else { throw LocalDatabaseError.unavailable }
        let statement = try prepare("SELECT COUNT(*) FROM writing_memory;")
        defer { sqlite3_finalize(statement) }
        let status = sqlite3_step(statement)
        guard status == SQLITE_ROW else { throw error(status: status, operation: "count writing memory") }
        return Int(sqlite3_column_int64(statement, 0))
    }

    public func clearWritingMemory() throws {
        guard isPersistent else { throw LocalDatabaseError.unavailable }
        try execute("DELETE FROM writing_memory;")
        secureFiles()
    }

    public func loadDraftSnapshots(limit: Int) throws -> [DraftSnapshot] {
        try loadRecords(
            sql: """
            SELECT payload, created_at FROM (
                SELECT payload, created_at
                FROM draft_snapshots
                ORDER BY created_at DESC
                LIMIT ?
            ) ORDER BY created_at ASC;
            """,
            limit: limit,
            as: DraftSnapshot.self, timestamp: \.createdAt
        )
    }

    public func appendDraftSnapshot(_ snapshot: DraftSnapshot, retainedCount: Int) throws {
        try transaction {
            try writeSnapshot(snapshot)
            try trim(table: "draft_snapshots", retainedCount: retainedCount)
        }
        secureFiles()
    }

    private func writeSnapshot(_ snapshot: DraftSnapshot) throws {
        let statement = try prepare(
            """
            INSERT OR REPLACE INTO draft_snapshots
                (id, draft_id, created_at, payload)
            VALUES (?, ?, ?, ?);
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind(snapshot.id.uuidString, at: 1, in: statement)
        try bind(snapshot.draftID.uuidString, at: 2, in: statement)
        sqlite3_bind_double(statement, 3, snapshot.createdAt.timeIntervalSince1970)
        try bind(try encoder.encode(snapshot), at: 4, in: statement)
        try stepDone(statement)
    }

    public func clearDraftSnapshots() throws {
        guard isPersistent else { throw LocalDatabaseError.unavailable }
        try execute("DELETE FROM draft_snapshots;")
        secureFiles()
    }

    private func open(at path: String, createsPersistentFile: Bool) throws {
        if createsPersistentFile {
            let directoryURL = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        }

        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(path, &database, flags, nil)
        guard status == SQLITE_OK else {
            throw error(status: status, operation: "open local database")
        }
        sqlite3_busy_timeout(database, 2_500)
        let version = try schemaVersion()
        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA synchronous = NORMAL;")
        if version < 4 {
            try transaction {
                let lockedVersion = try schemaVersion()
                if lockedVersion < 2 { try migrateToVersion2() }
                if lockedVersion < 4 { try migrateToVersion4() }
            }
        }
        secureFiles()
    }

    private func schemaVersion() throws -> Int32 {
        let statement = try prepare("PRAGMA user_version;")
        defer { sqlite3_finalize(statement) }
        let status = sqlite3_step(statement)
        guard status == SQLITE_ROW else { throw error(status: status, operation: "read local database version") }
        let version = sqlite3_column_int(statement, 0)
        guard version <= 4 else {
            throw LocalDatabaseError.operationFailed("This database requires a newer version of zDraft. Update the app to open your local data.")
        }
        return version
    }

    // Versions 0 and 1 predate the history table. IF NOT EXISTS also adopts
    // unversioned databases without replacing their saved payloads.
    private func migrateToVersion2() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS app_state (
                key TEXT PRIMARY KEY NOT NULL,
                payload BLOB NOT NULL,
                updated_at REAL NOT NULL
            );
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS writing_memory (
                id TEXT PRIMARY KEY NOT NULL,
                created_at REAL NOT NULL,
                payload BLOB NOT NULL
            );
            """)
        try execute("CREATE INDEX IF NOT EXISTS writing_memory_created_at ON writing_memory(created_at);")
        try execute("""
            CREATE TABLE IF NOT EXISTS draft_snapshots (
                id TEXT PRIMARY KEY NOT NULL,
                draft_id TEXT NOT NULL,
                created_at REAL NOT NULL,
                payload BLOB NOT NULL
            );
            """)
        try execute("CREATE INDEX IF NOT EXISTS draft_snapshots_created_at ON draft_snapshots(created_at);")
        try execute("""
            CREATE TABLE IF NOT EXISTS draft_history (
                id TEXT PRIMARY KEY NOT NULL,
                closed_at REAL NOT NULL,
                payload BLOB NOT NULL
            );
            """)
        try execute("CREATE INDEX IF NOT EXISTS draft_history_closed_at ON draft_history(closed_at DESC, id DESC);")
        try execute("PRAGMA user_version = 2;")
    }

    private func migrateToVersion4() throws {
        let workspace: SourceDraftCollection?
        do {
            workspace = try loadSourceDraftCollection()
        } catch is DecodingError {
            // Keep the original payload and schema version for recovery. Other
            // records can still use this database while the workspace is unreadable.
            return
        }
        // Move open attachment metadata and save the new format in the same
        // transaction, so an already-running older editor cannot overwrite it.
        // Archived payloads and the original JPEG rows are left intact.
        if let workspace {
            try execute("""
                INSERT INTO app_state (key, payload, updated_at)
                SELECT 'legacy-window-references',
                       CAST(json_group_object(json_extract(draft.value, '$.id'),
                                              json_extract(draft.value, '$.windowReference')) AS BLOB),
                       MAX(state.updated_at)
                FROM app_state AS state, json_each(CAST(state.payload AS TEXT), '$.drafts') AS draft
                WHERE state.key = 'source-drafts' AND json_type(draft.value, '$.windowReference') = 'object'
                HAVING COUNT(*) > 0;
                """)
            try saveState(workspace, key: "source-drafts")
        }
        try execute("PRAGMA user_version = 4;")
    }

    private func loadState<Value: Decodable>(key: String, as type: Value.Type) throws -> Value? {
        let statement = try prepare("SELECT payload FROM app_state WHERE key = ?;")
        defer { sqlite3_finalize(statement) }
        try bind(key, at: 1, in: statement)
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else {
            throw error(status: status, operation: "load \(key)")
        }
        return try decoder.decode(Value.self, from: data(in: statement, column: 0))
    }

    private func saveState<Value: Encodable>(_ value: Value, key: String) throws {
        let statement = try prepare(
            """
            INSERT INTO app_state (key, payload, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET
                payload = excluded.payload,
                updated_at = excluded.updated_at;
            """
        )
        defer { sqlite3_finalize(statement) }
        try bind(key, at: 1, in: statement)
        try bind(try encoder.encode(value), at: 2, in: statement)
        sqlite3_bind_double(statement, 3, Date().timeIntervalSince1970)
        try stepDone(statement)
        secureFiles()
    }

    private func loadRecords<Value: Decodable>(
        sql: String,
        limit: Int,
        as type: Value.Type,
        timestamp: WritableKeyPath<Value, Date>? = nil
    ) throws -> [Value] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int(statement, 1, Int32(max(limit, 0)))
        var values: [Value] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return values }
            guard status == SQLITE_ROW else {
                throw error(status: status, operation: "load local records")
            }
            var record = try decoder.decode(Value.self, from: data(in: statement, column: 0))
            // SQLite retains subsecond ordering that the ISO-8601 payload omits.
            if let timestamp {
                record[keyPath: timestamp] = Date(timeIntervalSince1970: sqlite3_column_double(statement, 1))
            }
            values.append(record)
        }
    }

    private func trim(table: String, retainedCount: Int) throws {
        let statement = try prepare(
            "DELETE FROM \(table) WHERE id NOT IN (SELECT id FROM \(table) ORDER BY created_at DESC LIMIT ?);"
        )
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int(statement, 1, Int32(max(retainedCount, 0)))
        try stepDone(statement)
    }

    private func transaction<Result>(_ changes: () throws -> Result) throws -> Result {
        try execute("BEGIN IMMEDIATE;")
        do {
            let result = try changes()
            try execute("COMMIT;")
            return result
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let database else { throw LocalDatabaseError.unavailable }
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        guard status == SQLITE_OK, let statement else {
            throw error(status: status, operation: "prepare local database statement")
        }
        return statement
    }

    private func execute(_ sql: String) throws {
        guard let database else { throw LocalDatabaseError.unavailable }
        var message: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(database, sql, nil, nil, &message)
        defer { sqlite3_free(message) }
        guard status == SQLITE_OK else {
            let details = message.map { String(cString: $0) }
            throw LocalDatabaseError.operationFailed(details ?? "SQLite error \(status)")
        }
    }

    private func bind(_ value: String, at index: Int32, in statement: OpaquePointer) throws {
        let status = sqlite3_bind_text(statement, index, value, -1, Self.sqliteTransient)
        guard status == SQLITE_OK else {
            throw error(status: status, operation: "bind text value")
        }
    }

    private func bind(_ value: Data, at index: Int32, in statement: OpaquePointer) throws {
        let status = value.withUnsafeBytes { bytes in
            sqlite3_bind_blob(statement, index, bytes.baseAddress, Int32(bytes.count), Self.sqliteTransient)
        }
        guard status == SQLITE_OK else {
            throw error(status: status, operation: "bind data value")
        }
    }

    private func stepDone(_ statement: OpaquePointer) throws {
        let status = sqlite3_step(statement)
        guard status == SQLITE_DONE else {
            throw error(status: status, operation: "write local database")
        }
    }

    private func data(in statement: OpaquePointer, column: Int32) -> Data {
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count > 0, let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: count)
    }

    private func error(status: Int32, operation: String) -> LocalDatabaseError {
        if let database, let message = sqlite3_errmsg(database) {
            return .operationFailed("Could not \(operation): \(String(cString: message))")
        }
        return .operationFailed("Could not \(operation): SQLite error \(status)")
    }

    private func secureFiles() {
        let paths = [fileURL.path, fileURL.path + "-wal", fileURL.path + "-shm"]
        for path in paths where FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        }
    }

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}

public enum LocalDatabaseError: LocalizedError {
    case unavailable
    case operationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            "Local data storage is unavailable."
        case .operationFailed(let message):
            message
        }
    }
}
