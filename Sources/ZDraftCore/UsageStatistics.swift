import Foundation

public struct DailyUsageActivity: Codable, Equatable, Identifiable, Sendable {
    public var day: Date
    public var writingActions: Int
    public var inlineAccepts: Int
    public var wordsAssisted: Int
    public var charactersAssisted: Int
    public var polishedCharacters: Int
    public var translatedCharacters: Int
    public var activeSeconds: TimeInterval
    public var appActivations: Int
    public var translationCompletions: Int
    public var polishAccepts: Int
    public var polishApplications: Int
    public var completionCharactersInserted: Int
    public var messagesCreated: Int
    public var messagesArchived: Int
    public var sessionsCreated: Int
    public var sessionsArchived: Int
    public var copyActions: Int

    public init(
        day: Date,
        writingActions: Int = 0,
        inlineAccepts: Int = 0,
        wordsAssisted: Int = 0,
        charactersAssisted: Int = 0,
        polishedCharacters: Int = 0,
        translatedCharacters: Int = 0,
        activeSeconds: TimeInterval = 0,
        appActivations: Int = 0,
        translationCompletions: Int = 0,
        polishAccepts: Int = 0,
        polishApplications: Int = 0,
        completionCharactersInserted: Int = 0,
        messagesCreated: Int = 0,
        messagesArchived: Int = 0,
        sessionsCreated: Int = 0,
        sessionsArchived: Int = 0,
        copyActions: Int = 0
    ) {
        self.day = day
        self.writingActions = max(writingActions, 0)
        self.inlineAccepts = max(inlineAccepts, 0)
        self.wordsAssisted = max(wordsAssisted, 0)
        self.charactersAssisted = max(charactersAssisted, 0)
        self.polishedCharacters = max(polishedCharacters, 0)
        self.translatedCharacters = max(translatedCharacters, 0)
        self.activeSeconds = max(activeSeconds, 0)
        self.appActivations = max(appActivations, 0)
        self.translationCompletions = max(translationCompletions, 0)
        self.polishAccepts = max(polishAccepts, 0)
        self.polishApplications = max(polishApplications, 0)
        self.completionCharactersInserted = max(completionCharactersInserted, 0)
        self.messagesCreated = max(messagesCreated, 0)
        self.messagesArchived = max(messagesArchived, 0)
        self.sessionsCreated = max(sessionsCreated, 0)
        self.sessionsArchived = max(sessionsArchived, 0)
        self.copyActions = max(copyActions, 0)
    }

    public var id: Date { day }
    public var totalActions: Int { writingActions + inlineAccepts }
    public var totalAIActions: Int { totalActions }
    public var totalWorkspaceActions: Int {
        messagesCreated + messagesArchived + sessionsCreated + sessionsArchived
    }
    public var totalInteractions: Int {
        totalAIActions + totalWorkspaceActions + copyActions
    }
    public var uncategorizedWritingActions: Int {
        max(0, writingActions - translationCompletions - polishAccepts)
    }
    public var activeMinutes: Double { activeSeconds / 60 }
    public var hasActivity: Bool {
        activeSeconds > 0 || appActivations > 0 || totalInteractions > 0 || polishApplications > 0 || completionCharactersInserted > 0
    }

    private enum CodingKeys: String, CodingKey {
        case day
        case writingActions
        case inlineAccepts
        case wordsAssisted
        case charactersAssisted
        case polishedCharacters
        case translatedCharacters
        case activeSeconds
        case appActivations
        case translationCompletions
        case polishAccepts
        case polishApplications
        case completionCharactersInserted
        case messagesCreated
        case messagesArchived
        case sessionsCreated
        case sessionsArchived
        case copyActions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            day: try container.decode(Date.self, forKey: .day),
            writingActions: try container.decodeIfPresent(Int.self, forKey: .writingActions) ?? 0,
            inlineAccepts: try container.decodeIfPresent(Int.self, forKey: .inlineAccepts) ?? 0,
            wordsAssisted: try container.decodeIfPresent(Int.self, forKey: .wordsAssisted) ?? 0,
            charactersAssisted: try container.decodeIfPresent(Int.self, forKey: .charactersAssisted) ?? 0,
            polishedCharacters: try container.decodeIfPresent(Int.self, forKey: .polishedCharacters) ?? 0,
            translatedCharacters: try container.decodeIfPresent(Int.self, forKey: .translatedCharacters) ?? 0,
            activeSeconds: try container.decodeIfPresent(TimeInterval.self, forKey: .activeSeconds) ?? 0,
            appActivations: try container.decodeIfPresent(Int.self, forKey: .appActivations) ?? 0,
            translationCompletions: try container.decodeIfPresent(Int.self, forKey: .translationCompletions) ?? 0,
            polishAccepts: try container.decodeIfPresent(Int.self, forKey: .polishAccepts) ?? 0,
            polishApplications: try container.decodeIfPresent(Int.self, forKey: .polishApplications) ?? 0,
            completionCharactersInserted: try container.decodeIfPresent(Int.self, forKey: .completionCharactersInserted) ?? 0,
            messagesCreated: try container.decodeIfPresent(Int.self, forKey: .messagesCreated) ?? 0,
            messagesArchived: try container.decodeIfPresent(Int.self, forKey: .messagesArchived) ?? 0,
            sessionsCreated: try container.decodeIfPresent(Int.self, forKey: .sessionsCreated) ?? 0,
            sessionsArchived: try container.decodeIfPresent(Int.self, forKey: .sessionsArchived) ?? 0,
            copyActions: try container.decodeIfPresent(Int.self, forKey: .copyActions) ?? 0
        )
    }
}

