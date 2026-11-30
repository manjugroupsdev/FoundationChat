import Foundation

struct MyWorkReadFailure: LocalizedError {
    enum Kind: Sendable { case authentication, forbidden, rateLimited, unavailable }
    let kind: Kind
    let retryAt: Date?
    var errorDescription: String? {
        switch kind {
        case .authentication: return "Couldn't verify My Work access. Please refresh."
        case .forbidden: return "My Work isn't available for your account. Contact your administrator."
        case .rateLimited: return "Too many requests. Please wait before trying again."
        case .unavailable: return "My Work is temporarily unavailable. Please try again."
        }
    }
    static func from(status: Int?, code: String?, message: String?, retryAfter: String?, now: Date) -> Self {
        let legacy = message?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let kind: Kind
        if status == 401 || code?.uppercased() == "UNAUTHORIZED" || legacy == "unauthorized" { kind = .authentication }
        else if status == 403 || code?.uppercased() == "FORBIDDEN" || legacy == "forbidden" || legacy?.hasPrefix("forbidden:") == true { kind = .forbidden }
        else if status == 429 || code?.uppercased() == "RATE_LIMITED" || legacy == "rate limit exceeded" { kind = .rateLimited }
        else { kind = .unavailable }
        var retryAt: Date?
        if let value = retryAfter?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if value.range(of: "^[0-9]+$", options: .regularExpression) != nil,
               let seconds = Double(value), seconds.isFinite {
                let timestamp = now.timeIntervalSince1970 + seconds
                retryAt = Date(timeIntervalSince1970: min(timestamp, Date.distantFuture.timeIntervalSince1970))
            } else {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
                formatter.isLenient = false
                if let parsed = formatter.date(from: value), formatter.string(from: parsed) == value { retryAt = parsed }
            }
        }
        return Self(kind: kind, retryAt: retryAt.map { max($0, now) })
    }
}

/// MMS API projections only. Scope, ordering, counts and settlement stay on the server.
struct MyWorkReadQuery: Equatable, Sendable {
    let startDayKey: String
    let endDayKey: String
    let stage: String
    let queue: String

    init(startDayKey: String, endDayKey: String, stage: String = "yet_to_call", queue: String = "all") throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard startDayKey.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil,
              endDayKey.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil,
              let start = formatter.date(from: startDayKey), let end = formatter.date(from: endDayKey),
              formatter.string(from: start) == startDayKey, formatter.string(from: end) == endDayKey,
              start <= end, end.timeIntervalSince(start) < 92 * 86_400,
              ["yet_to_call", "ai_processing", "outcome_pending", "completed"].contains(stage),
              ["all", "facebook", "first_contact", "followup", "abandoned", "mobile_missed", "call_review"].contains(queue)
        else { throw MyWorkReadError.invalidData }
        self.startDayKey = startDayKey
        self.endDayKey = endDayKey
        self.stage = stage
        self.queue = queue
    }

    func mission(page: Int, nowMs: Int64) throws -> [String: Any] {
        guard page > 0, nowMs >= 0 else { throw MyWorkReadError.invalidData }
        return ["startDayKey": startDayKey, "endDayKey": endDayKey,
                "stage": stage, "queueFilter": queue, "page": page, "pageSize": 30,
                "now": nowMs, "includeCounts": true, "includeStaffOptions": false]
    }
    func summary() -> [String: Any] { ["startDayKey": startDayKey, "endDayKey": endDayKey] }
}

enum MyWorkReadError: LocalizedError {
    case invalidData
    var errorDescription: String? { "My Work data is unavailable. Please retry." }
}

struct MyWorkReadItem: Decodable, Identifiable, Sendable {
    let id: String
    let clientName: String?
    let title: String?
    let workState: String?
    let leadId: String?
    let coreLeadId: String?
    let workItemId: String?
    let callId: String?
    let coreCallId: String?
    let callEntryId: String?
    let coreCallEntryId: String?
    let followupId: String?
    let coreFollowupId: String?
}

struct MyWorkReadPage: Decodable, Sendable {
    let items: [MyWorkReadItem]
    let page: Int
    let pageSize: Int
    let totalItems: Int
    let totalPages: Int
    let sourceComplete: Bool
    let countsAvailable: Bool
    let stageCounts: [String: Int]?
    let itemsCapped: Bool
    let projectionPending: Bool
    let rollupRefreshing: Bool

    /// Unknown counts remain unknown; never substitute the visible row count.
    var availableStageCounts: [String: Int]? { countsAvailable ? stageCounts : nil }
}

struct MyWorkReadSummary: Decodable, Sendable {
    let pending: Int
    let completed: Int
    let total: Int
    let toCall: Int
    let aiReview: Int
    let outcomePending: Int
    let ready: Bool
    let capped: Bool
}

enum MyWorkReadContract {
    /// Menu visibility only; server authorization and scope resolution remain authoritative.
    static func canOpen(effectiveAdmin: Bool, permissions: Set<String>) -> Bool {
        effectiveAdmin || permissions.contains("telecaller.externalLeads.viewOwn")
    }
    static func summary(_ data: Data) throws -> MyWorkReadSummary {
        let value = try JSONDecoder().decode(MyWorkReadSummary.self, from: data)
        guard [value.pending, value.completed, value.total, value.toCall, value.aiReview, value.outcomePending].allSatisfy({ $0 >= 0 })
        else { throw MyWorkReadError.invalidData }
        return value
    }
    static func search(_ data: Data) throws -> [MyWorkReadItem] {
        let items = try JSONDecoder().decode([MyWorkReadItem].self, from: data)
        guard items.allSatisfy({ !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw MyWorkReadError.invalidData }
        return items
    }

    static func page(_ data: Data) throws -> MyWorkReadPage {
        let page = try JSONDecoder().decode(MyWorkReadPage.self, from: data)
        guard page.page >= 1, (1...30).contains(page.pageSize),
              page.totalItems >= 0, page.totalPages >= 0,
              page.items.allSatisfy({ !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw MyWorkReadError.invalidData }
        if page.countsAvailable {
            guard let counts = page.stageCounts,
                  ["yet_to_call", "ai_processing", "outcome_pending", "completed"].allSatisfy({ (counts[$0] ?? -1) >= 0 })
            else { throw MyWorkReadError.invalidData }
        }
        return page
    }
}
