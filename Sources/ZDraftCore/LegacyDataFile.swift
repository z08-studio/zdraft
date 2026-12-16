import Foundation

/// Only an explicit clear may remove a recognized file left by the SQLite migration.
public enum LegacyDataFile {
    public static func remove(_ url: URL?, validating validate: (Data) throws -> Void) throws {
        guard let url else { return }
        let manager = FileManager.default
        do {
            let attributes = try manager.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw LocalDatabaseError.operationFailed("Expected a regular file at \(url.lastPathComponent).")
            }
            try validate(Data(contentsOf: url))
            try manager.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // A fresh installation has no legacy file.
        }
    }
}
