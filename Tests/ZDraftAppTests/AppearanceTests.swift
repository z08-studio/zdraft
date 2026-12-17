import AppKit
import Combine
import ZDraftCore
import SwiftUI
import XCTest
@testable import ZDraft

@MainActor
final class AppearanceTests: XCTestCase {
    func testAppearanceModeDefaultsToSystemAndRoundTripsWithoutAThemeSetting() throws {
        let configuration = try JSONDecoder().decode(AppConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(configuration.appearanceMode, .system)

        for mode in AppAppearanceMode.allCases {
            let data = try JSONEncoder().encode(AppConfiguration(appearanceMode: mode))
            let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNil(saved["colorTheme"])
            XCTAssertEqual(try JSONDecoder().decode(AppConfiguration.self, from: data).appearanceMode, mode)
        }
    }

    func testPanelsDefaultToGlassAndPersistIndependentlyOfAppearance() throws {
        let oldData = Data(#"{"appearanceMode":"dark","editorZoomPercentage":120}"#.utf8)
        var config = try JSONDecoder().decode(AppConfiguration.self, from: oldData)
        XCTAssertTrue(config.translucentPanels)
        config.translucentPanels = false
        let saved = try JSONDecoder().decode(AppConfiguration.self, from: JSONEncoder().encode(config))
        XCTAssertFalse(saved.translucentPanels)
        XCTAssertEqual(saved.appearanceMode, .dark)
        XCTAssertEqual(saved.editorZoomPercentage, 120)
    }

    func testFailedAppearanceSaveNeverPublishesTheUnsavedMode() {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "config.json")
        let store = ConfigStore(fileURL: url, writer: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        var observed: [AppAppearanceMode] = []
        let subscription = store.$configuration.map(\.appearanceMode).removeDuplicates().sink { observed.append($0) }
        defer { subscription.cancel() }

        var next = store.configuration
        next.appearanceMode = .dark
        XCTAssertFalse(store.save(next))
        XCTAssertEqual(store.configuration.appearanceMode, .system)
        XCTAssertEqual(observed, [.system])
        XCTAssertNotNil(store.lastError)
    }

    func testConfigStoreRetiresSavedThemesAndPreservesOtherPreferences() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "theme-migration-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "config.json")
        let expected = AppConfiguration(appearanceMode: .dark, editorZoomPercentage: 140,
            writingPreferences: "Keep technical terms", sessionSidebarWidth: 246, resetWindowShortcut: .unassigned)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(expected)) as? [String: Any])
        let retiredValues: [Any] = ["ink", "aurora", "blueprint", "ember", "lagoon", "moss", "orchid", "unknown", NSNull(), 42]

