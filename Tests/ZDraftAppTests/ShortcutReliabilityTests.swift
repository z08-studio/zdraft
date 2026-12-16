import AppKit
import Foundation
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class ShortcutReliabilityTests: XCTestCase {
    private let production = ApplicationEnvironment(infoDictionary: ["ZDraftBuildChannel": "production"])

    func testDisabledShortcutsSurvivePersistenceAndDoNotMatchKeys() throws {
        var configuration = AppConfiguration.default
        for action in ShortcutAction.allCases { configuration[keyPath: action.keyPath] = .unassigned }
        let restored = try JSONDecoder().decode(AppConfiguration.self, from: JSONEncoder().encode(configuration))
        for action in ShortcutAction.allCases {
            XCTAssertFalse(restored[keyPath: action.keyPath].isAssigned, action.title)
        }
        XCTAssertTrue(ShortcutValidation.issues(in: restored, systemShortcuts: []).isEmpty)
    }

    func testUsageSummaryDefaultsForLegacyConfigAndPreservesSavedChoice() throws {
        let legacy = try JSONDecoder().decode(AppConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.menuBarUsageSummary, .today)
        var configuration = legacy
        configuration.menuBarUsageSummary = .off
        let restored = try JSONDecoder().decode(AppConfiguration.self, from: JSONEncoder().encode(configuration))
        XCTAssertEqual(restored.menuBarUsageSummary, .off)
    }

    func testValidationNamesConflictingActionAndSystemShortcut() {
        var configuration = AppConfiguration.default
        configuration.polishInputShortcut = configuration.translateShortcut
        let duplicateIssues = ShortcutValidation.issues(in: configuration, systemShortcuts: [])
        XCTAssertTrue(duplicateIssues[.polish]?.contains("Translate input") == true)
        configuration.polishInputShortcut = .defaultPolishInputShortcut
        let systemIssues = ShortcutValidation.issues(in: configuration, systemShortcuts: [configuration.polishInputShortcut])
        XCTAssertEqual(systemIssues[.polish], "Used by an enabled system shortcut")
        configuration.polishInputShortcut = .init(keyCode: 49, modifierFlags: KeyboardShortcutConfiguration.shiftModifierFlag)
        XCTAssertEqual(ShortcutValidation.issues(in: configuration, systemShortcuts: [])[.polish], "Include Control, Option, or Command")
        configuration.polishInputShortcut = .unassigned
        XCTAssertNil(ShortcutValidation.issues(in: configuration, systemShortcuts: [])[.polish])
    }

    func testFailedDiskWriteRestoresConfiguration() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appending(path: "config.json")
        let previous = AppConfiguration.default
        try JSONEncoder().encode(previous).write(to: fileURL)
        let store = ConfigStore(fileURL: fileURL, environment: production, writer: { _, _ in
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        })
        var candidate = store.configuration
        candidate.polishInputShortcut = customKey(38)
        XCTAssertFalse(store.saveShortcuts(from: candidate))
        XCTAssertEqual(store.configuration.polishInputShortcut, previous.polishInputShortcut)
        let persisted = try JSONDecoder().decode(AppConfiguration.self, from: Data(contentsOf: fileURL))
        XCTAssertEqual(persisted, previous)
        XCTAssertTrue(store.lastError?.contains("Could not save settings") == true)
    }

    func testStandardWindowAndAppSwitchingKeysCannotBecomeWritingCommands() {
        let command = KeyboardShortcutConfiguration.commandModifierFlag
        let shift = KeyboardShortcutConfiguration.shiftModifierFlag
        let shortcuts = [UInt16(13), 46, 48, 50].map {
            KeyboardShortcutConfiguration(keyCode: $0, modifierFlags: command)
        } + [UInt16(48), 50].map {
            KeyboardShortcutConfiguration(keyCode: $0, modifierFlags: command | shift)
        }
        for shortcut in shortcuts {
            var candidate = AppConfiguration.default
            candidate.polishInputShortcut = shortcut
            XCTAssertEqual(ShortcutValidation.issues(in: candidate, systemShortcuts: [])[.polish],
                           "Reserved for standard editing or an app command")
        }
        XCTAssertTrue(ShortcutValidation.issues(in: .default, systemShortcuts: []).isEmpty)
    }

    func testGeneralSettingsMergeKeepsIndependentlySavedShortcuts() {
        var oldDraft = AppConfiguration.default
        oldDraft.appearanceMode = .dark
        var latest = oldDraft
        latest.polishInputShortcut = .unassigned
        latest.quickSwitcherShortcut = customKey(40)
        latest.toggleToDoShortcut = customKey(2)
        oldDraft.preserveShortcuts(from: latest)
        XCTAssertFalse(oldDraft.polishInputShortcut.isAssigned)
        XCTAssertEqual(oldDraft.quickSwitcherShortcut, customKey(40))
        XCTAssertEqual(oldDraft.toggleToDoShortcut, customKey(2))
    }

    func testNewWorkspaceShortcutDefaultsAvoidPreexistingCustomBindingsOnUpgrade() throws {
        let command = KeyboardShortcutConfiguration.commandModifierFlag
        let data = Data("""
        {"polishInputShortcut":{"keyCode":40,"modifierFlags":\(command)},"translateShortcut":{"keyCode":2,"modifierFlags":\(command)}}
        """.utf8)
        let upgraded = try JSONDecoder().decode(AppConfiguration.self, from: data)
        XCTAssertEqual(upgraded.polishInputShortcut, .init(keyCode: 40, modifierFlags: command))
        XCTAssertEqual(upgraded.translateShortcut, .init(keyCode: 2, modifierFlags: command))
        XCTAssertNotEqual(upgraded.quickSwitcherShortcut, upgraded.polishInputShortcut)
        XCTAssertNotEqual(upgraded.toggleToDoShortcut, upgraded.translateShortcut)
        XCTAssertTrue(ShortcutValidation.issues(in: upgraded, systemShortcuts: []).isEmpty)
    }

    func testFindCannotBeAssignedOrSavedToAnyWritingCommand() {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var writes = 0
        let store = ConfigStore(fileURL: directory.appending(path: "config.json"), environment: production,
            writer: { _, _ in writes += 1 })
        let original = store.configuration
        for action in ShortcutAction.allCases {
            var candidate = original
            candidate[keyPath: action.keyPath] = .init(keyCode: 3,
                modifierFlags: KeyboardShortcutConfiguration.commandModifierFlag)
            XCTAssertEqual(ShortcutValidation.issues(in: candidate, systemShortcuts: [])[action],
                           "Reserved for standard editing or an app command", action.title)
            XCTAssertFalse(store.saveShortcuts(from: candidate), action.title)
            XCTAssertEqual(store.configuration, original)
            XCTAssertNotNil(store.lastError)
            candidate[keyPath: action.keyPath].modifierFlags |= KeyboardShortcutConfiguration.optionModifierFlag
            XCTAssertNil(ShortcutValidation.issues(in: candidate, systemShortcuts: [])[action], action.title)
        }
        XCTAssertEqual(writes, 0)
    }

    func testRecorderFocusDoesNotStartRecordingAndEscapeCancels() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let field = ShortcutRecorderField(frame: NSRect(x: 10, y: 10, width: 180, height: 30))
        field.updateShortcut(displayString: "Control + D", accessibilityValue: "Control + D", isValid: true)
        window.contentView?.addSubview(field)
        var changed = false
        field.onShortcutChange = { _ in changed = true }
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertFalse(field.isRecording)
        field.keyDown(with: try keyEvent(code: 49, characters: " "))
        XCTAssertTrue(field.isRecording)
        field.keyDown(with: try keyEvent(code: 53, characters: "\u{1b}"))
        XCTAssertFalse(field.isRecording)
        XCTAssertFalse(changed)
        XCTAssertEqual(field.stringValue, "Control + D")
    }

    private func keyEvent(code: UInt16, characters: String) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: 0, context: nil, characters: characters,
                                      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private func customKey(_ key: UInt16) -> KeyboardShortcutConfiguration {
        .init(keyCode: key, modifierFlags: KeyboardShortcutConfiguration.controlModifierFlag
              | KeyboardShortcutConfiguration.optionModifierFlag | KeyboardShortcutConfiguration.commandModifierFlag)
    }
}