public struct UsageStatistics: Codable, Equatable, Sendable {
    public private(set) var dailyActivity: [DailyUsageActivity]
    public private(set) var polishApplicationsStartedAt: Date?
    public private(set) var outputCharactersStartedAt: Date?
    public private(set) var completionCharactersInsertedStartedAt: Date?

    public init(
        dailyActivity: [DailyUsageActivity] = [],
        polishApplicationsStartedAt: Date? = nil,
        completionCharactersInsertedStartedAt: Date? = nil
    ) {
        self.dailyActivity = dailyActivity.sorted { $0.day < $1.day }
        self.polishApplicationsStartedAt = polishApplicationsStartedAt
        self.completionCharactersInsertedStartedAt = completionCharactersInsertedStartedAt
    }

    /// Call when this version begins observing outcomes, even if no AI action happens.
    /// Decoding older data deliberately leaves these dates unknown until that point.
    public mutating func beginOutcomeRecording(at date: Date = Date()) {
        if polishApplicationsStartedAt == nil { polishApplicationsStartedAt = date }
        if completionCharactersInsertedStartedAt == nil { completionCharactersInsertedStartedAt = date }
        if outputCharactersStartedAt == nil { outputCharactersStartedAt = date }
    }

    public mutating func recordPolishApplication(
        originalText: String,
        appliedText: String,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        guard originalText != appliedText,
              !appliedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if polishApplicationsStartedAt == nil { polishApplicationsStartedAt = date }
        // Automatic application is independent of the historical explicit-acceptance total.
        if outputCharactersStartedAt == nil { outputCharactersStartedAt = date }
        updateActivity(at: date, calendar: calendar) {
            $0.polishApplications += 1
            $0.polishedCharacters += appliedText.lazy.filter { !$0.isWhitespace }.count
        }
    }

    public mutating func recordWritingAction(
        text: String,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        recordAssistedText(text, at: date, calendar: calendar) {
            $0.writingActions += 1
        }
    }

    public mutating func recordTranslationCompletion(
        text: String,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        if outputCharactersStartedAt == nil { outputCharactersStartedAt = date }
        recordAssistedText(text, at: date, calendar: calendar) {
            $0.writingActions += 1
            $0.translationCompletions += 1
            $0.translatedCharacters += text.lazy.filter { !$0.isWhitespace }.count
        }
    }

    public mutating func recordPolishAccept(
        text: String,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        recordAssistedText(text, at: date, calendar: calendar) {
            $0.writingActions += 1
            $0.polishAccepts += 1
        }
    }

    public mutating func recordInlineAccept(
        text: String,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        guard !text.isEmpty else { return }
        if completionCharactersInsertedStartedAt == nil { completionCharactersInsertedStartedAt = date }
        recordAssistedText(text, at: date, calendar: calendar) {
            $0.inlineAccepts += 1
            // Swift Character counts grapheme clusters, including inserted spaces and punctuation.
            $0.completionCharactersInserted += text.count
        }
    }

    public mutating func recordMessageCreated(
        count: Int = 1,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        recordCount(count, at: date, calendar: calendar) { $0.messagesCreated += $1 }
    }

    public mutating func recordMessageArchived(
        count: Int = 1,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        recordCount(count, at: date, calendar: calendar) { $0.messagesArchived += $1 }
    }

    public mutating func recordSessionCreated(
        count: Int = 1,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        recordCount(count, at: date, calendar: calendar) { $0.sessionsCreated += $1 }
    }

    public mutating func recordSessionArchived(
        count: Int = 1,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        recordCount(count, at: date, calendar: calendar) { $0.sessionsArchived += $1 }
    }

    public mutating func recordCopyAction(
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        updateActivity(at: date, calendar: calendar) { $0.copyActions += 1 }
    }

