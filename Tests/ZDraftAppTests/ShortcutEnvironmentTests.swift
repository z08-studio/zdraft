import Foundation
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class ShortcutEnvironmentTests: XCTestCase {
    private let production = ApplicationEnvironment(infoDictionary: ["ZDraftBuildChannel": "production"])
    private let development = ApplicationEnvironment(infoDictionary: ["ZDraftBuildChannel": "development"])

    func testMissingShortcutFieldsUseTheSameChannelDefaultsAsAFreshInstall() throws {
        for environment in [production, development] {
            try withConfig(Data("{}".utf8)) { url in
                let restored = ConfigStore(fileURL: url, environment: environment)
                let fresh = ConfigStore(fileURL: url.deletingLastPathComponent().appending(path: "fresh.json"), environment: environment)
                for action in ShortcutAction.allCases {
                    XCTAssertEqual(restored.configuration[keyPath: action.keyPath], fresh.configuration[keyPath: action.keyPath], action.title)
                }
                let persisted = try JSONDecoder().decode(AppConfiguration.self, from: Data(contentsOf: url))
                XCTAssertEqual(persisted, restored.configuration)
            }
        }
    }

    func testRetiredToggleIsRemovedWithoutChangingEditorCommands() throws {
        let keys: [[String: Any]] = [
            ["keyCode": 0, "modifierFlags": 262144],
            ["keyCode": 49, "modifierFlags": 393216],
            ["keyCode": 49, "modifierFlags": 655360],
            ["keyCode": 38, "modifierFlags": 786432],
            ["modifierFlags": 0],
        ]
        for environment in [production, development] {
            for retiredKey in keys {
                var expected = AppConfiguration.default
                expected.writingPreferences = "Keep technical terms."
                expected.translateShortcut = .init(keyCode: 38, modifierFlags: 786432)
                expected.polishInputShortcut = .unassigned
                var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(expected)) as? [String: Any])
                object["toggleShortcut"] = retiredKey
                try withConfig(JSONSerialization.data(withJSONObject: object)) { url in
                    let store = ConfigStore(fileURL: url, environment: environment)
                    XCTAssertEqual(store.configuration, expected)
                    XCTAssertNil(store.lastError)
                    let saved = try Data(contentsOf: url)
                    XCTAssertNil((try JSONSerialization.jsonObject(with: saved) as? [String: Any])?["toggleShortcut"])
                    var writes = 0
                    let reloaded = ConfigStore(fileURL: url, environment: environment, writer: { _, _ in writes += 1 })
                    XCTAssertEqual(reloaded.configuration, expected)
                    XCTAssertEqual(writes, 0)
                }
            }
        }
    }

    func testRetiredArchiveShortcutIsRemovedWithoutChangingOtherCommands() throws {
        let retiredKeys: [[String: Any]] = [
            ["keyCode": 13, "modifierFlags": 1048576],
            ["keyCode": 13, "modifierFlags": 1179648],
            ["keyCode": 38, "modifierFlags": 786432],
            ["modifierFlags": 0],
        ]
        for environment in [production, development] {
            for retiredKey in retiredKeys {
                var expected = AppConfiguration.default
                expected.polishInputShortcut = .init(keyCode: 38, modifierFlags: 786432)
                expected.translateShortcut = .unassigned
                expected.writingPreferences = "Keep technical terms."
                var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(expected)) as? [String: Any])
                object["closeDraftShortcut"] = retiredKey
                try withConfig(JSONSerialization.data(withJSONObject: object)) { url in
                    let store = ConfigStore(fileURL: url, environment: environment)
                    XCTAssertEqual(store.configuration, expected)
                    XCTAssertNil(store.lastError)
                    let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
                    XCTAssertNil(saved["closeDraftShortcut"])
                    var writes = 0
                    let reloaded = ConfigStore(fileURL: url, environment: environment, writer: { _, _ in writes += 1 })
                    XCTAssertEqual(reloaded.configuration, expected)
                    XCTAssertEqual(writes, 0)
                }
            }
        }
    }

    func testLegacyResetMigratesWithoutTakingACustomBinding() throws {
        let data = Data(#"{"resetWindowShortcut":{"keyCode":29,"modifierFlags":262144},"polishInputShortcut":{"keyCode":29,"modifierFlags":1572864}}"#.utf8)
        try withConfig(data) { url in
            let store = ConfigStore(fileURL: url)
            XCTAssertEqual(store.configuration.resetWindowShortcut, .unassigned)
            XCTAssertEqual(store.configuration.polishInputShortcut, .defaultResetWindowShortcut)
        }
    }

    func testLegacyCustomCommandsReleaseStandardWindowKeys() throws {
        for keyCode in [13, 46, 48, 50] {
            let data = Data("{\"polishInputShortcut\":{\"keyCode\":\(keyCode),\"modifierFlags\":1048576}}".utf8)
            try withConfig(data) { url in
                let store = ConfigStore(fileURL: url)
                XCTAssertEqual(store.configuration.polishInputShortcut, .unassigned)
                XCTAssertEqual(ConfigStore(fileURL: url).configuration, store.configuration)
            }
        }
    }

    func testCurrentDefaultsAreNotRewritten() throws {
        for environment in [production, development] {
            let original = AppConfiguration.default
            let bytes = try JSONEncoder().encode(original)
            try withConfig(bytes) { url in
                let store = ConfigStore(fileURL: url, environment: environment)
                XCTAssertEqual(store.configuration, original)
                XCTAssertEqual(try Data(contentsOf: url), bytes)
            }
        }
    }

    func testFindMigrationPreservesOtherBindingsAndOnlyRewritesOnce() throws {
        for environment in [production, development] {
            for action in ShortcutAction.allCases {
                var original = AppConfiguration.default
                original.newDraftShortcut = .unassigned
                original.polishInputShortcut = .defaultNewDraftShortcut
                original.translateShortcut = .unassigned
                original.writingPreferences = "Keep technical terms."
                original.appearanceMode = .dark
                original[keyPath: action.keyPath] = .init(keyCode: 3,
                    modifierFlags: KeyboardShortcutConfiguration.commandModifierFlag)
                var expected = original
                expected[keyPath: action.keyPath] = .unassigned
                try withConfig(JSONEncoder().encode(original)) { url in
                    let store = ConfigStore(fileURL: url, environment: environment)
                    XCTAssertEqual(store.configuration, expected, action.title)
                    XCTAssertNil(store.lastError)
                    let saved = try JSONDecoder().decode(AppConfiguration.self, from: Data(contentsOf: url))
                    XCTAssertEqual(saved, expected, action.title)
                    var writes = 0
                    let reloaded = ConfigStore(fileURL: url, environment: environment,
                        writer: { _, _ in writes += 1 })
                    XCTAssertEqual(reloaded.configuration, expected)
                    XCTAssertEqual(writes, 0)
                }
            }
        }
    }

    func testFindMigrationWriteFailureKeepsOriginalFileAndReleasesFindInMemory() throws {
        var original = AppConfiguration.default
        original.newDraftShortcut = .init(keyCode: 3,
            modifierFlags: KeyboardShortcutConfiguration.commandModifierFlag)
        let data = try JSONEncoder().encode(original)
        try withConfig(data) { url in
            let store = ConfigStore(fileURL: url, environment: development, writer: { _, _ in
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
            })
            XCTAssertEqual(store.configuration.newDraftShortcut, .unassigned)
            XCTAssertNotNil(store.lastError)
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
    }

    func testBothChannelsPreserveCustomAndDisabledShortcuts() throws {
        var custom = AppConfiguration.default
        custom.translateShortcut = .init(keyCode: 38, modifierFlags: KeyboardShortcutConfiguration.controlModifierFlag | KeyboardShortcutConfiguration.optionModifierFlag)
        custom.resetWindowShortcut = .init(keyCode: 29, modifierFlags: KeyboardShortcutConfiguration.commandModifierFlag | KeyboardShortcutConfiguration.optionModifierFlag)
        var disabled = custom
        for action in ShortcutAction.allCases { disabled[keyPath: action.keyPath] = .unassigned }
        for original in [custom, disabled] {
            for environment in [production, development] {
                try withConfig(JSONEncoder().encode(original)) { url in
                    XCTAssertEqual(ConfigStore(fileURL: url, environment: environment).configuration, original)
                }
            }
        }
    }

    func testMissingEnvironmentKeysDoNotNormalizeAwayCustomEditorBindings() throws {
        let data = Data(#"{"translateShortcut":{"keyCode":2,"modifierFlags":1835008},"polishInputShortcut":{"keyCode":29,"modifierFlags":262144}}"#.utf8)
        try withConfig(data) { url in
            let store = ConfigStore(fileURL: url, environment: development)
            XCTAssertEqual(store.configuration.resetWindowShortcut, development.defaultResetWindowShortcut)
            XCTAssertEqual(store.configuration.translateShortcut, .init(keyCode: 2, modifierFlags: 1835008))
            XCTAssertEqual(store.configuration.polishInputShortcut, .init(keyCode: 29, modifierFlags: 262144))
        }
    }

    func testMissingDefaultsDoNotTakeCustomKeysInEitherChannel() throws {
        for environment in [production, development] {
            var original = AppConfiguration.default
            original.translateShortcut = .init(keyCode: 49, modifierFlags: 655360)
            original.polishInputShortcut = .defaultResetWindowShortcut
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
            object.removeValue(forKey: "resetWindowShortcut")
            try withConfig(JSONSerialization.data(withJSONObject: object)) { url in
                let store = ConfigStore(fileURL: url, environment: environment)
                XCTAssertEqual(store.configuration.resetWindowShortcut, .unassigned)
                XCTAssertEqual(store.configuration.translateShortcut, original.translateShortcut)
                XCTAssertEqual(store.configuration.polishInputShortcut, original.polishInputShortcut)
            }
        }
    }

    func testRetiredCaptureShortcutIsRemovedWithoutChangingOtherPreferences() throws {
        for environment in [production, development] {
            var original = AppConfiguration.default
            original.writingPreferences = "Keep technical terms."
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
            object["captureWindowContextShortcut"] = ["keyCode": 8, "modifierFlags": 1310720]
            try withConfig(JSONSerialization.data(withJSONObject: object)) { url in
                let store = ConfigStore(fileURL: url, environment: environment)
                XCTAssertEqual(store.configuration, original)
                let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
                XCTAssertNil(saved["captureWindowContextShortcut"])
                var writes = 0
                _ = ConfigStore(fileURL: url, environment: environment, writer: { _, _ in writes += 1 })
                XCTAssertEqual(writes, 0)
            }
        }
    }

    func testMigrationWriteFailureKeepsTheOriginalFileAndReportsTheError() throws {
        let data = Data(#"{"toggleShortcut":{"keyCode":0,"modifierFlags":262144}}"#.utf8)
        try withConfig(data) { url in
            let store = ConfigStore(fileURL: url, environment: development, writer: { _, _ in
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
            })
            XCTAssertNotNil(store.lastError)
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
    }

    private func withConfig(_ data: Data, body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "config.json")
        try data.write(to: url)
        try body(url)
    }
}
