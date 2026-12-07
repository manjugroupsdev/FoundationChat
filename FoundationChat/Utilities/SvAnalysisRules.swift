import Foundation

/// SV Analysis (web /marketing/site-visits/analysis on the phone): one day's
/// SVs counted by status, in total and per AVP, and the SVs behind a count.
/// Read-only. Who sees what is decided by the server; the app shows what it
/// gets. Foundation only, so tests/SvAnalysisRulesTests.swift can run it.

/// The seven status boxes, in the web's order (`SV_ANALYSIS_BUCKETS`).
nonisolated enum SvAnalysisBucket: String, CaseIterable, Identifiable, Sendable {
    case pending, scheduled, enroute, onsite, counselling, completed, cancelled

    var id: String { rawValue }

    /// Status card label (web `label`).
    var label: String {
        switch self {
        case .pending: return "Fixed (pending confirmation)"
        case .scheduled: return "Scheduled"
        case .enroute: return "En route"
        case .onsite: return "On site"
        case .counselling: return "On counselling"
        case .completed: return "Completed"
        case .cancelled: return "Cancelled"
        }
    }

    /// Chip, pill and sheet-title label (web `short`).
    var shortLabel: String {
        switch self {
        case .pending: return "Fixed"
        case .scheduled: return "Scheduled"
        case .enroute: return "En route"
        case .onsite: return "On site"
        case .counselling: return "Counselling"
        case .completed: return "Completed"
        case .cancelled: return "Cancelled"
        }
    }
}

private nonisolated struct SvAnalysisAnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Count per status. A missing or null key reads as 0.
nonisolated struct SvAnalysisCounts: Decodable, Equatable, Sendable {
    private var values: [SvAnalysisBucket: Int]

    init(_ values: [SvAnalysisBucket: Int] = [:]) {
        self.values = values
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: SvAnalysisAnyKey.self)
        var values: [SvAnalysisBucket: Int] = [:]
        for bucket in SvAnalysisBucket.allCases {
            values[bucket] = (try? container.decodeIfPresent(Int.self, forKey: SvAnalysisAnyKey(bucket.rawValue))) ?? 0
        }
        self.values = values
    }

    subscript(bucket: SvAnalysisBucket) -> Int {
        max(0, values[bucket] ?? 0)
    }

    var sum: Int { SvAnalysisBucket.allCases.reduce(0) { $0 + self[$1] } }
}

/// One AVP's row in the AVP-wise list. `avpStaffId` is nil for "No AVP"
/// (avpKey "none").
nonisolated struct SvAnalysisAvp: Decodable, Identifiable, Equatable, Sendable {
    let avpKey: String
    let avpStaffId: String?
    let name: String
    let total: Int
    let counts: SvAnalysisCounts

    var id: String { avpKey }

    private enum CodingKeys: String, CodingKey { case avpKey, avpStaffId, name, total, counts }

    init(avpKey: String, avpStaffId: String?, name: String, total: Int, counts: SvAnalysisCounts) {
        self.avpKey = avpKey
        self.avpStaffId = avpStaffId
        self.name = name
        self.total = total
        self.counts = counts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let staffId = SvAnalysisRules.clean(try? c.decodeIfPresent(String.self, forKey: .avpStaffId))
        avpStaffId = staffId
        avpKey = SvAnalysisRules.clean(try? c.decodeIfPresent(String.self, forKey: .avpKey))
            ?? staffId ?? SvAnalysisRules.noAvpKey
        name = SvAnalysisRules.clean(try? c.decodeIfPresent(String.self, forKey: .name))
            ?? (staffId == nil ? "No AVP" : "Unknown AVP")
        counts = (try? c.decodeIfPresent(SvAnalysisCounts.self, forKey: .counts)) ?? SvAnalysisCounts()
        total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? counts.sum
    }
}