    public mutating func recordAppActivation(
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        updateActivity(at: date, calendar: calendar) { $0.appActivations += 1 }
    }

    public mutating func recordActiveDuration(
        _ duration: TimeInterval,
        at date: Date = Date(),
        calendar: Calendar = .current
    ) {
        guard duration.isFinite, duration > 0 else { return }
        updateActivity(at: date, calendar: calendar) {
            $0.activeSeconds += duration
        }
    }

    public mutating func recordActiveInterval(from start: Date, to end: Date, calendar: Calendar = .current) {
        guard start < end, end.timeIntervalSince(start).isFinite else { return }
        var cursor = start
        while cursor < end {
            // A checkpoint can cross midnight or DST. Attribute each piece to the day
            // it actually occupies, rather than putting the whole interval on the final day.
            let nextMidnight = calendar.dateInterval(of: .day, for: cursor)?.end ?? end
            guard nextMidnight > cursor else { return }
            let segmentEnd = min(nextMidnight, end)
            recordActiveDuration(segmentEnd.timeIntervalSince(cursor), at: cursor, calendar: calendar)
            cursor = segmentEnd
        }
    }

    public func activity(
        forLast numberOfDays: Int,
        through date: Date = Date(),
        calendar: Calendar = .current
    ) -> [DailyUsageActivity] {
        guard numberOfDays > 0 else { return [] }
        let endDay = calendar.startOfDay(for: date)
        let activityByDay = normalizedActivity(calendar: calendar)
        return (0..<numberOfDays).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: endDay) else {
                return nil
            }
            return activityByDay[day] ?? DailyUsageActivity(day: day)
        }
    }

    /// Stored buckets retain their original midnight instant. After a time-zone change,
    /// group them by the current calendar date; original event times cannot be recovered.
    func normalizedActivity(calendar: Calendar) -> [Date: DailyUsageActivity] {
        var grouped: [Date: DailyUsageActivity] = [:]
        for activity in dailyActivity {
            let day = calendar.startOfDay(for: activity.day)
            var aggregate = grouped[day] ?? DailyUsageActivity(day: day)
            aggregate.add(activity)
            grouped[day] = aggregate
        }
        return grouped
    }

    private mutating func recordAssistedText(
        _ text: String,
        at date: Date,
        calendar: Calendar,
        update: (inout DailyUsageActivity) -> Void
    ) {
        let wordCount = text.split { !$0.isLetter && !$0.isNumber }.count
        let characterCount = text.filter { !$0.isWhitespace }.count
        updateActivity(at: date, calendar: calendar) {
            update(&$0)
            $0.wordsAssisted += wordCount
            $0.charactersAssisted += characterCount
        }
    }

    private mutating func recordCount(
        _ count: Int,
        at date: Date,
        calendar: Calendar,
        update: (inout DailyUsageActivity, Int) -> Void
    ) {
        let normalizedCount = max(count, 0)
        guard normalizedCount > 0 else { return }
        updateActivity(at: date, calendar: calendar) {
            update(&$0, normalizedCount)
        }
    }

    private mutating func updateActivity(
        at date: Date,
        calendar: Calendar,
        update: (inout DailyUsageActivity) -> Void
    ) {
        let day = calendar.startOfDay(for: date)
        if let index = dailyActivity.firstIndex(where: {
            calendar.isDate($0.day, inSameDayAs: day)
        }) {
            update(&dailyActivity[index])
        } else {
            var activity = DailyUsageActivity(day: day)
            update(&activity)
            dailyActivity.append(activity)
            dailyActivity.sort { $0.day < $1.day }
        }

        guard let cutoff = calendar.date(byAdding: .day, value: -365, to: day) else { return }
        dailyActivity.removeAll { $0.day < cutoff }
    }
}

extension DailyUsageActivity {
    mutating func add(_ activity: DailyUsageActivity) {
        writingActions += activity.writingActions
        inlineAccepts += activity.inlineAccepts
        wordsAssisted += activity.wordsAssisted
        charactersAssisted += activity.charactersAssisted
        polishedCharacters += activity.polishedCharacters
        translatedCharacters += activity.translatedCharacters
        activeSeconds += activity.activeSeconds
        appActivations += activity.appActivations
        translationCompletions += activity.translationCompletions
        polishAccepts += activity.polishAccepts
        polishApplications += activity.polishApplications
        completionCharactersInserted += activity.completionCharactersInserted
        messagesCreated += activity.messagesCreated
        messagesArchived += activity.messagesArchived
        sessionsCreated += activity.sessionsCreated
        sessionsArchived += activity.sessionsArchived
        copyActions += activity.copyActions
    }
}
