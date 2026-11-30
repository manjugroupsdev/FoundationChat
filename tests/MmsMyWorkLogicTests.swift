import Foundation

// MMS-328: MMS outcome rules (Android MmsOutcomeRulesTest) and the read-only
// dialer call tracker (Android CallManager). Compile with:
//   swiftc -parse-as-library FoundationChat/Services/{MyWorkModels,MyWorkFormat,
//     MyWorkLeadTimeline,OutcomeLogic,MyWorkCallTracking}.swift tests/MmsMyWorkLogicTests.swift

@main
struct MmsMyWorkLogicTests {
    static let target = OutcomeTarget(leadId: "lead1", customerName: "Ravi", source: MyWorkOutcomeSource(workItemId: "w1"))
    static let now: Int64 = 1_700_000_000_000

    static func main() async {
        flowsMatchTheWebInWebOrder()
        aiSuggestionsMapToMmsFlows()
        notInterestedDifferentPropertyNeedsTypeAndBudget()
        notInterestedRemarksMatchTheWebEncoding()
        notInterestedOtherReasonUsesNotes()
        svNeedsTheCreatedVisitAndLinksIt()
        cpNeedsTheCreatedVisitAndLinksIt()
        bookingMarksOnlineBookingHot()
        invalidLeadAndJobEnquiryAreConfirmOnly()
        idempotencyKeyChangesWithTheLinkedVisit()
        leadStatusesAreTheMmsList()
        await saverRunsTheWebOrder()
        callTrackerLabelsAndEndsOnce()
        callTrackerIncomingIsNotPlaced()
        print("MmsMyWorkLogicTests passed")
    }

    static func flowsMatchTheWebInWebOrder() {
        precondition(OutcomeRules.visibleFlows() == [.followUp, .sv, .cpVisit, .booking, .notInterested, .complaint, .jobEnquiry, .invalidLead])
        precondition(OutcomeRules.visibleFlows().map(\.label) == ["Follow-up", "SV", "CP", "Booking", "Not Interested", "Complaint", "Job Enquiry", "Invalid Lead"])
    }

    static func aiSuggestionsMapToMmsFlows() {
        precondition(OutcomeRules.suggestedFlow("site_visit") == .sv)
        precondition(OutcomeRules.suggestedFlow("CP") == .cpVisit)
        precondition(OutcomeRules.suggestedFlow("booking") == .booking)
        precondition(OutcomeRules.suggestedFlow("support") == nil)
    }

    static func notInterestedDifferentPropertyNeedsTypeAndBudget() {
        let base = OutcomeDraft(flow: .notInterested)
        precondition(OutcomeRules.validate(base, nowMs: now) == "Select preferred property type")
        var typed = base
        typed.niPropertyType = "Plot"
        precondition(OutcomeRules.validate(typed, nowMs: now) == "Select budget or choose custom entry")
        var custom = typed
        custom.niBudget = MmsNotInterested.customBudget
        precondition(OutcomeRules.validate(custom, nowMs: now) == "Enter the customer's budget")
        custom.niCustomBudget = "40 lakhs"
        precondition(OutcomeRules.validate(custom, nowMs: now) == nil)
    }

