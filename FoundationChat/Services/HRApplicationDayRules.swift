import Foundation

/// Picker values retain their displayed local day; the allowed minimum is IST today.
nonisolated enum HRApplicationDayRules {
    static let ist = TimeZone(identifier: "Asia/Kolkata")!
    struct Period: Equatable, Sendable {
        let year: Int
        let month: Int
        var key: String { String(format: "%04d-%02d", year, month) }
    }
    static func period(_ now: Date = Date()) -> Period {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ist
        return Period(year: calendar.component(.year, from: now), month: calendar.component(.month, from: now))
    }
    static func day(_ value: Date, zone: TimeZone) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: value)
    }
    static func isPast(_ selected: Date, now: Date = Date(), pickerZone: TimeZone = .current) -> Bool {
        day(selected, zone: pickerZone) < day(now, zone: ist)
    }
    static func startOfToday(now: Date = Date(), pickerZone: TimeZone = .current) -> Date {
        var istCalendar = Calendar(identifier: .gregorian)
        istCalendar.timeZone = ist
        var components = istCalendar.dateComponents([.year, .month, .day], from: now)
        components.hour = 12
        var picker = Calendar(identifier: .gregorian)
        picker.timeZone = pickerZone
        // Calendar resolves a valid day's DST midnight gap to its first valid time.
        return picker.startOfDay(for: picker.date(from: components)!)
    }
}
