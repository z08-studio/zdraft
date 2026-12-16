import Charts
import SwiftUI
import ZDraftCore

struct UsageView: View {
    @ObservedObject var statisticsStore: UsageStatisticsStore
    @Binding var period: UsagePeriod
    @State private var trend: UsageTrend = .polish
    @State private var showsDefinitions = false
    let openPrivacy: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let summary = statisticsStore.statistics.summary(for: period, now: context.date)
            ScrollView {
                content(summary, now: context.date)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func content(_ summary: UsageSummary, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Period", selection: $period) {
                    ForEach(UsagePeriod.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 330)
                Spacer(minLength: 12)
                Text(period.rangeLabel(now: now))
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
            }

            UsageCard("Overview") {
                HStack(alignment: .top, spacing: 0) {
                    metric("Active days", value: summary.activeDays.formatted())
                        .help("Any foreground time or recorded activity counts, including Settings.")
                    metricDivider
                    metric("New messages", value: summary.totals.messagesCreated.formatted())
                    metricDivider
                    metric("Polishes applied", value: summary.polishApplications?.formatted() ?? "—",
                           note: polishNote(summary))
                    metricDivider
                    metric("Translations generated", value: summary.translationCompletions.formatted())
                }
            }
            trendChart(summary)
            breakdown(summary)
            if let error = statisticsStore.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.danger)
            }
            HStack(alignment: .top) {
                DisclosureGroup("How these numbers are counted", isExpanded: $showsDefinitions) {
                    Text(definitions)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
                Spacer()
                Button("Manage data…", action: openPrivacy)
                    .buttonStyle(.link)
                    .fixedSize()
            }
            .font(ZDraftTheme.Typography.helper)
            .foregroundStyle(ZDraftTheme.Palette.textSecondary)
        }
    }

    private var metricDivider: some View { Divider().frame(height: 46) }

    private func metric(_ title: String, value: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(ZDraftTheme.Typography.helper)
                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(value)
                .font(.system(size: 21, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(ZDraftTheme.Palette.textPrimary)
            if let note {
                Text(note)
                    .font(ZDraftTheme.Typography.helper)
                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .accessibilityElement(children: .combine)
    }

    private func trendChart(_ summary: UsageSummary) -> some View {
        UsageCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(period == .today ? "Today’s activity" : "Daily activity")
                        .font(ZDraftTheme.Typography.buttonLabel)
                    Spacer()
                    Picker("Trend", selection: $trend) {
                        ForEach(UsageTrend.allCases) { Text($0.label).tag($0) }
                    }
                    .frame(width: 175)
                    .labelsHidden()
                }
                if let total = trend.total(in: summary), total > 0 {
                    if period == .today {
                        Text("\(trend.formatted(total)) \(trend.unit) today")
                            .font(.system(size: 20, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    } else {
                        dailyChart(summary)
                    }
                } else {
                    Text(trend.total(in: summary) == nil
                         ? "This metric was not recorded during this period."
                         : trend.emptyMessage)
                        .font(ZDraftTheme.Typography.control)
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: period == .today ? 40 : 100)
                }
                if let note = trend.historyNote(summary) {
                    Text(note)
                        .font(ZDraftTheme.Typography.helper)
                        .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                }
            }
        }
    }

    private func dailyChart(_ summary: UsageSummary) -> some View {
        GeometryReader { bounds in
            let labels = max(2, Int((bounds.size.width - 50) / 62))
            let stride = max(1, (summary.activity.count + labels - 1) / labels)
            Chart(summary.activity) { day in
                if let value = trend.value(for: day, summary: summary) {
                    BarMark(x: .value("Day", day.day, unit: .day), y: .value(trend.unit, value))
                        .foregroundStyle(ZDraftTheme.Palette.accent.gradient)
                        .cornerRadius(3)
                        .accessibilityLabel(day.day.formatted(date: .abbreviated, time: .omitted))
                        .accessibilityValue("\(trend.formatted(value)) \(trend.unit)")
                }
            }
            .chartXScale(domain: summary.range.start...summary.range.end)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: stride)) {
                    AxisGridLine().foregroundStyle(.clear)
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .chartYAxisLabel(trend.unit)
        }
        .frame(height: 130)
    }

    private func breakdown(_ summary: UsageSummary) -> some View {
        let totals = summary.totals
        return UsageCard {
            VStack(spacing: 12) {
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Workspace").font(ZDraftTheme.Typography.buttonLabel).accessibilityAddTraits(.isHeader)
                        row("Archived messages", totals.messagesArchived)
                        row("New sessions", totals.sessionsCreated)
                        row("Archived sessions", totals.sessionsArchived)
                        row("Manual copies", totals.copyActions)
                    }
                    .frame(maxWidth: .infinity)
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("AI output").font(ZDraftTheme.Typography.buttonLabel).accessibilityAddTraits(.isHeader)
                        if let start = summary.outputCharactersStartedAt, start < summary.range.end {
                            row("Polished characters", totals.polishedCharacters)
                            row("Translated characters", totals.translatedCharacters)
                            Text("Counts each full result, excluding whitespace.")
                                .font(ZDraftTheme.Typography.helper)
                                .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                            if start > summary.range.start {
                                Text("Character counts since \(summary.recordingLabel(start))")
                                    .font(ZDraftTheme.Typography.helper)
                                    .foregroundStyle(ZDraftTheme.Palette.textSecondary)
                            }
                        } else {
                            Text("Character counts were not recorded for this period.")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                HStack(spacing: 18) {
                    HStack {
                        Text("Time in foreground").foregroundStyle(ZDraftTheme.Palette.textSecondary)
                        Spacer()
                        Text(duration(totals.activeSeconds)).font(ZDraftTheme.Typography.buttonLabel)
                    }
                    .accessibilityElement(children: .combine)
                    Divider()
                    row("App activations", totals.appActivations)
                }
            }
        }
    }

    private func row(_ label: String, _ value: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(ZDraftTheme.Palette.textSecondary)
            Spacer(minLength: 6)
            Text(value.formatted()).font(ZDraftTheme.Typography.buttonLabel).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func polishNote(_ summary: UsageSummary) -> String? {
        guard summary.polishApplications != nil else { return "Not recorded" }
        return summary.hasPartialPolishHistory ? "Since \(summary.recordingLabel(summary.polishApplicationsStartedAt))" : nil
    }

    private func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "0 min" }
        let minutes = max(Int((seconds / 60).rounded()), 0)
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
    }

    private var definitions: String {
        """
        Active days include any recorded activity. Foreground time includes Settings. Workspace totals count actions, even if a message is later archived.

        Polish counts changes applied, including ones later undone. Each successful translation counts, including alternatives. Character totals count the full output each time, excluding whitespace.
        """
    }
}

