import AppKit
import ZDraftCore
import SwiftUI
import XCTest
@testable import ZDraft

final class SettingsPresentationTests: XCTestCase {
    func testTranslateSettingsUseDedicatedLabelAndOneMode() throws {
        XCTAssertEqual(SettingsTab.translate.label, "Translate")
        XCTAssertEqual(SettingsTab.translate.systemImage, "translate")
        let legacy = Data(#"{"defaultWritingStyle":"concise","translationTargetLanguage":"ja"}"#.utf8)
        let configuration = try JSONDecoder().decode(AppConfiguration.self, from: legacy)
        XCTAssertEqual(configuration.translationTargetLanguage, .japanese)
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any]
        XCTAssertNil(saved?["defaultWritingStyle"])
    }

    func testSettingsGroupPreferencesWritingAndDataWithoutArchiveContent() {
        XCTAssertEqual(
            SettingsTab.configurationTabs.map(\.label),
            [
                "General",
                "Shortcuts",
                "Polish",
                "Translate",
                "AI Providers",
                "Writing activity",
                "Privacy & data",
            ]
        )
        XCTAssertEqual(SettingsTab.analytics.systemImage, "chart.xyaxis.line")
        XCTAssertEqual(SettingsTab.archiveHistory.systemImage, "archivebox")
        XCTAssertFalse(SettingsTab.analytics.showsSaveStatus)
        XCTAssertFalse(SettingsTab.archiveHistory.showsSaveStatus)
        XCTAssertFalse(SettingsTab.shortcuts.showsSaveStatus)
        XCTAssertFalse(SettingsTab.privacy.showsSaveStatus)
        XCTAssertEqual(SettingsTab.preferenceTabs, [.general, .shortcuts])
        XCTAssertEqual(SettingsTab.writingTabs, [.polish, .translate, .providers])
        XCTAssertEqual(SettingsTab.dataTabs, [.analytics, .privacy])
    }

    @MainActor
    func testMenuUsageNavigationSelectsTheRequestedPeriod() {
        let navigation = SettingsNavigationStore()
        XCTAssertEqual(navigation.usagePeriod, .thisMonth)
        navigation.showUsage(.today)
        XCTAssertEqual(navigation.selectedTab, .analytics)
        XCTAssertEqual(navigation.usagePeriod, .today)
        navigation.selectedTab = .providers
        navigation.showUsage(.lastSevenDays)
        XCTAssertEqual(navigation.selectedTab, .analytics)
        XCTAssertEqual(navigation.usagePeriod, .lastSevenDays)
    }

    func testMainWindowDefaultUsesSixtyPercentOfEachDisplayDimension() {
        let defaultPreference = PanelPresentation.defaultSizePreference
        let standardAvailableArea = PanelPresentation.availableContentArea(
            visibleWidth: 1_440,
            visibleHeight: 900
        )
        let largeAvailableArea = PanelPresentation.availableContentArea(
            visibleWidth: 3_008,
            visibleHeight: 1_661
        )

        let standardDisplaySize = PanelPresentation.contentSize(
            preference: defaultPreference,
            availableWidth: standardAvailableArea.width,
            availableHeight: standardAvailableArea.height
        )
        let largeDisplaySize = PanelPresentation.contentSize(
            preference: defaultPreference,
            availableWidth: largeAvailableArea.width,
            availableHeight: largeAvailableArea.height
        )

        XCTAssertEqual(defaultPreference, PanelSizePreference(widthPercentage: 60, heightPercentage: 60))
        XCTAssertEqual(standardDisplaySize, PanelContentSize(width: 850, height: 497))
        XCTAssertEqual(largeDisplaySize, PanelContentSize(width: 1_790, height: 953))
    }

    @MainActor
    func testWindowResetReplacesSavedSizeWithCenteredSixtyPercentDefault() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appending(path: "window-reset-\(UUID())")
        let suite = "SettingsPresentationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let configURL = directory.appending(path: "config.json")
        let config = ConfigStore(fileURL: configURL)
        let previousSize = PanelSizePreference(widthPercentage: 60, heightPercentage: 50)
        config.configuration.panelSizePreference = previousSize
        XCTAssertTrue(config.save())
        let reloadedConfig = ConfigStore(fileURL: configURL)
        XCTAssertEqual(reloadedConfig.configuration.panelSizePreference, previousSize)