        for value in retiredValues {
            legacy["colorTheme"] = value
            try JSONSerialization.data(withJSONObject: legacy).write(to: url)

            let store = ConfigStore(fileURL: url)
            XCTAssertNil(store.lastError)
            XCTAssertEqual(store.configuration, expected)
            let data = try Data(contentsOf: url)
            let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNil(saved["colorTheme"])
            XCTAssertEqual(try JSONDecoder().decode(AppConfiguration.self, from: data), expected)
            _ = ConfigStore(fileURL: url, writer: { _, _ in XCTFail("A migrated theme should only be removed once") })
        }
    }

    func testSessionSidebarWidthDefaultsClampsAndPersists() throws {
        let legacy = try JSONDecoder().decode(AppConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(
            legacy.sessionSidebarWidth,
            AppConfiguration.defaultSessionSidebarWidth
        )
        XCTAssertFalse(legacy.isSessionSidebarCollapsed)

        let expected = AppConfiguration(sessionSidebarWidth: 244, isSessionSidebarCollapsed: true)
        let decoded = try JSONDecoder().decode(
            AppConfiguration.self,
            from: JSONEncoder().encode(expected)
        )
        XCTAssertEqual(decoded.sessionSidebarWidth, 244)
        XCTAssertTrue(decoded.isSessionSidebarCollapsed)
        XCTAssertEqual(
            AppConfiguration(sessionSidebarWidth: 0).sessionSidebarWidth,
            AppConfiguration.minimumSessionSidebarWidth
        )
        XCTAssertEqual(
            AppConfiguration(sessionSidebarWidth: 10_000).sessionSidebarWidth,
            AppConfiguration.maximumSessionSidebarWidth
        )
    }

    func testConfigurationIgnoresRetiredAlwaysOnTopPreference() throws {
        for previousValue in [false, true] {
            let data = Data(
                #"{"keepMainWindowOnTop":\#(previousValue),"writingPreferences":"Keep this preference"}"#.utf8
            )
            let decoded = try JSONDecoder().decode(AppConfiguration.self, from: data)
            XCTAssertEqual(decoded, AppConfiguration(writingPreferences: "Keep this preference"))

            let saved = try XCTUnwrap(
                JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any]
            )
            XCTAssertNil(saved["keepMainWindowOnTop"])
        }
    }

    func testConfigurationIgnoresRetiredDisplayPreferencesWithoutLosingOtherSettings() throws {
        let expected = AppConfiguration(
            appearanceMode: .dark,
            writingPreferences: "Keep this preference",
            sessionSidebarWidth: 246,
            resetWindowShortcut: .init(
                keyCode: 15,
                modifierFlags: KeyboardShortcutConfiguration.controlModifierFlag
                    | KeyboardShortcutConfiguration.optionModifierFlag
            ),
            polishInputShortcut: .unassigned
        )
        let original = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(expected)) as? [String: Any]
        )
        let retiredValues: [Any] = [
            ["mode": "mouse"],
            ["mode": "lastUsed"],
            ["mode": "specified", "displayID": "retired-display", "displayName": "External display"],
            ["mode": 17, "displayID": false],
            "malformed preference",
            NSNull(),
        ]

        for value in retiredValues {
            var legacy = original
            legacy["panelDisplayPreference"] = value
            let decoded = try JSONDecoder().decode(
                AppConfiguration.self,
                from: JSONSerialization.data(withJSONObject: legacy)
            )
            XCTAssertEqual(decoded, expected)

            let saved = try XCTUnwrap(
                JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any]
            )
            XCTAssertNil(saved["panelDisplayPreference"])
        }
    }

    func testConfigStoreRemovesRetiredDisplayPreferenceOnceWithoutChangingOtherSettings() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "display-preference-migration-tests-\(UUID())")
        let fileURL = directory.appending(path: "config.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let environment = ApplicationEnvironment(infoDictionary: ["ZDraftBuildChannel": "production"])
        let expected = AppConfiguration(
            appearanceMode: .dark,
            writingPreferences: "Keep this preference",
            sessionSidebarWidth: 246,
            resetWindowShortcut: .init(
                keyCode: 15,
                modifierFlags: KeyboardShortcutConfiguration.controlModifierFlag
                    | KeyboardShortcutConfiguration.optionModifierFlag
            ),
            polishInputShortcut: .unassigned
        )
        let original = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(expected)) as? [String: Any]
        )

        for value in [["mode": "specified", "displayID": "retired-display"], "malformed", NSNull()] as [Any] {
            var legacy = original
            legacy["panelDisplayPreference"] = value
            try JSONSerialization.data(withJSONObject: legacy).write(to: fileURL)

            let store = ConfigStore(fileURL: fileURL, environment: environment)
            let savedData = try Data(contentsOf: fileURL)
            let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: savedData) as? [String: Any])
            XCTAssertNil(store.lastError)
            XCTAssertEqual(store.configuration, expected)
            XCTAssertEqual(try JSONDecoder().decode(AppConfiguration.self, from: savedData), expected)
            XCTAssertNil(saved["panelDisplayPreference"])

            var repeatedWrites = 0
            _ = ConfigStore(fileURL: fileURL, environment: environment, writer: { _, _ in
                repeatedWrites += 1
            })
            XCTAssertEqual(repeatedWrites, 0)
        }
    }

    func testRetiredDisplayPreferenceMigrationFailurePreservesSettingsAndOriginalFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "display-preference-migration-failure-tests-\(UUID())")
        let fileURL = directory.appending(path: "config.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let environment = ApplicationEnvironment(infoDictionary: ["ZDraftBuildChannel": "production"])
        let expected = AppConfiguration(writingPreferences: "Keep this preference", polishInputShortcut: .unassigned)
        var legacy = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(expected)) as? [String: Any]
        )
        legacy["panelDisplayPreference"] = ["mode": "specified", "displayID": "retired-display"]
        let originalData = try JSONSerialization.data(withJSONObject: legacy)
        try originalData.write(to: fileURL)

        let store = ConfigStore(fileURL: fileURL, environment: environment, writer: { _, _ in
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        })

        XCTAssertEqual(store.configuration, expected)
        XCTAssertTrue(store.lastError?.contains("Could not save settings") == true)
        XCTAssertEqual(try Data(contentsOf: fileURL), originalData)
    }

    func testEditorPersistsAdjustedSessionSidebarWidth() throws {
        let fixture = try AppearanceFixture(mode: .light)
        fixture.editor.persistSessionSidebarWidth(246)

        let persisted = try JSONDecoder().decode(
            AppConfiguration.self,
            from: Data(contentsOf: fixture.directory.appending(path: "config.json"))
        )
        XCTAssertEqual(fixture.config.configuration.sessionSidebarWidth, 246)
        XCTAssertEqual(persisted.sessionSidebarWidth, 246)
    }

    func testUnknownAppearanceValuesDoNotDiscardOtherSettings() throws {
        let data = Data(
            #"{"appearanceMode":"future","colorTheme":"future","translationTargetLanguage":"future","writingPreferences":"Keep this"}"#.utf8
        )
        let configuration = try JSONDecoder().decode(AppConfiguration.self, from: data)

        XCTAssertEqual(configuration.appearanceMode, .system)
        XCTAssertEqual(configuration.translationTargetLanguage, .english)
        XCTAssertEqual(configuration.writingPreferences, "Keep this")
    }

    func testConfigStoreRemovesLegacyCommonPhrasesOnLoad() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "config-migration-tests-\(UUID())")
        let fileURL = directory.appending(path: "config.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(
            #"{"writingPreferences":"Keep this","commonPhrases":{"phrases":["Thanks!"]}}"#.utf8
        ).write(to: fileURL)

        let store = ConfigStore(fileURL: fileURL)
        let persistedObject = try JSONSerialization.jsonObject(
            with: Data(contentsOf: fileURL)
        ) as? [String: Any]

        XCTAssertEqual(store.configuration.writingPreferences, "Keep this")
        XCTAssertNil(store.lastError)
        XCTAssertNil(persistedObject?["commonPhrases"])
    }

    func testConfigStoreMigratesPointBasedWindowDefaultOnLoad() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "window-size-migration-tests-\(UUID())")
        let fileURL = directory.appending(path: "config.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(
            #"{"panelSizePreference":{"width":960,"height":560}}"#.utf8
        ).write(to: fileURL)

        let store = ConfigStore(fileURL: fileURL)
        let persistedObject = try JSONSerialization.jsonObject(
            with: Data(contentsOf: fileURL)
        ) as? [String: Any]
        let persistedSize = persistedObject?["panelSizePreference"] as? [String: Any]

        XCTAssertEqual(store.configuration.panelSizePreference, PanelPresentation.defaultSizePreference)
        XCTAssertNil(store.lastError)
        XCTAssertEqual(
            persistedSize?["widthPercentage"] as? Int,
            PanelPresentation.defaultWidthPercentage
        )
        XCTAssertEqual(
            persistedSize?["heightPercentage"] as? Int,
            PanelPresentation.defaultHeightPercentage
        )
        XCTAssertNil(persistedSize?["width"])
        XCTAssertNil(persistedSize?["height"])
    }

    func testConfigStoreMigratesLegacyTranslateShortcutOnLoad() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "shortcut-migration-tests-\(UUID())")
        let fileURL = directory.appending(path: "config.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(
            #"{"writingPreferences":"Keep this","translateShortcut":{"keyCode":17,"modifierFlags":262144}}"#.utf8
        ).write(to: fileURL)

        let store = ConfigStore(fileURL: fileURL)
        let persistedObject = try JSONSerialization.jsonObject(
            with: Data(contentsOf: fileURL)
        ) as? [String: Any]
        let persistedShortcut = persistedObject?["translateShortcut"] as? [String: Any]

        XCTAssertEqual(store.configuration.writingPreferences, "Keep this")
        XCTAssertEqual(store.configuration.translateShortcut, .defaultTranslateShortcut)
        XCTAssertEqual(store.configuration.translateShortcut.displayString, "⌘T")
        XCTAssertNil(store.lastError)
        XCTAssertEqual(
            persistedShortcut?["modifierFlags"] as? UInt,
            KeyboardShortcutConfiguration.commandModifierFlag
        )
    }

    func testConfigStoreMigratesLegacyPolishShortcutsOnLoad() throws {
        let legacyModifierFlags: [UInt] = [
            KeyboardShortcutConfiguration.controlModifierFlag,
            KeyboardShortcutConfiguration.commandModifierFlag
                | KeyboardShortcutConfiguration.shiftModifierFlag,
        ]

        for modifierFlags in legacyModifierFlags {
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "polish-shortcut-migration-tests-\(UUID())")
            let fileURL = directory.appending(path: "config.json")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            try Data(
                #"{"writingPreferences":"Keep this","polishInputShortcut":{"keyCode":35,"modifierFlags":\#(modifierFlags)}}"#.utf8
            ).write(to: fileURL)

            let store = ConfigStore(fileURL: fileURL)
            let persistedObject = try JSONSerialization.jsonObject(
                with: Data(contentsOf: fileURL)
            ) as? [String: Any]
            let persistedShortcut = persistedObject?["polishInputShortcut"] as? [String: Any]

            XCTAssertEqual(store.configuration.writingPreferences, "Keep this")
            XCTAssertEqual(store.configuration.polishInputShortcut, .defaultPolishInputShortcut)
            XCTAssertEqual(store.configuration.polishInputShortcut.displayString, "⌘P")
            XCTAssertNil(store.lastError)
            XCTAssertEqual(
                persistedShortcut?["modifierFlags"] as? UInt,
                KeyboardShortcutConfiguration.commandModifierFlag
            )
        }
    }

    func testAppearanceModeUpdatesAppKitAndUsesBlueprintAccent() throws {
        let appearance = ZDraftAppearance.shared
        let previousMode = appearance.mode
        defer { appearance.apply(mode: previousMode) }

        let variants: [(AppAppearanceMode, NSAppearance.Name, [Int], [Int])] = [
            (.light, .aqua, [0x21, 0x5D, 0xB3], [0x0B, 0x39, 0x7D]),
            (.dark, .darkAqua, [0x95, 0xBF, 0xFF], [0xC8, 0xDD, 0xFF]),
        ]
        for (mode, name, accent, highContrastAccent) in variants {
            appearance.apply(mode: mode)
            let current = try XCTUnwrap(NSApplication.shared.appearance)
            XCTAssertEqual(current.bestMatch(from: [.darkAqua, .aqua]), name)
            let matched = current.bestMatch(from: [.accessibilityHighContrastDarkAqua, .darkAqua,
                                                    .accessibilityHighContrastAqua, .aqua])
            let increasedContrast = matched == .accessibilityHighContrastDarkAqua || matched == .accessibilityHighContrastAqua
            let rgb = resolvedComponents(of: ZDraftTheme.Palette.appKitAccent, appearance: current)
            XCTAssertEqual(rgb.map { Int(($0 * 255).rounded()) }, increasedContrast ? highContrastAccent : accent)
        }
        appearance.apply(mode: .system)
        XCTAssertNil(NSApplication.shared.appearance)
    }

    func testBlueprintTextAndActionsKeepAccessibleContrast() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            let surfaces = [ZDraftTheme.Palette.appKitWindowCanvas, ZDraftTheme.Palette.appKitSurface,
                            ZDraftTheme.Palette.appKitSurfaceSubtle]
            for surface in surfaces {
                for text in [ZDraftTheme.Palette.appKitTextPrimary, ZDraftTheme.Palette.appKitTextSecondary,
                             ZDraftTheme.Palette.appKitTextTertiary] {
                    XCTAssertGreaterThanOrEqual(contrastRatio(text, surface, appearance: appearance), 4.5)
                }
            }
            XCTAssertGreaterThanOrEqual(contrastRatio(NSColor(ZDraftTheme.Palette.toDoText),
                NSColor(ZDraftTheme.Palette.toDoBackground), appearance: appearance), 4.5)
            XCTAssertGreaterThanOrEqual(contrastRatio(ZDraftTheme.Palette.appKitTranslationText,
                ZDraftTheme.Palette.appKitSurfaceSubtle, appearance: appearance), 4.5)
            for background in [ZDraftTheme.Palette.surface, ZDraftTheme.Palette.accentSoft] {
                XCTAssertGreaterThanOrEqual(contrastRatio(ZDraftTheme.Palette.appKitAccent,
                    NSColor(background), appearance: appearance), 4.5)
            }
            for stop in BlueprintColors.primaryStops {
                XCTAssertGreaterThanOrEqual(contrastRatio(.white, stop.dynamic, appearance: appearance), 4.5)
            }
            for background in BlueprintColors.headerStops + [BlueprintColors.accentSoft] {
                for text in [ZDraftTheme.Palette.appKitTextPrimary, ZDraftTheme.Palette.appKitTextTertiary] {
                    XCTAssertGreaterThanOrEqual(contrastRatio(text, background.dynamic, appearance: appearance), 4.5)
                }
            }
        }
    }

    func testIncreasedContrastStrengthensBlueprintTextAndBoundaries() throws {
        let variants: [(NSAppearance.Name, NSAppearance.Name)] = [
            (.aqua, .accessibilityHighContrastAqua), (.darkAqua, .accessibilityHighContrastDarkAqua),
        ]
        for (regular, increased) in variants {
            let appearance = try XCTUnwrap(NSAppearance(named: regular))
            for background in [BlueprintColors.windowCanvas, BlueprintColors.surface, BlueprintColors.surfaceSubtle] {
                let surface = background.resolved(for: increased)
                XCTAssertGreaterThanOrEqual(contrastRatio(BlueprintColors.textPrimary.resolved(for: increased),
                    surface, appearance: appearance), 7)
                XCTAssertGreaterThanOrEqual(contrastRatio(BlueprintColors.textSecondary.resolved(for: increased),
                    surface, appearance: appearance), 4.5)
            }
            for token in [BlueprintColors.textPrimary, BlueprintColors.accent, BlueprintColors.border, BlueprintColors.divider] {
                XCTAssertGreaterThan(
                    contrastRatio(token.resolved(for: increased), BlueprintColors.surface.resolved(for: increased), appearance: appearance),
                    contrastRatio(token.resolved(for: regular), BlueprintColors.surface.resolved(for: regular), appearance: appearance)
                )
            }
        }
    }

    func testMainWindowAndSettingsRenderInLightAndDarkAppearances() async throws {
        let snapshots = ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"]
        let previousMode = ZDraftAppearance.shared.mode
        defer { ZDraftAppearance.shared.apply(mode: previousMode) }
        for mode in [AppAppearanceMode.light, .dark] {
            let name = "blueprint-\(mode.rawValue)"
            let fixture = try AppearanceFixture(mode: mode)
            fixture.editor.inputText = "把这段想法整理得清楚、自然，并保留原来的语气。"
            fixture.editor.createSourceDraft()
            fixture.editor.inputText = "A second draft for planning the next iteration."
            fixture.editor.createSourceSession()
            fixture.editor.inputText = "Review the interaction details before shipping."
            let firstSessionID = try XCTUnwrap(fixture.editor.sourceSessions.first?.id)
            fixture.editor.renameSourceSession(firstSessionID, customTitle: "Launch notes")
            fixture.editor.setSourceSessionPinned(firstSessionID, isPinned: true)
            fixture.editor.selectSourceSession(firstSessionID)
            let archivedMessageID = try XCTUnwrap(
                fixture.editor.sourceDrafts.first {
                    $0.hasContent && $0.id != fixture.editor.selectedSourceDraftID
                }?.id
            )
            fixture.editor.archiveSourceDraft(archivedMessageID)
            fixture.usage.recordAppActivation()
            fixture.usage.recordActiveDuration(4_860)
            fixture.usage.recordTranslationCompletion(text: "A translated sample")
            fixture.usage.recordPolishAccept(text: "A polished sample")

            ZDraftAppearance.shared.apply(mode: mode)

            let mainHost = NSHostingView(
                rootView: MainPanelView(viewModel: fixture.editor)
            )
            let mainWindow = testWindow(size: NSSize(width: 760, height: 450), contentView: mainHost)
            defer { mainWindow.close() }

            let settingsHost = NSHostingView(
                rootView: SettingsView(
                    configStore: fixture.config,
                    usageStatisticsStore: fixture.usage,
                    editorViewModel: fixture.editor
                )
            )
            let settingsWindow = testWindow(
                size: NSSize(width: 920, height: 640),
                contentView: settingsHost
            )
            defer { settingsWindow.close() }

            let translateSettingsHost = NSHostingView(
                rootView: SettingsView(
                    configStore: fixture.config,
                    usageStatisticsStore: fixture.usage,
                    editorViewModel: fixture.editor,
                    initialTab: .translate
                )
            )
            let translateSettingsWindow = testWindow(
                size: NSSize(width: 920, height: 640),
                contentView: translateSettingsHost
            )
            defer { translateSettingsWindow.close() }

            let intelligenceSettingsHost = NSHostingView(
                rootView: SettingsView(
                    configStore: fixture.config,
                    usageStatisticsStore: fixture.usage,
                    editorViewModel: fixture.editor,
                    initialTab: .providers
                )
            )
            let intelligenceSettingsWindow = testWindow(
                size: NSSize(width: 920, height: 640),
                contentView: intelligenceSettingsHost
            )
            defer { intelligenceSettingsWindow.close() }

            let privacySettingsHost = NSHostingView(
                rootView: SettingsView(
                    configStore: fixture.config,
                    usageStatisticsStore: fixture.usage,
                    editorViewModel: fixture.editor,
                    initialTab: .privacy,
                    localDatabase: fixture.database,
                    transfer: WorkspaceTransfer(database: fixture.database, drafts: fixture.drafts,
                                                config: fixture.config, usage: fixture.usage,
                                                commitEditing: { true }, checkpoint: {}, didReplace: {})
                )
            )
            let privacySettingsWindow = testWindow(
                size: NSSize(width: 920, height: 640),
                contentView: privacySettingsHost
            )
            defer { privacySettingsWindow.close() }

            fixture.config.configuration.newDraftShortcut = KeyboardShortcutConfiguration(
                keyCode: 5,
                modifierFlags: KeyboardShortcutConfiguration.commandModifierFlag
                    | KeyboardShortcutConfiguration.optionModifierFlag
            )

            let shortcutsHost = NSHostingView(
                rootView: SettingsView(
                    configStore: fixture.config,
                    usageStatisticsStore: fixture.usage,
                    editorViewModel: fixture.editor,
                    initialTab: .shortcuts
                )
            )
            let shortcutsWindow = testWindow(
                size: NSSize(width: 920, height: 640),
                contentView: shortcutsHost
            )
            defer { shortcutsWindow.close() }

            let analyticsHost = NSHostingView(
                rootView: SettingsView(
                    configStore: fixture.config,
                    usageStatisticsStore: fixture.usage,
                    editorViewModel: fixture.editor,
                    initialTab: .analytics
                )
            )
            let analyticsWindow = testWindow(
                size: NSSize(width: 920, height: 640),
                contentView: analyticsHost
            )
            defer { analyticsWindow.close() }

            let archiveHistoryHost = NSHostingView(
                rootView: SettingsView(
                    configStore: fixture.config,
                    usageStatisticsStore: fixture.usage,
                    editorViewModel: fixture.editor,
                    initialTab: .archiveHistory
                )
            )
            let archiveHistoryWindow = testWindow(
                size: NSSize(width: 920, height: 640),
                contentView: archiveHistoryHost
            )
            defer { archiveHistoryWindow.close() }

            try await Task.sleep(for: .milliseconds(120))
            mainHost.layoutSubtreeIfNeeded()
            settingsHost.layoutSubtreeIfNeeded()
            translateSettingsHost.layoutSubtreeIfNeeded()
            intelligenceSettingsHost.layoutSubtreeIfNeeded()
            privacySettingsHost.layoutSubtreeIfNeeded()
            shortcutsHost.layoutSubtreeIfNeeded()
            analyticsHost.layoutSubtreeIfNeeded()
            archiveHistoryHost.layoutSubtreeIfNeeded()

            XCTAssertGreaterThan(mainHost.fittingSize.width, 500)
            XCTAssertGreaterThan(settingsHost.fittingSize.width, 800)
            XCTAssertGreaterThan(translateSettingsHost.fittingSize.width, 800)
            XCTAssertGreaterThan(intelligenceSettingsHost.fittingSize.width, 800)
            XCTAssertGreaterThan(privacySettingsHost.fittingSize.width, 800)
            XCTAssertGreaterThan(shortcutsHost.fittingSize.width, 800)
            XCTAssertGreaterThan(analyticsHost.fittingSize.width, 800)
            XCTAssertGreaterThan(archiveHistoryHost.fittingSize.width, 800)
            let mainTextEditors = textEditors(in: mainHost)
            XCTAssertFalse(mainTextEditors.isEmpty)
            let activeDocument = try XCTUnwrap(
                draftDocument(containing: mainTextEditors.first)
            )
            var ancestor = activeDocument.superview
            while let view = ancestor, !(view is NSScrollView) {
                ancestor = view.superview
            }
            let sessionScroll = try XCTUnwrap(ancestor as? NSScrollView)
            XCTAssertEqual(activeDocument.frame.height,
                           2 * MessageEditorLayout.bodyLineHeight + 2 * MessageEditorLayout.bodyVerticalInset, accuracy: 2)
            XCTAssertLessThan(
                activeDocument.frame.height,
                sessionScroll.contentSize.height - 92,
                "A short message should leave room around the editor in \(name)"
            )
            XCTAssertGreaterThanOrEqual(
                activeDocument.visibleRect.height,
                activeDocument.bounds.height - 2,
                "The restored active draft should be fully visible in \(name)"
            )

            if let snapshots {
                try writeSnapshot(mainHost, named: "main-\(name).png", to: snapshots)
                try writeSnapshot(settingsHost, named: "settings-\(name).png", to: snapshots)
                try writeSnapshot(
                    translateSettingsHost,
                    named: "settings-translate-\(name).png",
                    to: snapshots
                )
                try writeSnapshot(
                    intelligenceSettingsHost,
                    named: "settings-intelligence-\(name).png",
                    to: snapshots
                )
                try writeSnapshot(
                    privacySettingsHost,
                    named: "settings-privacy-\(name).png",
                    to: snapshots
                )
                try writeSnapshot(
                    shortcutsHost,
                    named: "settings-shortcuts-\(name).png",
                    to: snapshots
                )
                try writeSnapshot(
                    analyticsHost,
                    named: "settings-analytics-\(name).png",
                    to: snapshots
                )
                try writeSnapshot(
                    archiveHistoryHost,
                    named: "settings-archive-history-\(name).png",
                    to: snapshots
                )
            }
        }
    }

    private func testWindow<Content: NSView>(size: NSSize, contentView: Content) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = contentView
        return window
    }

    private func resolvedComponents(of color: NSColor, appearance: NSAppearance) -> [CGFloat] {
        var components: [CGFloat] = []
        appearance.performAsCurrentDrawingAppearance {
            guard let resolved = color.usingColorSpace(.sRGB) else { return }
            components = [resolved.redComponent, resolved.greenComponent, resolved.blueComponent]
        }
        return components
    }

    private func contrastRatio(
        _ first: NSColor,
        _ second: NSColor,
        appearance: NSAppearance
    ) -> CGFloat {
        let firstLuminance = relativeLuminance(
            resolvedComponents(of: first, appearance: appearance)
        )
        let secondLuminance = relativeLuminance(
            resolvedComponents(of: second, appearance: appearance)
        )
        let lighter = max(firstLuminance, secondLuminance)
        let darker = min(firstLuminance, secondLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private func relativeLuminance(_ components: [CGFloat]) -> CGFloat {
        precondition(components.count == 3)
        let linear = components.map { component in
            component <= 0.04045
                ? component / 12.92
                : pow((component + 0.055) / 1.055, 2.4)
        }
        return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
    }

    private func writeSnapshot(_ view: NSView, named name: String, to directory: String) throws {
        let folder = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            XCTFail("Could not allocate snapshot bitmap")
            return
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let url = folder.appending(path: name)
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    private func textEditors(in root: NSView) -> [NSTextView] {
        root.subviews.flatMap { child -> [NSTextView] in
            let current = child as? NSTextView
            return (current.map { [$0] } ?? []) + textEditors(in: child)
        }
    }
}

@MainActor
private final class AppearanceFixture {
    let directory: URL
    let database: LocalDatabase
    let drafts: SourceDraftStore
    let config: ConfigStore
    let usage: UsageStatisticsStore
    let editor: EditorViewModel

    init(mode: AppAppearanceMode) throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "appearance-tests-\(UUID())")
        database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
        config = ConfigStore(fileURL: directory.appending(path: "config.json"))
        config.configuration.appearanceMode = mode
        usage = UsageStatisticsStore(
            database: database,
            legacyFileURL: directory.appending(path: "no-legacy-statistics.json")
        )
        drafts = SourceDraftStore(
            database: database,
            legacyFileURL: directory.appending(path: "no-legacy-drafts.json")
        )
        XCTAssertTrue(drafts.createSession())
        _ = try XCTUnwrap(drafts.selectedDraftID)
        let engine = AppearanceWritingEngine()
        editor = EditorViewModel(
            configStore: config,
            sourceDraftStore: drafts,
            polishEngine: engine,
            translationEngine: engine,
            usageStatisticsStore: usage,
            clipboardWriter: { _ in }
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

private actor AppearanceWritingEngine: WritingEngine, TranslationEngine {
    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        throw AppearanceTestError.unavailable
    }

    func complete(
        _ request: WritingCompletionRequest
    ) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        throw AppearanceTestError.unavailable
    }
}

private enum AppearanceTestError: Error {
    case unavailable
}
