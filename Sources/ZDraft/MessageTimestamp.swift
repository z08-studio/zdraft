import SwiftUI

struct MessageTimestamp: View {
    let updatedAt: Date
    let referenceDate: Date
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        var localCalendar = calendar
        localCalendar.timeZone = timeZone
        let label = Self.label(for: updatedAt, relativeTo: referenceDate, calendar: localCalendar, locale: locale)
        let fullTimestamp = updatedAt.formatted(Date.FormatStyle(
            date: .long, time: .shortened, locale: locale, calendar: localCalendar, timeZone: timeZone
        ))
        return Text(verbatim: label)
            .font(ZDraftTheme.Typography.metadata)
            .foregroundStyle(ZDraftTheme.Palette.textTertiary)
            .fixedSize()
            .frame(minWidth: 34, minHeight: 26, alignment: .trailing)
            .accessibilityLabel(Text(verbatim: fullTimestamp))
    }

    static func label(for date: Date, relativeTo now: Date, calendar: Calendar, locale: Locale) -> String {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        if day == today {
            return date.formatted(Date.VerbatimFormatStyle(
                format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                locale: locale, timeZone: calendar.timeZone, calendar: calendar
            ))
        }

        // Count forward so month ends and leap-day anniversaries use the calendar's actual boundaries.
        let elapsed = calendar.dateComponents([.year, .month, .day], from: min(day, today), to: max(day, today))
        let count: Int
        let unit: String
        if let years = elapsed.year, years > 0 {
            (count, unit) = (years, "y")
        } else if let months = elapsed.month, months > 0 {
            (count, unit) = (months, "mo")
        } else {
            (count, unit) = (elapsed.day ?? 0, "d")
        }
        let age = count.formatted(.number.grouping(.never).locale(locale)) + unit
        return day < today ? age : "+\(age)"
    }
}
