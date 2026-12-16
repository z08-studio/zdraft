import AppKit
import XCTest
import ZDraftCore
@testable import ZDraft

@MainActor
final class ContentZoomTests: XCTestCase {
    func testLegacyAndMalformedPreferencesUseBoundedDefaults() throws {
        for json in ["{}", #"{"editorZoomPercentage":"invalid"}"#] {
            let decoded = try JSONDecoder().decode(AppConfiguration.self, from: Data(json.utf8))
            XCTAssertEqual(decoded.editorZoomPercentage, 100)
        }
        for (value, expected) in [(-100, 80), (150, 150), (10_000, 200)] {
            let decoded = try JSONDecoder().decode(AppConfiguration.self,
                from: Data("{\"editorZoomPercentage\":\(value)}".utf8))
            XCTAssertEqual(decoded.editorZoomPercentage, expected)
        }
    }

    func testNativeMenuKeysPersistZoomAndRespectWindowScopeAndLimits() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "config.json")
        let store = ConfigStore(fileURL: url)
        var allowed = true
        let actions = ContentZoomMenuActions(configStore: store, canZoom: { allowed })
        let menu = actions.makeMenu()
        func press(_ character: String, code: UInt16, flags: NSEvent.ModifierFlags = .command) throws {
            menu.update()
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: character, charactersIgnoringModifiers: character,
                isARepeat: false, keyCode: code))
            XCTAssertTrue(menu.performKeyEquivalent(with: event), "Key: \(character), flags: \(flags)")
        }
        try press("=", code: 24)
        XCTAssertEqual(store.configuration.editorZoomPercentage, 110)
        try press("+", code: 24, flags: [.command, .shift])
        XCTAssertEqual(store.configuration.editorZoomPercentage, 120)
        try press("+", code: 69, flags: [.command, .numericPad])
        XCTAssertEqual(store.configuration.editorZoomPercentage, 130)
        try press("-", code: 27)
        XCTAssertEqual(store.configuration.editorZoomPercentage, 120)
        XCTAssertEqual(ConfigStore(fileURL: url).configuration.editorZoomPercentage, 120)
        try press("0", code: 29)
        XCTAssertEqual(store.configuration.editorZoomPercentage, 100)
        for _ in 0..<20 { actions.zoomIn() }
        XCTAssertEqual(store.configuration.editorZoomPercentage, 200)
        XCTAssertFalse(actions.validateMenuItem(menu.items[0]))
        for _ in 0..<20 { actions.zoomOut() }
        XCTAssertEqual(store.configuration.editorZoomPercentage, 80)
        XCTAssertFalse(actions.validateMenuItem(menu.items[2]))
        allowed = false
        actions.zoomIn()
        actions.resetZoom()
        XCTAssertEqual(store.configuration.editorZoomPercentage, 80)
        XCTAssertTrue(menu.items.filter { !$0.isSeparatorItem }.allSatisfy { !actions.validateMenuItem($0) })
    }

    func testSaveFailureRestoresPreviousZoom() {
        let store = ConfigStore(fileURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString),
            writer: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        let actions = ContentZoomMenuActions(configStore: store, canZoom: { true })
        actions.zoomIn()
        XCTAssertEqual(store.configuration.editorZoomPercentage, 100)
        XCTAssertNotNil(store.lastError)
    }

    func testZoomKeysAreReservedAndOldBindingsMigrateOnlyOnce() throws {
        for keyCode: UInt16 in [24, 27, 29, 69, 78, 81, 82] {
            XCTAssertTrue(KeyboardShortcutConfiguration(keyCode: keyCode,
                modifierFlags: KeyboardShortcutConfiguration.commandModifierFlag).isReservedApplicationShortcut)
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "config.json")
        var original = AppConfiguration.default
        original.resetWindowShortcut = .init(keyCode: 29, modifierFlags: KeyboardShortcutConfiguration.commandModifierFlag)
        original.newDraftShortcut = .init(keyCode: 24, modifierFlags: KeyboardShortcutConfiguration.commandModifierFlag)
        original.writingPreferences = "Keep technical terms."
        try JSONEncoder().encode(original).write(to: url)
        let store = ConfigStore(fileURL: url)
        XCTAssertEqual(store.configuration.resetWindowShortcut, .defaultResetWindowShortcut)
        XCTAssertEqual(store.configuration.resetWindowShortcut.displayString, "⌥⌘0")
        XCTAssertEqual(store.configuration.newDraftShortcut, .unassigned)
        XCTAssertEqual(store.configuration.writingPreferences, original.writingPreferences)
        var writes = 0
        let reloaded = ConfigStore(fileURL: url, writer: { _, _ in writes += 1 })
        XCTAssertEqual(reloaded.configuration, store.configuration)
        XCTAssertEqual(writes, 0)
    }

    func testZoomDefersTypographyUntilInputCompositionCommits() throws {
        let appearance = ZDraftAppearance.shared
        let previous = AppConfiguration(appearanceMode: appearance.mode,
            editorZoomPercentage: appearance.editorZoomPercentage)
        defer { appearance.apply(previous) }
        appearance.apply(AppConfiguration(editorZoomPercentage: 100))
        let sections = DraftDocumentSections()
        sections.applyTheme()
        let source = sections.sourceEditor
        let initialSize = try XCTUnwrap(source.font).pointSize
        source.setMarkedText("composing", selectedRange: NSRange(location: 9, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        appearance.apply(AppConfiguration(editorZoomPercentage: 200))
        sections.applyTheme()
        XCTAssertTrue(source.hasMarkedText())
        XCTAssertEqual(source.font?.pointSize, initialSize)
        source.insertText("composed", replacementRange: source.markedRange())
        XCTAssertFalse(source.hasMarkedText())
        XCTAssertEqual(source.string, "composed")
        XCTAssertEqual(source.font?.pointSize, initialSize * 2)
        XCTAssertEqual((source.typingAttributes[.font] as? NSFont)?.pointSize, initialSize * 2)
    }
}
