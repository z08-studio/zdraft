import Foundation
import XCTest
import ZDraftCore
import ZIPFoundation
@testable import ZDraft

@MainActor
final class WorkspaceTransferTests: XCTestCase {
    func testRoundTripReplacesAllPagesAndPreservesOnlyLocalCredentials() throws {
        let source = Fixture(), destination = Fixture()
        defer { source.cleanup(); destination.cleanup() }
        try source.seed("Source")
        try destination.seed("Destination")
        let provider = try destination.providerContents()
        for n in 0..<62 {
            XCTAssertTrue(source.drafts.createDraft(text: "Archived \(n)"))
            XCTAssertTrue(source.drafts.archiveDraft(id: try XCTUnwrap(source.drafts.selectedDraftID)))
        }
        let id = try XCTUnwrap(source.drafts.selectedDraftID)
        let session = try XCTUnwrap(source.drafts.selectedSessionID)
        XCTAssertTrue(source.drafts.setSessionPinned(id: session, isPinned: true))
        XCTAssertTrue(source.drafts.setToDoMarkedAt(1_800_000_000.125, for: id))
        XCTAssertTrue(source.drafts.createSession(customTitle: "Another session"))
        XCTAssertTrue(source.drafts.selectSession(id: session))
        source.usage.recordCopyAction()
        source.drafts.updateSelectedDraftText("Unsaved text")
        let archive = try source.transfer.capture()
        XCTAssertEqual(archive.workspace.selectedDraft?.text, "Unsaved text")
        XCTAssertEqual(archive.history.count, 63)
        try archive.write(to: source.url)
        let file = try Archive(url: source.url, accessMode: .read)
        XCTAssertEqual(file.map(\.path), ["workspace.json"])
        var json = Data()
        _ = try file.extract(try XCTUnwrap(file["workspace.json"])) { json.append($0) }
        let text = String(decoding: json, as: UTF8.self)
        XCTAssertFalse(text.contains("Source-secret"))
        XCTAssertFalse(text.contains("private-host"))
        let incoming = try WorkspaceArchive.read(from: source.url)
        try destination.transfer.replace(with: incoming)
        XCTAssertEqual(destination.reloads, 1)
        XCTAssertEqual(try destination.providerContents(), provider)
        XCTAssertEqual(destination.config.configuration, source.config.configuration)
        XCTAssertEqual(destination.usage.statistics, archive.activity)
        XCTAssertEqual(destination.drafts.collection, archive.workspace)
        XCTAssertEqual(destination.drafts.selectedDraftID, id)
        XCTAssertEqual(destination.drafts.selectedDraft?.toDoMarkedAt, 1_800_000_000.125)
        XCTAssertTrue(destination.drafts.selectedSession?.isPinned == true)
        XCTAssertEqual(destination.drafts.archivedMessageCount, 63)
        XCTAssertEqual(try destination.drafts.loadHistory(limit: 100), archive.history)
        XCTAssertEqual(destination.snapshots.loadSnapshots(), archive.snapshots)
        XCTAssertTrue(try destination.database.isMigrationComplete("local-marker"))
        let reopened = LocalDatabase(fileURL: destination.folder.appending(path: "state.sqlite"))
        XCTAssertEqual(try reopened.loadSourceDraftCollection(), archive.workspace)
        XCTAssertEqual(try reopened.loadUsageStatistics(), archive.activity)
        XCTAssertEqual(ConfigStore(fileURL: destination.configURL).configuration, archive.settings)
        let importedAgain = try destination.transfer.capture()
        XCTAssertEqual(importedAgain.history.map(\.id), archive.history.map(\.id))
        let previous = destination.drafts
        try destination.transfer.replace(with: incoming)
        previous.updateSelectedDraftText("Late update from a detached editor")
        XCTAssertFalse(previous.save())
        XCTAssertEqual(try destination.database.loadSourceDraftCollection(), archive.workspace)
        XCTAssertEqual(destination.drafts.archivedMessageCount, 63)
        XCTAssertEqual(destination.snapshots.loadSnapshots(), archive.snapshots)
    }

