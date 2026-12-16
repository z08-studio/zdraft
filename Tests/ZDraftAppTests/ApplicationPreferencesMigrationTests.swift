import XCTest
@testable import ZDraftCore

final class ApplicationPreferencesMigrationTests: XCTestCase {
    func testMigrationRemapsWindowAndMenuBarKeysWithoutOverwritingNewPreferences() {
        let environment = ApplicationEnvironment(infoDictionary: ["ZDraftBuildChannel": "development"])
        let legacyID = "com.bearwang.draftbuffer.dev"
        let currentWindowKey = "NSWindow Frame \(environment.bundleIdentifier).SettingsWindow"
        let result = ApplicationPreferencesMigrator.mergedPreferences(
            current: [currentWindowKey: "new-frame"],
            legacyDomains: [
                (legacyID, [
                    "NSWindow Frame \(legacyID).SettingsWindow": "old-frame",
                    "NSStatusItem Preferred Position \(legacyID).StatusItem.v1": 180,
                    "ExistingPreference": "keep-value",
                ]),
                ("com.bearwang.littleswan.dev", ["ExistingPreference": "older-value"]),
                ("com.bearwang.draftbuffer.app", ["ProductionPreference": "isolated"]),
            ],
            environment: environment
        )
        XCTAssertEqual(result[currentWindowKey] as? String, "new-frame")
        XCTAssertEqual(result["NSStatusItem Preferred Position \(environment.bundleIdentifier).StatusItem.v1"] as? Int, 180)
        XCTAssertEqual(result["ExistingPreference"] as? String, "keep-value")
        XCTAssertNil(result["ProductionPreference"])
        XCTAssertNil(result["NSWindow Frame \(legacyID).SettingsWindow"])
    }

    func testCompletedMigrationDoesNotRestoreRemovedPreferences() {
        let environment = ApplicationEnvironment(infoDictionary: [:])
        let current: [String: Any] = [ApplicationPreferencesMigrator.migrationKey: 1]
        let result = ApplicationPreferencesMigrator.mergedPreferences(
            current: current,
            legacyDomains: [("com.bearwang.draftbuffer.dev", ["RemovedPreference": "old-value"])],
            environment: environment
        )
        XCTAssertNil(result["RemovedPreference"])
        XCTAssertEqual(result[ApplicationPreferencesMigrator.migrationKey] as? Int, 1)
    }
}