    static func json(_ remarks: String) -> [String: Any] {
        precondition(remarks.hasPrefix("NOT_INTERESTED::"))
        let body = String(remarks.dropFirst("NOT_INTERESTED::".count))
        return (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
    }

    static func notInterestedRemarksMatchTheWebEncoding() {
        let draft = OutcomeDraft(
            flow: .notInterested, niPropertyType: "Villa", niLocations: " Kovai, Salem ,Kovai ",
            niPaymentType: "Loan", niBudget: MmsNotInterested.budgetRanges[1]
        )
        let parsed = json(OutcomeRules.remarks(draft)!)
        precondition((parsed["reasons"] as? [String]) == [])
        precondition((parsed["locations"] as? [String]) == ["Kovai", "Salem"])
        precondition(parsed["propertyType"] as? String == "Villa")
        precondition(parsed["paymentType"] as? String == "Loan")
        precondition(parsed["budgetRange"] as? String == MmsNotInterested.budgetRanges[1])
        let update = OutcomeRules.leadStatusRequest(target, draft)!
        precondition(update.followUpStatus == "rejected")
        precondition(update.locationPreferred == "Kovai, Salem")
        precondition(update.budget == MmsNotInterested.budgetRanges[1])
        precondition(OutcomeRules.temperature(draft) == "cold")
    }

    static func notInterestedOtherReasonUsesNotes() {
        var draft = OutcomeDraft(flow: .notInterested, niMode: .other)
        precondition(OutcomeRules.validate(draft, nowMs: now) == "Enter notes for the not interested reason")
        draft.notes = " Bought elsewhere "
        let parsed = json(OutcomeRules.remarks(draft)!)
        precondition((parsed["reasons"] as? [String]) == ["Other"])
        precondition(parsed["notes"] as? String == "Bought elsewhere")
        let update = OutcomeRules.leadStatusRequest(target, draft)!
        precondition(update.locationPreferred == nil && update.budget == nil)
    }

    static func svNeedsTheCreatedVisitAndLinksIt() {
        let draft = OutcomeDraft(flow: .sv)
        precondition(OutcomeRules.validate(draft, nowMs: now) == "Create the site visit or GM handoff before completing this call as Site visit.")
        let created = OutcomeDraft(flow: .sv, createdSiteVisitId: "sv1")
        precondition(OutcomeRules.validate(created, nowMs: now) == nil)
        let request = OutcomeRules.saveRequest(target, created, linkedFollowupId: nil)
        precondition(request.result == "site_visit" && request.temperature == "hot")
        precondition(request.mfplSiteVisitId == "sv1" && request.mfplCpVisitId == nil)
        let handoff = OutcomeDraft(flow: .sv, createdHandoffId: "h1")
        precondition(OutcomeRules.validate(handoff, nowMs: now) == nil)
        precondition(OutcomeRules.saveRequest(target, handoff, linkedFollowupId: nil).mfplHandoffId == "h1")
        precondition(OutcomeRules.leadStatusBeforeSave(.sv) == nil)
    }

    static func cpNeedsTheCreatedVisitAndLinksIt() {
        let draft = OutcomeDraft(flow: .cpVisit)
        precondition(OutcomeRules.validate(draft, nowMs: now) == "Create the CP visit before completing this call as CP visit.")
        let request = OutcomeRules.saveRequest(target, OutcomeDraft(flow: .cpVisit, createdVisitId: "cp1"), linkedFollowupId: nil)
        precondition(request.result == "client_place_visit" && request.temperature == "warm")
        precondition(request.mfplCpVisitId == "cp1" && request.mfplSiteVisitId == nil)
    }

    static func bookingMarksOnlineBookingHot() {
        let draft = OutcomeDraft(flow: .booking, notes: "Pay link sent")
        precondition(OutcomeRules.validate(draft, nowMs: now) == nil)
        precondition(OutcomeRules.leadStatusBeforeSave(.booking) == "online_booking")
        let request = OutcomeRules.saveRequest(target, draft, linkedFollowupId: nil)
        precondition(request.result == "booking" && request.temperature == "hot" && request.remarks == "Pay link sent")
        precondition(OutcomeRules.leadStatusBeforeSave(.complaint) == "complaints")
        precondition(OutcomeRules.temperature(OutcomeDraft(flow: .complaint)) == "warm")
    }

    static func invalidLeadAndJobEnquiryAreConfirmOnly() {
        precondition(OutcomeRules.validate(OutcomeDraft(flow: .invalidLead), nowMs: now) == nil)
        precondition(OutcomeRules.validate(OutcomeDraft(flow: .jobEnquiry), nowMs: now) == nil)
        precondition(OutcomeRules.notesHint(OutcomeDraft(flow: .invalidLead)) == nil)
        precondition(OutcomeRules.notesHint(OutcomeDraft(flow: .jobEnquiry)) == nil)
    }

    static func idempotencyKeyChangesWithTheLinkedVisit() {
        let a = OutcomeRules.saveRequest(target, OutcomeDraft(flow: .sv, createdSiteVisitId: "sv1"), linkedFollowupId: nil)
        let b = OutcomeRules.saveRequest(target, OutcomeDraft(flow: .sv, createdSiteVisitId: "sv2"), linkedFollowupId: nil)
        let c = OutcomeRules.saveRequest(target, OutcomeDraft(flow: .sv, createdHandoffId: "h1"), linkedFollowupId: nil)
        precondition(OutcomeRules.idempotencyKey(a, staffId: "s1", nowMs: now) != OutcomeRules.idempotencyKey(b, staffId: "s1", nowMs: now))
        precondition(OutcomeRules.idempotencyKey(c, staffId: "s1", nowMs: now) != OutcomeRules.idempotencyKey(a, staffId: "s1", nowMs: now))
        precondition(OutcomeRules.idempotencyKey(a, staffId: "s1", nowMs: now) == OutcomeRules.idempotencyKey(a, staffId: "s1", nowMs: now + 1_000))
        precondition(OutcomeRules.idempotencyKey(a, staffId: "s1", nowMs: now).hasPrefix("outcome:lead1:"))
    }

    static func leadStatusesAreTheMmsList() {
        precondition(MyWorkOptions.leadStatuses.map(\.value) == [
            "all", "pending", "hot", "warm", "cold", "follow_up", "not_interested", "no_response",
            "abandoned", "complaint", "job_enquiry", "sv_fixed", "cp_fixed", "booking", "trash",
        ])
        precondition(MyWorkOptions.leadStatuses.first?.label == "All lead statuses")
        precondition(MyWorkOptions.leadStatuses.last?.label == "Trash / Invalid")
        precondition(!MyWorkOptions.showsOrgTypeFilter && !MyWorkOptions.showsOutcomeFilter)
    }

    final class FakeSource: OutcomeSource, @unchecked Sendable {
        var log: [String] = []
        var lastUpdate: LeadStatusUpdateRequest?
        var lastSave: OutcomeSaveRequest?
        var failSave = false
        func staffId() async -> String? { "s1" }
        func availableSlots(_ request: FollowUpSlotsRequest) async throws -> [FollowUpSlot] { [] }
        func createFollowUp(_ request: FollowUpCreateRequest) async throws -> String { log.append("createRow"); return "f1" }
        func updateLeadStatus(_ request: LeadStatusUpdateRequest) async throws { log.append("update:\(request.followUpStatus)"); lastUpdate = request }
        func saveOutcome(_ request: OutcomeSaveRequest, idempotencyKey: String) async throws -> OutcomeReceipt {
            log.append("save:\(request.result)")
            lastSave = request
            if failSave { throw OutcomeFollowUpNotCreated() }
            return OutcomeReceipt(applied: true, result: request.result, workItemAlreadyClosed: nil)
        }
        func rescheduleFollowUp(_ request: FollowUpRescheduleRequest) async throws {}
    }

    static func saverRunsTheWebOrder() async {
        let booking = FakeSource()
        let result = await OutcomeSaver(source: booking, clock: { now }).save(target, OutcomeDraft(flow: .booking))
        precondition(result == .saved(OutcomeReceipt(applied: true, result: "booking", workItemAlreadyClosed: nil)))
        precondition(booking.log == ["update:online_booking", "save:booking"])

        let sv = FakeSource()
        _ = await OutcomeSaver(source: sv, clock: { now }).save(target, OutcomeDraft(flow: .sv, createdSiteVisitId: "sv1"))
        precondition(sv.log == ["save:site_visit"] && sv.lastSave?.mfplSiteVisitId == "sv1")

        let failing = FakeSource()
        failing.failSave = true
        let cp = await OutcomeSaver(source: failing, clock: { now }).save(target, OutcomeDraft(flow: .cpVisit, createdVisitId: "cp1"))
        guard case .failed(let message, let kept) = cp else { preconditionFailure("CP save should fail") }
        precondition(message.hasPrefix("The CP visit is created, but the call outcome was not saved"))
        precondition(kept.createdVisitId == "cp1")

        let invalid = FakeSource()
        let blocked = await OutcomeSaver(source: invalid, clock: { now }).save(target, OutcomeDraft(flow: .sv))
        precondition(blocked == .invalid(OutcomeRules.svCreateFirst) && invalid.log.isEmpty)
    }

    static func callTrackerLabelsAndEndsOnce() {
        var tracker = MyWorkCallTracker()
        tracker.expect(MyWorkCallRequest(leadId: "lead1", knownPhone: "+91 98765 43210", displayName: "Ravi"), nowMs: now)
        tracker.observe(stage: .connecting, peer: "919876543210", nowMs: now + 10_000)
        precondition(tracker.snapshot.seq == 1 && tracker.snapshot.phase == .dialing)
        precondition(tracker.snapshot.leadId == "lead1" && tracker.snapshot.title == "Ravi")
        tracker.observe(stage: .inCall, peer: "919876543210", nowMs: now + 20_000)
        precondition(tracker.snapshot.answeredAt == now + 20_000)
        tracker.observe(stage: .idle, peer: "919876543210", nowMs: now + 80_000)
        precondition(tracker.snapshot.phase == .ended && !tracker.snapshot.failed)
        precondition(MyWorkCallTracker.isPlaced(tracker.snapshot, placedAt: now, leadId: "lead1"))
        // A repeated idle does not end it again.
        precondition(!tracker.observe(stage: .idle, peer: nil, nowMs: now + 90_000))

        // The next call is unlabelled (the request was used) and unanswered.
        tracker.observe(stage: .connecting, peer: "9000000000", nowMs: now + 100_000)
        precondition(tracker.snapshot.seq == 2 && tracker.snapshot.leadId == nil)
        tracker.observe(stage: .idle, peer: "9000000000", nowMs: now + 130_000)
        precondition(tracker.snapshot.failed && tracker.snapshot.answeredAt == nil)

        // A stale request (over 10 minutes) labels nothing; another number labels nothing.
        tracker.expect(MyWorkCallRequest(leadId: "lead2", knownPhone: "9111111111"), nowMs: now)
        tracker.observe(stage: .connecting, peer: "9111111111", nowMs: now + 11 * 60_000)
        precondition(tracker.snapshot.leadId == nil)
        tracker.observe(stage: .idle, peer: nil, nowMs: now + 12 * 60_000)
        tracker.expect(MyWorkCallRequest(leadId: "lead3", knownPhone: "9222222222"), nowMs: now + 12 * 60_000)
        tracker.observe(stage: .connecting, peer: "9333333333", nowMs: now + 12 * 60_000 + 1_000)
        precondition(tracker.snapshot.leadId == nil)
    }

    static func callTrackerIncomingIsNotPlaced() {
        var tracker = MyWorkCallTracker()
        tracker.observe(stage: .incoming, peer: "9876543210", nowMs: now)
        tracker.observe(stage: .connecting, peer: "9876543210", nowMs: now + 1_000)
        tracker.observe(stage: .inCall, peer: "9876543210", nowMs: now + 2_000)
        tracker.observe(stage: .idle, peer: "9876543210", nowMs: now + 9_000)
        precondition(tracker.snapshot.isIncoming && tracker.snapshot.phase == .ended)
        precondition(!MyWorkCallTracker.isPlaced(tracker.snapshot, placedAt: now - 1_000, leadId: nil))
    }
}
