import Foundation

/// Date and time text for the chat list and the transcript, in the user's
/// locale and calendar. Dates close to now read as words ("Today"), older
/// ones as dates (HIG, Writing: use plain, familiar words).
extension Date {
    /// The time of day, such as "14:05" or "2:05 PM".
    var timeLabel: String {
        formatted(date: .omitted, time: .shortened)
    }

    /// The day of the transcript separators: "Today", "Yesterday", or the
    /// weekday and date, with the year when it is not this year.
    func dayLabel(calendar: Calendar = .current, now: Date = .now) -> String {
        if calendar.isDate(self, inSameDayAs: now) { return String(localized: "Today") }
        if calendar.isDateInYesterday(self) { return String(localized: "Yesterday") }
        if calendar.isDate(self, equalTo: now, toGranularity: .year) {
            return atSentenceStart(.dateTime.weekday(.wide).day().month(.wide))
        }
        return formatted(.dateTime.day().month(.wide).year())
    }

    /// The short label of a chat row: the time today, then "Yesterday", the
    /// weekday for the rest of the week, and the date for older chats.
    func chatListLabel(calendar: Calendar = .current, now: Date = .now) -> String {
        if calendar.isDate(self, inSameDayAs: now) { return timeLabel }
        if calendar.isDateInYesterday(self) { return String(localized: "Yesterday") }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: self),
                                           to: calendar.startOfDay(for: now)).day ?? .max
        if days < 7 { return atSentenceStart(.dateTime.weekday(.wide)) }
        if calendar.isDate(self, equalTo: now, toGranularity: .year) {
            return formatted(.dateTime.day().month(.abbreviated))
        }
        return formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// A weekday label that stands alone starts with a capital letter, as
    /// "Yesterday" does ("środa" becomes "Środa").
    private func atSentenceStart(_ style: Date.FormatStyle) -> String {
        var style = style
        style.capitalizationContext = .beginningOfSentence
        return formatted(style)
    }
}
