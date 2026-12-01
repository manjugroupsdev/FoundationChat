import Foundation

/// SV & CP update flow rules (MMS-278 / MMS-279), ported from Android
/// (SvOutcomeAnswers.kt, SiteVisitOverviewFragment.applyCounsellingGate,
/// CpOutcomeLabels.kt). Foundation only, so tests/SvFlowRulesTests.swift can
/// check them without the app.

// MARK: - Booking outcome questions

nonisolated enum SvOutcomeAnswersRules {
    struct Option: Identifiable, Hashable, Sendable {
        let key: String
        let label: String
        var id: String { key }
    }

    static let incomeRanges: [Option] = [
        Option(key: "below_25k", label: "Below ₹25,000"),
        Option(key: "25k_50k", label: "₹25,000 – ₹50,000"),
        Option(key: "50k_1l", label: "₹50,000 – ₹1,00,000"),
        Option(key: "above_1l", label: "Above ₹1,00,000"),
    ]
    static let budgets: [Option] = [
        Option(key: "below_10l", label: "Below 10 Lacs"),
        Option(key: "10_20l", label: "10 to 20 Lacs"),
        Option(key: "20_40l", label: "20 to 40 Lacs"),
        Option(key: "above_40l", label: "Above 40 Lacs"),
    ]
    static let repaymentModes: [Option] = [
        Option(key: "home_loan", label: "Home loan"),
        Option(key: "own_funds", label: "Own funds"),
        Option(key: "home_loan_own_funds", label: "Home loan + own funds"),
    ]
    static let propertyTypes: [Option] = [
        Option(key: "villa", label: "Villa"),
        Option(key: "plot", label: "Plot"),
    ]
    static let bookingReasons: [Option] = [
        Option(key: "location", label: "Location"),
        Option(key: "budget_fits", label: "Budget fits"),
        Option(key: "liked_plot", label: "Liked the plot or facing"),
        Option(key: "amenities", label: "Amenities"),
        Option(key: "offer", label: "Offer or discount"),
        Option(key: "loan_support", label: "Loan support"),
        Option(key: "other", label: "Other"),
    ]

    static let remarksMax = 1000
    static let otherReasonMax = 200
    static let outcomeBooking = "converted_to_booking"
    static let outcomeFollowUp = "follow_up"

    struct Draft: Equatable, Sendable {
        var incomeRange = ""
        var budgetPreferred = ""
        var repaymentMode = ""
        var propertyType = ""
        var detailedRemarks = ""
        var bookingReasons: [String] = []
        var bookingReasonOther = ""
    }

    /// The first problem as the message to show, or nil when it can be saved.
    static func validate(outcome: String, draft: Draft) -> String? {
        if draft.incomeRange.isEmpty { return "Choose the Income Range" }
        if draft.budgetPreferred.isEmpty { return "Choose the Budget Preferred" }
        if draft.repaymentMode.isEmpty { return "Choose the Repayment Mode" }
        if draft.propertyType.isEmpty { return "Choose Villa or Plot" }
        let remarks = draft.detailedRemarks.trimmingCharacters(in: .whitespacesAndNewlines)
        if remarks.isEmpty { return "Detailed Remarks are required" }
        if remarks.count > remarksMax { return "Detailed Remarks must be at most \(remarksMax) characters" }
        if outcome == outcomeBooking {
            if draft.bookingReasons.isEmpty { return "Choose at least one Reason for Booking" }
            if draft.bookingReasons.contains("other") {
                let other = draft.bookingReasonOther.trimmingCharacters(in: .whitespacesAndNewlines)
                if other.isEmpty { return "Type the other Reason for Booking" }
                if other.count > otherReasonMax {
                    return "The other Reason for Booking must be at most \(otherReasonMax) characters"
                }
            }
        }
        return nil
    }

    /// AI pre-fill: only the values the AI actually chose from the lists.
    static func prefilled(
        _ draft: Draft,
        incomeRange: String?,
        budgetPreferred: String?,
        repaymentMode: String?,
        propertyType: String?,
        summary: String?,
        bookingReasons: [String]?
    ) -> Draft {
        func pick(_ value: String?, _ options: [Option]) -> String? {
            guard let value, options.contains(where: { $0.key == value }) else { return nil }
            return value
        }
        var next = draft
        if next.incomeRange.isEmpty, let v = pick(incomeRange, incomeRanges) { next.incomeRange = v }
        if next.budgetPreferred.isEmpty, let v = pick(budgetPreferred, budgets) { next.budgetPreferred = v }
        if next.repaymentMode.isEmpty, let v = pick(repaymentMode, repaymentModes) { next.repaymentMode = v }
        if next.propertyType.isEmpty, let v = pick(propertyType, propertyTypes) { next.propertyType = v }
        if next.detailedRemarks.isEmpty, let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            next.detailedRemarks = String(summary.prefix(remarksMax))
        }
        if next.bookingReasons.isEmpty {
            let keys = (bookingReasons ?? []).filter { key in
                key != "other" && self.bookingReasons.contains(where: { $0.key == key })
            }
            next.bookingReasons = Array(Set(keys)).sorted()
        }
        return next
    }

    /// The request body's outcomeAnswers.
    static func payload(outcome: String, draft: Draft) -> SvOutcomeAnswersFields {
        let booking = outcome == outcomeBooking
        var reasons: [String] = []
        for key in draft.bookingReasons where !reasons.contains(key) { reasons.append(key) }
        return SvOutcomeAnswersFields(
            incomeRange: draft.incomeRange,
            budgetPreferred: draft.budgetPreferred,
            repaymentMode: draft.repaymentMode,
            propertyType: draft.propertyType,
            detailedRemarks: draft.detailedRemarks.trimmingCharacters(in: .whitespacesAndNewlines),
            bookingReasons: booking ? reasons : nil,
            bookingReasonOther: booking && reasons.contains("other")
                ? draft.bookingReasonOther.trimmingCharacters(in: .whitespacesAndNewlines)
                : nil
        )
    }
}

