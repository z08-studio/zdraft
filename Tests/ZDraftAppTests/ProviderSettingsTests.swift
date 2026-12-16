import Foundation
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class ProviderSettingsTests: XCTestCase {
    private func fixture(_ body: (AIProviderStore) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(AIProviderStore(directory: directory))
    }

    private func provider(_ model: String) throws -> PersonalAIProvider {
        try PersonalAIProvider(baseURL: "https://example.invalid/v1", model: model, apiKey: UUID().uuidString)
    }

    func testOfflineConnectionSelectionPersistsAndUsesPrivatePermissions() throws {
        try fixture { storage in
            let settings = ProviderSettingsStore(storage: storage)
            XCTAssertThrowsError(try settings.writingConnection())
            let a = try provider("first"), b = try provider("second")
            try settings.saveProvider(a)
            XCTAssertNil(settings.accessMessage)
            XCTAssertNoThrow(try settings.writingConnection())
            let firstRevision = settings.accessRevision
            try settings.saveProvider(b)
            XCTAssertEqual(firstRevision, settings.accessRevision)
            try settings.selectProvider(b.id)
            XCTAssertNotEqual(firstRevision, settings.accessRevision)
            let reopened = ProviderSettingsStore(storage: storage)
            XCTAssertEqual(reopened.personalProvider, b)
            try reopened.removeProvider(b.id)
            XCTAssertNil(reopened.personalProvider)
            XCTAssertThrowsError(try reopened.selectProvider(b.id))
            XCTAssertEqual(try storage.load().providers, [a])
            for (url, mode) in [(storage.directory, 0o700), (storage.directory.appending(path: "local.json"), 0o600)] {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                XCTAssertEqual(attributes[.posixPermissions] as? Int, mode)
            }
        }
    }

    func testPreviousFilesRequireSelectionAndKeepOriginals() throws {
        try fixture { storage in
            let a = try provider("work"), b = try provider("personal")
            let data = try JSONEncoder().encode(AIProviderProfiles(providers: [a, b], activeID: b.id))
            let old = storage.directory.appending(path: String(repeating: "a", count: 64) + ".json")
            try data.write(to: old)
            try data.write(to: storage.directory.appending(path: "other.json"))
            try FileManager.default.createSymbolicLink(at: storage.directory.appending(path: String(repeating: "b", count: 64) + ".json"), withDestinationURL: old)
            let settings = ProviderSettingsStore(storage: storage)
            XCTAssertEqual(settings.previous.count, 1)
            XCTAssertNil(settings.personalProvider)
            let item = try XCTUnwrap(settings.previous.first)
            XCTAssertFalse(item.summary.contains(a.apiKey))
            try settings.importProfiles(item)
            XCTAssertEqual(settings.personalProvider, b)
            XCTAssertEqual(try Data(contentsOf: old), data)
            XCTAssertThrowsError(try settings.importProfiles(item))
            try settings.removeProvider(b.id)
            let reopened = ProviderSettingsStore(storage: storage)
            XCTAssertNil(reopened.personalProvider)
            XCTAssertTrue(reopened.previous.isEmpty)
            XCTAssertEqual(reopened.providerProfiles.providers, [a])
        }
    }

    func testImportsDoNotReplaceCurrentSelectionOrOverwriteConflictingIDs() throws {
        try fixture { storage in
            let current = try provider("current"), extra = try provider("extra")
            try storage.save(AIProviderProfiles(providers: [current], activeID: current.id))
            for (name, profile) in [("a", extra), ("b", current)] {
                let url = storage.directory.appending(path: String(repeating: name, count: 64) + ".json")
                try JSONEncoder().encode(AIProviderProfiles(providers: [profile], activeID: profile.id)).write(to: url)
            }
            let settings = ProviderSettingsStore(storage: storage)
            XCTAssertEqual(settings.previous.count, 2)
            try settings.importProfiles(try XCTUnwrap(settings.previous.first))
            XCTAssertEqual(settings.personalProvider, current)
            XCTAssertThrowsError(try settings.importProfiles(XCTUnwrap(settings.previous.first)))
            XCTAssertEqual(try storage.load().providers, [current, extra])
        }
    }

    func testCorruptSettingsCannotBeSilentlyReplaced() throws {
        try fixture { storage in
            let file = storage.directory.appending(path: "local.json")
            let original = Data("corrupt".utf8)
            try original.write(to: file)
            let settings = ProviderSettingsStore(storage: storage)
            XCTAssertNotNil(settings.providerStorageError)
            XCTAssertThrowsError(try settings.saveProvider(provider("new")))
            XCTAssertEqual(try Data(contentsOf: file), original)
        }
    }
}
