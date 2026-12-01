import Foundation

/// Booking from the 3D layout map (Mconnect / web parity): which plots the
/// booking form offers, the per-plot draft key and the booking date window.
/// Pure, so the helper harness can test it.
nonisolated enum BookingLayoutRules {
    /// Free plots, plus the plots this staff holds on the layout map (the
    /// server marks only the caller's own holds with heldByMe).
    static func isBookable(status: String?, rawStatus: String?, heldByMe: Bool?) -> Bool {
        func clean(_ value: String?) -> String {
            (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return clean(status) == "available" || clean(rawStatus) == "available" || heldByMe == true
    }

    /// A booking opened on a plot keeps its own draft, so it never overwrites
    /// (or mixes with) the "+" booking's draft.
    static func standaloneDraftKey(staffId: String, plotId: String?) -> String {
        if let plotId, !plotId.isEmpty { return "standalone:\(staffId):plot:\(plotId)" }
        return "standalone:\(staffId)"
    }

    /// Server rule (bookings.create): no future booking date; older than 7
    /// days only for super admins ([oldestYmd] nil). Dates are yyyy-MM-dd.
    static func bookingDateError(dateYmd: String?, todayYmd: String, oldestYmd: String?) -> String? {
        guard let dateYmd, !dateYmd.isEmpty else { return nil }
        if dateYmd > todayYmd { return "Booking date cannot be in the future" }
        if let oldestYmd, dateYmd < oldestYmd {
            return "Booking date can only be today or within the last 7 days"
        }
        return nil
    }

    static let bookingDateBackDays = 7
}