/// The answers as they go to the server (see SvOutcomeAnswersPayload).
nonisolated struct SvOutcomeAnswersFields: Encodable, Equatable, Sendable {
    let incomeRange: String
    let budgetPreferred: String
    let repaymentMode: String
    let propertyType: String
    let detailedRemarks: String
    let bookingReasons: [String]?
    let bookingReasonOther: String?
}

// MARK: - Counselling gate on the SV page

/// After the client's QR scan: Start Counselling → Outcome (stops the
/// recording) → Booking / Not Booking. There is no recording screen. An SV that
/// was never QR scanned (older flow) shows the two outcomes directly.
nonisolated enum SvCounsellingGate {
    enum Step: Equatable, Sendable {
        /// Nothing to record yet (the outcome is closed or locked).
        case none
        case startCounselling
        /// Recording (here or on the Site Incharge's phone): Outcome stops it.
        case outcome
        case choices
    }

    static func step(
        outcomeOpen: Bool,
        qrScannedIn: Bool,
        started: Bool,
        stopped: Bool,
        choicesOpen: Bool
    ) -> Step {
        guard outcomeOpen else { return .none }
        let newFlow = qrScannedIn
        if !newFlow { return .choices }
        if !started { return .startCounselling }
        if stopped && choicesOpen { return .choices }
        return .outcome
    }

    /// "AI suggests: Booking (high confidence) …" while the outcome is open.
    static func aiSuggestionLine(status: String?, suggestedOutcome: String?, confidence: String?) -> String? {
        switch status {
        case "disabled": return nil
        case "completed" where suggestedOutcome != nil:
            let booking = suggestedOutcome == SvOutcomeAnswersRules.outcomeBooking
            let outcome = booking ? "Booking" : "Not Booking"
            let level = confidence.map { " (\($0) confidence)" } ?? ""
            return booking
                ? "✨ AI suggests: \(outcome)\(level). The answers are pre-filled; you can change them."
                : "✨ AI suggests: \(outcome)\(level). You decide the outcome."
        case "failed":
            return "AI suggestion isn't available for this recording. Pick the outcome yourself."
        default:
            return "✨ AI is listening to the recording… you can pick the outcome yourself meanwhile."
        }
    }

    /// The SV's own status after the QR scan (on_site, or on_counselling until
    /// the server's rollout switch is on).
    static func isQrScannedIn(qrScannedAt: Int64?, status: String?) -> Bool {
        guard qrScannedAt != nil else { return false }
        let normalized = (status ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: " ", with: "_")
        return ["on_site", "on_counselling"].contains(normalized)
    }
}

