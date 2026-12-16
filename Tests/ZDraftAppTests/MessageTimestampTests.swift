import Foundation
import XCTest
@testable import ZDraft

@MainActor
final class MessageTimestampTests: XCTestCase {
    func testClockBecomesOneDayAgoAtLocalMidnight() throws {
        let update = "2026-12-03T15:59:00Z"
        XCTAssertEqual(try label(update, asOf: "2026-12-03T15:59:59Z"), "23:59")
        XCTAssertEqual(try label(update, asOf: "2026-12-03T15:59:59Z", locale: "en_US"), "23:59")
        XCTAssertEqual(try label(update, asOf: "2026-12-03T16:00:00Z"), "1d")
        XCTAssertEqual(try label(update, asOf: "2026-12-03T16:00:00Z", zone: "America/Los_Angeles"), "07:59")
    }

    func testOlderDatesUseCompactDayMonthAndYearLabels() throws {
        let now = "2026-12-03T05:06:00Z"
        let cases = [
            ("2026-12-02", "1d"),
            ("2026-12-01", "2d"),
            ("2026-11-26", "7d"),
            ("2026-11-04", "29d"),
            ("2026-11-03", "1mo"),
            ("2026-10-03", "2mo"),
            ("2025-12-04", "11mo"),
            ("2025-12-03", "1y"),
            ("2024-10-03", "2y"),
        ]
        for (day, expected) in cases {
            let update = day + "T15:59:00Z"
            XCTAssertEqual(try label(update, asOf: now), expected, day)
            XCTAssertEqual(try label(update, asOf: now, locale: "zh_CN"), expected, day)
        }
    }

    func testMonthEndsLeapDaysAndDaylightSavingTransitions() throws {
        XCTAssertEqual(try label("2025-01-31T15:59:00Z", asOf: "2025-02-27T16:00:00Z"), "1mo")
        XCTAssertEqual(try label("2024-02-29T15:59:00Z", asOf: "2025-02-27T16:00:00Z"), "1y")
        XCTAssertEqual(try label("2026-03-08T08:01:00Z", asOf: "2026-03-09T07:00:00Z", zone: "America/Los_Angeles"), "1d")
        XCTAssertEqual(try label("2026-11-01T07:01:00Z", asOf: "2026-11-02T07:59:00Z", zone: "America/Los_Angeles"), "00:01")
    }

    private func label(_ update: String, asOf reference: String, zone: String = "Asia/Shanghai",
                       locale: String = "en_GB") throws -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return try MessageTimestamp.label(for: Date(update, strategy: .iso8601),
                                          relativeTo: Date(reference, strategy: .iso8601),
                                          calendar: calendar, locale: Locale(identifier: locale))
    }
}
