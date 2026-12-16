import Foundation

public struct ApplicationEnvironment: Equatable, Sendable {
    public static let productName = "zDraft"

    public static func productDisplayName(isDevelopment: Bool) -> String {
        isDevelopment ? "\(productName) Dev" : productName
    }

    public static let currentBundleIdentifierPrefix = "com.bearwang.zdraft"
    public static let previousBundleIdentifierPrefix = "com.bearwang.draftbuffer"
    public static let legacyBundleIdentifierPrefix = "com.bearwang.littleswan"

    public enum BuildChannel: String, Equatable, Sendable {
        case development
        case production

        public var displayName: String {
            switch self {
            case .development:
                "Development"
            case .production:
                "Production"
            }
        }
    }

    public static let current = ApplicationEnvironment(bundle: .main)

    public let buildChannel: BuildChannel
    public let displayName: String
    public let bundleIdentifier: String
    public let applicationSupportDirectoryName: String

    public init(infoDictionary: [String: Any]) {
        let configuredChannel = Self.stringValue(
            forKey: "ZDraftBuildChannel",
            in: infoDictionary
        )
        buildChannel = configuredChannel == BuildChannel.production.rawValue
            ? .production
            : .development

        displayName = Self.stringValue(forKey: "CFBundleDisplayName", in: infoDictionary)
            ?? Self.stringValue(forKey: "CFBundleName", in: infoDictionary)
            ?? Self.productDisplayName(isDevelopment: buildChannel == .development)
        bundleIdentifier = Self.stringValue(forKey: "CFBundleIdentifier", in: infoDictionary)
            ?? (buildChannel == .development
                ? "com.bearwang.zdraft.dev"
                : "com.bearwang.zdraft.app")
        applicationSupportDirectoryName = Self.stringValue(
            forKey: "ZDraftApplicationSupportDirectory",
            in: infoDictionary
        ) ?? (buildChannel == .development ? "zdraft Dev" : "zdraft")
    }

    public init(bundle: Bundle) {
        self.init(infoDictionary: bundle.infoDictionary ?? [:])
    }

    public var isDevelopment: Bool {
        buildChannel == .development
    }

    public var defaultResetWindowShortcut: KeyboardShortcutConfiguration {
        .defaultResetWindowShortcut
    }

    public var applicationSupportDirectoryURL: URL {
        FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appending(path: applicationSupportDirectoryName, directoryHint: .isDirectory)
    }

    public var legacyApplicationSupportDirectoryName: String {
        legacyApplicationSupportDirectoryNames[0]
    }

    /// Prefer the latest previous product while keeping release and Dev data separate.
    public var legacyApplicationSupportDirectoryNames: [String] {
        isDevelopment ? ["DraftBuffer Dev", "Little Swan Dev"] : ["DraftBuffer", "Little Swan"]
    }

    public var legacyBundleIdentifiers: [String] {
        let prefixes = [Self.previousBundleIdentifierPrefix, Self.legacyBundleIdentifierPrefix]
        if isDevelopment {
            return prefixes.map { "\($0).dev" }
        }
        // The original unqualified identities belonged to production installations.
        return prefixes.flatMap { ["\($0).app", $0] }
    }

    public static func isZDraftBundleIdentifier(_ bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        let prefixes = [
            currentBundleIdentifierPrefix,
            previousBundleIdentifierPrefix,
            legacyBundleIdentifierPrefix,
        ]
        return prefixes.contains { prefix in
            bundleIdentifier == prefix
                || bundleIdentifier == "\(prefix).app"
                || bundleIdentifier == "\(prefix).dev"
        }
    }

    public var statusItemAutosaveName: String {
        "\(bundleIdentifier).StatusItem.v1"
    }

    public var settingsWindowAutosaveName: String {
        "\(bundleIdentifier).SettingsWindow"
    }

    private static func stringValue(
        forKey key: String,
        in dictionary: [String: Any]
    ) -> String? {
        let value = dictionary[key].map { String(describing: $0) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
