import Foundation
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class ApplicationUpdaterTests: XCTestCase {
    func testOnlyProductionIdentityCanStartSparkle() {
        for (channel, identifier, expected) in [
            ("production", "com.bearwang.zdraft.app", true),
            ("production", "com.bearwang.zdraft.dev", false),
            ("development", "com.bearwang.zdraft.app", false),
            ("development", "com.bearwang.zdraft.dev", false)
        ] {
            let environment = ApplicationEnvironment(infoDictionary: [
                "ZDraftBuildChannel": channel, "CFBundleIdentifier": identifier
            ])
            XCTAssertEqual(ApplicationUpdater.supportsInstallation(in: environment), expected)
        }
        let updates = ApplicationUpdater()
        updates.start()
        XCTAssertFalse(updates.isEnabled)
        XCTAssertFalse(updates.canPerformAction)
    }

    func testPostponingKeepsRestartAvailableAndFailedTerminationCanBeRetried() {
        let updates = ApplicationUpdater()
        var installs = 0
        updates.prepare(version: "0.8.1") { installs += 1 }
        XCTAssertEqual(updates.actionTitle, "Restart to Update")
        updates.deferRestart()
        XCTAssertTrue(updates.prepared?.deferred == true)
        XCTAssertEqual(installs, 0)
        XCTAssertTrue(updates.canPerformAction)
        updates.performAction()
        updates.performAction()
        XCTAssertEqual(installs, 1)
        XCTAssertFalse(updates.canPerformAction)
        updates.terminationCancelled()
        updates.performAction()
        XCTAssertEqual(installs, 2)
    }

    func testSavingBeforeRelaunchRestoresTheSelectedSessionAndLatestUnflushedText() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "fixture.sqlite")
        let legacy = directory.appending(path: "none.json")
        let store = SourceDraftStore(database: LocalDatabase(fileURL: file), legacyFileURL: legacy)
        XCTAssertTrue(store.createSession(customTitle: "Selected session"))
        XCTAssertTrue(store.createDraft(text: "Before editing"))
        store.updateSelectedDraftText("Last words before restart")
        XCTAssertTrue(store.save())
        let restored = SourceDraftStore(database: LocalDatabase(fileURL: file), legacyFileURL: legacy)
        XCTAssertEqual(restored.selectedSessionID, store.selectedSessionID)
        XCTAssertEqual(restored.selectedDraftID, store.selectedDraftID)
        XCTAssertEqual(restored.selectedDraft?.text, "Last words before restart")
    }
}
