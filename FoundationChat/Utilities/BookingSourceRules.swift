import Foundation

/// One automatic (or hand-edited) booking form value: what was written and
/// how strong its source was. Web twin: `lib/booking-source-prefill.ts`.
nonisolated struct BookingSourcePrefillEntry: Codable, Equatable, Sendable {
    var value: String
    var priority: Int
}

/// Booking source auto-mapping (web parity): the Client Source list, the
/// campaign check, "a manual edit always wins" and the original staff chain.
/// Pure, so the helper harness can test it.
/// GET /api/bookings/gm-template-rule (web `BookingGmTemplateRule` in
/// lib/booking-original-staff.ts): which IAM templates are the booking GM
/// ("gm", Sales & Marketing - 2) and AVP ("avp", Sales & Marketing - 1)
/// templates, and which designation names resolve to them.
nonisolated struct BookingGmTemplateRule: Decodable, Equatable, Sendable {
    struct Template: Decodable, Equatable, Sendable {
        let id: String?
        let kind: String?
    }

    struct Department: Decodable, Equatable, Sendable {
        let department: String?
        let kind: String?
    }

    struct Designation: Decodable, Equatable, Sendable {
        let name: String?
        let kind: String?
        let departments: [Department]?
    }

    let templates: [Template]?
    let designations: [Designation]?
}