    func testEmptyWorkspaceCanReplacePopulatedWorkspace() throws {
        let source = Fixture(), destination = Fixture()
        defer { source.cleanup(); destination.cleanup() }
        try destination.seed("Old")
        try source.transfer.capture().write(to: source.url)
        try destination.transfer.replace(with: WorkspaceArchive.read(from: source.url))
        XCTAssertTrue(destination.drafts.sessions.isEmpty)
        XCTAssertTrue(destination.drafts.drafts.isEmpty)
        XCTAssertEqual(destination.drafts.archivedMessageCount, 0)
        XCTAssertTrue(destination.snapshots.loadSnapshots().isEmpty)
        XCTAssertEqual(destination.config.configuration, .default)
        XCTAssertTrue(destination.usage.statistics.dailyActivity.isEmpty)
    }

    func testStaleOrUncommittedEditorCannotTransfer() throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.seed("Initial")
        let archive = try fixture.transfer.capture()
        fixture.canCommit = false
        XCTAssertThrowsError(try fixture.transfer.capture())
        XCTAssertThrowsError(try fixture.transfer.replace(with: archive))
        fixture.canCommit = true
        let other = fixture.makeStore()
        other.updateSelectedDraftText("Newer edit in a second instance")
        XCTAssertTrue(other.save())
        let saved = try XCTUnwrap(fixture.database.loadSourceDraftCollection())
        XCTAssertEqual(saved.selectedDraft?.text, "Newer edit in a second instance")
        XCTAssertThrowsError(try fixture.transfer.capture())
        XCTAssertThrowsError(try fixture.transfer.replace(with: archive))
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection(), saved)
        XCTAssertEqual(fixture.reloads, 0)
    }

    func testFailedWriteKeepsOriginalDataAndSettings() throws {
        let source = Fixture(), destination = Fixture()
        defer { source.cleanup(); destination.cleanup() }
        try source.seed("Incoming")
        try destination.seed("Keep")
        let original = try destination.transfer.capture()
        let incoming = try source.transfer.capture()
        destination.config = ConfigStore(fileURL: destination.configURL) { _, _ in
            throw CocoaError(.fileWriteOutOfSpace)
        }
        XCTAssertThrowsError(try destination.transfer.replace(with: incoming))
        XCTAssertEqual(try destination.database.loadSourceDraftCollection(), original.workspace)
        XCTAssertEqual(try destination.database.loadUsageStatistics(), original.activity)
        XCTAssertEqual(try destination.database.loadDraftHistory(), original.history)
        XCTAssertEqual(try destination.database.loadDraftSnapshots(limit: 500), original.snapshots)
        XCTAssertEqual(destination.config.configuration, original.settings)
        XCTAssertEqual(destination.reloads, 0)
    }

    func testSettingsAreOnlyPublishedAfterTheDatabaseCommits() throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.seed("Original")
        let original = fixture.config.configuration
        XCTAssertThrowsError(try fixture.config.importSettings(.default) { write in
            try write()
            XCTAssertEqual(fixture.config.configuration, original)
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertEqual(ConfigStore(fileURL: fixture.configURL).configuration, original)
    }

    func testInvalidTruncatedUnrecognizedAndCorruptedFilesAreRejected() throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.seed("Unchanged")
        let original = try fixture.transfer.capture()
        try original.write(to: fixture.url)
        let data = try Data(contentsOf: fixture.url)
        try data.dropLast(10).write(to: fixture.url)
        XCTAssertThrowsError(try WorkspaceArchive.read(from: fixture.url))
        var damaged = data
        let central = try XCTUnwrap(damaged.range(of: Data([0x50, 0x4b, 0x01, 0x02]), options: .backwards))
        damaged[central.lowerBound + 16] ^= 0xff
        try damaged.write(to: fixture.url)
        XCTAssertThrowsError(try WorkspaceArchive.read(from: fixture.url))
        for payload in ["not JSON", "{}", #"{"formatVersion":1}"#, #"{"formatVersion":900}"#] {
            try fixture.writeZIP(payload: Data(payload.utf8))
            XCTAssertThrowsError(try WorkspaceArchive.read(from: fixture.url))
        }
        try fixture.writeZIP(payload: data, name: "../workspace.json")
        XCTAssertThrowsError(try WorkspaceArchive.read(from: fixture.url))
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection(), original.workspace)
    }

    func testIncompletePayloadCannotSilentlyNormalizeIntoAReplacement() throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        try fixture.seed("Keep all text")
        let export = try fixture.transfer.capture()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(export)) as? [String: Any])
        func reject(_ key: String, _ value: Any) throws {
            var damaged = json
            damaged[key] = value
            try fixture.writeZIP(payload: JSONSerialization.data(withJSONObject: damaged))
            XCTAssertThrowsError(try WorkspaceArchive.read(from: fixture.url), "Accepted invalid \(key)")
        }
        try reject("settings", [:] as [String: Any])
        let history = try XCTUnwrap(json["history"] as? [Any])
        try reject("history", history + history)
        var workspace = try XCTUnwrap(json["workspace"] as? [String: Any])
        let drafts = try XCTUnwrap(workspace["drafts"] as? [[String: Any]])
        workspace["drafts"] = drafts + drafts
        try reject("workspace", workspace)
        var emptyText = try XCTUnwrap(drafts.first)
        emptyText.removeValue(forKey: "text")
        workspace["drafts"] = [emptyText]
        try reject("workspace", workspace)
        workspace["drafts"] = drafts
        workspace["sessions"] = []
        try reject("workspace", workspace)
        var activity = try XCTUnwrap(json["activity"] as? [String: Any])
        var daily = try XCTUnwrap(activity["dailyActivity"] as? [[String: Any]])
        daily[0]["writingActions"] = Int.max
        activity["dailyActivity"] = daily
        try reject("activity", activity)
        XCTAssertEqual(try fixture.database.loadSourceDraftCollection(), export.workspace)
    }

    @MainActor
    private final class Fixture {
        let folder: URL
        var url: URL { folder.appending(path: "data.zdraft") }
        var configURL: URL { folder.appending(path: "config.json") }
        var providerURL: URL { folder.appending(path: "AI Providers/local.json") }
        let database: LocalDatabase
        lazy var usage = UsageStatisticsStore(database: database, legacyFileURL: folder.appending(path: "usage.json"))
        lazy var drafts = makeStore()
        lazy var snapshots = DraftSnapshotStore(database: database)
        lazy var config = ConfigStore(fileURL: configURL)
        var canCommit = true
        var reloads = 0
        var transfer: WorkspaceTransfer {
            WorkspaceTransfer(database: database, drafts: drafts, config: config, usage: usage,
                              commitEditing: { self.canCommit }, checkpoint: {}, didReplace: {
                self.reloads += 1
                self.drafts = self.makeStore()
                self.snapshots = DraftSnapshotStore(database: self.database)
            })
        }

        init() {
            folder = FileManager.default.temporaryDirectory.appending(path: "transfer-\(UUID())")
            database = LocalDatabase(fileURL: folder.appending(path: "state.sqlite"))
        }

        func makeStore() -> SourceDraftStore {
            SourceDraftStore(database: database, legacyFileURL: folder.appending(path: "missing.json"))
        }

        func seed(_ text: String) throws {
            try FileManager.default.createDirectory(at: providerURL.deletingLastPathComponent(),
                                                   withIntermediateDirectories: true)
            try Data("private-host \(text)-secret".utf8).write(to: providerURL)
            try database.markMigrationComplete("local-marker")
            XCTAssertTrue(drafts.createSession(customTitle: text))
            XCTAssertTrue(drafts.createDraft(text: "\(text) archive"))
            XCTAssertTrue(drafts.archiveDraft(id: try XCTUnwrap(drafts.selectedDraftID)))
            drafts.updateSelectedDraftText(text)
            XCTAssertTrue(drafts.save())
            let id = try XCTUnwrap(drafts.selectedDraftID)
            snapshots.record(draftID: id, text: "\(text) snapshot", reason: .beforeClear)
            snapshots.record(draftID: id, text: "\(text) snapshot 2", reason: .beforePolish)
            usage.recordWritingAction(text: text)
            XCTAssertTrue(config.save(AppConfiguration(appearanceMode: .dark, translationTargetLanguage: .japanese,
                writingPreferences: text, polishVocabulary: [.init(term: text, aliases: ["Writing"])],
                showToDosFirst: true, newDraftShortcut: .unassigned)))
        }

        func providerContents() throws -> Data { try Data(contentsOf: providerURL) }

        func writeZIP(payload: Data, name: String = "workspace.json") throws {
            try? FileManager.default.removeItem(at: url)
            let file = try Archive(url: url, accessMode: .create)
            try file.addEntry(with: name, type: .file, uncompressedSize: Int64(payload.count)) { offset, size in
                payload.subdata(in: Int(offset)..<min(Int(offset) + size, payload.count))
            }
        }

        func cleanup() { try? FileManager.default.removeItem(at: folder) }
    }
}
