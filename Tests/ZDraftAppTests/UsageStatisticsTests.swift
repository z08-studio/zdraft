import Foundation
import XCTest
import ZDraftCore
@testable import ZDraft

final class UsageStatisticsTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    func testLocalCalendarPeriodsIncludeTodayAndRespectMonthAndDSTBoundaries() {
        let now = date("2026-03-01T12:00:00Z")
        let month = UsagePeriod.thisMonth.dateRange(now: now, calendar: utc)
        XCTAssertEqual(month.start, date("2026-03-01T00:00:00Z"))
        XCTAssertEqual(month.end, date("2026-03-02T00:00:00Z"))
        let week = UsagePeriod.lastSevenDays.dateRange(now: now, calendar: utc)
        XCTAssertEqual(week.start, date("2026-02-23T00:00:00Z"))
        XCTAssertEqual(week.end, month.end)

        var losAngeles = utc
        losAngeles.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let springDay = UsagePeriod.today.dateRange(now: date("2026-03-08T18:00:00Z"), calendar: losAngeles)
        XCTAssertEqual(springDay.duration, 23 * 3600)
        let autumnDay = UsagePeriod.today.dateRange(now: date("2026-11-01T18:00:00Z"), calendar: losAngeles)
        XCTAssertEqual(autumnDay.duration, 25 * 3600)
        let leapMonth = UsagePeriod.thisMonth.dateRange(now: date("2028-02-29T12:00:00Z"), calendar: utc)
        XCTAssertEqual(utc.dateComponents([.day], from: leapMonth.start, to: leapMonth.end).day, 29)
    }

    func testLegacyMetricsStayDistinctAndUnknownOutcomesAreNotReportedAsZero() throws {
        let legacy = #"{"dailyActivity":[{"day":0,"writingActions":8,"polishAccepts":3,"inlineAccepts":4,"charactersAssisted":200}]}"#
        var statistics = try JSONDecoder().decode(UsageStatistics.self, from: Data(legacy.utf8))
        let legacyNow = Date(timeIntervalSinceReferenceDate: 3600)
        let summary = statistics.summary(for: .today, now: legacyNow, calendar: utc)
        XCTAssertEqual(summary.totals.totalAIActions, 12)
        XCTAssertEqual(summary.totals.polishAccepts, 3)
        XCTAssertEqual(summary.totals.uncategorizedWritingActions, 5)
        XCTAssertNil(summary.polishApplications)
        XCTAssertNil(summary.completionCharactersInserted)
        XCTAssertEqual(summary.menuLines, ["Polishes applied · not recorded", "Translations generated · 0"])
        XCTAssertNil(summary.outputCharactersStartedAt)

        statistics.beginOutcomeRecording(at: date("2026-09-11T09:30:00Z"))
        let old = statistics.summary(for: .today, now: legacyNow, calendar: utc)
        XCTAssertNil(old.polishApplications)
        XCTAssertNil(old.completionCharactersInserted)
        XCTAssertFalse(old.isRecorded(legacyNow, since: statistics.polishApplicationsStartedAt))
        XCTAssertEqual(statistics.dailyActivity.first?.charactersAssisted, 200)
    }

    func testPartialPeriodsRetainKnownCountsAndShowRecordingStart() {
        let started = date("2026-09-11T09:30:00Z")
        let now = date("2026-09-12T12:00:00Z")
        var statistics = UsageStatistics()
        statistics.beginOutcomeRecording(at: started)
        statistics.recordPolishApplication(originalText: "one one", appliedText: "one", at: started, calendar: utc)
        statistics.recordInlineAccept(text: " 👨‍👩‍👧‍👦é，", at: started, calendar: utc)
        let summary = statistics.summary(for: .thisMonth, now: now, calendar: utc)
        XCTAssertEqual(summary.polishApplications, 1)
        XCTAssertEqual(summary.completionCharactersInserted, 4)
        XCTAssertTrue(summary.hasPartialPolishHistory)
        XCTAssertTrue(summary.hasPartialCompletionHistory)
        XCTAssertEqual(summary.activity.count, 12)
        XCTAssertFalse(summary.isRecorded(summary.activity[9].day, since: started))
        XCTAssertTrue(summary.isRecorded(summary.activity[10].day, since: started))
        XCTAssertTrue(summary.menuLines[0].contains("since"))
        XCTAssertEqual(summary.menuLines[1], "Translations generated · 0")
        XCTAssertEqual(summary.polishApplicationsStartedAt, started)

        let today = statistics.summary(for: .today, now: now, calendar: utc)
        XCTAssertEqual(today.polishApplications, 0)
        XCTAssertEqual(today.completionCharactersInserted, 0)
        XCTAssertFalse(today.hasPartialPolishHistory)
        XCTAssertFalse(today.hasPartialCompletionHistory)
    }

    func testOutputCountsUseWholeNonWhitespaceCharactersAndPreserveLegacyTotals() throws {
        let now = date("2026-09-11T12:00:00Z")
        var statistics = UsageStatistics()
        for _ in 0..<3 {
            statistics.recordPolishApplication(originalText: "原文", appliedText: "润 色\n👩‍💻", at: now, calendar: utc)
        }
        let polish = statistics.summary(for: .today, now: now, calendar: utc)
        XCTAssertEqual(polish.polishApplications, 3)
        XCTAssertEqual(polish.totals.polishedCharacters, 9)
        XCTAssertEqual(polish.totals.translatedCharacters, 0)
        XCTAssertTrue(polish.menuLines[0].contains("Polishes applied · 3"))
        XCTAssertFalse(polish.menuLines.joined().contains("Completion"))
        statistics.recordTranslationCompletion(text: "今天把课程作业写完了", at: now, calendar: utc)
        statistics.recordTranslationCompletion(text: "a b", at: now, calendar: utc)
        statistics.recordInlineAccept(text: "old", at: now, calendar: utc)
        let saved = try JSONEncoder().encode(statistics)
        let summary = try JSONDecoder().decode(UsageStatistics.self, from: saved)
            .summary(for: .today, now: now, calendar: utc)
        XCTAssertEqual(summary.outputCharactersStartedAt, now)
        XCTAssertEqual(summary.totals.translatedCharacters, 12)
        XCTAssertEqual(summary.totals.polishedCharacters, 9)
        XCTAssertEqual(summary.menuLines[1], "Translations generated · 2")
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("作业"))
    }

    func testPolishApplicationsDoNotChangeHistoricalAIAssistsAndNoopsDoNotCount() {
        let now = date("2026-09-11T12:00:00Z")
        var statistics = UsageStatistics()
        statistics.recordPolishApplication(originalText: "same", appliedText: "same", at: now, calendar: utc)
        statistics.recordPolishApplication(originalText: "text", appliedText: " \n", at: now, calendar: utc)
        XCTAssertTrue(statistics.dailyActivity.isEmpty)
        XCTAssertNil(statistics.polishApplicationsStartedAt)
        statistics.recordPolishApplication(originalText: "one one", appliedText: "one", at: now, calendar: utc)
        let summary = statistics.summary(for: .today, now: now, calendar: utc)
        XCTAssertEqual(summary.polishApplications, 1)
        XCTAssertEqual(summary.totals.polishAccepts, 0)
        XCTAssertEqual(summary.totals.totalAIActions, 0)
        XCTAssertEqual(summary.totals.totalInteractions, 0)
        XCTAssertEqual(summary.activeDays, 1)
    }

    func testConfirmedCompletionCountsInsertedGraphemesIncludingWhitespace() throws {
        let now = date("2026-09-11T12:00:00Z")
        var statistics = UsageStatistics()
        statistics.recordInlineAccept(text: "", at: now, calendar: utc)
        XCTAssertTrue(statistics.dailyActivity.isEmpty)
        statistics.recordInlineAccept(text: "👨‍👩‍👧‍👦e\u{301} ", at: now, calendar: utc)
        statistics.recordInlineAccept(text: "，中\n", at: now, calendar: utc)
        let day = try XCTUnwrap(statistics.dailyActivity.first)
        XCTAssertEqual(day.inlineAccepts, 2)
        XCTAssertEqual(day.completionCharactersInserted, 6)
        XCTAssertEqual(day.charactersAssisted, 4, "The older mixed character total still excludes whitespace")
        XCTAssertEqual(day.totalAIActions, 2)
        let data = try JSONEncoder().encode(statistics)
        let roundTrip = try JSONDecoder().decode(UsageStatistics.self, from: data)
        XCTAssertEqual(roundTrip, statistics)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("👨‍👩‍👧‍👦"))
    }

    func testOverviewIncludesForegroundAndWorkspaceActivityWithoutAI() {
        let now = date("2026-09-11T12:00:00Z")
        var statistics = UsageStatistics()
        statistics.recordActiveDuration(60, at: now, calendar: utc)
        statistics.recordAppActivation(at: date("2026-09-10T12:00:00Z"), calendar: utc)
        statistics.recordMessageCreated(at: date("2026-09-09T12:00:00Z"), calendar: utc)
        statistics.recordMessageArchived(at: date("2026-09-09T12:00:00Z"), calendar: utc)
        statistics.recordSessionCreated(at: date("2026-09-09T12:00:00Z"), calendar: utc)
        statistics.recordSessionArchived(at: date("2026-09-09T12:00:00Z"), calendar: utc)
        statistics.recordCopyAction(at: date("2026-09-08T12:00:00Z"), calendar: utc)
        let summary = statistics.summary(for: .lastSevenDays, now: now, calendar: utc)
        XCTAssertEqual(summary.activeDays, 4)
        XCTAssertEqual(summary.totals.activeSeconds, 60)
        XCTAssertEqual(summary.totals.appActivations, 1)
        XCTAssertEqual(summary.totals.totalAIActions, 0)
        XCTAssertEqual(summary.totals.messagesCreated, 1)
        XCTAssertEqual(summary.totals.messagesArchived, 1)
        XCTAssertEqual(summary.totals.sessionsCreated, 1)
        XCTAssertEqual(summary.totals.sessionsArchived, 1)
        XCTAssertEqual(summary.totals.copyActions, 1)
    }

    func testCalendarRegroupingAddsBucketsWithoutDuplicateKeyCrashOrFutureData() {
        let statistics = UsageStatistics(dailyActivity: [
            DailyUsageActivity(day: date("2026-09-10T00:00:00Z"), translationCompletions: 1),
            DailyUsageActivity(day: date("2026-09-10T07:00:00Z"), translationCompletions: 2),
            DailyUsageActivity(day: date("2026-09-12T00:00:00Z"), translationCompletions: 99)
        ])
        let summary = statistics.summary(for: .thisMonth, now: date("2026-09-11T12:00:00Z"), calendar: utc)
        XCTAssertEqual(summary.translationCompletions, 3)
        XCTAssertEqual(summary.activity[9].translationCompletions, 3)
        XCTAssertEqual(summary.activity.last?.translationCompletions, 0)
        XCTAssertEqual(summary.menuLines.count, 2)
    }

    func testRecordedOutcomesRemainVisibleWhenTimezoneMovesTheirSavedBucketEarlier() {
        var tokyo = utc
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        var losAngeles = utc
        losAngeles.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let event = date("2026-09-11T09:00:00Z")
        var statistics = UsageStatistics()
        statistics.recordPolishApplication(originalText: "one one", appliedText: "one", at: event, calendar: tokyo)
        statistics.recordInlineAccept(text: " text", at: event, calendar: tokyo)
        // Tokyo's saved midnight falls on September 10 in Los Angeles. The timestamp
        // of the actual recording start is September 11 there; the nonzero bucket is still known.
        let earlierDay = statistics.summary(for: .today, now: date("2026-09-10T20:00:00Z"), calendar: losAngeles)
        XCTAssertEqual(earlierDay.polishApplications, 1)
        XCTAssertEqual(earlierDay.completionCharactersInserted, 5)
        let month = statistics.summary(for: .thisMonth, now: event, calendar: losAngeles)
        XCTAssertEqual(month.polishApplications, 1)
        XCTAssertEqual(month.completionCharactersInserted, 5)
    }

    @MainActor
    func testStoreStartsTrackingAtMigrationPersistsItAndResetRestartsOnlyUsage() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = LocalDatabase(fileURL: directory.appending(path: "data.sqlite"))
        let legacyURL = directory.appending(path: "missing.json")
        var legacy = UsageStatistics()
        legacy.recordTranslationCompletion(text: "hello", at: date("2026-09-10T12:00:00Z"), calendar: utc)
        try database.saveUsageStatistics(legacy)
        let started = date("2026-09-11T09:30:00Z")
        let store = UsageStatisticsStore(database: database, legacyFileURL: legacyURL, now: started)
        XCTAssertEqual(store.statistics.polishApplicationsStartedAt, started)
        XCTAssertEqual(store.statistics.completionCharactersInsertedStartedAt, started)
        XCTAssertEqual(store.statistics.dailyActivity.first?.translationCompletions, 1)
        let later = date("2026-09-12T12:00:00Z")
        let reloaded = UsageStatisticsStore(database: database, legacyFileURL: legacyURL, now: later)
        XCTAssertEqual(reloaded.statistics.polishApplicationsStartedAt, started)
        store.clear(at: later)
        XCTAssertTrue(store.statistics.dailyActivity.isEmpty)
        XCTAssertEqual(store.statistics.polishApplicationsStartedAt, later)
        XCTAssertEqual(try database.loadUsageStatistics(), store.statistics)
        XCTAssertNil(store.lastError)
    }
}
