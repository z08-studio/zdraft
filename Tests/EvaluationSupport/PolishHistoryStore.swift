import Foundation
import ZDraftCore

public final class PolishHistoryStore {
    public private(set) var lastError: String?

    private let historyURL: URL
    private let snapshotsURL: URL
    private var sessions: [PolishSessionEvent] = []
    private var snapshots: [DraftSnapshot] = []
    private var lastSnapshotByDraft: [UUID: String] = [:]
    private static let maximumSessionCount = 1_000
    private static let retainedSnapshotCount = 500
    private static let snapshotCompactionThreshold = 550

    public init(
        historyURL: URL? = nil,
        snapshotsURL: URL? = nil
    ) {
        self.historyURL = historyURL ?? PolishHistoryStore.defaultHistoryURL()
        self.snapshotsURL = snapshotsURL ?? PolishHistoryStore.defaultSnapshotsURL()

        sessions = Array(
            loadJSONLines(from: self.historyURL, as: PolishSessionEvent.self)
                .suffix(Self.maximumSessionCount)
        )
        snapshots = Array(
            loadJSONLines(from: self.snapshotsURL, as: DraftSnapshot.self)
                .suffix(Self.snapshotCompactionThreshold)
        )
        for snapshot in snapshots {
            lastSnapshotByDraft[snapshot.draftID] = snapshot.text
        }
        secureExistingFiles()
    }

    public func recordSession(_ event: PolishSessionEvent) {
        append(event, to: historyURL)
        guard lastError == nil else { return }
        sessions.append(event)
        if sessions.count > Self.maximumSessionCount {
            sessions = Array(sessions.suffix(Self.maximumSessionCount))
            rewriteHistory()
        }
    }

    public func recordSnapshot(
        draftID: UUID,
        text: String,
        reason: DraftSnapshotReason
    ) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              lastSnapshotByDraft[draftID] != text else {
            return
        }
        let snapshot = DraftSnapshot(draftID: draftID, text: text, reason: reason)
        append(snapshot, to: snapshotsURL)
        if lastError == nil {
            snapshots.append(snapshot)
            lastSnapshotByDraft[draftID] = text
            if snapshots.count > Self.snapshotCompactionThreshold {
                snapshots = Array(snapshots.suffix(Self.retainedSnapshotCount))
                rewriteSnapshots()
            }
        }
    }

    public func loadSessions() -> [PolishSessionEvent] {
        sessions
    }

    public func loadDraftSnapshots() -> [DraftSnapshot] {
        snapshots
    }

    public func relevantExamples(
        for sourceText: String,
        limit: Int = 2
    ) -> [PolishHistoryExample] {
        let sourceTerms = SourceAnalyzer.retrievalTerms(in: sourceText)
        guard !sourceTerms.isEmpty else { return [] }

        let ranked = sessions
            .compactMap { event -> (event: PolishSessionEvent, score: Int)? in
                let eventTerms = SourceAnalyzer.retrievalTerms(in: event.sourceText)
                let score = sourceTerms.intersection(eventTerms).count
                return score > 0 ? (event, score) : nil
            }
            .sorted { left, right in
                if left.score != right.score { return left.score > right.score }
                return left.event.createdAt > right.event.createdAt
            }

        // Accept followed by a manual revision or Undo creates multiple events
        // for one source. Select its latest outcome before filtering decisions
        // so an Undo suppresses the earlier accepted proposal.
        var seenSources = Set<String>()
        return ranked
            .filter { seenSources.insert($0.event.sourceText).inserted }
            .compactMap { rankedEvent -> PolishHistoryExample? in
                let event = rankedEvent.event
                guard event.decision != .rejected,
                      let finalText = event.finalText,
                      event.sourceText != finalText else {
                    return nil
                }
                return PolishHistoryExample(
                    sourceText: String(event.sourceText.prefix(800)),
                    finalText: String(finalText.prefix(800))
                )
            }
            .prefix(limit)
            .map { $0 }
    }

    public func clearHistory() {
        removeFile(at: historyURL)
        if lastError == nil {
            sessions = []
        }
    }

    public func clearSnapshots() {
        removeFile(at: snapshotsURL)
        snapshots = []
        lastSnapshotByDraft = [:]
    }

    private func append<Value: Encodable>(_ value: Value, to fileURL: URL) {
        do {
            try prepareStorage(for: fileURL)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            var data = try encoder.encode(value)
            data.append(0x0A)

            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.close()
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path
            )
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func rewriteHistory() {
        do {
            try prepareStorage(for: historyURL)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            var data = Data()
            for session in sessions {
                data.append(try encoder.encode(session))
                data.append(0x0A)
            }
            try data.write(to: historyURL, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: historyURL.path
            )
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func rewriteSnapshots() {
        do {
            try prepareStorage(for: snapshotsURL)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            var data = Data()
            for snapshot in snapshots {
                data.append(try encoder.encode(snapshot))
                data.append(0x0A)
            }
            try data.write(to: snapshotsURL, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: snapshotsURL.path
            )
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func loadJSONLines<Value: Decodable>(
        from fileURL: URL,
        as type: Value.Type
    ) -> [Value] {
        guard let data = try? Data(contentsOf: fileURL),
              let content = String(data: data, encoding: .utf8) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var values: [Value] = []
        var foundInvalidLine = false
        for line in content.split(separator: "\n", omittingEmptySubsequences: true) {
            if let value = try? decoder.decode(Value.self, from: Data(line.utf8)) {
                values.append(value)
            } else {
                foundInvalidLine = true
            }
        }
        if foundInvalidLine {
            lastError = "Some local Polish history entries could not be read."
        }
        return values
    }

    private func prepareStorage(for fileURL: URL) throws {
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directoryURL.path
        )
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            guard FileManager.default.createFile(
                atPath: fileURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            ) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
    }

    private func secureExistingFiles() {
        for url in [historyURL, snapshotsURL]
        where FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o700],
                    ofItemAtPath: url.deletingLastPathComponent().path
                )
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: url.path
                )
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private func removeFile(at fileURL: URL) {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            lastError = nil
            return
        }
        do {
            try FileManager.default.removeItem(at: fileURL)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private static func defaultHistoryURL() -> URL {
        applicationSupportDirectory().appending(path: "polish-history.jsonl")
    }

    private static func defaultSnapshotsURL() -> URL {
        applicationSupportDirectory().appending(path: "draft-snapshots.jsonl")
    }

    private static func applicationSupportDirectory() -> URL {
        ApplicationEnvironment.current.applicationSupportDirectoryURL
    }
}
