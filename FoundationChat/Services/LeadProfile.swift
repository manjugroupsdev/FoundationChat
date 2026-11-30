import Foundation

// MMS-328: the customer screen's READ-ONLY Profile section. Same display
// model as Aivida Airix eb1ecc5 Services/LeadProfile.swift (a saved staff
// value is never confused with an AI suggestion), but with the MMS real-estate
// profile keys telecaller-core aggregates (internal/compat/leads.go
// profileKeys + propertyInterest). No editor and no save: the Airix
// safe-save / edit-state endpoints are undeployed and not part of MMS.
// Foundation-only (tests/LeadWorkspaceTests.swift).

nonisolated enum ProfileValueOrigin: Sendable, Equatable { case manual, ai, suggested, lead, empty }

nonisolated struct ProfileValue: Sendable, Equatable {
    var text: String
    var origin: ProfileValueOrigin
}

nonisolated struct LeadProfileField: Sendable, Equatable {
    let key: String
    let label: String
}

nonisolated enum LeadProfileSchema {
    /// Display order. `propertyInterest.*` keys read the nested object.
    static let fields: [LeadProfileField] = [
        LeadProfileField(key: "clientName", label: "Client name"),
        LeadProfileField(key: "alternateMobileNumber", label: "Alternate number"),
        LeadProfileField(key: "propertyType", label: "Property type"),
        LeadProfileField(key: "propertyInterest.type", label: "Interested in"),
        LeadProfileField(key: "propertyInterest.location", label: "Preferred location"),
        LeadProfileField(key: "propertyInterest.priceRangeLakhs", label: "Budget (lakhs)"),
        LeadProfileField(key: "propertyInterest.extentInSqft", label: "Extent (sq ft)"),
        LeadProfileField(key: "purchasePurpose", label: "Purchase purpose"),
        LeadProfileField(key: "fundingPlan", label: "Funding plan"),
        LeadProfileField(key: "timeToDecision", label: "Time to decision"),
        LeadProfileField(key: "profession", label: "Profession"),
        LeadProfileField(key: "salaryRange", label: "Salary range"),
        LeadProfileField(key: "doorNo", label: "Door no."),
        LeadProfileField(key: "address", label: "Address"),
        LeadProfileField(key: "landmark", label: "Landmark"),
        LeadProfileField(key: "district", label: "District"),
        LeadProfileField(key: "state", label: "State"),
        LeadProfileField(key: "pincode", label: "Pincode"),
    ]
    static var keys: [String] { fields.map(\.key) }
}

/// Server timeline display only. AI values are never mistaken for saved staff values.
nonisolated struct LeadProfileSnapshot: Sendable, Equatable {
    let leadId: String
    private let values: [String: ProfileValue]

    func value(_ key: String) -> ProfileValue { values[key] ?? ProfileValue(text: "", origin: .empty) }

    /// Fields with a value, in display order.
    var filled: [(field: LeadProfileField, value: ProfileValue)] {
        LeadProfileSchema.fields.compactMap { field in
            let value = value(field.key)
            return value.text.isEmpty ? nil : (field, value)
        }
    }

    /// `leads/getPhoneTimeline` data: mainLead.manualProfile (saved by staff)
    /// wins, then aggregatedProfile (merged), then aiProfile, then the lead's
    /// own name / alternate number. A non-object profile makes it unavailable.
    static func parse(_ json: MyWorkJSON?) -> LeadProfileSnapshot? {
        guard let root = json?.object, let lead = root["mainLead"]?.object else { return nil }
        func identifier(_ key: String) -> String {
            guard case .string(let raw) = lead[key] else { return "" }
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let core = identifier("coreLeadId")
        let id = core.isEmpty ? identifier("_id") : core
        guard !id.isEmpty else { return nil }
        for (object, key) in [(lead, "manualProfile"), (root, "aggregatedProfile"), (root, "aiProfile")] {
            if let raw = object[key], raw != .null, raw.object == nil { return nil }
        }
        let manual = lead["manualProfile"]?.object ?? [:]
        let aggregate = root["aggregatedProfile"]?.object ?? [:]
        let aiProfile = root["aiProfile"]?.object ?? [:]
        var values: [String: ProfileValue] = [:]
        for key in LeadProfileSchema.keys {
            let saved = text(read(manual, key))
            let merged = text(read(aggregate, key))
            let ai = text(read(aiProfile, key))
            let fallback = key == "clientName" ? text(lead["contactName"])
                : key == "alternateMobileNumber" ? text(lead["alternateNumber"]) : ""
            if !saved.isEmpty { values[key] = ProfileValue(text: saved, origin: .manual) }
            else if !merged.isEmpty { values[key] = ProfileValue(text: merged, origin: merged == ai ? .ai : .suggested) }
            else if !ai.isEmpty { values[key] = ProfileValue(text: ai, origin: .ai) }
            else { values[key] = ProfileValue(text: fallback, origin: fallback.isEmpty ? .empty : .lead) }
        }
        return LeadProfileSnapshot(leadId: id, values: values)
    }

    private static func read(_ object: [String: MyWorkJSON], _ key: String) -> MyWorkJSON? {
        let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return object[key] }
        return object[parts[0]]?.object?[parts[1]]
    }

    private static func text(_ json: MyWorkJSON?) -> String {
        let value: String
        switch json {
        case .string(let raw): value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        case .number(let raw) where raw.isFinite: value = raw.rounded() == raw ? String(format: "%.0f", raw) : String(raw)
        case .array(let items):
            value = items.compactMap { item -> String? in
                let part = text(item)
                return part.isEmpty ? nil : part
            }.joined(separator: ", ")
        default: return ""
        }
        return value.lowercased() == "unknown" ? "" : value
    }
}
