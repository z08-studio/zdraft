import Foundation
import XCTest
import ZDraftCore

final class IdentityMigrationTests: XCTestCase {
    func testCanonicalIdentitiesAndLegacySourcesKeepChannelsSeparate() {
        let production = environment(.production)
        let development = environment(.development)

        XCTAssertEqual(production.bundleIdentifier, "com.bearwang.zdraft.app")
        XCTAssertEqual(production.applicationSupportDirectoryName, "zdraft")
        XCTAssertEqual(production.legacyApplicationSupportDirectoryNames, ["DraftBuffer", "Little Swan"])
        XCTAssertEqual(production.legacyBundleIdentifiers, [
            "com.bearwang.draftbuffer.app", "com.bearwang.draftbuffer",
            "com.bearwang.littleswan.app", "com.bearwang.littleswan",
        ])
        XCTAssertEqual(development.bundleIdentifier, "com.bearwang.zdraft.dev")
        XCTAssertEqual(development.applicationSupportDirectoryName, "zdraft Dev")
        XCTAssertEqual(development.legacyApplicationSupportDirectoryNames, ["DraftBuffer Dev", "Little Swan Dev"])
        XCTAssertEqual(development.legacyBundleIdentifiers, [
            "com.bearwang.draftbuffer.dev", "com.bearwang.littleswan.dev",
        ])
        XCTAssertTrue(Set(production.legacyBundleIdentifiers).isDisjoint(with: development.legacyBundleIdentifiers))
        XCTAssertEqual(development.settingsWindowAutosaveName, "com.bearwang.zdraft.dev.SettingsWindow")
        XCTAssertEqual(production.statusItemAutosaveName, "com.bearwang.zdraft.app.StatusItem.v1")
    }

    func testBundleRecognitionRequiresAnExactKnownIdentity() {
        for prefix in ["com.bearwang.zdraft", "com.bearwang.draftbuffer", "com.bearwang.littleswan"] {
            for suffix in ["", ".app", ".dev"] {
                XCTAssertTrue(ApplicationEnvironment.isZDraftBundleIdentifier(prefix + suffix))
            }
            for suffix in ["other", ".app.other", ".development", ".helper"] {
                XCTAssertFalse(ApplicationEnvironment.isZDraftBundleIdentifier(prefix + suffix))
            }
        }
        XCTAssertFalse(ApplicationEnvironment.isZDraftBundleIdentifier(nil))
        XCTAssertFalse(ApplicationEnvironment.isZDraftBundleIdentifier("com.example.editor"))
    }

    func testBothPreviousNamesMoveTheWholeWorkspaceForEachChannel() throws {
        for channel in [ApplicationEnvironment.BuildChannel.production, .development] {
            let environment = environment(channel)
            for previousName in environment.legacyApplicationSupportDirectoryNames {
                let root = try temporaryDirectory()
                defer { try? FileManager.default.removeItem(at: root) }
                let source = try workspace(named: previousName, under: root, marker: previousName)
                let inodeBefore = try FileManager.default.attributesOfItem(atPath: source.path)[.systemFileNumber] as? NSNumber

                XCTAssertTrue(try migrate(environment, under: root))

                let destination = root.appending(path: environment.applicationSupportDirectoryName)
                XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
                XCTAssertEqual(try marker(at: destination), previousName)
                for filename in ["Models/model.gguf", "local-data.sqlite", "local-data.sqlite-wal", "local-data.sqlite-shm"] {
                    XCTAssertEqual(try String(contentsOf: destination.appending(path: filename), encoding: .utf8), filename)
                }
                XCTAssertEqual(
                    try FileManager.default.attributesOfItem(atPath: destination.path)[.systemFileNumber] as? NSNumber,
                    inodeBefore
                )
                XCTAssertFalse(try migrate(environment, under: root))
            }
        }
    }

