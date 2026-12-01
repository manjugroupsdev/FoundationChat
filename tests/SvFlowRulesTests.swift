import Foundation

/// MMS-278 / MMS-279 (Android parity): booking outcome questions, the SV
/// counselling gate, the AI line, CP outcome names and the Not Booking
/// location reason.
@main
struct SvFlowRulesTests {
    static func main() {
        // Outcome questions: every field, then booking reasons (+ other text).
        var draft = SvOutcomeAnswersRules.Draft()
        precondition(SvOutcomeAnswersRules.validate(outcome: "converted_to_booking", draft: draft) == "Choose the Income Range")
        draft.incomeRange = "25k_50k"
        draft.budgetPreferred = "10_20l"
        draft.repaymentMode = "home_loan"
        draft.propertyType = "plot"
        precondition(SvOutcomeAnswersRules.validate(outcome: "converted_to_booking", draft: draft) == "Detailed Remarks are required")
        draft.detailedRemarks = "  Family liked the layout.  "
        precondition(SvOutcomeAnswersRules.validate(outcome: "follow_up", draft: draft) == nil)
        precondition(SvOutcomeAnswersRules.validate(outcome: "converted_to_booking", draft: draft) == "Choose at least one Reason for Booking")
        draft.bookingReasons = ["location", "other"]
        precondition(SvOutcomeAnswersRules.validate(outcome: "converted_to_booking", draft: draft) == "Type the other Reason for Booking")
        draft.bookingReasonOther = String(repeating: "a", count: 201)
        precondition(SvOutcomeAnswersRules.validate(outcome: "converted_to_booking", draft: draft)?.contains("at most 200") == true)
        draft.bookingReasonOther = "Near my office"
        precondition(SvOutcomeAnswersRules.validate(outcome: "converted_to_booking", draft: draft) == nil)
        let booking = SvOutcomeAnswersRules.payload(outcome: "converted_to_booking", draft: draft)
        precondition(booking.detailedRemarks == "Family liked the layout.")
        precondition(booking.bookingReasons == ["location", "other"] && booking.bookingReasonOther == "Near my office")
        let followUp = SvOutcomeAnswersRules.payload(outcome: "follow_up", draft: draft)
        precondition(followUp.bookingReasons == nil && followUp.bookingReasonOther == nil)

        // AI pre-fill keeps typed values and drops unknown keys.
        var typed = SvOutcomeAnswersRules.Draft()
        typed.budgetPreferred = "above_40l"
        let filled = SvOutcomeAnswersRules.prefilled(
            typed, incomeRange: "50k_1l", budgetPreferred: "10_20l", repaymentMode: "unknown",
            propertyType: "villa", summary: "Wants a villa.", bookingReasons: ["offer", "nope", "other"]
        )
        precondition(filled.incomeRange == "50k_1l" && filled.budgetPreferred == "above_40l")
        precondition(filled.repaymentMode.isEmpty && filled.propertyType == "villa")
        precondition(filled.detailedRemarks == "Wants a villa." && filled.bookingReasons == ["offer"])

        // Counselling gate: Start → Outcome (recording) → Booking / Not Booking.
        typealias Gate = SvCounsellingGate
        precondition(Gate.step(outcomeOpen: false, qrScannedIn: true, started: false, stopped: false, choicesOpen: false) == .none)
        precondition(Gate.step(outcomeOpen: true, qrScannedIn: false, started: false, stopped: false, choicesOpen: false) == .choices)
        precondition(Gate.step(outcomeOpen: true, qrScannedIn: true, started: false, stopped: false, choicesOpen: false) == .startCounselling)
        precondition(Gate.step(outcomeOpen: true, qrScannedIn: true, started: true, stopped: false, choicesOpen: false) == .outcome)
        precondition(Gate.step(outcomeOpen: true, qrScannedIn: true, started: true, stopped: false, choicesOpen: true) == .outcome)
        precondition(Gate.step(outcomeOpen: true, qrScannedIn: true, started: true, stopped: true, choicesOpen: false) == .outcome)
        precondition(Gate.step(outcomeOpen: true, qrScannedIn: true, started: true, stopped: true, choicesOpen: true) == .choices)
        precondition(Gate.isQrScannedIn(qrScannedAt: 1, status: "on_site"))
        precondition(Gate.isQrScannedIn(qrScannedAt: 1, status: "On Counselling"))
        precondition(!Gate.isQrScannedIn(qrScannedAt: nil, status: "on_site"))
        precondition(!Gate.isQrScannedIn(qrScannedAt: 1, status: "completed"))
        precondition(Gate.aiSuggestionLine(status: "disabled", suggestedOutcome: nil, confidence: nil) == nil)
        precondition(Gate.aiSuggestionLine(status: "completed", suggestedOutcome: "converted_to_booking", confidence: "high")!
            .hasPrefix("✨ AI suggests: Booking (high confidence)"))
        precondition(Gate.aiSuggestionLine(status: "completed", suggestedOutcome: "follow_up", confidence: nil)!
            .hasPrefix("✨ AI suggests: Not Booking."))
        precondition(Gate.aiSuggestionLine(status: "queued", suggestedOutcome: nil, confidence: nil)!.contains("listening"))

        // CP outcome names and the SV-fixed order.
        precondition(CpOutcomeLabels.svFixedOptions.map(\.label) == [
            "Site Visit Confirmed / Rescheduled", "Converted as Booking",
            "Client Not Interested / Cancelled", "Rejected",
        ])
        precondition(CpOutcomeLabels.completedLabel("converted_to_site_visit", svFixed: true) == "Site Visit Confirmed / Rescheduled")
        precondition(CpOutcomeLabels.completedLabel("converted_to_site_visit", svFixed: false) == "Site Visit")
        precondition(CpOutcomeLabels.completedLabel("not_interested", svFixed: true) == "Client Not Interested / Cancelled")
        precondition(CpOutcomeLabels.completedLabel("postponed", svFixed: false) == "Follow-up")
        precondition(CpOutcomeLabels.completedLabel("some_new_outcome", svFixed: false) == "Some new outcome")
        precondition(CpOutcomeLabels.completedLabel(nil, svFixed: false) == nil)
        precondition(CpOutcomeLabels.cpTypeGetsAiOutcomeHint("sv_cum_cp"))
        precondition(!CpOutcomeLabels.cpTypeGetsAiOutcomeHint("collection_cp"))

        print("SvFlowRulesTests: all checks passed")

        // SV stepper (Android parity): 6 cab / 3 own-vehicle nodes; QR scan = On Site;
        // a driver-only "on site" (travel desk) stays at Picked From CP.
        precondition(SvStatusStepper.cabTitles.count == 6 && SvStatusStepper.ownVehicleTitles.count == 3)
        precondition(SvStatusStepper.index(legacyCabIndex: 0, completed: false, onSite: false, ownVehicle: false) == 0)
        precondition(SvStatusStepper.index(legacyCabIndex: 2, completed: false, onSite: false, ownVehicle: false) == 2)
        precondition(SvStatusStepper.index(legacyCabIndex: 4, completed: false, onSite: false, ownVehicle: false) == 3)
        precondition(SvStatusStepper.index(legacyCabIndex: 3, completed: false, onSite: true, ownVehicle: false) == 4)
        precondition(SvStatusStepper.index(legacyCabIndex: 1, completed: true, onSite: false, ownVehicle: false) == 5)
        precondition(SvStatusStepper.index(legacyCabIndex: 8, completed: false, onSite: false, ownVehicle: false) == 5)
        precondition(SvStatusStepper.index(legacyCabIndex: 3, completed: false, onSite: false, ownVehicle: true) == 0)
        precondition(SvStatusStepper.index(legacyCabIndex: 0, completed: false, onSite: true, ownVehicle: true) == 1)
        precondition(SvStatusStepper.index(legacyCabIndex: 0, completed: true, onSite: true, ownVehicle: true) == 2)
        precondition(SvStatusStepper.isOnSite(status: "scheduled", qrScannedIn: true))
        precondition(SvStatusStepper.isOnSite(status: "On Counselling", qrScannedIn: false))
        precondition(!SvStatusStepper.isOnSite(status: "arrived", qrScannedIn: false))
    }
}
