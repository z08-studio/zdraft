import Foundation

@MainActor
final class AppUsageSessionTracker {
    private let statisticsStore: UsageStatisticsStore
    private let checkpointInterval: Duration?
    private let calendar: () -> Calendar
    private var activeSince: Date?
    private var checkpointTask: Task<Void, Never>?

    init(
        statisticsStore: UsageStatisticsStore,
        checkpointInterval: Duration? = .seconds(60),
        calendar: @escaping () -> Calendar = { .current }
    ) {
        self.statisticsStore = statisticsStore
        self.checkpointInterval = checkpointInterval
        self.calendar = calendar
    }

    func start(at date: Date = Date()) {
        guard activeSince == nil else { return }
        activeSince = date
        statisticsStore.recordAppActivation(at: date, calendar: calendar())

        guard let checkpointInterval else { return }
        checkpointTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: checkpointInterval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.checkpoint()
            }
        }
    }

    func checkpoint(at date: Date = Date()) {
        guard let activeSince else { return }
        let duration = date.timeIntervalSince(activeSince)
        guard duration > 0 else { return }
        statisticsStore.recordActiveInterval(from: activeSince, to: date, calendar: calendar())
        self.activeSince = date
    }

    func stop(at date: Date = Date()) {
        checkpointTask?.cancel()
        checkpointTask = nil
        checkpoint(at: date)
        activeSince = nil
    }
}
