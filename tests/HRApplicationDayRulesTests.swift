import Foundation

@main struct HRApplicationDayRulesTests {
    static func main() {
        let now = ISO8601DateFormatter().date(from: "2026-11-30T19:00:00Z")!
        precondition(HRApplicationDayRules.period(now).key == "2026-12")
        precondition(HRApplicationDayRules.period(now).year == 2026 && HRApplicationDayRules.period(now).month == 12)
        let yearBoundary = ISO8601DateFormatter().date(from: "2026-12-31T18:30:00Z")!
        precondition(HRApplicationDayRules.period(yearBoundary).key == "2027-01")
        let newYork = TimeZone(identifier: "America/New_York")!
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let picked = ISO8601DateFormatter().date(from: "2026-11-30T15:00:00Z")! // Tokyo's selected Dec 1.
        precondition(HRApplicationDayRules.day(picked, zone: tokyo) == "2026-12-01")
        precondition(!HRApplicationDayRules.isPast(picked, now: now, pickerZone: tokyo))
        let todayInNewYork = HRApplicationDayRules.startOfToday(now: now, pickerZone: newYork)
        precondition(HRApplicationDayRules.day(todayInNewYork, zone: newYork) == "2026-12-01")
        precondition(HRApplicationDayRules.isPast(now, now: now, pickerZone: newYork))
        let before = ISO8601DateFormatter().date(from: "2026-11-30T17:00:00Z")!
        precondition(!HRApplicationDayRules.isPast(now, now: before, pickerZone: newYork))
        let santiago = TimeZone(identifier: "America/Santiago")!
        let gap = ISO8601DateFormatter().date(from: "2026-09-06T08:00:00Z")!
        precondition(HRApplicationDayRules.day(HRApplicationDayRules.startOfToday(now: gap, pickerZone: santiago), zone: santiago) == "2026-09-06")
        print("HRApplicationDayRulesTests passed")
    }
}
