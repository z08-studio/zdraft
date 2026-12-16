import Foundation

public enum UsagePeriod: String, CaseIterable, Identifiable, Sendable {
    case today
    case lastSevenDays
    case thisMonth

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .today: "Today"
        case .lastSevenDays: "Last 7 days"
        case .thisMonth: "This month"
        }
    }

    /// Includes today and excludes future days; calendar arithmetic follows local DST rules.
    public func dateRange(now: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        let start: Date
        switch self {
        case .today: start = today
        case .lastSevenDays: start = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        case .thisMonth: start = calendar.dateInterval(of: .month, for: today)?.start ?? today
        }
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        return DateInterval(start: start, end: end)
    }

    public func rangeLabel(now: Date = Date(), calendar: Calendar = .current) -> String {
        let range = dateRange(now: now, calendar: calendar)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        let last = calendar.date(byAdding: .day, value: -1, to: range.end) ?? now
        if calendar.isDate(range.start, inSameDayAs: last) { return formatter.string(from: last) }
        return "\(formatter.string(from: range.start)) – \(formatter.string(from: last))"
    }
}

public enum MenuBarUsageSummary: String, Codable, CaseIterable, Identifiable, Sendable {
    case today
    case thisMonth
    case off

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .today: "Today"
        case .thisMonth: "This month"
        case .off: "Off"
        }
    }
    public var period: UsagePeriod? {
        switch self {
        case .today: .today
        case .thisMonth: .thisMonth
        case .off: nil
        }
    }
}

public struct UsageSummary: Sendable {
    public let period: UsagePeriod
    public let range: DateInterval
    public let activity: [DailyUsageActivity]
    public let totals: DailyUsageActivity
    public let activeDays: Int
    public let polishApplications: Int?
    public let translationCompletions: Int
    public let completionCharactersInserted: Int?
    public let outputCharactersStartedAt: Date?
    public let polishApplicationsStartedAt: Date?
    public let completionCharactersInsertedStartedAt: Date?
    public let hasPartialPolishHistory: Bool
    public let hasPartialCompletionHistory: Bool
    private let calendar: Calendar

    init(statistics: UsageStatistics, period: UsagePeriod, now: Date, calendar: Calendar) {
        self.period = period
        self.calendar = calendar
        let range = period.dateRange(now: now, calendar: calendar)
        self.range = range
        let days = max(1, calendar.dateComponents([.day], from: range.start, to: range.end).day ?? 1)
        activity = statistics.activity(forLast: days, through: now, calendar: calendar)
        var sum = DailyUsageActivity(day: range.start)
        for day in activity { sum.add(day) }
        totals = sum
        activeDays = activity.filter(\.hasActivity).count
        translationCompletions = sum.translationCompletions
        outputCharactersStartedAt = statistics.outputCharactersStartedAt
        polishApplicationsStartedAt = statistics.polishApplicationsStartedAt
        completionCharactersInsertedStartedAt = statistics.completionCharactersInsertedStartedAt
        // A saved midnight bucket can move to an earlier date after a time-zone change.
        // Observed outcomes remain known even if that date precedes the tracking timestamp.
        polishApplications = sum.polishApplications > 0 || statistics.polishApplicationsStartedAt.map { $0 < range.end } == true
            ? sum.polishApplications : nil
        completionCharactersInserted = sum.completionCharactersInserted > 0 || statistics.completionCharactersInsertedStartedAt.map { $0 < range.end } == true
            ? sum.completionCharactersInserted : nil
        hasPartialPolishHistory = statistics.polishApplicationsStartedAt.map { $0 > range.start && $0 < range.end } ?? false
        hasPartialCompletionHistory = statistics.completionCharactersInsertedStartedAt.map { $0 > range.start && $0 < range.end } ?? false
    }

    public var menuLines: [String] {
        let polish = polishApplications.map { $0.formatted() } ?? "not recorded"
        let note = hasPartialPolishHistory ? " (since \(recordingLabel(polishApplicationsStartedAt)))" : ""
        return [
            "Polishes applied · \(polish)\(note)",
            "Translations generated · \(translationCompletions.formatted())"
        ]
    }

    public func recordingLabel(_ date: Date?) -> String {
        guard let date else { return "not recorded" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(period == .today ? "j:mm" : "MMM d")
        return formatter.string(from: date)
    }

    public func isRecorded(_ day: Date, since start: Date?) -> Bool {
        guard let start else { return false }
        return day >= calendar.startOfDay(for: start)
    }
}

extension UsageStatistics {
    public func summary(
        for period: UsagePeriod,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> UsageSummary {
        UsageSummary(statistics: self, period: period, now: now, calendar: calendar)
    }
}
