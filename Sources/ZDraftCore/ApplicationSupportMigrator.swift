import Darwin
import Foundation

public enum ApplicationSupportMigrationError: LocalizedError, Equatable {
    case unsafeDirectory(String)
    case legacyApplicationRunning

    public var errorDescription: String? {
        switch self {
        case .unsafeDirectory(let path):
            "The data path must be a real directory, not a symbolic link or file: \(path)"
        case .legacyApplicationRunning:
            "Quit the previous DraftBuffer or Little Swan app for this build channel, then reopen zDraft to migrate its data."
        }
    }
}

public enum ApplicationSupportMigrator {
    /// Renames one prior data directory as a unit without merging or copying databases and models.
    @discardableResult
    public static func migrateLegacyDirectoryIfNeeded(
        environment: ApplicationEnvironment,
        applicationSupportRootURL: URL? = nil,
        fileManager: FileManager = .default,
        runningBundleIdentifiers: Set<String> = []
    ) throws -> Bool {
        let rootURL = applicationSupportRootURL ?? fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]
        let currentURL = rootURL.appending(
            path: environment.applicationSupportDirectoryName,
            directoryHint: .isDirectory
        )
        if try isRealDirectoryIfPresent(at: currentURL, fileManager: fileManager) {
            return false
        }

        for directoryName in environment.legacyApplicationSupportDirectoryNames {
            let legacyURL = rootURL.appending(path: directoryName, directoryHint: .isDirectory)
            guard try isRealDirectoryIfPresent(at: legacyURL, fileManager: fileManager) else {
                continue
            }
            guard runningBundleIdentifiers.isDisjoint(with: environment.legacyBundleIdentifiers) else {
                throw ApplicationSupportMigrationError.legacyApplicationRunning
            }

            // Both names share a parent. An exclusive rename is atomic and refuses a
            // destination created concurrently; a cross-volume source fails without copying.
            let result = legacyURL.withUnsafeFileSystemRepresentation { source in
                currentURL.withUnsafeFileSystemRepresentation { destination in
                    renameatx_np(AT_FDCWD, source!, AT_FDCWD, destination!, UInt32(RENAME_EXCL))
                }
            }
            guard result == 0 else {
                throw NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(errno),
                    userInfo: [NSFilePathErrorKey: legacyURL.path]
                )
            }
            return true
        }
        return false
    }

    private static func isRealDirectoryIfPresent(
        at url: URL,
        fileManager: FileManager
    ) throws -> Bool {
        let attributes: [FileAttributeKey: Any]
        do {
            // attributesOfItem inspects the link itself, including dangling links.
            attributes = try fileManager.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return false
        }
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw ApplicationSupportMigrationError.unsafeDirectory(url.path)
        }
        return true
    }
}
