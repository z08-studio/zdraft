import Foundation
import XCTest
import ZDraftCore

@MainActor
final class ApplicationUpdateCheckerTests: XCTestCase {
    func testOnlyPublishedStableOfficialDownloadsEstablishAVersion() {
        for url in ["/downloads/zdraft.dmg", "/downloads/zdraft.zip"] {
            XCTAssertEqual(ApplicationUpdateChecker.latestVersion(in: Data(
                "{\"download\":{\"version\":\"0.4.0\",\"url\":\"\(url)\"}}".utf8
            )), "0.4.0")
        }
        for body in ["{}", #"{"download":null}"#, "not json",
                     #"{"download":{"version":"0.4.0","url":"https://example.test/app.dmg"}}"#,
                     #"{"download":{"version":"0.4.0-rc.1","url":"/downloads/zdraft.dmg"}}"#,
                     #"{"download":{"version":"04.0.0","url":"/downloads/zdraft.dmg"}}"#] {
            XCTAssertNil(ApplicationUpdateChecker.latestVersion(in: Data(body.utf8)))
        }
    }

    func testUpdateChecksUseThePublicConfigurationWithoutCachedResponses() async throws {
        let session = fixtureSession(body: #"{"download":{"version":"0.4.0","url":"/downloads/zdraft.dmg"}}"#)
        defer { session.invalidateAndCancel() }
        let update = try await ApplicationUpdateChecker.check(currentVersion: "0.3.2", session: session)
        XCTAssertEqual(update, .updateAvailable(currentVersion: "0.3.2", latestVersion: "0.4.0"))
        for current in ["0.4.0", "0.10.0"] {
            let result = try await ApplicationUpdateChecker.check(currentVersion: current, session: session)
            XCTAssertEqual(result, .upToDate(version: current))
        }
    }

    func testUnavailableDownloadsAndHTTPFailuresDoNotReportUpToDate() async {
        for (status, body, expected) in [
            (200, #"{"download":null}"#, ApplicationUpdateCheckerError.unavailable),
            (200, "invalid JSON", .unavailable),
            (503, #"{"download":null}"#, .invalidResponse)
        ] {
            let session = fixtureSession(body: body, status: status)
            defer { session.invalidateAndCancel() }
            do {
                _ = try await ApplicationUpdateChecker.check(currentVersion: "0.4.0", session: session)
                XCTFail("A missing release or failed response must not appear up to date")
            } catch { XCTAssertEqual(error as? ApplicationUpdateCheckerError, expected) }
        }
    }

    private func fixtureSession(body: String, status: Int = 200) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UpdateFixtureProtocol.self]
        configuration.httpAdditionalHeaders = ["X-Fixture-Body": body, "X-Fixture-Status": String(status)]
        return URLSession(configuration: configuration)
    }
}

private final class UpdateFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTAssertEqual(request.url?.absoluteString, "https://zdraft.app/web/config")
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        let status = Int(request.value(forHTTPHeaderField: "X-Fixture-Status")!)!
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(request.value(forHTTPHeaderField: "X-Fixture-Body")!.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
