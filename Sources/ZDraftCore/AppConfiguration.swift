import Foundation

public struct AppConfiguration: Codable, Equatable, Sendable {
    public static let defaultSessionSidebarWidth = 224
    public static let minimumSessionSidebarWidth = 176
    public static let maximumSessionSidebarWidth = 320
    public static let defaultEditorZoomPercentage = 100
    public static let minimumEditorZoomPercentage = 80
    public static let maximumEditorZoomPercentage = 200
    public static let editorZoomStep = 10

    public var appearanceMode: AppAppearanceMode
    public var translucentPanels: Bool
    public var editorZoomPercentage: Int
    public var menuBarUsageSummary: MenuBarUsageSummary
    public var copyGeneratedResultToClipboard: Bool
    public var translationTargetLanguage: TranslationLanguage
    public var writingPreferences: String
    public var polishVocabulary: [PolishVocabularyEntry]
    public var panelSizePreference: PanelSizePreference
    public var mainWindowFloatsAboveOthers: Bool
    public var sessionSidebarWidth: Int
    public var isSessionSidebarCollapsed: Bool
    public var showToDosFirst: Bool
    public var resetWindowShortcut: KeyboardShortcutConfiguration
    public var translateShortcut: KeyboardShortcutConfiguration
    public var polishInputShortcut: KeyboardShortcutConfiguration
    public var nextDraftShortcut: KeyboardShortcutConfiguration
    public var previousDraftShortcut: KeyboardShortcutConfiguration
    public var newDraftShortcut: KeyboardShortcutConfiguration
    public var quickSwitcherShortcut: KeyboardShortcutConfiguration
    public var toggleToDoShortcut: KeyboardShortcutConfiguration

    public init(
        appearanceMode: AppAppearanceMode = .system,
        translucentPanels: Bool = true,
        editorZoomPercentage: Int = Self.defaultEditorZoomPercentage,
        menuBarUsageSummary: MenuBarUsageSummary = .today,
        copyGeneratedResultToClipboard: Bool = true,
        translationTargetLanguage: TranslationLanguage = .default,
        writingPreferences: String = "",
        polishVocabulary: [PolishVocabularyEntry] = [],
        panelSizePreference: PanelSizePreference = PanelPresentation.defaultSizePreference,
        mainWindowFloatsAboveOthers: Bool = false,
        sessionSidebarWidth: Int = Self.defaultSessionSidebarWidth,
        isSessionSidebarCollapsed: Bool = false,
        showToDosFirst: Bool = false,
        resetWindowShortcut: KeyboardShortcutConfiguration = .defaultResetWindowShortcut,
        translateShortcut: KeyboardShortcutConfiguration = .defaultTranslateShortcut,
        polishInputShortcut: KeyboardShortcutConfiguration = .defaultPolishInputShortcut,
        nextDraftShortcut: KeyboardShortcutConfiguration = .defaultNextDraftShortcut,
        previousDraftShortcut: KeyboardShortcutConfiguration = .defaultPreviousDraftShortcut,
        newDraftShortcut: KeyboardShortcutConfiguration = .defaultNewDraftShortcut,
        quickSwitcherShortcut: KeyboardShortcutConfiguration = .defaultQuickSwitcherShortcut,
        toggleToDoShortcut: KeyboardShortcutConfiguration = .defaultToggleToDoShortcut
    ) {
        self.appearanceMode = appearanceMode
        self.translucentPanels = translucentPanels
        self.editorZoomPercentage = Self.normalizedEditorZoomPercentage(editorZoomPercentage)
        self.menuBarUsageSummary = menuBarUsageSummary
        self.copyGeneratedResultToClipboard = copyGeneratedResultToClipboard
        self.translationTargetLanguage = translationTargetLanguage
        self.writingPreferences = writingPreferences.trimmingCharacters(in: .whitespacesAndNewlines)
        self.polishVocabulary = PolishVocabularyEntry.sanitized(polishVocabulary)
        self.panelSizePreference = PanelPresentation.normalized(panelSizePreference)
        self.mainWindowFloatsAboveOthers = mainWindowFloatsAboveOthers
        self.sessionSidebarWidth = Self.normalizedSessionSidebarWidth(sessionSidebarWidth)
        self.isSessionSidebarCollapsed = isSessionSidebarCollapsed
        self.showToDosFirst = showToDosFirst
        self.resetWindowShortcut = resetWindowShortcut
        self.translateShortcut = Self.nonConflictingTranslateShortcut(
            translateShortcut,
            resetWindowShortcut: self.resetWindowShortcut
        )
        self.polishInputShortcut = Self.nonConflictingPolishInputShortcut(
            polishInputShortcut,
            resetWindowShortcut: self.resetWindowShortcut,
            translateShortcut: self.translateShortcut
        )
        self.nextDraftShortcut = Self.nonConflictingNextDraftShortcut(
            nextDraftShortcut,
            existingShortcuts: [
                self.resetWindowShortcut,
                self.translateShortcut,
                self.polishInputShortcut
            ]
        )
        self.previousDraftShortcut = Self.nonConflictingPreviousDraftShortcut(
            previousDraftShortcut,
            existingShortcuts: [
                self.resetWindowShortcut,
                self.translateShortcut,
                self.polishInputShortcut,
                self.nextDraftShortcut
            ]
        )
        self.newDraftShortcut = newDraftShortcut
        self.quickSwitcherShortcut = quickSwitcherShortcut
        self.toggleToDoShortcut = toggleToDoShortcut
        normalizeNewDraftShortcut()
        normalizeWorkspaceShortcuts()
    }