private enum UsageTrend: String, CaseIterable, Identifiable {
    case polish, translation, messages, activeTime
    var id: String { rawValue }
    var label: String {
        switch self {
        case .polish: "Polish"
        case .translation: "Translate"
        case .activeTime: "Foreground time"
        case .messages: "New messages"
        }
    }
    var emptyMessage: String {
        switch self {
        case .polish: "No polishes applied during this period."
        case .translation: "No translations generated during this period."
        case .messages: "No new messages during this period."
        case .activeTime: "No foreground time recorded during this period."
        }
    }
    var unit: String {
        switch self {
        case .polish: "polishes applied"
        case .translation: "translations"
        case .activeTime: "minutes"
        case .messages: "new messages"
        }
    }
    func value(for day: DailyUsageActivity, summary: UsageSummary) -> Double? {
        switch self {
        case .polish:
            day.polishApplications > 0 || summary.isRecorded(day.day, since: summary.polishApplicationsStartedAt)
                ? Double(day.polishApplications) : nil
        case .translation: Double(day.translationCompletions)
        case .activeTime: day.activeMinutes
        case .messages: Double(day.messagesCreated)
        }
    }
    func total(in summary: UsageSummary) -> Double? {
        switch self {
        case .polish: summary.polishApplications.map(Double.init)
        case .translation: Double(summary.translationCompletions)
        case .activeTime: summary.totals.activeMinutes
        case .messages: Double(summary.totals.messagesCreated)
        }
    }
    func formatted(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...(self == .activeTime ? 1 : 0))))
    }
    func historyNote(_ summary: UsageSummary) -> String? {
        let start: Date?
        switch self {
        case .polish where summary.hasPartialPolishHistory: start = summary.polishApplicationsStartedAt
        default: return nil
        }
        return "Recorded since \(summary.recordingLabel(start)). The first day may be partial."
    }
}

/// Usage needs denser grouping than configurable settings so the workspace stays in view.
private struct UsageCard<Content: View>: View {
    let title: String?
    let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(ZDraftTheme.Typography.buttonLabel)
                    .accessibilityAddTraits(.isHeader)
            }
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .zDraftSurface()
        .accessibilityElement(children: .contain)
    }
}
