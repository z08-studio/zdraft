import AppKit
import Combine
import Foundation
import Darwin
import ZDraftCore

@MainActor
final class ConfigStore: ObservableObject {
    @Published var configuration: AppConfiguration
    @Published private(set) var lastError: String?
    let environment: ApplicationEnvironment

    private let fileURL: URL
    private var persistedConfiguration: AppConfiguration
    private let writeConfiguration: (AppConfiguration, URL) throws -> Void

    init(
        fileURL: URL? = nil,
        environment: ApplicationEnvironment = .current,
        writer: ((AppConfiguration, URL) throws -> Void)? = nil
    ) {
        let fileURL = fileURL ?? environment.applicationSupportDirectoryURL.appending(path: "config.json")
        self.fileURL = fileURL
        self.environment = environment
        self.writeConfiguration = writer ?? Self.writeConfiguration
        let loaded = Self.load(from: fileURL, environment: environment)
        var loadedConfiguration = loaded.configuration
        let migratedPointSize = Self.migratePointBasedPanelSize(in: &loadedConfiguration)
        configuration = loadedConfiguration
        persistedConfiguration = loadedConfiguration

        if Self.configExists(at: fileURL) {
            do {
                let needsMigrationRewrite = Self.needsMigrationRewrite(at: fileURL)
                try Self.secureExistingStorage(at: fileURL)
                if migratedPointSize || loaded.migratedShortcuts || needsMigrationRewrite {
                    save()
                }
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    @discardableResult
    func save() -> Bool { save(configuration) }

    @discardableResult
    func saveShortcuts(from draft: AppConfiguration) -> Bool {
        var candidate = configuration
        candidate.preserveShortcuts(from: draft)
        return save(candidate)
    }

    func save(_ candidate: AppConfiguration) -> Bool {
        do {
            try validate(candidate)
        } catch {
            lastError = error.localizedDescription
            configuration = persistedConfiguration
            return false
        }
        do {
            try writeConfiguration(candidate, fileURL)
        } catch {
            lastError = "Could not save settings: \(error.localizedDescription)"
            configuration = persistedConfiguration
            return false
        }
        publish(candidate)
        return true
    }

    func importSettings(_ candidate: AppConfiguration, during replacement: (() throws -> Void) throws -> Void) throws {
        try validate(candidate)
        // Publish only after the workspace transaction succeeds. Observers may write settings themselves.
        var wroteSettings = false
        do {
            try replacement {
                try writeConfiguration(candidate, fileURL)
                wroteSettings = true
            }
        } catch {
            // SQLite can still reject COMMIT after the atomic settings write (for example, disk full).
            if wroteSettings { try writeConfiguration(persistedConfiguration, fileURL) }
            throw error
        }
        publish(candidate)
    }

    private func publish(_ candidate: AppConfiguration) {
        persistedConfiguration = candidate
        configuration = candidate
        lastError = nil
    }

    private func validate(_ candidate: AppConfiguration) throws {
        try PolishConfiguration.validatePreferences(candidate.writingPreferences, vocabulary: candidate.polishVocabulary)
        let changedActions = ShortcutAction.allCases.filter {
            candidate[keyPath: $0.keyPath] != persistedConfiguration[keyPath: $0.keyPath]
        }
        guard !changedActions.isEmpty else { return }
        let issues = ShortcutValidation.issues(in: candidate, systemShortcuts: ShortcutValidation.enabledSystemShortcuts())
        if let action = changedActions.first(where: { issues[$0] != nil }), let issue = issues[action] {
            throw LocalDatabaseError.operationFailed("\(action.title): \(issue)")
        }
    }

    private static func writeConfiguration(_ configuration: AppConfiguration, to fileURL: URL) throws {
        try PolishConfiguration.validatePreferences(
            configuration.writingPreferences,
            vocabulary: configuration.polishVocabulary
        )
        try writePrivateConfiguration(JSONEncoder().encode(configuration), to: fileURL)
    }

    nonisolated static func writePrivateConfiguration(_ data: Data, to fileURL: URL) throws {
        // Apply permissions before the atomic rename, so a failure never publishes a partial file.
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        let temporaryURL = directoryURL.appending(path: ".config-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        try data.write(to: temporaryURL, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporaryURL.path)
        guard rename(temporaryURL.path, fileURL.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private static func load(from fileURL: URL, environment: ApplicationEnvironment) -> (configuration: AppConfiguration, migratedShortcuts: Bool) {
        if let data = try? Data(contentsOf: fileURL),
           var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            // Release content commands before conflict normalization can replace their bindings.
            let retiredContentShortcut = retireContentShortcuts(in: &object)
            let environmentActions: [(ShortcutAction, String)] = [
                (.resetWindow, "resetWindowShortcut"),
            ]
            var migratedActions: [ShortcutAction] = []
            for (action, key) in environmentActions {
                let needsMigration = storedShortcut(in: object[key]).map {
                    shouldMigrate($0, for: action)
                } == true
                if object[key] == nil || needsMigration {
                    // Remove migrating keys before the decoder normalizes conflicts, so a
                    // new default cannot rewrite an existing custom editor command.
                    object[key] = ["modifierFlags": 0]
                    migratedActions.append(action)
                }
            }
            if let preparedData = try? JSONSerialization.data(withJSONObject: object),
               var configuration = try? JSONDecoder().decode(AppConfiguration.self, from: preparedData) {
                for action in migratedActions {
                    configuration[keyPath: action.keyPath] = action.defaultShortcut(in: environment)
                }
                // A migrated default must never replace another action's explicit custom key.
                // Leave this action available through the UI if its default is already occupied.
                for action in migratedActions {
                    if ShortcutAction.allCases.contains(where: {
                        $0 != action && configuration[keyPath: $0.keyPath] == configuration[keyPath: action.keyPath]
                    }) {
                        configuration[keyPath: action.keyPath] = .unassigned
                    }
                }
                // Legacy custom commands must also release the standard window keys.
                var retiredWindowShortcut = false
                for action in ShortcutAction.allCases where configuration[keyPath: action.keyPath].isReservedWindowShortcut {
                    configuration[keyPath: action.keyPath] = .unassigned
                    retiredWindowShortcut = true
                }
                return (configuration, !migratedActions.isEmpty || retiredWindowShortcut || retiredContentShortcut)
            }
        }

        return (AppConfiguration(
            resetWindowShortcut: environment.defaultResetWindowShortcut
        ), false)
    }

    private static func retireContentShortcuts(in object: inout [String: Any]) -> Bool {
        var retired = false
        let commandKeys = ["resetWindowShortcut", "translateShortcut", "polishInputShortcut",
                           "nextDraftShortcut", "previousDraftShortcut", "newDraftShortcut",
                           "quickSwitcherShortcut", "toggleToDoShortcut"]
        for key in commandKeys {
            guard let shortcut = storedShortcut(in: object[key]) else { continue }
            // The old Reset Window default migrates to Option-Command-0 below.
            if key == "resetWindowShortcut", shouldMigrate(shortcut, for: .resetWindow) { continue }
            guard shortcut == .findShortcut || shortcut.isReservedZoomShortcut else { continue }
            object[key] = ["modifierFlags": 0]
            retired = true
        }
        for key in ["cloudCompletionEnabled", "inlineAssistPaused", "completionPausedBundleIdentifiers",
                    "completionUseCurrentWindowContext", "inlineShortcuts"] {
            if object.removeValue(forKey: key) != nil { retired = true }
        }
        return retired
    }

    private static func storedShortcut(in object: Any?) -> KeyboardShortcutConfiguration? {
        guard let object, JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(KeyboardShortcutConfiguration.self, from: data)
    }

    private static func shouldMigrate(
        _ shortcut: KeyboardShortcutConfiguration,
        for action: ShortcutAction
    ) -> Bool {
        let control = KeyboardShortcutConfiguration.controlModifierFlag
        let shift = KeyboardShortcutConfiguration.shiftModifierFlag
        switch action {
        case .resetWindow:
            return shortcut.keyCode == KeyboardShortcutConfiguration.zeroKeyCode
                && [control, control | shift, KeyboardShortcutConfiguration.commandModifierFlag].contains(shortcut.modifierFlags)
        default:
            return false
        }
    }

    private static func configExists(at fileURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    private static func needsMigrationRewrite(at fileURL: URL) -> Bool {
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (try? JSONDecoder().decode(AppConfiguration.self, from: data)) != nil
        else { return false }
        return object["colorTheme"] != nil
            || object["commonPhrases"] != nil
            || object["toggleShortcut"] != nil
            || object["closeDraftShortcut"] != nil
            || object["captureWindowContextShortcut"] != nil
            || object["excludedBundleIdentifiers"] != nil
            || object["panelDisplayPreference"] != nil
            || containsLegacyTranslateShortcut(in: object)
            || containsLegacyPolishShortcut(in: object)
            || object["selectedLocalModelID"] != nil
            || object["polish"] != nil
            || object["translationCloudModel"] != nil
            || object["completionCloudModel"] != nil
    }

    private static func containsLegacyTranslateShortcut(in object: [String: Any]) -> Bool {
        guard let shortcut = storedShortcut(in: object["translateShortcut"]) else { return false }
        return shortcut.keyCode == KeyboardShortcutConfiguration.tKeyCode
            && shortcut.modifierFlags == KeyboardShortcutConfiguration.controlModifierFlag
    }

    private static func containsLegacyPolishShortcut(in object: [String: Any]) -> Bool {
        guard let shortcut = storedShortcut(in: object["polishInputShortcut"]) else { return false }
        let legacyModifierFlags = [
            KeyboardShortcutConfiguration.controlModifierFlag,
            KeyboardShortcutConfiguration.commandModifierFlag
                | KeyboardShortcutConfiguration.shiftModifierFlag,
        ]
        return shortcut.keyCode == KeyboardShortcutConfiguration.pKeyCode
            && legacyModifierFlags.contains(shortcut.modifierFlags)
    }

    private static func migratePointBasedPanelSize(
        in configuration: inout AppConfiguration
    ) -> Bool {
        let storedPreference = configuration.panelSizePreference
        guard storedPreference.hasLegacyPointDimensions,
              let screen = NSScreen.main
        else { return false }
        let availableArea = PanelPresentation.availableContentArea(
            visibleWidth: Int(screen.visibleFrame.width.rounded()),
            visibleHeight: Int(screen.visibleFrame.height.rounded())
        )
        configuration.panelSizePreference = PanelPresentation.percentagePreference(
            migrating: storedPreference,
            availableWidth: availableArea.width,
            availableHeight: availableArea.height
        )
        return true
    }

    private static func secureExistingStorage(at fileURL: URL) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: fileURL.deletingLastPathComponent().path
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }
}