    public static let `default` = AppConfiguration()

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case appearanceMode
        case translucentPanels
        case editorZoomPercentage
        case menuBarUsageSummary
        case copyGeneratedResultToClipboard
        case translationTargetLanguage
        case writingPreferences
        case polishVocabulary
        case panelSizePreference
        case mainWindowFloatsAboveOthers
        case sessionSidebarWidth
        case isSessionSidebarCollapsed
        case showToDosFirst
        case resetWindowShortcut
        case translateShortcut
        case polishInputShortcut
        case nextDraftShortcut
        case previousDraftShortcut
        case newDraftShortcut
        case quickSwitcherShortcut
        case toggleToDoShortcut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if decoder.userInfo[.workspaceImport] != nil {
            for key in CodingKeys.allCases where try container.decodeNil(forKey: key) {
                throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Missing setting.")
            }
            _ = try container.decode([PolishVocabularyEntry].self, forKey: .polishVocabulary)
        }
        appearanceMode = (try? container.decode(AppAppearanceMode.self, forKey: .appearanceMode))
            ?? .system
        translucentPanels = (try? container.decode(Bool.self, forKey: .translucentPanels)) ?? true
        editorZoomPercentage = Self.normalizedEditorZoomPercentage(
            (try? container.decode(Int.self, forKey: .editorZoomPercentage)) ?? Self.defaultEditorZoomPercentage
        )
        menuBarUsageSummary = (try? container.decode(MenuBarUsageSummary.self, forKey: .menuBarUsageSummary)) ?? .today
        copyGeneratedResultToClipboard = try container.decodeIfPresent(
            Bool.self,
            forKey: .copyGeneratedResultToClipboard
        ) ?? true
        translationTargetLanguage = (
            try? container.decode(TranslationLanguage.self, forKey: .translationTargetLanguage)
        ) ?? .default
        writingPreferences = try container.decodeIfPresent(String.self, forKey: .writingPreferences) ?? ""
        polishVocabulary = PolishVocabularyEntry.sanitized(
            (try? container.decodeIfPresent([PolishVocabularyEntry].self, forKey: .polishVocabulary)) ?? []
        )
        resetWindowShortcut = try container.decodeIfPresent(
            KeyboardShortcutConfiguration.self,
            forKey: .resetWindowShortcut
        ) ?? .defaultResetWindowShortcut
        let persistedTranslateShortcut = try container.decodeIfPresent(
            KeyboardShortcutConfiguration.self,
            forKey: .translateShortcut
        ) ?? .defaultTranslateShortcut
        let decodedTranslateShortcut = persistedTranslateShortcut == .legacyDefaultTranslateShortcut
            ? .defaultTranslateShortcut
            : persistedTranslateShortcut
        translateShortcut = Self.nonConflictingTranslateShortcut(
            decodedTranslateShortcut,
            resetWindowShortcut: resetWindowShortcut
        )
        let persistedPolishInputShortcut = try container.decodeIfPresent(
            KeyboardShortcutConfiguration.self,
            forKey: .polishInputShortcut
        ) ?? .defaultPolishInputShortcut
        let decodedPolishInputShortcut = KeyboardShortcutConfiguration
            .legacyDefaultPolishInputShortcuts
            .contains(persistedPolishInputShortcut)
            ? .defaultPolishInputShortcut
            : persistedPolishInputShortcut
        polishInputShortcut = Self.nonConflictingPolishInputShortcut(
            decodedPolishInputShortcut,
            resetWindowShortcut: resetWindowShortcut,
            translateShortcut: translateShortcut
        )
        let decodedNextDraftShortcut = try container.decodeIfPresent(
            KeyboardShortcutConfiguration.self,
            forKey: .nextDraftShortcut
        ) ?? .defaultNextDraftShortcut
        nextDraftShortcut = Self.nonConflictingNextDraftShortcut(
            decodedNextDraftShortcut,
            existingShortcuts: [
                resetWindowShortcut,
                translateShortcut,
                polishInputShortcut
            ]
        )
        let decodedPreviousDraftShortcut = try container.decodeIfPresent(
            KeyboardShortcutConfiguration.self,
            forKey: .previousDraftShortcut
        ) ?? .defaultPreviousDraftShortcut
        previousDraftShortcut = Self.nonConflictingPreviousDraftShortcut(
            decodedPreviousDraftShortcut,
            existingShortcuts: [
                resetWindowShortcut,
                translateShortcut,
                polishInputShortcut,
                nextDraftShortcut
            ]
        )
        newDraftShortcut = try container.decodeIfPresent(
            KeyboardShortcutConfiguration.self,
            forKey: .newDraftShortcut
        ) ?? .defaultNewDraftShortcut
        quickSwitcherShortcut = try container.decodeIfPresent(
            KeyboardShortcutConfiguration.self,
            forKey: .quickSwitcherShortcut
        ) ?? .defaultQuickSwitcherShortcut
        toggleToDoShortcut = try container.decodeIfPresent(
            KeyboardShortcutConfiguration.self,
            forKey: .toggleToDoShortcut
        ) ?? .defaultToggleToDoShortcut
        panelSizePreference = PanelPresentation.normalized(
            try container.decodeIfPresent(
                PanelSizePreference.self,
                forKey: .panelSizePreference
            ) ?? PanelPresentation.defaultSizePreference
        )
        mainWindowFloatsAboveOthers = try container.decodeIfPresent(Bool.self, forKey: .mainWindowFloatsAboveOthers) ?? false
        sessionSidebarWidth = Self.normalizedSessionSidebarWidth(
            try container.decodeIfPresent(Int.self, forKey: .sessionSidebarWidth)
                ?? Self.defaultSessionSidebarWidth
        )
        isSessionSidebarCollapsed = try container.decodeIfPresent(
            Bool.self, forKey: .isSessionSidebarCollapsed
        ) ?? false
        showToDosFirst = try container.decodeIfPresent(Bool.self, forKey: .showToDosFirst) ?? false
        normalizeNewDraftShortcut()
        normalizeWorkspaceShortcuts()
    }

    public static func normalizedSessionSidebarWidth(_ width: Int) -> Int {
        min(max(width, minimumSessionSidebarWidth), maximumSessionSidebarWidth)
    }

    public static func normalizedEditorZoomPercentage(_ percentage: Int) -> Int {
        min(max(percentage, minimumEditorZoomPercentage), maximumEditorZoomPercentage)
    }

    private mutating func normalizeNewDraftShortcut() {
        guard newDraftShortcut.isAssigned else { return }
        let occupied = [resetWindowShortcut, translateShortcut, polishInputShortcut,
                        nextDraftShortcut, previousDraftShortcut]
        let candidates = [newDraftShortcut, .defaultNewDraftShortcut] + [UInt16(45), 13, 17, 2].map {
            KeyboardShortcutConfiguration(keyCode: $0, modifierFlags: KeyboardShortcutConfiguration.commandModifierFlag | KeyboardShortcutConfiguration.optionModifierFlag | KeyboardShortcutConfiguration.shiftModifierFlag)
        }
        newDraftShortcut = candidates.first {
            $0.isValid && !$0.isReservedApplicationShortcut && !occupied.contains(where: $0.conflicts)
        } ?? .defaultNewDraftShortcut
    }

    private static func nonConflictingTranslateShortcut(
        _ shortcut: KeyboardShortcutConfiguration,
        resetWindowShortcut: KeyboardShortcutConfiguration
    ) -> KeyboardShortcutConfiguration {
        let existingShortcuts = [resetWindowShortcut]
        guard !existingShortcuts.contains(where: shortcut.conflicts) else {
            let defaultShortcut = KeyboardShortcutConfiguration.defaultTranslateShortcut
            guard existingShortcuts.contains(where: defaultShortcut.conflicts) else {
                return defaultShortcut
            }
            return .fallbackTranslateShortcut
        }
        return shortcut
    }

    private static func nonConflictingPolishInputShortcut(
        _ shortcut: KeyboardShortcutConfiguration,
        resetWindowShortcut: KeyboardShortcutConfiguration,
        translateShortcut: KeyboardShortcutConfiguration
    ) -> KeyboardShortcutConfiguration {
        let existingShortcuts = [resetWindowShortcut, translateShortcut]
        guard !existingShortcuts.contains(where: shortcut.conflicts) else {
            let defaultShortcut = KeyboardShortcutConfiguration.defaultPolishInputShortcut
            guard existingShortcuts.contains(where: defaultShortcut.conflicts) else {
                return defaultShortcut
            }
            return .fallbackPolishInputShortcut
        }
        return shortcut
    }

    private static func nonConflictingNextDraftShortcut(
        _ shortcut: KeyboardShortcutConfiguration,
        existingShortcuts: [KeyboardShortcutConfiguration]
    ) -> KeyboardShortcutConfiguration {
        nonConflictingShortcut(
            shortcut,
            defaultShortcut: .defaultNextDraftShortcut,
            fallbackShortcut: .fallbackNextDraftShortcut,
            existingShortcuts: existingShortcuts
        )
    }

    private static func nonConflictingPreviousDraftShortcut(
        _ shortcut: KeyboardShortcutConfiguration,
        existingShortcuts: [KeyboardShortcutConfiguration]
    ) -> KeyboardShortcutConfiguration {
        nonConflictingShortcut(
            shortcut,
            defaultShortcut: .defaultPreviousDraftShortcut,
            fallbackShortcut: .fallbackPreviousDraftShortcut,
            existingShortcuts: existingShortcuts
        )
    }

    private static func nonConflictingShortcut(
        _ shortcut: KeyboardShortcutConfiguration,
        defaultShortcut: KeyboardShortcutConfiguration,
        fallbackShortcut: KeyboardShortcutConfiguration,
        existingShortcuts: [KeyboardShortcutConfiguration]
    ) -> KeyboardShortcutConfiguration {
        guard !existingShortcuts.contains(where: shortcut.conflicts) else {
            guard existingShortcuts.contains(where: defaultShortcut.conflicts) else {
                return defaultShortcut
            }
            return fallbackShortcut
        }
        return shortcut
    }

    private mutating func normalizeWorkspaceShortcuts() {
        let fallbackFlags = KeyboardShortcutConfiguration.commandModifierFlag
            | KeyboardShortcutConfiguration.optionModifierFlag
            | KeyboardShortcutConfiguration.shiftModifierFlag
        var occupied = [
            resetWindowShortcut, translateShortcut, polishInputShortcut,
            nextDraftShortcut, previousDraftShortcut, newDraftShortcut,
        ]
        if quickSwitcherShortcut.isAssigned {
            let candidates = [
                quickSwitcherShortcut,
                .defaultQuickSwitcherShortcut,
                KeyboardShortcutConfiguration(keyCode: KeyboardShortcutConfiguration.kKeyCode, modifierFlags: fallbackFlags),
            ]
            quickSwitcherShortcut = candidates.first {
                $0.isValid && !$0.isReservedApplicationShortcut && !occupied.contains(where: $0.conflicts)
            } ?? .unassigned
            occupied.append(quickSwitcherShortcut)
        }
        if toggleToDoShortcut.isAssigned {
            let candidates = [
                toggleToDoShortcut,
                .defaultToggleToDoShortcut,
                KeyboardShortcutConfiguration(keyCode: KeyboardShortcutConfiguration.dKeyCode, modifierFlags: fallbackFlags),
            ]
            toggleToDoShortcut = candidates.first {
                $0.isValid && !$0.isReservedApplicationShortcut && !occupied.contains(where: $0.conflicts)
            } ?? .unassigned
        }
    }

    /// Settings pages save independently; unrelated preferences must keep the latest shortcuts.
    public mutating func preserveShortcuts(from configuration: AppConfiguration) {
        resetWindowShortcut = configuration.resetWindowShortcut
        polishInputShortcut = configuration.polishInputShortcut
        translateShortcut = configuration.translateShortcut
        newDraftShortcut = configuration.newDraftShortcut
        nextDraftShortcut = configuration.nextDraftShortcut
        previousDraftShortcut = configuration.previousDraftShortcut
        quickSwitcherShortcut = configuration.quickSwitcherShortcut
        toggleToDoShortcut = configuration.toggleToDoShortcut
    }

}