/// GET /api/marketing/siteVisits/analysis/summary
nonisolated struct SvAnalysisSummary: Decodable, Equatable, Sendable {
    let success: Bool
    let date: String
    let total: Int
    let counts: SvAnalysisCounts
    let avps: [SvAnalysisAvp]
    let truncated: Bool

    private enum CodingKeys: String, CodingKey { case success, date, total, counts, avps, truncated }

    init(date: String, total: Int, counts: SvAnalysisCounts, avps: [SvAnalysisAvp], truncated: Bool = false) {
        success = true
        self.date = date
        self.total = total
        self.counts = counts
        self.avps = avps
        self.truncated = truncated
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = (try? c.decodeIfPresent(Bool.self, forKey: .success)) ?? false
        date = (try? c.decodeIfPresent(String.self, forKey: .date)) ?? ""
        counts = (try? c.decodeIfPresent(SvAnalysisCounts.self, forKey: .counts)) ?? SvAnalysisCounts()
        total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? counts.sum
        avps = (try? c.decodeIfPresent([SvAnalysisAvp].self, forKey: .avps)) ?? []
        truncated = (try? c.decodeIfPresent(Bool.self, forKey: .truncated)) ?? false
    }
}

/// One SV (or an open GM handoff, kind "handoff") behind a count.
nonisolated struct SvAnalysisRow: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let kind: String?
    let bucket: String?
    let clientName: String?
    let mobileNumber: String?
    let projectName: String?
    let scheduledDate: String?
    let scheduledTime: String?
    let telecallerName: String?
    let avpName: String?
    let gmName: String?

    var status: SvAnalysisBucket? { bucket.flatMap(SvAnalysisBucket.init(rawValue:)) }
}

/// GET /api/marketing/siteVisits/analysis/list
nonisolated struct SvAnalysisListPage: Decodable, Equatable, Sendable {
    let success: Bool
    let rows: [SvAnalysisRow]
    let total: Int
    let hasMore: Bool

    private enum CodingKeys: String, CodingKey { case success, rows, total, hasMore }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        success = (try? c.decodeIfPresent(Bool.self, forKey: .success)) ?? false
        // Rows decode strictly: a broken row is a broken reply, not a gap.
        rows = try c.decodeIfPresent([SvAnalysisRow].self, forKey: .rows) ?? []
        total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? rows.count
        hasMore = (try? c.decodeIfPresent(Bool.self, forKey: .hasMore)) ?? false
    }
}

/// Why a read failed, from the HTTP status.
nonisolated enum SvAnalysisFailure: Error, Equatable, Sendable {
    case sessionExpired
    case forbidden
    case failed

    /// nil for a 2xx answer.
    static func forStatus(_ status: Int) -> SvAnalysisFailure? {
        switch status {
        case 200..<300: return nil
        case 401: return .sessionExpired
        case 403: return .forbidden
        default: return .failed
        }
    }

    var message: String {
        switch self {
        case .sessionExpired: return "Session expired. Please sign in again."
        case .forbidden: return "You don't have access to Site Visit Analysis"
        case .failed: return "Couldn't load. Pull to refresh."
        }
    }
}

/// What a count opens: status card → bucket; Total card → nothing; AVP chip →
/// bucket + AVP; AVP total → AVP only.
nonisolated struct SvAnalysisSelection: Identifiable, Hashable, Sendable {
    let bucket: SvAnalysisBucket?
    let avpKey: String?
    let avpName: String?
    let count: Int

    init(bucket: SvAnalysisBucket?, avpKey: String? = nil, avpName: String? = nil, count: Int) {
        self.bucket = bucket
        self.avpKey = avpKey
        self.avpName = avpName
        self.count = count
    }

    var id: String { "\(bucket?.rawValue ?? "all")|\(avpKey ?? "")" }

    var title: String {
        SvAnalysisRules.sheetTitle(avpName: avpKey == nil ? nil : avpName, bucket: bucket, count: count)
    }
}

