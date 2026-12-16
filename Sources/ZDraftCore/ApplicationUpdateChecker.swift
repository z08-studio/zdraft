import Foundation

public enum ApplicationUpdateCheckResult: Equatable, Sendable {
    case upToDate(version: String)
    case updateAvailable(currentVersion: String, latestVersion: String)
}

public enum ApplicationUpdateCheckerError: LocalizedError, Equatable {
    case invalidResponse
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "The update server returned an invalid response."
        case .unavailable:
            "zdraft could not determine the latest available version."
        }
    }
}

public enum ApplicationUpdateChecker {
    public static let configurationURL = URL(string: "https://zdraft.app/web/config")!
    public static let updatePageURL = URL(string: "https://zdraft.app/download")!

    public static func check(
        currentVersion: String,
        session: URLSession = .shared
    ) async throws -> ApplicationUpdateCheckResult {
        let request = URLRequest(url: configurationURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else {
            throw ApplicationUpdateCheckerError.invalidResponse
        }
        guard let latestVersion = latestVersion(in: data) else {
            throw ApplicationUpdateCheckerError.unavailable
        }
        if latestVersion.compare(currentVersion, options: .numeric) == .orderedDescending {
            return .updateAvailable(currentVersion: currentVersion, latestVersion: latestVersion)
        }
        return .upToDate(version: currentVersion)
    }

    public static func latestVersion(in data: Data) -> String? {
        // Only an available official download establishes a published Mac version.
        guard let download = try? JSONDecoder().decode(WebsiteConfiguration.self, from: data).download,
              ["/downloads/zdraft.dmg", "/downloads/zdraft.zip"].contains(download.url),
              download.version.wholeMatch(of: /(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)/) != nil else { return nil }
        return download.version
    }

    private struct WebsiteConfiguration: Decodable {
        struct Download: Decodable {
            let version: String
            let url: String
        }
        let download: Download?
    }
}
