import Foundation
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class PolishPreferencesStorageTests: XCTestCase {
    func testCredentialInPreferencesCannotCreateAConfigurationFile() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "polish-preferences-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appending(path: "config.json")
        let store = ConfigStore(fileURL: fileURL)
        store.configuration.writingPreferences = "sk-or-v1-synthetic-fixture"

        store.save()

        XCTAssertEqual(store.lastError, PolishGenerationError.credentialInPreferences.localizedDescription)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testCredentialInPreferencesPreservesPreviousFileAndAllowsCorrection() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "polish-preferences-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appending(path: "config.json")
        let store = ConfigStore(fileURL: fileURL)
        store.configuration.writingPreferences = "Use natural paragraphs."
        store.save()
        XCTAssertNil(store.lastError)
        let previousData = try Data(contentsOf: fileURL)

        store.configuration.writingPreferences = "Use natural paragraphs. sk-or-v1-synthetic-fixture"
        store.save()

        XCTAssertEqual(store.lastError, PolishGenerationError.credentialInPreferences.localizedDescription)
        XCTAssertEqual(try Data(contentsOf: fileURL), previousData)

        store.configuration.writingPreferences = "Use concise paragraphs."
        store.save()

        XCTAssertNil(store.lastError)
        let saved = try JSONDecoder().decode(AppConfiguration.self, from: Data(contentsOf: fileURL))
        XCTAssertEqual(saved.writingPreferences, "Use concise paragraphs.")
    }
}
