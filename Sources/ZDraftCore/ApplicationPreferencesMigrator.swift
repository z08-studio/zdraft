import Foundation

public enum ApplicationPreferencesMigrator {
    static let migrationKey = "ZDraftIdentityMigrationVersion"

    /// Copies app-owned preferences once, remapping autosave keys to the new bundle identity.
    public static func migrateLegacyPreferencesIfNeeded(
        environment: ApplicationEnvironment,
        defaults: UserDefaults = .standard
    ) {
        let current = defaults.persistentDomain(forName: environment.bundleIdentifier) ?? [:]
        guard current[migrationKey] as? Int != 1 else { return }
        let legacyDomains = environment.legacyBundleIdentifiers.map { identifier in
            (identifier, defaults.persistentDomain(forName: identifier) ?? [:])
        }
        defaults.setPersistentDomain(
            mergedPreferences(current: current, legacyDomains: legacyDomains, environment: environment),
            forName: environment.bundleIdentifier
        )
    }

    static func mergedPreferences(
        current: [String: Any],
        legacyDomains: [(String, [String: Any])],
        environment: ApplicationEnvironment
    ) -> [String: Any] {
        guard current[migrationKey] as? Int != 1 else { return current }
        var result = current
        for (identifier, preferences) in legacyDomains where environment.legacyBundleIdentifiers.contains(identifier) {
            for (key, value) in preferences where key != migrationKey {
                let migratedKey = key.replacingOccurrences(of: identifier, with: environment.bundleIdentifier)
                if result[migratedKey] == nil {
                    result[migratedKey] = value
                }
            }
        }
        result[migrationKey] = 1
        return result
    }
}