/// A non-zero status on an AVP card ("Scheduled 3").
nonisolated struct SvAnalysisChip: Identifiable, Equatable, Sendable {
    let bucket: SvAnalysisBucket
    let count: Int

    var id: String { bucket.rawValue }
    var title: String { "\(bucket.shortLabel) \(count)" }
}

nonisolated struct SvAnalysisProjectOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

/// Small in-memory cache with oldest-first eviction.
nonisolated struct SvAnalysisMemoryCache<Value> {
    let capacity: Int
    private var values: [String: Value] = [:]
    private var order: [String] = []

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    var count: Int { values.count }

    func value(for key: String) -> Value? { values[key] }

    mutating func store(_ value: Value, for key: String) {
        values[key] = value
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > capacity {
            values.removeValue(forKey: order.removeFirst())
        }
    }
}

nonisolated enum SvAnalysisRules {
    static let ist = TimeZone(identifier: "Asia/Kolkata") ?? TimeZone(secondsFromGMT: 19_800)!
    /// `avpKey` of SVs with no AVP.
    static let noAvpKey = "none"
    /// List page size and the server's cap (`limit` 1...200).
    static let pageSize = 50
    static let maxLimit = 200
    /// Summaries kept in memory, per (staff, day, project).
    static let summaryCacheCapacity = 24
    static let allProjectsLabel = "All projects"

    static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    // MARK: Days (IST)

    private static var istCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ist
        return calendar
    }

    /// yyyy-MM-dd of `date` in IST (what the server takes).
    static func ymd(_ date: Date) -> String {
        let parts = istCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func ymdParts(_ ymd: String) -> (year: Int, month: Int, day: Int)? {
        let parts = ymd.split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        return (year, month, day)
    }

    /// dd-MM-yyyy for display; anything unreadable is shown as given.
    static func displayDate(_ ymd: String) -> String {
        guard let parts = ymdParts(ymd) else { return ymd }
        return String(format: "%02d-%02d-%04d", parts.day, parts.month, parts.year)
    }

    /// Noon IST of the day, for the date picker (same day in any time zone).
    static func pickerDate(_ ymd: String) -> Date? {
        guard let parts = ymdParts(ymd) else { return nil }
        return istCalendar.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day, hour: 12))
    }

    // MARK: Time

    /// "09:30" → "9:30 am", "15:00" → "3:00 pm", "02:00 pm" → "2:00 pm"
    /// (the web's `minutesOfDay` forms). Blank → nil; anything else is shown
    /// as given.
    static func displayTime(_ raw: String?) -> String? {
        guard let value = clean(raw) else { return nil }
        var body = value.lowercased()
        var isPMSuffix: Bool?
        for marker in ["a.m.", "a.m", "am.", "am", "p.m.", "p.m", "pm.", "pm"] where body.hasSuffix(marker) {
            isPMSuffix = marker.hasPrefix("p")
            body = String(body.dropLast(marker.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        let parts = body.split(separator: ":", omittingEmptySubsequences: false)
        func digits(_ part: Substring, _ lengths: ClosedRange<Int>) -> Int? {
            guard lengths.contains(part.count), part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(part)
        }
        guard parts.count == 2, let hour = digits(parts[0], 1...2), let minute = digits(parts[1], 2...2),
              minute < 60 else { return value }
        let isPM: Bool
        if let isPMSuffix {
            guard hour <= 12 else { return value }
            isPM = isPMSuffix
        } else {
            guard hour < 24 else { return value }
            isPM = hour >= 12
        }
        let hour12 = hour % 12 == 0 ? 12 : hour % 12
        return "\(hour12):\(minute < 10 ? "0" : "")\(minute) \(isPM ? "pm" : "am")"
    }

    // MARK: Titles and lines

    static func svCount(_ count: Int) -> String {
        count == 1 ? "1 SV" : "\(count) SVs"
    }

    /// "Scheduled · 5 SVs", "All SVs · 6", "VENKATESH BABU · Scheduled · 3 SVs",
    /// "VENKATESH BABU · All · 4 SVs".
    static func sheetTitle(avpName: String?, bucket: SvAnalysisBucket?, count: Int) -> String {
        if let avp = clean(avpName) {
            return "\(avp) · \(bucket?.shortLabel ?? "All") · \(svCount(count))"
        }
        if let bucket {
            return "\(bucket.shortLabel) · \(svCount(count))"
        }
        return "All SVs · \(count)"
    }

    /// The non-zero statuses, in box order.
    static func chips(_ counts: SvAnalysisCounts) -> [SvAnalysisChip] {
        SvAnalysisBucket.allCases.compactMap { bucket in
            let count = counts[bucket]
            return count > 0 ? SvAnalysisChip(bucket: bucket, count: count) : nil
        }
    }

    /// "8390644344 · 9:30 am", skipping what is missing.
    static func phoneTimeLine(mobile: String?, time: String?) -> String? {
        join([clean(mobile), displayTime(time)])
    }

    /// "TC: … · AVP: … · GM: …", skipping what is missing.
    static func staffLine(telecaller: String?, avp: String?, gm: String?) -> String? {
        join([
            clean(telecaller).map { "TC: \($0)" },
            clean(avp).map { "AVP: \($0)" },
            clean(gm).map { "GM: \($0)" }
        ])
    }

    private static func join(_ parts: [String?]) -> String? {
        let present = parts.compactMap { $0 }
        return present.isEmpty ? nil : present.joined(separator: " · ")
    }

    // MARK: Requests

    static func summaryQuery(date: String, projectId: String?) -> [URLQueryItem] {
        var items = [URLQueryItem(name: "date", value: date)]
        if let projectId = clean(projectId) { items.append(URLQueryItem(name: "projectId", value: projectId)) }
        return items
    }

    static func listQuery(
        date: String,
        projectId: String?,
        bucket: SvAnalysisBucket?,
        avpKey: String?,
        limit: Int
    ) -> [URLQueryItem] {
        var items = summaryQuery(date: date, projectId: projectId)
        if let bucket { items.append(URLQueryItem(name: "bucket", value: bucket.rawValue)) }
        if let avpKey = clean(avpKey) { items.append(URLQueryItem(name: "avpKey", value: avpKey)) }
        items.append(URLQueryItem(name: "limit", value: String(min(max(limit, 1), maxLimit))))
        return items
    }

    /// The next "Load more" limit, or nil at the cap.
    static func nextLimit(after limit: Int) -> Int? {
        limit >= maxLimit ? nil : min(limit + pageSize, maxLimit)
    }

    static func canLoadMore(hasMore: Bool, limit: Int) -> Bool {
        hasMore && nextLimit(after: limit) != nil
    }

    static func cacheKey(owner: String, date: String, projectId: String?) -> String {
        "\(owner)|\(date)|\(clean(projectId) ?? "")"
    }

    // MARK: Projects

    /// Named projects, sorted by name, each id once.
    static func projectOptions(_ projects: [(id: String, name: String?)]) -> [SvAnalysisProjectOption] {
        var seen = Set<String>()
        return projects
            .compactMap { project -> SvAnalysisProjectOption? in
                guard let id = clean(project.id), let name = clean(project.name), seen.insert(id).inserted else { return nil }
                return SvAnalysisProjectOption(id: id, name: name)
            }
            .sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    static func projectLabel(projectId: String?, options: [SvAnalysisProjectOption]) -> String {
        guard let projectId = clean(projectId) else { return allProjectsLabel }
        return options.first { $0.id == projectId }?.name ?? allProjectsLabel
    }

    // MARK: Errors

    /// What to show for a failed read; nil when it was cancelled (a newer
    /// filter replaced it, or the screen closed).
    static func message(for error: Error) -> String? {
        if error is CancellationError { return nil }
        if let url = error as? URLError, url.code == .cancelled { return nil }
        return (error as? SvAnalysisFailure ?? .failed).message
    }
}