        let placementStore = WindowPlacementStore(defaults: defaults)
        let controller = MainWindowController(
            rootView: Text("Reset workspace"),
            titlebarAccessoryView: EmptyView(),
            configStore: reloadedConfig,
            placementStore: placementStore
        )
        let window = controller.window
        defer { window.close() }
        controller.resetPlacementAndSize()

        let display = try XCTUnwrap(WindowDisplay.connected.first { $0.id == window.screen?.stableDisplayID })
        let availableArea = PanelPresentation.availableContentArea(
            visibleWidth: Int(display.visibleFrame.width.rounded()),
            visibleHeight: Int(display.visibleFrame.height.rounded())
        )
        let expectedSize = PanelPresentation.contentSize(
            preference: PanelSizePreference(widthPercentage: 60, heightPercentage: 60),
            availableWidth: availableArea.width,
            availableHeight: availableArea.height
        )
        let contentSize = window.contentRect(forFrameRect: window.frame).size
        XCTAssertEqual(contentSize.width, CGFloat(expectedSize.width), accuracy: 1)
        XCTAssertEqual(contentSize.height, CGFloat(expectedSize.height), accuracy: 1)
        let centeredFrame = PanelPlacement.frame(
            frameSize: window.frame.size,
            screenFrame: display.frame,
            visibleFrame: display.visibleFrame
        )
        XCTAssertEqual(window.frame.minX, centeredFrame.minX, accuracy: 1)
        XCTAssertEqual(window.frame.minY, centeredFrame.minY, accuracy: 1)
        XCTAssertEqual(
            try JSONDecoder().decode(AppConfiguration.self, from: Data(contentsOf: configURL)).panelSizePreference,
            PanelSizePreference(widthPercentage: 60, heightPercentage: 60)
        )
        let restoredPlacement = WindowPlacementStore(defaults: defaults)
        let restoredPosition = try XCTUnwrap(restoredPlacement.position(for: display.id))
        let restoredFrame = restoredPosition.frame(size: window.frame.size, visibleFrame: display.visibleFrame)
        XCTAssertEqual(restoredPlacement.lastUsedDisplayID, display.id)
        XCTAssertEqual(restoredFrame.minX, window.frame.minX, accuracy: 1)
        XCTAssertEqual(restoredFrame.minY, window.frame.minY, accuracy: 1)
    }

    func testWindowPercentageEntryAcceptsFiniteNumbersAndIgnoresInvalidInput() {
        for invalid in ["", "NaN", "+infinity", "-inf", "1e999", "6%0"] {
            XCTAssertNil(PercentageSliderScale.parsedValue(invalid, minimumValue: 50), invalid)
        }
        XCTAssertEqual(PercentageSliderScale.parsedValue(" 62.6 % ", minimumValue: 50), 63)
        XCTAssertEqual(PercentageSliderScale.parsedValue("10", minimumValue: 50), 50)
        XCTAssertEqual(PercentageSliderScale.parsedValue("120%", minimumValue: 50), 100)
    }

    func testPercentageSliderUsesTheFullZeroToOneHundredTrack() {
        XCTAssertEqual(PercentageSliderScale.range, 0...100)

        for percentage in [40.0, 50.0, 60.0] {
            let fraction = (percentage - PercentageSliderScale.range.lowerBound)
                / (PercentageSliderScale.range.upperBound - PercentageSliderScale.range.lowerBound)
            XCTAssertEqual(fraction, percentage / 100, accuracy: 0.001)
        }

        XCTAssertEqual(
            PercentageSliderScale.clampedValue(30, minimumValue: 50),
            50
        )
        XCTAssertEqual(
            PercentageSliderScale.clampedValue(60, minimumValue: 50),
            60
        )
    }

    @MainActor
    func testMainWindowUsesStandardWindowLevelSpacesAndMinimization() throws {
        _ = NSApplication.shared
        let window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600))
        window.isReleasedWhenClosed = false
        defer { window.close() }

        XCTAssertEqual(window.level, .normal)
        XCTAssertFalse(window.hidesOnDeactivate)
        XCTAssertFalse(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertFalse(window.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenPrimary))
        XCTAssertTrue(window.styleMask.contains(.closable))
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertTrue(window.styleMask.contains(.miniaturizable))
        XCTAssertTrue(try XCTUnwrap(window.standardWindowButton(.miniaturizeButton)).isEnabled)
        // AppKit only makes a visible ordinary window eligible to become main.
        window.orderFront(nil)
        XCTAssertTrue(window.canBecomeMain)
    }

    func testMainWindowPercentagesClampToSupportedBounds() {
        let preference = PanelPresentation.normalized(
            PanelSizePreference(widthPercentage: 10, heightPercentage: 200)
        )

        XCTAssertEqual(
            preference,
            PanelSizePreference(
                widthPercentage: PanelPresentation.minimumWidthPercentage,
                heightPercentage: PanelPresentation.maximumHeightPercentage
            )
        )
    }

    func testOneHundredPercentUsesTheEntireLargeDisplayArea() {
        let availableArea = PanelPresentation.availableContentArea(
            visibleWidth: 3_456,
            visibleHeight: 2_234
        )

        XCTAssertEqual(
            PanelPresentation.contentSize(
                preference: PanelSizePreference(widthPercentage: 100, heightPercentage: 100),
                availableWidth: availableArea.width,
                availableHeight: availableArea.height
            ),
            PanelContentSize(width: 3_432, height: 2_162)
        )
    }

    func testPointBasedPreferenceMigratesOnCurrentDisplay() throws {
        let customPointPreference = try JSONDecoder().decode(
            PanelSizePreference.self,
            from: Data(#"{"width":1813,"height":774}"#.utf8)
        )
        let migrated = PanelPresentation.percentagePreference(
            migrating: customPointPreference,
            availableWidth: 3_008,
            availableHeight: 1_613
        )
        let oldDefaultPreference = try JSONDecoder().decode(
            PanelSizePreference.self,
            from: Data(#"{"width":960,"height":560}"#.utf8)
        )

        XCTAssertEqual(migrated, PanelSizePreference(widthPercentage: 61, heightPercentage: 49))
        XCTAssertEqual(
            PanelPresentation.percentagePreference(
                migrating: oldDefaultPreference,
                availableWidth: 3_008,
                availableHeight: 1_613
            ),
            PanelPresentation.defaultSizePreference
        )
    }

    @MainActor
    func testTitlebarAccessoriesStayVerticallyCenteredWhenAppKitExpandsTheirHeight() throws {
        let configURL = FileManager.default.temporaryDirectory.appending(path: "titlebar-layout-\(UUID()).json")
        let accessorySize = NSSize(width: 138, height: 44)
        let titleMargins = try visibleVerticalMargins(
            of: MainPanelTitleView(),
            in: accessorySize
        )
        let controlsMargins = try visibleVerticalMargins(
            of: MainPanelTitlebarControlsView(
                configStore: ConfigStore(fileURL: configURL),
                resetMainWindow: {},
                openSettings: {}
            ),
            in: accessorySize
        )

        XCTAssertGreaterThan(titleMargins.bottom, 0)
        XCTAssertGreaterThan(titleMargins.top, 0)
        // The logo and text have an optically asymmetric antialiased outline.
        XCTAssertLessThanOrEqual(abs(titleMargins.bottom - titleMargins.top), 2, "Title margins: \(titleMargins)")
        XCTAssertGreaterThan(controlsMargins.bottom, 0)
        XCTAssertGreaterThan(controlsMargins.top, 0)
        XCTAssertLessThanOrEqual(abs(controlsMargins.bottom - controlsMargins.top), 1)
    }

    func testWindowResizeKeepsTopLeadingCornerStable() {
        let currentFrame = NSRect(x: 180, y: 120, width: 960, height: 600)
        let resizedFrame = PanelPlacement.framePreservingTopLeadingCorner(
            currentFrame,
            newSize: NSSize(width: 1_240, height: 480)
        )

        XCTAssertEqual(resizedFrame.minX, currentFrame.minX)
        XCTAssertEqual(resizedFrame.maxY, currentFrame.maxY)
        XCTAssertEqual(resizedFrame.size, NSSize(width: 1_240, height: 480))
    }

    func testWindowFrameClampsInsideDockSafeDisplayWithoutChangingSize() {
        let screenFrame = NSRect(x: 0, y: 0, width: 1_440, height: 900)
        let frame = NSRect(x: -80, y: 10, width: 960, height: 560)
        let constrainedFrame = PanelPlacement.constrainedFrame(
            frame,
            screenFrame: screenFrame,
            visibleFrame: screenFrame,
            dockConfiguration: DockConfiguration(orientation: .bottom, tileSize: 64)
        )

        XCTAssertEqual(constrainedFrame.minX, 12)
        XCTAssertEqual(constrainedFrame.minY, 96)
        XCTAssertEqual(constrainedFrame.size, frame.size)
    }

    @MainActor
    func testOpenSettingsPreservesEditorPreferencesWhenAutosavingWindowChanges() async throws {
        _ = NSApplication.shared
        let appearance = ZDraftAppearance.shared
        let originalMode = appearance.mode
        let directory = FileManager.default.temporaryDirectory.appending(path: "settings-sync-\(UUID())")
        defer {
            appearance.apply(mode: originalMode)
            try? FileManager.default.removeItem(at: directory)
        }
        let configURL = directory.appending(path: "config.json")
        let config = ConfigStore(fileURL: configURL)
        let database = LocalDatabase(fileURL: directory.appending(path: "state.sqlite"))
        let usage = UsageStatisticsStore(database: database, legacyFileURL: directory.appending(path: "no-usage.json"))
        let engine = SettingsSynchronizationEngine()
        let editor = EditorViewModel(configStore: config, polishEngine: engine,
            translationEngine: engine, clipboardWriter: { _ in })
        let host = NSHostingView(rootView: SettingsView(configStore: config,
            usageStatisticsStore: usage, editorViewModel: editor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))

        editor.persistSessionSidebarWidth(304)
        editor.persistSessionSidebarCollapsed(true)
        editor.selectTargetLanguage(.japanese, regenerate: false)
        // Shortcut recording now saves independently from the mounted Settings draft.
        let changedShortcut = KeyboardShortcutConfiguration(
            keyCode: 11,
            modifierFlags: KeyboardShortcutConfiguration.controlModifierFlag
                | KeyboardShortcutConfiguration.optionModifierFlag
        )
        config.configuration.polishInputShortcut = changedShortcut
        config.configuration.mainWindowFloatsAboveOthers = true
        config.configuration.appearanceMode = .dark
        config.configuration.translucentPanels = false
        XCTAssertTrue(config.save())
        // Resizing the main window makes the already-mounted Settings draft autosave.
        let resized = PanelSizePreference(widthPercentage: 78, heightPercentage: 66)
        config.configuration.panelSizePreference = resized

        var savedConfiguration: AppConfiguration?
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
            if let data = try? Data(contentsOf: configURL),
               let saved = try? JSONDecoder().decode(AppConfiguration.self, from: data),
               saved.panelSizePreference == resized {
                savedConfiguration = saved
                break
            }
        }
        let saved = try XCTUnwrap(savedConfiguration, "The mounted Settings view must actually autosave")
        XCTAssertEqual(saved.sessionSidebarWidth, 304)
        XCTAssertTrue(saved.mainWindowFloatsAboveOthers)
        XCTAssertTrue(saved.isSessionSidebarCollapsed)
        XCTAssertEqual(saved.translationTargetLanguage, .japanese)
        XCTAssertEqual(saved.panelSizePreference, resized)
        XCTAssertEqual(saved.polishInputShortcut, changedShortcut)
        XCTAssertEqual(saved.appearanceMode, .dark)
        XCTAssertFalse(saved.translucentPanels)
        XCTAssertEqual(config.configuration, saved)
        XCTAssertEqual(editor.selectedTargetLanguage, .japanese)
        XCTAssertEqual(ConfigStore(fileURL: configURL).configuration, saved)
        XCTAssertFalse(window.isVisible, "Preference synchronization should not require showing a test window")
    }

    @MainActor
    func testRenderSettingsForVisualReviewWhenRequested() async throws {
        let renderWebsite = ProcessInfo.processInfo.environment["ZDRAFT_RENDER_WEBSITE"] == "1"
        let renderWorkspace = renderWebsite || ProcessInfo.processInfo.environment["ZDRAFT_RENDER_THEME_QA"] == "1"
        guard renderWorkspace || ProcessInfo.processInfo.environment["ZDRAFT_RENDER_SETTINGS_QA"] == "1" else {
            throw XCTSkip("Set ZDRAFT_RENDER_SETTINGS_QA=1, ZDRAFT_RENDER_THEME_QA=1 or ZDRAFT_RENDER_WEBSITE=1 to render synthetic screenshots.")
        }
        _ = NSApplication.shared
        let output = ProcessInfo.processInfo.environment["ZDRAFT_UI_SNAPSHOTS"] ?? "/tmp/zdraft-settings-qa"
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stateDirectory = directory.appending(path: "synthetic-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stateDirectory) }

        let now = Date()
        let calendar = Calendar.current
        let start = calendar.dateInterval(of: .month, for: now)!.start
        let config = ConfigStore(fileURL: stateDirectory.appending(path: "config.json"))
        config.configuration.writingPreferences = "Keep my tone natural and use concise paragraphs."
        let database = LocalDatabase(fileURL: stateDirectory.appending(path: "state.sqlite"))
        let usage = UsageStatisticsStore(database: database,
            legacyFileURL: stateDirectory.appending(path: "unused-usage.json"), now: start)
        for offset in 0..<min(calendar.component(.day, from: now), 11) {
            let day = calendar.date(byAdding: .day, value: -offset, to: now)!
            usage.recordAppActivation(at: day)
            usage.recordActiveDuration(Double(420 + offset * 180), at: day)
            usage.recordMessageCreated(count: 2 + offset % 3, at: day)
            usage.recordMessageArchived(at: day)
            usage.recordSessionCreated(at: day)
            usage.recordCopyAction(at: day)
            for _ in 0..<(2 + offset % 4) {
                usage.recordPolishApplication(originalText: "Rough example.", appliedText: "Clear example.", at: day)
                usage.recordTranslationCompletion(text: "An example translation.", at: day)
            }
        }
        let storage = AIProviderStore(directory: stateDirectory.appending(path: "providers"))
        let providers = ProviderSettingsStore(storage: storage)
        let engine = ThemeRenderEngine()
        let snapshots = DraftSnapshotStore(database: database)
        let draftID = UUID()
        snapshots.record(draftID: draftID, text: "A few thoughts on making writing feel calmer.", reason: .beforePolish)
        snapshots.record(draftID: draftID, text: "A quieter space for writing.\n\n留出一点空间，把想法写清楚。", reason: .afterPolishApply)
        let editor = EditorViewModel(configStore: config, draftSnapshotStore: snapshots, polishEngine: engine,
            translationEngine: engine, clipboardWriter: { _ in })

        let appearance = ZDraftAppearance.shared
        let original = AppConfiguration(appearanceMode: appearance.mode, translucentPanels: appearance.translucentPanels,
                                        editorZoomPercentage: appearance.editorZoomPercentage)
        defer { appearance.apply(original) }
        if renderWorkspace {
            let workspace = EditorViewModel(configStore: config, initialDraftCollection: workspacePreviewDrafts(now: now),
                polishEngine: engine, translationEngine: engine, clipboardWriter: { _ in })
            workspace.selectTargetLanguage(.chinese, regenerate: false)
            workspace.translate()
            for _ in 0..<100 where workspace.isLoading {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertFalse(workspace.isLoading)
            XCTAssertNil(workspace.errorMessage)

            if renderWebsite {
                // Render a synthetic translation in the real app window, off screen.
                try providers.saveProvider(PersonalAIProvider(baseURL: "https://example.test/v1",
                    model: "preview", apiKey: "synthetic-local-only"))
                XCTAssertNil(providers.accessMessage)
                appearance.apply(mode: .light, editorZoomPercentage: 120)
                let controller = MainWindowController(
                    rootView: MainPanelView(viewModel: workspace, providerSettings: providers).environment(\.colorScheme, .light),
                    titlebarAccessoryView: MainPanelTitlebarControlsView(configStore: config,
                        resetMainWindow: {}, openSettings: {}), configStore: config)
                let window = controller.window
                defer { window.close() }
                window.appearance = NSAppearance(named: .aqua)
                // XCTest has no app-channel metadata. Show the production title variant.
                let title = try XCTUnwrap(window.titlebarAccessoryViewControllers.first { $0.layoutAttribute == .left })
                let titleView = try XCTUnwrap(title.view as? NSHostingView<MainPanelTitleView>)
                titleView.rootView = MainPanelTitleView(isDevelopment: false)
                window.setContentSize(NSSize(width: 1_188, height: 572))
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(350))
                window.layoutIfNeeded()
                let frame = try XCTUnwrap(window.contentView?.superview)
                let bitmap = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
                frame.cacheDisplay(in: frame.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: directory.appending(path: "website-workspace.png"))
                XCTAssertFalse(window.isVisible)
                return
            }

            let workspaceSizes: [(String, NSSize)] = [
                ("default", NSSize(width: 1_000, height: 650)),
                ("minimum", NSSize(width: 720, height: 360)),
            ]
            for dark in [false, true] {
                let mode = dark ? "dark" : "light"
                config.configuration.translucentPanels = true
                try await renderSettings(tab: .general, size: NSSize(width: 840, height: 560),
                    name: "theme-settings-blueprint-minimum-\(mode)", dark: dark,
                    directory: directory, config: config, usage: usage, editor: workspace, providers: providers, database: database)
                for (sizeName, size) in workspaceSizes {
                    config.configuration.appearanceMode = dark ? .dark : .light
                    appearance.apply(config.configuration)
                    let root = MainPanelView(viewModel: workspace, providerSettings: providers)
                        .environment(\.colorScheme, dark ? .dark : .light)
                    try await renderView(root, size: size,
                        name: "theme-workspace-blueprint-\(sizeName)-\(mode)",
                        dark: dark, directory: directory)
                }
                let writing = WritingWindowState()
                writing.mode = .translation
                let writingView = WritingWindowView(viewModel: workspace, draftID: try XCTUnwrap(workspace.selectedSourceDraftID),
                    documentState: DraftDocumentState(), writingState: writing, openProviderSettings: {})
                    .environment(\.colorScheme, dark ? .dark : .light)
                try await renderView(writingView, size: NSSize(width: 900, height: 500),
                    name: "theme-writing-split-\(mode)", dark: dark, directory: directory)
                config.configuration.translucentPanels = false
                appearance.apply(config.configuration)
                let solid = MainPanelView(viewModel: workspace, providerSettings: providers)
                    .environment(\.colorScheme, dark ? .dark : .light)
                try await renderView(solid, size: NSSize(width: 1_000, height: 650),
                    name: "theme-workspace-solid-\(mode)", dark: dark, directory: directory)
            }
            print("Synthetic theme renders: \(directory.path)")
            return
        }
        try database.appendWritingMemoryRecord(
            WritingMemoryRecord(scene: .editorAccept, finalText: "Sample from an earlier build", outcome: .natural),
            retainedCount: 10
        )
        let tabs = SettingsTab.configurationTabs + [.about]
        let sizes: [(String, NSSize)] = [
            ("default", NSSize(width: 920, height: 640)),
            ("minimum", NSSize(width: 840, height: 560))
        ]
        for tab in tabs {
            for (sizeName, size) in sizes {
                try await renderSettings(tab: tab, size: size, name: "\(tab.rawValue)-\(sizeName)-light",
                    dark: false, directory: directory, config: config, usage: usage,
                    editor: editor, providers: providers, database: database)
            }
        }
        for tab in SettingsTab.dataTabs {
            try await renderSettings(tab: tab, size: NSSize(width: 1_307, height: 826), name: "\(tab.rawValue)-wide-light",
                dark: false, directory: directory, config: config, usage: usage, editor: editor, providers: providers, database: database)
        }
        let recovery = RecoveryBrowser(store: snapshots, editor: editor, showEditor: {})
        try await renderView(recovery, size: NSSize(width: 730, height: 456),
            name: "recovery-light", dark: false, directory: directory)
        for tab in [SettingsTab.providers, .analytics, .shortcuts, .about, .privacy] {
            try await renderSettings(tab: tab, size: sizes[1].1, name: "\(tab.rawValue)-minimum-dark",
                dark: true, directory: directory, config: config, usage: usage,
                editor: editor, providers: providers, database: database)
        }
        print("Synthetic Settings renders: \(directory.path)")
    }

    @MainActor
    private func renderSettings(tab: SettingsTab, size: NSSize, name: String, dark: Bool,
                                directory: URL, config: ConfigStore, usage: UsageStatisticsStore,
                                editor: EditorViewModel, providers: ProviderSettingsStore, database: LocalDatabase) async throws {
        config.configuration.appearanceMode = dark ? .dark : .light
        ZDraftAppearance.shared.apply(config.configuration)
        let root = SettingsView(configStore: config, usageStatisticsStore: usage,
            editorViewModel: editor, providerSettings: providers, initialTab: tab, localDatabase: database)
            .environment(\.colorScheme, dark ? .dark : .light)
        try await renderView(root, size: size, name: name, dark: dark, directory: directory)
    }

    @MainActor
    private func renderView<Content: View>(_ root: Content, size: NSSize, name: String, dark: Bool,
                                           directory: URL) async throws {
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(size)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(220))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appending(path: name + ".png"))
        XCTAssertFalse(window.isVisible, "Rendering should not show or capture user windows")
    }

    private func workspacePreviewDrafts(now: Date) -> SourceDraftCollection {
        // Fixed session IDs also keep the two color markers stable between captures.
        let sessionID = UUID(uuidString: "007CE749-6530-4CE4-91E1-1EAA002275BA")!
        let chineseSessionID = UUID(uuidString: "0366BF35-CB28-45BA-9349-09B09C721682")!
        let first = SourceDraft(sessionID: sessionID,
            text: "A few thoughts on making the writing space feel calmer.",
            createdAt: now.addingTimeInterval(-300), updatedAt: now.addingTimeInterval(-300))
        let second = SourceDraft(sessionID: sessionID,
            text: "Keep the useful things close. Let everything else recede.",
            createdAt: now.addingTimeInterval(-180), updatedAt: now.addingTimeInterval(-180))
        let selected = SourceDraft(sessionID: sessionID, text: """
            Good writing often begins with a little room to think.

            A place to collect an unfinished thought, find the right words, and return to the work that matters.

            Keep it simple. Make it feel like your own.
            """, createdAt: now, updatedAt: now, customTitle: "Make room for better writing")
        let chinese = SourceDraft(sessionID: chineseSessionID,
            text: "好的写作，往往始于一点思考的空间。\n\n记下尚未成形的想法，慢慢找到合适的表达。",
            createdAt: now.addingTimeInterval(-600), updatedAt: now.addingTimeInterval(-600))
        return SourceDraftCollection(selectedDraftID: selected.id, drafts: [first, second, selected, chinese], sessions: [
            DraftSession(id: sessionID, createdAt: now, updatedAt: now,
                customTitle: "A little clarity", selectedDraftID: selected.id),
            DraftSession(id: chineseSessionID, createdAt: now.addingTimeInterval(-600),
                updatedAt: now.addingTimeInterval(-600), customTitle: "给表达留一点空间", selectedDraftID: chinese.id),
        ], selectedSessionID: sessionID)
    }

    @MainActor
    private func visibleVerticalMargins<Content: View>(
        of rootView: Content,
        in size: NSSize
    ) throws -> (bottom: Int, top: Int) {
        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(origin: .zero, size: size)
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        host.layoutSubtreeIfNeeded()

        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let width = bitmap.pixelsWide
        let height = bitmap.pixelsHigh
        var firstVisibleRow = height
        var lastVisibleRow = -1

        for y in 0..<height {
            for x in 0..<width where bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0 > 0.02 {
                firstVisibleRow = min(firstVisibleRow, y)
                lastVisibleRow = max(lastVisibleRow, y)
            }
        }

        XCTAssertGreaterThanOrEqual(lastVisibleRow, firstVisibleRow)
        return (
            bottom: firstVisibleRow,
            top: height - lastVisibleRow - 1
        )
    }
}

private struct SettingsSynchronizationEngine: WritingEngine, TranslationEngine {
    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        throw CancellationError()
    }

    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        throw CancellationError()
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        throw CancellationError()
    }
}

private struct ThemeRenderEngine: WritingEngine, TranslationEngine {
    func edit(_ request: WritingEditRequest) async throws -> WritingEditResult {
        throw CancellationError()
    }

    func complete(_ request: WritingCompletionRequest) async throws -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        TranslationResult(requestID: request.requestID, candidates: [
            TranslationCandidate(kind: .idiomatic, text: """
                好的写作，往往始于一点思考的空间。

                记下尚未成形的想法，找到合适的表达，再回到真正重要的事情上。

                简单一些，也更像自己。
                """),
        ])
    }
}
