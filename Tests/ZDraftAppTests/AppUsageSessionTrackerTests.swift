import ZDraftCore
import XCTest
@testable import ZDraft

@MainActor
final class AppUsageSessionTrackerTests: XCTestCase {
    func testResetExcludesTimeBeforeTheResetEvenWithinTheSameCheckpoint() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3_600)
        let store = UsageStatisticsStore(database: LocalDatabase(fileURL: directory.appending(path: "state.sqlite")),
            legacyFileURL: directory.appending(path: "missing.json"), now: start)
        let tracker = AppUsageSessionTracker(statisticsStore: store, checkpointInterval: nil)
        tracker.start(at: start)
        store.clear(at: start.addingTimeInterval(45))
        XCTAssertNil(store.lastError)
        tracker.checkpoint(at: start.addingTimeInterval(60))
        XCTAssertEqual(try XCTUnwrap(store.statistics.dailyActivity.first).activeSeconds, 15)
        tracker.stop(at: start.addingTimeInterval(75))
        XCTAssertEqual(try XCTUnwrap(store.statistics.dailyActivity.first).activeSeconds, 30)
        XCTAssertEqual(store.statistics.dailyActivity.first?.appActivations, 0)
    }

    func testTrackerRecordsForegroundDurationAndOneActivationPerSession() {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "app-usage-session-tests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = UsageStatisticsStore(
            database: LocalDatabase(fileURL: directory.appending(path: "state.sqlite")),
            legacyFileURL: directory.appending(path: "no-legacy-statistics.json")
        )
        let tracker = AppUsageSessionTracker(
            statisticsStore: store,
            checkpointInterval: nil
        )
        let start = Date()

        tracker.start(at: start)
        tracker.start(at: start.addingTimeInterval(10))
        tracker.checkpoint(at: start.addingTimeInterval(90))
        tracker.stop(at: start.addingTimeInterval(150))
        tracker.stop(at: start.addingTimeInterval(180))

        let activity = store.statistics.activity(
            forLast: 1,
            through: start.addingTimeInterval(180)
        )[0]
        XCTAssertEqual(activity.appActivations, 1)
        XCTAssertEqual(activity.activeSeconds, 150, accuracy: 0.001)
    }

    func testCheckpointSplitsForegroundTimeAcrossLocalMonthBoundary() {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = UsageStatisticsStore(
            database: LocalDatabase(fileURL: directory.appending(path: "state.sqlite")),
            legacyFileURL: directory.appending(path: "missing.json")
        )
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let tracker = AppUsageSessionTracker(statisticsStore: store, checkpointInterval: nil, calendar: { calendar })
        let start = ISO8601DateFormatter().date(from: "2026-09-30T15:59:30Z")!
        tracker.start(at: start)
        tracker.checkpoint(at: start.addingTimeInterval(60))
        tracker.stop(at: start.addingTimeInterval(90))
        let days = store.statistics.activity(forLast: 2, through: start.addingTimeInterval(90), calendar: calendar)
        XCTAssertEqual(days[0].activeSeconds, 30)
        XCTAssertEqual(days[0].appActivations, 1)
        XCTAssertEqual(days[1].activeSeconds, 60)
        XCTAssertEqual(days[1].appActivations, 0)
        let month = store.statistics.summary(for: .thisMonth, now: start.addingTimeInterval(90), calendar: calendar)
        XCTAssertEqual(month.totals.activeSeconds, 60)
        XCTAssertEqual(month.activeDays, 1)
    }

    func testCalendarDayIntervalUsesElapsedTimeThroughDSTTransition() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        var statistics = UsageStatistics()
        let start = ISO8601DateFormatter().date(from: "2026-03-08T08:00:00Z")!
        let end = ISO8601DateFormatter().date(from: "2026-03-09T07:30:00Z")!
        statistics.recordActiveInterval(from: start, to: end, calendar: calendar)
        let days = statistics.activity(forLast: 2, through: end, calendar: calendar)
        XCTAssertEqual(days[0].activeSeconds, 23 * 3600)
        XCTAssertEqual(days[1].activeSeconds, 30 * 60)
        XCTAssertEqual(days.reduce(0) { $0 + $1.activeSeconds }, end.timeIntervalSince(start))
    }

}
