import Foundation
import ZDraftCore

@MainActor
final class UsageStatisticsStore: ObservableObject {
    @Published private(set) var statistics: UsageStatistics
    @Published private(set) var lastError: String?

    private let database: LocalDatabase
    private let legacyFileURL: URL
    private var lastResetAt: Date?

    init(database: LocalDatabase, legacyFileURL: URL, now: Date = Date()) {
        self.database = database
        self.legacyFileURL = legacyFileURL
        statistics = UsageStatistics()
        do {
            let storedStatistics = try database.loadUsageStatistics()
            statistics = storedStatistics ?? Self.loadLegacyStatistics(from: legacyFileURL) ?? UsageStatistics()
            let beforeMigration = statistics
            statistics.beginOutcomeRecording(at: now)
            if storedStatistics == nil || statistics != beforeMigration {
                try database.saveUsageStatistics(statistics)
            }
            lastError = database.lastError
        } catch {
            // A failed migration save must not discard successfully loaded local totals.
            statistics.beginOutcomeRecording(at: now)
            lastError = error.localizedDescription
        }
    }

    func recordWritingAction(text: String, at date: Date = Date()) {
        statistics.recordWritingAction(text: text, at: date)
        save()
    }

    func recordTranslationCompletion(text: String, at date: Date = Date()) {
        statistics.recordTranslationCompletion(text: text, at: date)
        save()
    }

    func recordPolishAccept(text: String, at date: Date = Date()) {
        statistics.recordPolishAccept(text: text, at: date)
        save()
    }

    func recordPolishApplication(originalText: String, appliedText: String, at date: Date = Date()) {
        statistics.recordPolishApplication(originalText: originalText, appliedText: appliedText, at: date)
        save()
    }

    func recordInlineAccept(text: String, at date: Date = Date()) {
        statistics.recordInlineAccept(text: text, at: date)
        save()
    }

    func recordMessageCreated(count: Int = 1, at date: Date = Date()) {
        statistics.recordMessageCreated(count: count, at: date)
        save()
    }

    func recordMessageArchived(count: Int = 1, at date: Date = Date()) {
        statistics.recordMessageArchived(count: count, at: date)
        save()
    }

    func recordSessionCreated(count: Int = 1, at date: Date = Date()) {
        statistics.recordSessionCreated(count: count, at: date)
        save()
    }

    func recordSessionArchived(count: Int = 1, at date: Date = Date()) {
        statistics.recordSessionArchived(count: count, at: date)
        save()
    }

    func recordCopyAction(at date: Date = Date()) {
        statistics.recordCopyAction(at: date)
        save()
    }

    func recordAppActivation(at date: Date = Date(), calendar: Calendar = .current) {
        statistics.recordAppActivation(at: date, calendar: calendar)
        save()
    }

    func recordActiveDuration(_ duration: TimeInterval, at date: Date = Date()) {
        statistics.recordActiveDuration(duration, at: date)
        save()
    }

    func recordActiveInterval(from start: Date, to end: Date, calendar: Calendar = .current) {
        // A foreground checkpoint can straddle a successful reset.
        let recordedStart = max(start, lastResetAt ?? start)
        guard recordedStart < end else { return }
        statistics.recordActiveInterval(from: recordedStart, to: end, calendar: calendar)
        save()
    }

    func didImport(_ imported: UsageStatistics, at date: Date = Date()) {
        lastResetAt = date
        statistics = imported
        lastError = nil
    }

    func clear(at date: Date = Date()) {
        var cleared = UsageStatistics()
        cleared.beginOutcomeRecording(at: date)
        do {
            try database.saveUsageStatistics(cleared)
            lastResetAt = date
            statistics = cleared
            do {
                try LegacyDataFile.remove(legacyFileURL) { data in
                    _ = try JSONDecoder().decode(UsageStatistics.self, from: data)
                }
                lastError = nil
            } catch {
                lastError = "Activity reset. The old activity file was kept. " + error.localizedDescription
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func save() {
        do {
            try database.saveUsageStatistics(statistics)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private static func loadLegacyStatistics(from fileURL: URL) -> UsageStatistics? {
        guard let data = try? Data(contentsOf: fileURL),
              let statistics = try? JSONDecoder().decode(UsageStatistics.self, from: data) else {
            return nil
        }
        return statistics
    }
}