// MARK: - SV status stepper (Android SiteVisitOverviewFragment parity)

/// The SV detail stepper of the new flow. Cab: Scheduled · Assigned · Reached CP
/// · Picked From CP · On Site · Done. Own vehicle: Scheduled · On Site · Done.
/// The return trip (picked from site / dropped) and Consulting stay on the Fleet
/// screen only. Done once the outcome exists; On Site once the client's QR was
/// scanned (or an older SV is in a later status); otherwise at most Picked From
/// CP, because the driver reaching the site is a Fleet milestone, not the SV's.
nonisolated enum SvStatusStepper {
    static let cabTitles = ["SCHEDULED", "ASSIGNED", "REACHED CP", "PICKED FROM CP", "ON SITE", "DONE"]
    static let ownVehicleTitles = ["SCHEDULED", "ON SITE", "DONE"]

    /// Statuses that mean the client is (or was) at the site.
    static func isOnSite(status: String?, qrScannedIn: Bool) -> Bool {
        if qrScannedIn { return true }
        let normalized = (status ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: " ", with: "_")
        return ["on_site", "on_counselling", "consulting", "picked_from_site", "dropped"].contains(normalized)
    }

    /// - Parameter legacyCabIndex: the old 9-node cab index (0 Scheduled … 8 Done).
    static func index(legacyCabIndex: Int, completed: Bool, onSite: Bool, ownVehicle: Bool) -> Int {
        if ownVehicle {
            if completed || legacyCabIndex >= 8 { return 2 }
            return onSite ? 1 : 0
        }
        if completed || legacyCabIndex >= 8 { return 5 }
        if onSite { return 4 }
        return min(max(legacyCabIndex, 0), 3)
    }
}

// MARK: - CP outcome names

nonisolated enum CpOutcomeLabels {
    /// The SV-fixed CP outcome picker, in the order staff see it: key to label.
    static let svFixedOptions: [(key: String, label: String)] = [
        ("SITE_VISIT", "Site Visit Confirmed / Rescheduled"),
        ("BOOKING", "Converted as Booking"),
        ("NOT_INTERESTED", "Client Not Interested / Cancelled"),
        ("REJECT", "Rejected"),
    ]

    /// The CP outcome as staff saw it, for the "Outcome Completed" sheet.
    static func completedLabel(_ outcome: String?, svFixed: Bool) -> String? {
        let key = (outcome ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_")
        guard !key.isEmpty else { return nil }
        switch key {
        case "converted_to_booking", "booking": return "Converted as Booking"
        case "converted_to_site_visit", "site_visit":
            return svFixed ? "Site Visit Confirmed / Rescheduled" : "Site Visit"
        case "postponed", "follow_up": return "Follow-up"
        case "not_interested": return svFixed ? "Client Not Interested / Cancelled" : "Client Not Interested"
        case "rejected": return "Rejected"
        case "cancelled": return "Cancelled"
        case "interested": return "Interested"
        case "other": return "Others"
        case "old_client_visited": return "Old client visited"
        case "gift_distributed": return "Gift distributed"
        case "collection_done": return "Collection done"
        case "not_collected": return "Not collected"
        default:
            let words = key.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    /// Client-meeting CP types: they get the AI outcome hint (all types record).
    static func cpTypeGetsAiOutcomeHint(_ cpType: String?) -> Bool {
        ["new_client_cp", "follow_up", "sv_cum_cp"].contains((cpType ?? "").lowercased())
    }
}