    func testAnExistingCurrentWorkspaceWinsWithoutChangingEitherLegacyDirectory() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let environment = environment(.production)
        let current = try workspace(named: "zdraft", under: root, marker: "current")
        let previous = try workspace(named: "DraftBuffer", under: root, marker: "previous")
        let oldest = try workspace(named: "Little Swan", under: root, marker: "oldest")

        XCTAssertFalse(try migrate(environment, under: root))

        XCTAssertEqual(try marker(at: current), "current")
        XCTAssertEqual(try marker(at: previous), "previous")
        XCTAssertEqual(try marker(at: oldest), "oldest")
    }

    func testLatestPreviousWorkspaceTakesPrecedenceAndOlderDataSurvivesRepeatLaunch() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let environment = environment(.development)
        let previous = try workspace(named: "DraftBuffer Dev", under: root, marker: "previous")
        let oldest = try workspace(named: "Little Swan Dev", under: root, marker: "oldest")

        XCTAssertTrue(try migrate(environment, under: root))
        XCTAssertFalse(try migrate(environment, under: root))

        XCTAssertFalse(FileManager.default.fileExists(atPath: previous.path))
        XCTAssertEqual(try marker(at: root.appending(path: "zdraft Dev")), "previous")
        XCTAssertEqual(try marker(at: oldest), "oldest")
    }

    func testMigrationNeverSelectsDataFromTheOtherBuildChannel() throws {
        for channel in [ApplicationEnvironment.BuildChannel.production, .development] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let environment = environment(channel)
            let other = self.environment(channel == .production ? .development : .production)
            for name in other.legacyApplicationSupportDirectoryNames {
                try workspace(named: name, under: root, marker: name)
            }

            XCTAssertFalse(try migrate(environment, under: root))
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: environment.applicationSupportDirectoryName).path))
            for name in other.legacyApplicationSupportDirectoryNames {
                XCTAssertEqual(try marker(at: root.appending(path: name)), name)
            }
        }
    }

    func testNoPreviousDataDoesNotCreateAnEmptyCurrentDirectory() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertFalse(try migrate(environment(.production), under: root))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        XCTAssertFalse(try migrate(environment(.production), under: root.appending(path: "missing-parent")))
    }

    func testRunningPreviousAppPreventsMovingItsWorkspace() throws {
        for channel in [ApplicationEnvironment.BuildChannel.production, .development] {
            let environment = environment(channel)
            for runningIdentifier in environment.legacyBundleIdentifiers {
                let root = try temporaryDirectory()
                defer { try? FileManager.default.removeItem(at: root) }
                let source = try workspace(named: environment.legacyApplicationSupportDirectoryName, under: root, marker: "previous")

                XCTAssertThrowsError(try migrate(environment, under: root, runningBundleIdentifiers: [runningIdentifier])) { error in
                    XCTAssertEqual(error as? ApplicationSupportMigrationError, .legacyApplicationRunning)
                }
                XCTAssertEqual(try marker(at: source), "previous")
                XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: environment.applicationSupportDirectoryName).path))
            }
        }
    }

    func testExistingCurrentDataDoesNotBlockWhenPreviousAppIsRunning() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let environment = environment(.development)
        let current = try workspace(named: "zdraft Dev", under: root, marker: "current")
        let previous = try workspace(named: "DraftBuffer Dev", under: root, marker: "previous")

        XCTAssertFalse(try migrate(environment, under: root, runningBundleIdentifiers: ["com.bearwang.draftbuffer.dev"]))
        XCTAssertEqual(try marker(at: current), "current")
        XCTAssertEqual(try marker(at: previous), "previous")
    }

    func testRunningPreviousAppDoesNotBlockWhenThereIsNoDataToMigrate() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertFalse(try migrate(environment(.production), under: root, runningBundleIdentifiers: ["com.bearwang.draftbuffer.app"]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testOtherChannelAndUnrelatedRunningAppsDoNotBlockMigration() throws {
        for channel in [ApplicationEnvironment.BuildChannel.production, .development] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let environment = environment(channel)
            let other = self.environment(channel == .production ? .development : .production)
            try workspace(named: environment.legacyApplicationSupportDirectoryName, under: root, marker: "previous")
            let running = Set(other.legacyBundleIdentifiers + ["com.example.editor", "com.bearwang.draftbuffer.helper"])

            XCTAssertTrue(try migrate(environment, under: root, runningBundleIdentifiers: running))
            XCTAssertEqual(try marker(at: root.appending(path: environment.applicationSupportDirectoryName)), "previous")
        }
    }

    func testSourceSymlinksAreRefusedWithoutFallingBackToOlderData() throws {
        for destinationExists in [true, false] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let target = root.appending(path: "external")
            if destinationExists {
                try workspace(named: "external", under: root, marker: "external")
            }
            try workspace(named: "Little Swan", under: root, marker: "oldest")
            let source = root.appending(path: "DraftBuffer")
            try FileManager.default.createSymbolicLink(at: source, withDestinationURL: target)

            XCTAssertThrowsError(try migrate(environment(.production), under: root)) { error in
                XCTAssertEqual(error as? ApplicationSupportMigrationError, .unsafeDirectory(source.path))
            }
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: source.path), target.path)
            XCTAssertEqual(try marker(at: root.appending(path: "Little Swan")), "oldest")
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "zdraft").path))
        }
    }

    func testDestinationSymlinksAreRefusedWithoutMovingThePreviousWorkspace() throws {
        for destinationExists in [true, false] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let source = try workspace(named: "DraftBuffer", under: root, marker: "previous")
            let target = root.appending(path: "external")
            if destinationExists {
                try workspace(named: "external", under: root, marker: "external")
            }
            let current = root.appending(path: "zdraft")
            try FileManager.default.createSymbolicLink(at: current, withDestinationURL: target)

            XCTAssertThrowsError(try migrate(environment(.production), under: root)) { error in
                XCTAssertEqual(error as? ApplicationSupportMigrationError, .unsafeDirectory(current.path))
            }
            XCTAssertEqual(try marker(at: source), "previous")
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: current.path), target.path)
        }
    }

    func testNonDirectoryPathsStopMigrationWithoutOverwritingData() throws {
        for blockingName in ["DraftBuffer", "zdraft"] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let blocker = root.appending(path: blockingName)
            try Data("existing file".utf8).write(to: blocker)
            try workspace(named: "Little Swan", under: root, marker: "oldest")

            XCTAssertThrowsError(try migrate(environment(.production), under: root)) { error in
                XCTAssertEqual(error as? ApplicationSupportMigrationError, .unsafeDirectory(blocker.path))
            }
            XCTAssertEqual(try String(contentsOf: blocker, encoding: .utf8), "existing file")
            XCTAssertEqual(try marker(at: root.appending(path: "Little Swan")), "oldest")
        }
    }

    private func environment(_ channel: ApplicationEnvironment.BuildChannel) -> ApplicationEnvironment {
        ApplicationEnvironment(infoDictionary: ["ZDraftBuildChannel": channel.rawValue])
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "zdraft-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @discardableResult
    private func workspace(named name: String, under root: URL, marker: String) throws -> URL {
        let directory = root.appending(path: name)
        try FileManager.default.createDirectory(at: directory.appending(path: "Models"), withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: directory.appending(path: "config.json"))
        for filename in ["Models/model.gguf", "local-data.sqlite", "local-data.sqlite-wal", "local-data.sqlite-shm"] {
            try Data(filename.utf8).write(to: directory.appending(path: filename))
        }
        return directory
    }

    private func marker(at directory: URL) throws -> String {
        try String(contentsOf: directory.appending(path: "config.json"), encoding: .utf8)
    }

    private func migrate(
        _ environment: ApplicationEnvironment,
        under root: URL,
        runningBundleIdentifiers: Set<String> = []
    ) throws -> Bool {
        try ApplicationSupportMigrator.migrateLegacyDirectoryIfNeeded(
            environment: environment,
            applicationSupportRootURL: root,
            runningBundleIdentifiers: runningBundleIdentifiers
        )
    }
}
