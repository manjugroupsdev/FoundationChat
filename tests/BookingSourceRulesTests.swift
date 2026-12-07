import Foundation

/// Booking source auto-mapping (web parity): campaign check, Client Source
/// list, "a manual edit always wins", lock, approval gate and staff chain.
@main
struct BookingSourceRulesTests {
    static func main() {
        // Campaign sources.
        precondition(BookingSourceRules.isCampaignSource("Digital", campaignOptions: []))
        precondition(BookingSourceRules.isCampaignSource("Diwali Campaign", campaignOptions: []))
        precondition(BookingSourceRules.isCampaignSource(" SMS ", campaignOptions: []))
        precondition(BookingSourceRules.isCampaignSource("TV Ads", campaignOptions: []))
        precondition(BookingSourceRules.isCampaignSource("print / paper ads", campaignOptions: []))
        precondition(BookingSourceRules.isCampaignSource("AAYUDHA PUJA", campaignOptions: ["Aayudha Puja"]))
        precondition(!BookingSourceRules.isCampaignSource("Site Visit", campaignOptions: ["Aayudha Puja"]))
        precondition(!BookingSourceRules.isCampaignSource("Reference", campaignOptions: []))
        precondition(!BookingSourceRules.isCampaignSource("", campaignOptions: [""]))

        // Client Source list: server list, else static list + CP; current value kept.
        let fallback = BookingSourceRules.clientSourceOptions(serverOptions: nil, current: "")
        precondition(fallback == BookingSourceRules.staticClientSourceOptions + ["Client Place (CP)"])
        precondition(BookingSourceRules.clientSourceOptions(serverOptions: [], current: "").contains("Client Place (CP)"))
        let server = BookingSourceRules.clientSourceOptions(serverOptions: ["Direct / Walk-in", "Digital", "digital"], current: "Old Campaign")
        precondition(server == ["Direct / Walk-in", "Digital", "Old Campaign"])
        precondition(BookingSourceRules.clientSourceOptions(serverOptions: ["Reference"], current: "reference") == ["Reference"])

        // Automatic values replace empty / initial / earlier automatic values...
        var prefill: [String: BookingSourcePrefillEntry] = [:]
        var value = BookingSourceRules.prefillValue(&prefill, key: "clientSource", current: "", incoming: "Site Visit", replaceInitial: true)
        precondition(value == "Site Visit")
        value = BookingSourceRules.prefillValue(&prefill, key: "clientSource", current: value, incoming: "Digital", replaceInitial: true)
        precondition(value == "Digital")
        var initial: [String: BookingSourcePrefillEntry] = [:]
        precondition(BookingSourceRules.prefillValue(&initial, key: "clientSourceName", current: "From draft", incoming: "SV", replaceInitial: true) == "SV")
        // ...but never a value the user edited by hand.
        BookingSourceRules.markEdited(&prefill, key: "clientSource", value: "Reference")
        value = BookingSourceRules.prefillValue(&prefill, key: "clientSource", current: "Reference", incoming: "Site Visit", replaceInitial: true)
        precondition(value == "Reference")
        // A value changed outside the tracker is kept too.
        var drifted: [String: BookingSourcePrefillEntry] = ["clientSourceName": .init(value: "A", priority: 0)]
        precondition(BookingSourceRules.prefillValue(&drifted, key: "clientSourceName", current: "B", incoming: "C", replaceInitial: true) == "B")
        // Staff: a slot filled before any tracking stays; a lead fill gives
        // way to the visit; a stronger (selected visit) fill does not.
        var staff: [String: BookingSourcePrefillEntry] = [:]
        precondition(BookingSourceRules.prefillValue(&staff, key: "bdo", current: "s1", incoming: "s2", priority: 1) == "s1")
        staff["gm"] = .init(value: "g1", priority: BookingSourceRules.leadPriority)
        precondition(BookingSourceRules.prefillValue(&staff, key: "gm", current: "g1", incoming: "g2", priority: 1) == "g2")
        staff["avp"] = .init(value: "a1", priority: BookingSourceRules.selectedVisitPriority)
        precondition(BookingSourceRules.prefillValue(&staff, key: "avp", current: "a1", incoming: "a2", priority: 1) == "a1")

        // Site Visit name / mobile come from the SV.
        precondition(BookingSourceRules.sourceName(clientSource: "Site Visit", svName: "RAVI", clientSourceName: "X") == "RAVI")
        precondition(BookingSourceRules.sourceName(clientSource: "Site Visit", svName: "", clientSourceName: "X") == "X")
        precondition(BookingSourceRules.sourceName(clientSource: "Digital", svName: "RAVI", clientSourceName: "META LEADS") == "META LEADS")
        precondition(BookingSourceRules.sourceMobile(clientSource: "Site Visit", svMobileNo: "9876543210", clientSourceMobile: nil) == "9876543210")
        precondition(BookingSourceRules.sourceMobile(clientSource: "Reference", svMobileNo: "9876543210", clientSourceMobile: nil) == "")

        // Different SV mobile.
        precondition(BookingSourceRules.differentSvMobile(isAgainstSV: true, svMobileNo: "98765 43210", clientSource: "", clientSourceMobile: "", customerMobile: "9000000000") == "9876543210")
        precondition(BookingSourceRules.differentSvMobile(isAgainstSV: true, svMobileNo: "9000000000", clientSource: "", clientSourceMobile: "", customerMobile: "9000000000") == nil)
        precondition(BookingSourceRules.differentSvMobile(isAgainstSV: false, svMobileNo: "9876543210", clientSource: "", clientSourceMobile: "", customerMobile: "9000000000") == nil)
        precondition(BookingSourceRules.differentSvMobile(isAgainstSV: true, svMobileNo: "", clientSource: "Site Visit", clientSourceMobile: "9876543210", customerMobile: "9000000000") == "9876543210")
        precondition(BookingSourceRules.differentSvMobile(isAgainstSV: true, svMobileNo: "98765", clientSource: "", clientSourceMobile: "", customerMobile: "9000000000") == nil)

        // Lock: visit context, passed lead or a looked-up source; never for super admin.
        precondition(BookingSourceRules.isSourceLocked(hasVisitContext: true, hasPassedLead: false, lookupClientSource: nil, isSuperAdmin: false))
        precondition(BookingSourceRules.isSourceLocked(hasVisitContext: false, hasPassedLead: false, lookupClientSource: "Digital", isSuperAdmin: false))
        precondition(!BookingSourceRules.isSourceLocked(hasVisitContext: false, hasPassedLead: false, lookupClientSource: "", isSuperAdmin: false))
        precondition(!BookingSourceRules.isSourceLocked(hasVisitContext: true, hasPassedLead: true, lookupClientSource: "Digital", isSuperAdmin: true))

        // Approval gate; Internal Exchange skips it.
        precondition(BookingSourceRules.approvalBlockMessage(skipLookup: false, lookupFailed: true, lookupRunning: false) == BookingSourceRules.lookupFailedMessage)
        precondition(BookingSourceRules.approvalBlockMessage(skipLookup: false, lookupFailed: false, lookupRunning: true) == BookingSourceRules.lookupPendingMessage)
        precondition(BookingSourceRules.approvalBlockMessage(skipLookup: false, lookupFailed: false, lookupRunning: false) == nil)
        precondition(BookingSourceRules.approvalBlockMessage(skipLookup: true, lookupFailed: true, lookupRunning: true) == nil)

        // Core lead ids (UUIDs) are not sent as a Convex lead id.
        precondition(BookingSourceRules.isConvexLeadId("k57abc123def"))
        precondition(!BookingSourceRules.isConvexLeadId("3f2b8c1e-8d1a-4c7b-9a51-0a1b2c3d4e5f"))
        precondition(!BookingSourceRules.isConvexLeadId(nil))

        // Original staff: seeds kept, empty slots from the reporting chain.
        let nodes = [
            BookingSourceRules.StaffNode(id: "bdo1", reportingTo: "sm1"),
            BookingSourceRules.StaffNode(id: "sm1", reportingTo: "gm1"),
            BookingSourceRules.StaffNode(id: "gm1", reportingTo: "avp1"),
            BookingSourceRules.StaffNode(id: "avp1", reportingTo: "gm1"),
            BookingSourceRules.StaffNode(id: "tc1", reportingTo: "bdo1"),
            BookingSourceRules.StaffNode(id: "gm2", reportingTo: nil)
        ]
        let roles: [String: BookingSourceRules.StaffRole] = [
            "bdo1": .bdo, "sm1": .seniorManager, "gm1": .gm, "gm2": .gm, "avp1": .avp, "tc1": .telecaller
        ]
        let matches: (String, BookingSourceRules.StaffRole) -> Bool = { roles[$0] == $1 }
        let chain = BookingSourceRules.resolveOriginalStaffDefaults(staff: nodes, seeds: [.bdo: "bdo1", .gm: "gm2"], matches: matches)
        precondition(chain[.bdo] == "bdo1")
        precondition(chain[.seniorManager] == "sm1")
        precondition(chain[.gm] == "gm2")   // a seed is never replaced by the chain
        precondition(chain[.avp] == "avp1")  // cycle gm1 <-> avp1 stops
        precondition(chain[.telecaller] == nil)
        // The telecaller seed is kept only when it is an eligible telecaller.
        precondition(BookingSourceRules.resolveOriginalStaffDefaults(staff: nodes, seeds: [.telecaller: "tc1"], matches: matches)[.telecaller] == "tc1")
        let notTelecaller = BookingSourceRules.resolveOriginalStaffDefaults(staff: nodes, seeds: [.telecaller: "bdo1"], matches: matches)
        precondition(notTelecaller[.telecaller] == nil && notTelecaller[.bdo] == "bdo1")
        precondition(BookingSourceRules.resolveOriginalStaffDefaults(staff: [], seeds: [.telecaller: "tc1", .avp: "a"], matches: matches) == [.avp: "a"])

        // General Manager picker by IAM template (web #2919): the server's
        // rule decodes, then the staff row's template wins, else the
        // designation's (per department when the name exists in several).
        let ruleJSON = """
        {"templates":[{"id":"t-gm","kind":"gm"},{"id":"t-avp","kind":"avp"}],
         "designations":[{"name":"avp","kind":"avp","departments":[]},
                         {"name":"general manager","kind":"gm","departments":[]},
                         {"name":"manager","kind":null,"departments":[
                            {"department":"sales & marketing","kind":"gm"},
                            {"department":"finance","kind":null}]}]}
        """
        guard let gmRule = try? JSONDecoder().decode(BookingGmTemplateRule.self, from: Data(ruleJSON.utf8)) else {
            preconditionFailure("GM template rule did not decode")
        }
        let gm = BookingSourceRules.GmTemplateMatcher(gmRule)
        precondition(gm.kind(iamTemplateId: "t-gm", designation: "Anything", department: nil) == "gm")
        precondition(gm.kind(iamTemplateId: "t-avp", designation: "Anything", department: nil) == "avp")
        precondition(gm.kind(iamTemplateId: "t-other", designation: "General Manager", department: nil) == nil)
        precondition(gm.kind(iamTemplateId: nil, designation: "  general   MANAGER ", department: nil) == "gm")
        precondition(gm.kind(iamTemplateId: nil, designation: "AVP", department: "Sales & Marketing") == "avp")
        precondition(gm.kind(iamTemplateId: nil, designation: "Manager", department: "Sales  &  Marketing") == "gm")
        precondition(gm.kind(iamTemplateId: nil, designation: "Manager", department: "Finance") == nil)
        precondition(gm.kind(iamTemplateId: nil, designation: "Manager", department: nil) == nil)
        precondition(gm.kind(iamTemplateId: nil, designation: "Telecaller", department: nil) == nil)
        // An empty or partial rule never crashes and matches nobody.
        let empty = BookingSourceRules.GmTemplateMatcher(BookingGmTemplateRule(templates: nil, designations: nil))
        precondition(empty.kind(iamTemplateId: nil, designation: "General Manager", department: nil) == nil)
        precondition(BookingSourceRules.gmTemplateKindGM == "gm")

        print("BookingSourceRulesTests passed")
    }
}
