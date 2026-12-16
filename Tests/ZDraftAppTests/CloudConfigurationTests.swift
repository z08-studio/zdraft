import Foundation
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class CloudConfigurationTests: XCTestCase {
    func testRetiredProviderFieldsDoNotDiscardWritingPreferences() throws {
        for mode in ["local", "openRouter", "unknown-retired-mode"] {
            let data = try JSONSerialization.data(withJSONObject: [
                "polish": ["mode": mode, "cloudModel": PolishCloudModel.deepSeekPro.rawValue],
                "selectedLocalModelID": ["retired": "unexpected old format"],
                "writingPreferences": "Use concise paragraphs.",
                "appearanceMode": "dark",
                "excludedBundleIdentifiers": ["com.example.private-editor"],
                "sessionSidebarWidth": 246,
                "localLearningPaused": true,
            ])
            let configuration = try JSONDecoder().decode(AppConfiguration.self, from: data)

            XCTAssertEqual(configuration.writingPreferences, "Use concise paragraphs.")
            XCTAssertEqual(configuration.appearanceMode, .dark)
            XCTAssertEqual(configuration.sessionSidebarWidth, 246)
            let encoded = try JSONEncoder().encode(configuration)
            XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("localLearningPaused"))
        }
    }

    func testUnknownCloudSettingsKeepOtherPreferences() throws {
        let data = Data(#"{"polish":{"mode":"local","cloudModel":"unknown"},"translationCloudModel":"unknown","completionCloudModel":"unknown","cloudCompletionEnabled":"true","writingPreferences":"Keep this"}"#.utf8)
        let configuration = try JSONDecoder().decode(AppConfiguration.self, from: data)

        XCTAssertEqual(configuration.writingPreferences, "Keep this")
    }

    func testConfigStoreRewritesRetiredFieldsWithoutChangingExistingPreferences() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "cloud-config-migration-\(UUID())")
        let fileURL = directory.appending(path: "config.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var expected = AppConfiguration(
            copyGeneratedResultToClipboard: false,
            writingPreferences: "Keep this preference"
        )
        expected.translationTargetLanguage = .japanese
        let encoded = try JSONEncoder().encode(expected)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])

        // Earlier versions may have saved both provider and prediction preferences.
        for retiredFields in [
            ["selectedLocalModelID": "retired-local-model"],
            ["excludedBundleIdentifiers": ["com.example.private-editor"]],
            ["polish": ["mode": "local", "cloudModel": PolishCloudModel.deepSeekPro.rawValue]],
            ["translationCloudModel": PolishCloudModel.geminiFlash.rawValue],
            ["completionCloudModel": PolishCloudModel.deepSeekPro.rawValue],
        ] as [[String: Any]] {
            var legacy = original.merging(retiredFields) { _, value in value }
            legacy["cloudCompletionEnabled"] = true
            legacy["inlineShortcuts"] = ["acceptWord": ["keyCode": 48]]
            try JSONSerialization.data(withJSONObject: legacy).write(to: fileURL)

            let store = ConfigStore(fileURL: fileURL, environment: ApplicationEnvironment(infoDictionary: ["ZDraftBuildChannel": "production"]))
            let persistedData = try Data(contentsOf: fileURL)
            let persisted = try XCTUnwrap(JSONSerialization.jsonObject(with: persistedData) as? [String: Any])

            XCTAssertNil(store.lastError)
            XCTAssertEqual(store.configuration, expected)
            XCTAssertEqual(try JSONDecoder().decode(AppConfiguration.self, from: persistedData), expected)
            XCTAssertNil(persisted["excludedBundleIdentifiers"])
            XCTAssertNil(persisted["selectedLocalModelID"])
            XCTAssertNil(persisted["polish"])
            XCTAssertNil(persisted["translationCloudModel"])
            XCTAssertNil(persisted["completionCloudModel"])
            XCTAssertNil(persisted["cloudCompletionEnabled"])
            XCTAssertNil(persisted["inlineShortcuts"])
        }
    }
}
