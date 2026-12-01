import Foundation

/// Booking from the layout map (Mconnect parity): bookable plots, per-plot
/// drafts and the booking date window.
@main
struct BookingLayoutRulesTests {
    static func main() {
        // Free plots and my own holds are bookable; others' holds are not.
        precondition(BookingLayoutRules.isBookable(status: "available", rawStatus: nil, heldByMe: nil))
        precondition(BookingLayoutRules.isBookable(status: " Available ", rawStatus: nil, heldByMe: false))
        precondition(BookingLayoutRules.isBookable(status: "held", rawStatus: "available", heldByMe: nil))
        precondition(BookingLayoutRules.isBookable(status: "held", rawStatus: "reserved", heldByMe: true))
        precondition(!BookingLayoutRules.isBookable(status: "held", rawStatus: "reserved", heldByMe: nil))
        precondition(!BookingLayoutRules.isBookable(status: "booked", rawStatus: "reserved", heldByMe: false))

        // One draft per plot; the "+" booking keeps the old key.
        precondition(BookingLayoutRules.standaloneDraftKey(staffId: "s1", plotId: nil) == "standalone:s1")
        precondition(BookingLayoutRules.standaloneDraftKey(staffId: "s1", plotId: "") == "standalone:s1")
        precondition(BookingLayoutRules.standaloneDraftKey(staffId: "s1", plotId: "u25") == "standalone:s1:plot:u25")

        // Booking date: today back to 7 days; super admin any past date.
        let today = "2026-11-29", oldest = "2026-11-22"
        precondition(BookingLayoutRules.bookingDateError(dateYmd: "2026-11-29", todayYmd: today, oldestYmd: oldest) == nil)
        precondition(BookingLayoutRules.bookingDateError(dateYmd: "2026-11-22", todayYmd: today, oldestYmd: oldest) == nil)
        precondition(BookingLayoutRules.bookingDateError(dateYmd: "2026-11-30", todayYmd: today, oldestYmd: oldest) == "Booking date cannot be in the future")
        precondition(BookingLayoutRules.bookingDateError(dateYmd: "2026-11-21", todayYmd: today, oldestYmd: oldest) == "Booking date can only be today or within the last 7 days")
        precondition(BookingLayoutRules.bookingDateError(dateYmd: "2026-01-01", todayYmd: today, oldestYmd: nil) == nil)
        precondition(BookingLayoutRules.bookingDateError(dateYmd: "2026-12-01", todayYmd: today, oldestYmd: nil) == "Booking date cannot be in the future")
        precondition(BookingLayoutRules.bookingDateError(dateYmd: "", todayYmd: today, oldestYmd: oldest) == nil)
        print("BookingLayoutRulesTests passed")
    }
}
