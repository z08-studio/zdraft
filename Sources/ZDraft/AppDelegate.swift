import AppKit
import Combine
import ZDraftCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private static let statusBarIconSize = NSSize(width: 18, height: 18)
    private static let statusBarTemplateIconName = "zdraftMenuBarTemplate"

    private var statusItem: NSStatusItem?
    private var mainWindowController: MainWindowController?
    private var writingWindowController: WritingWindowController?
    private var documentState = DraftDocumentState()
    private var writingWindowState = WritingWindowState()
    private var providerSubscription: AnyCancellable?
    private var settingsController: SettingsWindowController?
    private let settingsNavigation = SettingsNavigationStore()
    private let updates = ApplicationUpdater()
    private var resetMainWindowMenuItem: NSMenuItem?
    private var newDraftMenuItem: NSMenuItem?
    private var nextDraftMenuItem: NSMenuItem?
    private var previousDraftMenuItem: NSMenuItem?
    private var translateMenuItem: NSMenuItem?
    private var polishMenuItem: NSMenuItem?
    private var toggleToDoMenuItem: NSMenuItem?
    private var quickSwitcherMenuItem: NSMenuItem?
    private var translationMenuActions: TranslationMenuActions?
    private var contentZoomMenuActions: ContentZoomMenuActions?
    private var cancellables = Set<AnyCancellable>()
    private lazy var configStore = ConfigStore()
    private lazy var providerSettings = ProviderSettingsStore(environment: .current)
    private var localDatabase: LocalDatabase?
    private var sourceDraftStore: SourceDraftStore?
    private var viewModel: EditorViewModel?
    private var usageStatisticsStore: UsageStatisticsStore?
    private var appUsageSessionTracker: AppUsageSessionTracker?
    private var workspaceUsageIsPaused = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let environment = ApplicationEnvironment.current
        do {
            try ApplicationSupportMigrator.migrateLegacyDirectoryIfNeeded(
                environment: environment,
                runningBundleIdentifiers: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            )
        } catch {
            // Never create an empty destination that would hide the source on the next launch.
            stopLaunch(
                message: "zDraft could not migrate your existing data.",
                detail: "Your existing data has not been replaced. Resolve the issue below, then open zDraft again.\n\n\(error.localizedDescription)"
            )
            return
        }
        ApplicationPreferencesMigrator.migrateLegacyPreferencesIfNeeded(environment: environment)

        configureAppearance()
        updates.start()
        configureApplicationMenu()

        let applicationSupportDirectory = ApplicationEnvironment.current.applicationSupportDirectoryURL
        let localDatabase = LocalDatabase(
            fileURL: applicationSupportDirectory.appending(path: "local-data.sqlite")
        )
        self.localDatabase = localDatabase
        let usageStatisticsStore = UsageStatisticsStore(
            database: localDatabase,
            legacyFileURL: applicationSupportDirectory.appending(path: "usage-statistics.json")
        )
        self.usageStatisticsStore = usageStatisticsStore
        let appUsageSessionTracker = AppUsageSessionTracker(
            statisticsStore: usageStatisticsStore
        )
        self.appUsageSessionTracker = appUsageSessionTracker
        observeWorkspaceAvailabilityForUsageTracking()
        mainWindowController = MainWindowController(
            rootView: makeWorkspace(localDatabase: localDatabase, usageStatisticsStore: usageStatisticsStore),
            titlebarAccessoryView: MainPanelTitlebarControlsView(
                configStore: configStore,
                resetMainWindow: { [weak self] in self?.resetMainWindow() },
                openSettings: { [weak self] in self?.showSettings() }
            ),
            configStore: configStore,
            updates: updates
        )

        configureStatusItem()
        configureShortcuts()
        mainWindowController?.show()
        if NSApp.isActive, !workspaceUsageIsPaused {
            appUsageSessionTracker.start()
        }
    }

    private func makeWorkspace(
        localDatabase: LocalDatabase,
        usageStatisticsStore: UsageStatisticsStore
    ) -> MainPanelView {
        let applicationSupportDirectory = ApplicationEnvironment.current.applicationSupportDirectoryURL
        let sourceDraftStore = SourceDraftStore(database: localDatabase)
        self.sourceDraftStore = sourceDraftStore
        let draftSnapshotStore = DraftSnapshotStore(
            database: localDatabase,
            legacyFileURL: applicationSupportDirectory.appending(path: "draft-snapshots.jsonl")
        )
        let connection: @Sendable () async throws -> PolishCloudConnection = { [providerSettings] in
            try await providerSettings.writingConnection()
        }
        let polishEngine = OpenRouterPolishEngine(connection: connection)
        let translationEngine = OpenRouterTranslationEngine(connection: connection)
        let viewModel = EditorViewModel(
            configStore: configStore,
            sourceDraftStore: sourceDraftStore,
            draftSnapshotStore: draftSnapshotStore,
            polishEngine: polishEngine,
            translationEngine: translationEngine,
            usageStatisticsStore: usageStatisticsStore,
            canUseCloudPolish: false,
            canUseCloudTranslation: false
        )
        self.viewModel = viewModel
        providerSubscription = providerSettings.$accessRevision
            .sink { [weak self, weak viewModel] revision in
                guard let self else { return }
                viewModel?.refreshProviderAccess(
                    canPolish: self.providerSettings.personalProvider != nil,
                    canTranslate: self.providerSettings.personalProvider != nil,
                    statusMessage: self.providerSettings.accessMessage,
                    connectionRevision: revision
                )
            }
        return MainPanelView(
            viewModel: viewModel,
            providerSettings: providerSettings,
            openProviderSettings: { [weak self] in self?.showProviderSettings() },
            documentState: documentState,
            writingWindowState: writingWindowState,
            openWritingWindow: { [weak self] draftID in self?.openWritingWindow(draftID: draftID) }
        )
    }

    // Recreate editor bindings, undo stacks and the archive index even if IDs match the previous workspace.
    private func reloadImportedWorkspace() {
        guard let localDatabase, let usageStatisticsStore else { return }
        viewModel?.stop()
        writingWindowController?.returnToMain()
        writingWindowController = nil
        writingWindowState = WritingWindowState()
        documentState = DraftDocumentState()
        settingsController?.close()
        settingsController = nil
        let workspace = makeWorkspace(localDatabase: localDatabase, usageStatisticsStore: usageStatisticsStore)
        mainWindowController?.window.contentView = NSHostingView(rootView: workspace)
        mainWindowController?.show()
    }

    private func stopLaunch(message: String, detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: "Quit")
        alert.runModal()
        NSApp.terminate(nil)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        sourceDraftStore?.refreshArchivedMessageCount()
        // Returning through Command-Tab should recover a closed workspace without
        // stealing focus from Settings, another document, or a minimized window.
        if !NSApp.windows.contains(where: {
            !($0 is NSPanel) && $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized)
        }) {
            showEditorWindow()
        }
        guard !workspaceUsageIsPaused else { return }
        appUsageSessionTracker?.start()
    }

    func applicationDidResignActive(_ notification: Notification) {
        appUsageSessionTracker?.stop()
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        // Dock and Finder reopen the current editor even when Settings is still visible.
        showEditorWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard viewModel?.commitDraftEditing?() != false else {
            updates.terminationCancelled()
            return .terminateCancel
        }
        if let sourceDraftStore, !sourceDraftStore.save() {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Your latest draft changes could not be saved."
            if updates.restarting {
                updates.terminationCancelled()
                alert.informativeText = "The update has been paused. Save your changes before restarting zDraft.\n\n"
                    + (sourceDraftStore.lastError ?? "The local workspace is unavailable.")
                alert.addButton(withTitle: "Keep Open")
                alert.runModal()
                return .terminateCancel
            }
            alert.informativeText = "Keep zDraft open to copy your text or resolve the save error, then try quitting again. Quitting now will discard any unsaved changes.\n\n"
                + (sourceDraftStore.lastError ?? "The local workspace is unavailable.")
            alert.addButton(withTitle: "Keep Open")
            alert.addButton(withTitle: "Quit Without Saving")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        appUsageSessionTracker?.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        viewModel?.stop()
        return .terminateNow
    }

    private func observeWorkspaceAvailabilityForUsageTracking() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self,
            selector: #selector(pauseUsageTrackingForWorkspace),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(pauseUsageTrackingForWorkspace),
            name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(resumeUsageTrackingForWorkspace),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(resumeUsageTrackingForWorkspace),
            name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func pauseUsageTrackingForWorkspace(_ notification: Notification) {
        workspaceUsageIsPaused = true
        appUsageSessionTracker?.stop()
    }

    @objc private func resumeUsageTrackingForWorkspace(_ notification: Notification) {
        workspaceUsageIsPaused = false
        if NSApp.isActive {
            appUsageSessionTracker?.start()
        }
    }

    private func configureApplicationMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem(
            title: ApplicationEnvironment.current.displayName,
            action: nil,
            keyEquivalent: ""
        )
        let appMenu = NSMenu()
        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        if updates.isEnabled {
            let item = NSMenuItem(title: updates.actionTitle, action: #selector(updateApplication), keyEquivalent: "")
            item.target = self
            appMenu.addItem(item)
        }
        appMenu.addItem(.separator())
        let hideItem = NSMenuItem(
            title: "Hide \(ApplicationEnvironment.current.displayName)",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        hideItem.target = NSApp
        appMenu.addItem(hideItem)
        let hideOthersItem = NSMenuItem(
            title: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        hideOthersItem.target = NSApp
        appMenu.addItem(hideOthersItem)
        let showAllItem = NSMenuItem(
            title: "Show All",
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        )
        showAllItem.target = NSApp
        appMenu.addItem(showAllItem)
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(
            title: "Quit \(ApplicationEnvironment.current.displayName)",
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        let undoItem = NSMenuItem(title: "Undo", action: #selector(undoTextEdit), keyEquivalent: "z")
        undoItem.target = self
        editMenu.addItem(undoItem)
        let redoItem = NSMenuItem(title: "Redo", action: #selector(redoTextEdit), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        redoItem.target = self
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenu.addItem(.separator())
        let findItem = NSMenuItem(title: "Find…", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "f")
        findItem.tag = NSTextFinder.Action.showFindInterface.rawValue
        editMenu.addItem(findItem)
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let zoomActions = ContentZoomMenuActions(configStore: configStore) { [weak self] in
            self?.canEditCurrentDraft == true
        }
        contentZoomMenuActions = zoomActions
        let viewMenuItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        viewMenuItem.submenu = zoomActions.makeMenu()
        mainMenu.addItem(viewMenuItem)

        let draftMenuItem = NSMenuItem(title: "Message", action: nil, keyEquivalent: "")
        let draftMenu = NSMenu(title: "Message")
        let newItem = NSMenuItem(title: "New Message", action: #selector(newDraft), keyEquivalent: "")
        newItem.target = self
        apply(configStore.configuration.newDraftShortcut, to: newItem)
        draftMenu.addItem(newItem)
        newDraftMenuItem = newItem
        let archiveItem = NSMenuItem(
            title: "Archive Message",
            action: #selector(archiveDraft),
            keyEquivalent: ""
        )
        archiveItem.target = self
        draftMenu.addItem(archiveItem)
        let toggleToDoItem = NSMenuItem(
            title: "Mark as To Do",
            action: #selector(toggleSelectedDraftToDo),
            keyEquivalent: ""
        )
        toggleToDoItem.target = self
        apply(configStore.configuration.toggleToDoShortcut, to: toggleToDoItem)
        draftMenu.addItem(toggleToDoItem)
        toggleToDoMenuItem = toggleToDoItem
        draftMenu.addItem(.separator())
        let quickSwitcherItem = NSMenuItem(
            title: "Quick Switcher…",
            action: #selector(toggleQuickSwitcher),
            keyEquivalent: ""
        )
        quickSwitcherItem.target = self
        apply(configStore.configuration.quickSwitcherShortcut, to: quickSwitcherItem)
        draftMenu.addItem(quickSwitcherItem)
        quickSwitcherMenuItem = quickSwitcherItem
        draftMenu.addItem(.separator())
        let nextDraftItem = NSMenuItem(
            title: "Next Message",
            action: #selector(selectNextDraft),
            keyEquivalent: ""
        )
        nextDraftItem.target = self
        apply(configStore.configuration.nextDraftShortcut, to: nextDraftItem)
        draftMenu.addItem(nextDraftItem)
        nextDraftMenuItem = nextDraftItem

        let previousDraftItem = NSMenuItem(
            title: "Previous Message",
            action: #selector(selectPreviousDraft),
            keyEquivalent: ""
        )
        previousDraftItem.target = self
        apply(configStore.configuration.previousDraftShortcut, to: previousDraftItem)
        draftMenu.addItem(previousDraftItem)
        previousDraftMenuItem = previousDraftItem
        draftMenu.addItem(.separator())
        let historyItem = NSMenuItem(title: "Archive History…", action: #selector(openArchiveHistory), keyEquivalent: "")
        historyItem.target = self
        draftMenu.addItem(historyItem)
        draftMenu.addItem(.separator())
        let polishItem = NSMenuItem(title: "Polish", action: #selector(polishDraft), keyEquivalent: "")
        polishItem.target = self
        apply(configStore.configuration.polishInputShortcut, to: polishItem)
        draftMenu.addItem(polishItem)
        polishMenuItem = polishItem
        let translationMenuActions = TranslationMenuActions(
            canTranslate: { [weak self] in
                self?.canEditCurrentDraft == true && self?.viewModel?.canPerformTranslationCommand == true
            },
            translateHandler: { [weak self] in self?.viewModel?.performTranslationCommand() }
        )
        self.translationMenuActions = translationMenuActions
        let translateItem = translationMenuActions.makeTranslateMenuItem(
            shortcut: configStore.configuration.translateShortcut
        )
        draftMenu.addItem(translateItem)
        translateMenuItem = translateItem
        draftMenuItem.submenu = draftMenu
        mainMenu.addItem(draftMenuItem)

        let windowMenuItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(
            title: "Minimize",
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        ))
        windowMenu.addItem(
            NSMenuItem(
                title: "Zoom",
                action: #selector(NSWindow.performZoom(_:)),
                keyEquivalent: ""
            )
        )
        windowMenu.addItem(.separator())
        let closeWindowItem = NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(closeWindowItem)
        windowMenu.addItem(.separator())
        let resetMainWindowItem = NSMenuItem(
            title: "Reset Main Window Position and Size",
            action: #selector(resetMainWindow),
            keyEquivalent: ""
        )
        resetMainWindowItem.target = self
        apply(configStore.configuration.resetWindowShortcut, to: resetMainWindowItem)
        windowMenu.addItem(resetMainWindowItem)
        resetMainWindowMenuItem = resetMainWindowItem
        windowMenu.addItem(.separator())
        let showEditorItem = NSMenuItem(title: "Show Writing Workspace", action: #selector(showEditorWindow), keyEquivalent: "")
        showEditorItem.target = self
        windowMenu.addItem(showEditorItem)
        windowMenu.addItem(NSMenuItem(title: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: ""))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    private func configureAppearance() {
        configStore.$configuration
            .removeDuplicates {
                $0.appearanceMode == $1.appearanceMode
                    && $0.translucentPanels == $1.translucentPanels
                    && $0.editorZoomPercentage == $1.editorZoomPercentage
            }
            .sink { ZDraftAppearance.shared.apply($0) }
            .store(in: &cancellables)
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // Use an explicit, versioned identity so macOS does not reuse a corrupted
        // automatically generated Control Center record such as `Item-0`.
        item.autosaveName = ApplicationEnvironment.current.statusItemAutosaveName
        let image = statusBarIcon()

        item.button?.image = image
        item.button?.imagePosition = .imageOnly
        item.button?.target = self
        item.button?.action = #selector(showEditorFromStatusItem)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
    }

    private func configureShortcuts() {
        configStore.$configuration
            .sink { [weak self] config in
                guard let self else { return }
                if let item = newDraftMenuItem { apply(config.newDraftShortcut, to: item) }
                if let item = polishMenuItem { apply(config.polishInputShortcut, to: item) }
                if let item = toggleToDoMenuItem { apply(config.toggleToDoShortcut, to: item) }
                if let item = quickSwitcherMenuItem { apply(config.quickSwitcherShortcut, to: item) }
            }
            .store(in: &cancellables)

        configStore.$configuration
            .map(\.translateShortcut)
            .removeDuplicates()
            .sink { [weak self] shortcut in
                if let self, let menuItem = self.translateMenuItem {
                    self.translationMenuActions?.apply(shortcut, to: menuItem)
                }
            }
            .store(in: &cancellables)

        configStore.$configuration
            .map(\.resetWindowShortcut)
            .removeDuplicates()
            .sink { [weak self] shortcut in
                if let menuItem = self?.resetMainWindowMenuItem {
                    self?.apply(shortcut, to: menuItem)
                }
            }
            .store(in: &cancellables)

        configStore.$configuration
            .map(\.nextDraftShortcut)
            .removeDuplicates()
            .sink { [weak self] shortcut in
                if let menuItem = self?.nextDraftMenuItem {
                    self?.apply(shortcut, to: menuItem)
                }
            }
            .store(in: &cancellables)

        configStore.$configuration
            .map(\.previousDraftShortcut)
            .removeDuplicates()
            .sink { [weak self] shortcut in
                if let menuItem = self?.previousDraftMenuItem {
                    self?.apply(shortcut, to: menuItem)
                }
            }
            .store(in: &cancellables)
    }

    private func apply(_ shortcut: KeyboardShortcutConfiguration, to menuItem: NSMenuItem) {
        menuItem.keyEquivalent = shortcut.menuKeyEquivalent ?? ""
        menuItem.keyEquivalentModifierMask = shortcut.menuModifierFlags.map(NSEvent.ModifierFlags.init(rawValue:)) ?? []
    }

    private func statusBarIcon() -> NSImage? {
        let templateURL = Bundle.main.url(
            forResource: Self.statusBarTemplateIconName,
            withExtension: "png"
        )
        let sourceImage = templateURL.flatMap(NSImage.init(contentsOf:))
            ?? NSImage(named: "zdraft")
            ?? NSApp.applicationIconImage
        guard let image = sourceImage?.copy() as? NSImage else { return nil }

        image.size = Self.statusBarIconSize
        image.isTemplate = true
        image.accessibilityDescription = ApplicationEnvironment.current.displayName
        return image
    }

    @objc private func showEditorFromStatusItem(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showStatusMenu()
            return
        }

        showEditorWindow()
    }

    private func showStatusMenu() {
        appUsageSessionTracker?.checkpoint()
        let menu = NSMenu()
        menu.addItem(NSMenuItem(
            title: writingWindowState.isPresented ? "Show Writing Window" : "Open \(ApplicationEnvironment.current.displayName)",
            action: #selector(showEditorWindow),
            keyEquivalent: ""
        ))

        if let period = configStore.configuration.menuBarUsageSummary.period {
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: period.label, action: nil, keyEquivalent: ""))
            if let usageStatisticsStore {
                if usageStatisticsStore.lastError != nil {
                    menu.addItem(NSMenuItem(title: "Writing activity is unavailable", action: nil, keyEquivalent: ""))
                } else {
                    let summary = usageStatisticsStore.statistics.summary(for: period)
                    for line in summary.menuLines {
                        menu.addItem(NSMenuItem(title: line, action: nil, keyEquivalent: ""))
                    }
                }
            }
            menu.addItem(NSMenuItem(title: "View writing activity…", action: #selector(openUsageFromMenu), keyEquivalent: ""))
        }

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        if updates.isEnabled {
            menu.addItem(NSMenuItem(title: updates.actionTitle, action: #selector(updateApplication), keyEquivalent: ""))
        }
        menu.addItem(.separator())
        menu.addItem(
            NSMenuItem(
                title: "Quit \(ApplicationEnvironment.current.displayName)",
                action: #selector(quit),
                keyEquivalent: "q"
            )
        )

        for item in menu.items {
            item.target = self
        }

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func openUsageFromMenu() {
        settingsNavigation.showUsage(configStore.configuration.menuBarUsageSummary.period ?? .today)
        showSettings()
    }

    @objc private func showEditorWindow() {
        if writingWindowState.isPresented { writingWindowController?.show() }
        else { mainWindowController?.show() }
    }

    private func openWritingWindow(draftID: UUID) {
        guard let viewModel else { return }
        if writingWindowController == nil {
            writingWindowController = WritingWindowController(
                viewModel: viewModel,
                documentState: documentState,
                writingWindowState: writingWindowState,
                onHideMain: { [weak self] in self?.mainWindowController?.hide() },
                onReturnToMain: { [weak self] in self?.mainWindowController?.show() },
                openProviderSettings: { [weak self] in self?.showProviderSettings() }
            )
        }
        writingWindowController?.open(draftID: draftID)
    }

    @objc private func openSettings() {
        showSettings()
    }

    @objc private func resetMainWindow() {
        guard canUseWorkspace else { return }
        mainWindowController?.resetPlacementAndSize()
    }

    private var canUseWorkspace: Bool {
        !writingWindowState.isPresented && mainWindowController?.isKeyWindow == true && NSApp.keyWindow?.attachedSheet == nil
            && NSApp.modalWindow == nil
    }

    private var canManageDrafts: Bool {
        canUseWorkspace && viewModel?.presentedSearch == nil
    }

    private var canEditCurrentDraft: Bool {
        ((mainWindowController?.isKeyWindow == true && viewModel?.isShowingToDos == false && viewModel?.presentedSearch == nil)
            || writingWindowController?.isKeyWindow == true)
            && NSApp.keyWindow?.attachedSheet == nil && NSApp.modalWindow == nil
    }

    private var canActOnSessionMessages: Bool {
        canManageDrafts && viewModel?.isShowingToDos == false
    }

    @objc private func polishDraft() {
        guard canEditCurrentDraft, viewModel?.hasDraftContent == true else { return }
        viewModel?.polishInput()
    }

    @objc private func newDraft() {
        guard canManageDrafts else { return }
        viewModel?.createSourceDraft()
    }

    @objc private func archiveDraft() {
        guard canActOnSessionMessages, let id = viewModel?.selectedSourceDraftID else { return }
        viewModel?.archiveSourceDraft(id)
    }

    @objc private func toggleSelectedDraftToDo() {
        guard canEditCurrentDraft, viewModel?.selectedSourceDraftID != nil else { return }
        viewModel?.toggleSelectedDraftToDo()
    }

    @objc private func toggleQuickSwitcher() {
        guard canUseWorkspace else { return }
        viewModel?.toggleQuickSwitcher()
    }

    @objc private func selectNextDraft() {
        guard canActOnSessionMessages else { return }
        viewModel?.selectNextSourceDraft()
    }

    @objc private func selectPreviousDraft() {
        guard canActOnSessionMessages else { return }
        viewModel?.selectPreviousSourceDraft()
    }

    @objc private func updateApplication() {
        updates.performAction()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(updateApplication) {
            menuItem.title = updates.actionTitle
            return updates.canPerformAction
        }
        if menuItem.action == #selector(resetMainWindow) {
            return canUseWorkspace
        }
        if menuItem.action == #selector(newDraft) {
            return canManageDrafts && viewModel?.canCreateSourceDraft == true
        }
        if menuItem.action == #selector(archiveDraft) {
            guard canActOnSessionMessages, let id = viewModel?.selectedSourceDraftID else { return false }
            return viewModel?.canArchiveSourceDraft(id) == true
        }
        if menuItem.action == #selector(toggleSelectedDraftToDo) {
            guard let id = viewModel?.selectedSourceDraftID,
                  let draft = viewModel?.sourceDrafts.first(where: { $0.id == id }) else {
                menuItem.title = "Mark as To Do"
                return false
            }
            menuItem.title = draft.isToDo ? "Mark as Done" : "Mark as To Do"
            return canEditCurrentDraft
        }
        if menuItem.action == #selector(toggleQuickSwitcher) {
            return canUseWorkspace
        }
        if menuItem.action == #selector(undoTextEdit) {
            return focusedTextUndoManager?.canUndo == true
        }
        if menuItem.action == #selector(redoTextEdit) {
            return focusedTextUndoManager?.canRedo == true
        }
        if menuItem.action == #selector(polishDraft) {
            return canEditCurrentDraft && viewModel?.hasDraftContent == true && viewModel?.polishInProgress != true
        }
        if menuItem.action == #selector(openArchiveHistory) {
            return !writingWindowState.isPresented
        }
        if menuItem.action == #selector(selectNextDraft)
            || menuItem.action == #selector(selectPreviousDraft) {
            return canActOnSessionMessages && (viewModel?.messagesInSelectedSession.count ?? 0) > 1
        }
        return true
    }

    // Resolve the manager at action time so Undo always belongs to the currently edited text.
    private var focusedTextUndoManager: UndoManager? {
        guard let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
              textView.isEditable, !textView.hasMarkedText() else { return nil }
        return textView.undoManager
    }

    @objc private func undoTextEdit() {
        focusedTextUndoManager?.undo()
    }

    @objc private func redoTextEdit() {
        focusedTextUndoManager?.redo()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func showProviderSettings() {
        settingsNavigation.selectedTab = .providers
        showSettings()
    }

    @objc private func openArchiveHistory() {
        guard !writingWindowState.isPresented, let viewModel else { return }
        if mainWindowController?.isKeyWindow != true { mainWindowController?.show() }
        viewModel.presentSearch(.archiveHistory)
    }

    private func showSettings() {
        guard let usageStatisticsStore, let viewModel, let localDatabase, let sourceDraftStore else { return }
        if settingsController == nil {
            let transfer = WorkspaceTransfer(
                database: localDatabase, drafts: sourceDraftStore, config: configStore, usage: usageStatisticsStore,
                commitEditing: { viewModel.commitDraftEditing?() != false },
                checkpoint: { [weak self] in self?.appUsageSessionTracker?.checkpoint() },
                didReplace: { [weak self] in self?.reloadImportedWorkspace() }
            )
            settingsController = SettingsWindowController(
                rootView: SettingsView(
                    configStore: configStore,
                    usageStatisticsStore: usageStatisticsStore,
                    editorViewModel: viewModel,
                    providerSettings: providerSettings,
                    navigation: settingsNavigation,
                    localDatabase: localDatabase,
                    updates: updates,
                    transfer: transfer,
                    showEditor: { [weak self] in self?.showEditorWindow() }
                )
            )
        }

        settingsController?.show()
    }
}
