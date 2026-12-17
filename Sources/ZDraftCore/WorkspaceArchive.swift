import Foundation
import ZIPFoundation

extension CodingUserInfoKey {
    // Legacy stores can supply defaults. A replacement file must contain the whole workspace.
    static let workspaceImport = CodingUserInfoKey(rawValue: "com.bearwang.zdraft.workspaceImport")!
}

/// A portable copy of the current writing workspace. Provider files, legacy data,
/// indexes and the window placement in UserDefaults never enter the archive.
public struct WorkspaceArchive: Codable, Sendable {
    private static let entryName = "workspace.json"
    private static let currentVersion = 1
    // Bound the actual bytes delivered by the decompressor as well as the ZIP header.
    private static let maximumPayloadSize = 512 * 1024 * 1024

    private let formatVersion: Int
    public let exportedAt: Date
    public let workspace: SourceDraftCollection
    public let history: [DraftHistoryEntry]
    public let snapshots: [DraftSnapshot]
    public let activity: UsageStatistics
    public let settings: AppConfiguration

    init(workspace: SourceDraftCollection, history: [DraftHistoryEntry], snapshots: [DraftSnapshot],
         activity: UsageStatistics, settings: AppConfiguration) {
        formatVersion = Self.currentVersion
        exportedAt = Date()
        self.workspace = workspace
        self.history = history
        self.snapshots = snapshots
        self.activity = activity
        self.settings = settings
    }

    public func write(to destination: URL) throws {
        try validate()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumPayloadSize else { throw TransferError.tooLarge }

        // Never truncate an existing export until the complete ZIP is ready.
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: destination, create: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let temporary = folder.appending(path: "export.zdraft")
        do {
            let zip = try Archive(url: temporary, accessMode: .create)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            try zip.addEntry(with: Self.entryName, type: .file, uncompressedSize: Int64(data.count),
                             permissions: 0o600, compressionMethod: .deflate) { offset, size in
                let start = Int(offset)
                return data.subdata(in: start..<min(start + size, data.count))
            }
        }
        guard rename(temporary.path, destination.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    public static func read(from url: URL) throws -> Self {
        let data: Data
        do {
            let zip = try Archive(url: url, accessMode: .read)
            let entries = zip.makeIterator()
            guard let entry = entries.next(), entry.type == .file,
                  entry.path == entryName, entries.next() == nil else { throw TransferError.invalid }
            guard entry.uncompressedSize <= maximumPayloadSize else { throw TransferError.tooLarge }
            var bytes = Data()
            let checksum = try zip.extract(entry) { chunk in
                guard bytes.count + chunk.count <= entry.uncompressedSize else { throw TransferError.invalid }
                bytes.append(chunk)
            }
            guard bytes.count == entry.uncompressedSize, checksum == entry.checksum else { throw TransferError.invalid }
            data = bytes
        } catch is Archive.ArchiveError {
            throw TransferError.invalid
        }

        let decoder = JSONDecoder()
        decoder.userInfo[.workspaceImport] = true
        decoder.dateDecodingStrategy = .custom { decoder in
            let seconds = try decoder.singleValueContainer().decode(TimeInterval.self)
            guard Date.distantPast.timeIntervalSince1970...Date.distantFuture.timeIntervalSince1970 ~= seconds else {
                throw TransferError.invalid
            }
            return Date(timeIntervalSince1970: seconds)
        }
        do {
            struct Header: Decodable { let formatVersion: Int }
            guard try decoder.decode(Header.self, from: data).formatVersion == currentVersion else {
                throw TransferError.unsupported
            }
            let archive = try decoder.decode(Self.self, from: data)
            try archive.validate()
            return archive
        } catch is DecodingError {
            throw TransferError.invalid
        }
    }

    private func validate() throws {
        guard formatVersion == Self.currentVersion else { throw TransferError.unsupported }
        guard Set(history.map(\.id)).count == history.count,
              Set(snapshots.map(\.id)).count == snapshots.count,
              snapshots.count <= DraftSnapshotStore.retainedCount,
              !workspace.drafts.contains(where: \.isHidden) else { throw TransferError.invalid }
        // Activity values feed integer totals and duration labels. Reject values that could overflow.
        let limit = Int.max / max(activity.dailyActivity.count, 1) / 32
        for day in activity.dailyActivity {
            let counts = [day.writingActions, day.inlineAccepts, day.wordsAssisted, day.charactersAssisted,
                          day.polishedCharacters, day.translatedCharacters, day.appActivations,
                          day.translationCompletions, day.polishAccepts, day.polishApplications,
                          day.completionCharactersInserted, day.messagesCreated, day.messagesArchived,
                          day.sessionsCreated, day.sessionsArchived, day.copyActions]
            guard day.activeSeconds < Double(limit), counts.allSatisfy({ $0 < limit }) else {
                throw TransferError.invalid
            }
        }
        try PolishConfiguration.validatePreferences(settings.writingPreferences, vocabulary: settings.polishVocabulary)
    }

    private enum TransferError: LocalizedError {
        case invalid, unsupported, tooLarge

        var errorDescription: String? {
            switch self {
            case .invalid: "This file is damaged or isn’t a complete zDraft export."
            case .unsupported: "This export uses an unsupported format. Check for a zDraft update."
            case .tooLarge: "This workspace exceeds the 512 MiB limit for uncompressed data."
            }
        }
    }
}