nonisolated enum BookingSourceRules {
    // Same order as the web's BOOKING_PREFILL_PRIORITY.
    static let leadPriority = 0
    static let visitPriority = 1
    static let selectedVisitPriority = 2
    static let manualPriority = 3

    static let siteVisitSource = "Site Visit"
    static let clientPlaceSource = "Client Place (CP)"

    /// The app's Client Source list before the server list existed.
    static let staticClientSourceOptions = [
        "Direct / Walk-in", "Reference", "Channel Partner", "Site Visit", "Online / Social Media", "Other"
    ]

    static let secondaryCampaignSuggestions = [
        "META", "GOOGLE", "WHATSAPP", "FLEX", "COMMUNICATION", "KTV", "COLOURS TV", "NEWSPAPER"
    ]

    static let lookupFailedMessage = "Visit/source lookup failed. Retry it before sending the booking for approval."
    static let lookupPendingMessage = "Please wait for the visit/source lookup to finish."

    /// A hand edit: later automatic values never replace it.
    static func markEdited(_ prefill: inout [String: BookingSourcePrefillEntry], key: String, value: String) {
        prefill[key] = BookingSourcePrefillEntry(value: value, priority: manualPriority)
    }

    /// Replace automatic values only; a manual edit always wins over later
    /// reads. `replaceInitial` lets an automatic value replace a value that
    /// was already there before any automatic fill (the form's initial value).
    static func prefillValue(
        _ prefill: inout [String: BookingSourcePrefillEntry],
        key: String,
        current: String,
        incoming: String,
        priority: Int = leadPriority,
        replaceInitial: Bool = false
    ) -> String {
        if let last = prefill[key], current != last.value || priority < last.priority { return current }
        if prefill[key] == nil, !current.isEmpty, !replaceInitial { return current }
        prefill[key] = BookingSourcePrefillEntry(value: incoming, priority: priority)
        return incoming
    }

    /// The Client Source picker: the server list, or the app's static list
    /// plus Client Place (CP) when the server list is unavailable. The current
    /// value always stays selectable.
    static func clientSourceOptions(serverOptions: [String]?, current: String) -> [String] {
        let base = (serverOptions?.isEmpty == false ? serverOptions! : staticClientSourceOptions + [clientPlaceSource])
        var seen = Set<String>()
        var merged: [String] = []
        for item in base {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = trimmed.lowercased()
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            merged.append(trimmed)
        }
        let currentTrimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !currentTrimmed.isEmpty, !seen.contains(currentTrimmed.lowercased()) {
            merged.append(current)
        }
        return merged
    }

    /// Web `isCampaignClientSource`.
    static func isCampaignSource(_ source: String, campaignOptions: [String]) -> Bool {
        let s = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.isEmpty { return false }
        return s.contains("digital")
            || s.contains("campaign")
            || ["sms", "branding", "tv ads", "tv_ad", "print / paper ads", "print"].contains(s)
            || campaignOptions.contains { $0.lowercased() == s }
    }

    /// Source / Reference Name from a lookup: the SV's name for a Site Visit.
    static func sourceName(clientSource: String?, svName: String?, clientSourceName: String?) -> String {
        if clientSource == siteVisitSource, let svName, !svName.isEmpty { return svName }
        return clientSourceName ?? ""
    }

    /// Source / Reference Mobile from a lookup: the SV's mobile for a Site Visit.
    static func sourceMobile(clientSource: String?, svMobileNo: String?, clientSourceMobile: String?) -> String {
        if clientSource == siteVisitSource, let svMobileNo, !svMobileNo.isEmpty { return svMobileNo }
        return clientSourceMobile ?? ""
    }

    static func lastTenDigits(_ value: String) -> String {
        String(value.filter(\.isNumber).suffix(10))
    }

    /// The SV mobile to look up on its own, when Against SV is on and it is a
    /// different 10-digit number from the customer's (web `isDifferentSvMobile`).
    static func differentSvMobile(
        isAgainstSV: Bool,
        svMobileNo: String,
        clientSource: String,
        clientSourceMobile: String,
        customerMobile: String
    ) -> String? {
        guard isAgainstSV else { return nil }
        let raw = svMobileNo.isEmpty ? (clientSource == siteVisitSource ? clientSourceMobile : "") : svMobileNo
        let digits = lastTenDigits(raw)
        guard digits.count == 10, digits != lastTenDigits(customerMobile) else { return nil }
        return digits
    }

    /// Client Source fields are read-only when the source came from a visit
    /// (an SV/CP context, a linked lead passed in, or a lookup that returned a
    /// client source). Never for a super admin.
    static func isSourceLocked(
        hasVisitContext: Bool,
        hasPassedLead: Bool,
        lookupClientSource: String?,
        isSuperAdmin: Bool
    ) -> Bool {
        guard !isSuperAdmin else { return false }
        return hasVisitContext || hasPassedLead || !(lookupClientSource ?? "").isEmpty
    }

    /// Send for approval waits for the lookup; drafts never call this.
    static func approvalBlockMessage(skipLookup: Bool, lookupFailed: Bool, lookupRunning: Bool) -> String? {
        guard !skipLookup else { return nil }
        if lookupFailed { return lookupFailedMessage }
        if lookupRunning { return lookupPendingMessage }
        return nil
    }

    /// Convex `telecallerLeads` ids only; Core lead ids are UUIDs and would
    /// make the server reject the lookup.
    static func isConvexLeadId(_ id: String?) -> Bool {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return false }
        return UUID(uuidString: id) == nil
    }

    enum StaffRole: String, CaseIterable, Sendable {
        case avp, gm, seniorManager, bdo, telecaller
    }

    struct StaffNode: Sendable {
        let id: String
        let reportingTo: String?
    }

    /// Web `resolveOriginalStaffDefaults`: keep the seeds (the telecaller seed
    /// only when it is an eligible telecaller), then walk each seed's
    /// reportingTo chain (seed order bdo, telecaller, seniorManager, gm, avp;
    /// up to 12 steps) and take the first match per empty role.
    static func resolveOriginalStaffDefaults(
        staff: [StaffNode],
        seeds: [StaffRole: String],
        matches: (String, StaffRole) -> Bool
    ) -> [StaffRole: String] {
        let staffById = Dictionary(staff.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var defaults: [StaffRole: String] = [:]
        for role in [StaffRole.avp, .gm, .seniorManager, .bdo] {
            if let seed = seeds[role], !seed.isEmpty { defaults[role] = seed }
        }
        if let seed = seeds[.telecaller], !seed.isEmpty, staffById[seed] != nil, matches(seed, .telecaller) {
            defaults[.telecaller] = seed
        }
        let seedIds = [StaffRole.bdo, .telecaller, .seniorManager, .gm, .avp]
            .compactMap { seeds[$0] }
            .filter { !$0.isEmpty }
        let chainOrder: [StaffRole] = [.telecaller, .bdo, .seniorManager, .gm, .avp]
        for seedId in seedIds {
            var cursor: String? = seedId
            var seen = Set<String>()
            var depth = 0
            while let id = cursor, !seen.contains(id), depth < 12 {
                seen.insert(id)
                guard let member = staffById[id] else { break }
                for role in chainOrder where defaults[role] == nil && matches(member.id, role) {
                    defaults[role] = member.id
                }
                cursor = member.reportingTo.flatMap { $0.isEmpty ? nil : $0 }
                depth += 1
            }
        }
        return defaults
    }

    // MARK: - General Manager picker by IAM template (web #2919)

    static let gmTemplateKindGM = "gm"

    /// Same normalisation as the web `normalizeIamLookupText`.
    static func normalizeIamLookupText(_ value: String?) -> String {
        (value ?? "").lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Web `createBookingGmTemplateMatcher`: which booking GM template ("gm"
    /// or "avp"), if any, a staff member effectively has. The template set on
    /// the staff row wins; otherwise their designation's template (the one
    /// for their department when the designation exists in several).
    struct GmTemplateMatcher: Sendable {
        private let kindByTemplateId: [String: String]
        private let designationByName: [String: BookingGmTemplateRule.Designation]

        init(_ rule: BookingGmTemplateRule) {
            var kinds: [String: String] = [:]
            for template in rule.templates ?? [] {
                if let id = template.id, let kind = template.kind { kinds[id] = kind }
            }
            kindByTemplateId = kinds
            var designations: [String: BookingGmTemplateRule.Designation] = [:]
            for designation in rule.designations ?? [] {
                if let name = designation.name, designations[name] == nil { designations[name] = designation }
            }
            designationByName = designations
        }

        func kind(iamTemplateId: String?, designation: String?, department: String?) -> String? {
            if let iamTemplateId { return kindByTemplateId[iamTemplateId] }
            guard let match = designationByName[BookingSourceRules.normalizeIamLookupText(designation)] else {
                return nil
            }
            let department = BookingSourceRules.normalizeIamLookupText(department)
            if !department.isEmpty,
               let row = match.departments?.first(where: { $0.department == department }) {
                return row.kind
            }
            return match.kind
        }
    }
}
