import Foundation

/// SV Analysis: reply decoding, IST days, time display, sheet titles, AVP
/// chips, request query items, Load more limits, the in-memory cache, the
/// project menu and error messages.
@main
struct SvAnalysisRulesTests {
    static func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T {
        try! JSONDecoder().decode(type, from: Data(json.utf8))
    }

    static func main() {
        // Summary reply, as the server sends it (one AVP, one "No AVP").
        let summary = decode(SvAnalysisSummary.self, """
        {"success":true,"date":"2026-12-07","total":6,
         "counts":{"pending":0,"scheduled":5,"enroute":0,"onsite":0,"counselling":0,"completed":0,"cancelled":1},
         "avps":[{"avpKey":"k57abc","avpStaffId":"k57abc","name":"VENKATESH BABU","total":4,
                  "counts":{"pending":0,"scheduled":3,"enroute":0,"onsite":0,"counselling":0,"completed":0,"cancelled":1}},
                 {"avpKey":"none","avpStaffId":null,"name":"No AVP","total":2,
                  "counts":{"scheduled":2}}],
         "truncated":false}
        """)
        precondition(summary.success && summary.date == "2026-12-07" && summary.total == 6 && !summary.truncated)
        precondition(summary.counts[.scheduled] == 5 && summary.counts[.cancelled] == 1 && summary.counts[.pending] == 0)
        precondition(summary.counts.sum == 6)
        precondition(summary.avps.map(\.id) == ["k57abc", "none"], "AVP order is the server's")
        precondition(summary.avps[1].avpStaffId == nil && summary.avps[1].name == "No AVP")
        precondition(summary.avps[1].counts[.scheduled] == 2 && summary.avps[1].counts[.completed] == 0, "missing key → 0")
        // Tolerant of missing fields: total falls back to the counts; null name → "No AVP".
        let sparse = decode(SvAnalysisSummary.self, #"{"success":true,"counts":{"onsite":2,"completed":null},"avps":[{"avpStaffId":null,"name":null,"counts":{}}],"truncated":true}"#)
        precondition(sparse.total == 2 && sparse.truncated && sparse.avps[0].avpKey == "none" && sparse.avps[0].name == "No AVP")
        precondition(!decode(SvAnalysisSummary.self, #"{"success":false,"error":"x"}"#).success)

        // List reply: every string but id/kind/bucket may be null.
        let page = decode(SvAnalysisListPage.self, """
        {"success":true,"rows":[{"id":"a1","kind":"visit","bucket":"scheduled","clientName":"NAGARAJ","mobileNumber":"8390644344",
          "projectName":"GS - Vandalur, Mambakkam","scheduledDate":"2026-12-07","scheduledTime":"09:30","telecallerName":"YOGESHWARI JEYARAJ",
          "avpName":"VENKATESH BABU","gmName":"AZEEM.MA"},
          {"id":"h1","kind":"handoff","bucket":"pending","clientName":null,"mobileNumber":null,"projectName":null,
           "scheduledDate":null,"scheduledTime":null,"telecallerName":null,"avpName":null,"gmName":null}],
         "total":5,"hasMore":true}
        """)
        precondition(page.success && page.rows.count == 2 && page.total == 5 && page.hasMore)
        precondition(page.rows[0].status == .scheduled && page.rows[1].status == .pending && page.rows[1].kind == "handoff")
        precondition(page.rows[1].clientName == nil && page.rows[1].scheduledTime == nil)
        precondition((try? JSONDecoder().decode(SvAnalysisListPage.self, from: Data(#"{"success":true,"rows":[{"kind":"visit"}]}"#.utf8))) == nil,
                     "a row without an id is a broken reply")

        // Days: IST, dd-MM-yyyy shown, yyyy-MM-dd sent.
        let lateUtc = Date(timeIntervalSince1970: 1_796_601_600 + 19 * 3600) // 2026-12-07 19:00 UTC = 08 Dec 00:30 IST
        precondition(SvAnalysisRules.ymd(lateUtc) == "2026-12-08")
        precondition(SvAnalysisRules.ymd(Date(timeIntervalSince1970: 1_796_601_600)) == "2026-12-07")
        precondition(SvAnalysisRules.displayDate("2026-12-07") == "07-12-2026")
        precondition(SvAnalysisRules.displayDate("bad") == "bad")
        let noon = SvAnalysisRules.pickerDate("2026-12-07")!
        precondition(SvAnalysisRules.ymd(noon) == "2026-12-07")
        precondition(SvAnalysisRules.pickerDate("2026-13-01") == nil)

        // Times.
        precondition(SvAnalysisRules.displayTime("09:30") == "9:30 am")
        precondition(SvAnalysisRules.displayTime("15:00") == "3:00 pm")
        precondition(SvAnalysisRules.displayTime("02:00 pm") == "2:00 pm")
        precondition(SvAnalysisRules.displayTime("12:00") == "12:00 pm")
        precondition(SvAnalysisRules.displayTime("00:05") == "12:05 am")
        precondition(SvAnalysisRules.displayTime("12:15 AM") == "12:15 am")
        precondition(SvAnalysisRules.displayTime("7:05P.M.") == "7:05 pm")
        precondition(SvAnalysisRules.displayTime("10:00 a.m") == "10:00 am")
        precondition(SvAnalysisRules.displayTime(" ") == nil && SvAnalysisRules.displayTime(nil) == nil)
        precondition(SvAnalysisRules.displayTime("Morning") == "Morning")
        precondition(SvAnalysisRules.displayTime("25:00") == "25:00" && SvAnalysisRules.displayTime("13:00 pm") == "13:00 pm")

        // Sheet titles, from what was tapped.
        precondition(SvAnalysisSelection(bucket: .scheduled, count: 5).title == "Scheduled · 5 SVs")
        precondition(SvAnalysisSelection(bucket: nil, count: 6).title == "All SVs · 6")
        precondition(SvAnalysisSelection(bucket: .scheduled, avpKey: "k57abc", avpName: "VENKATESH BABU", count: 3).title
                     == "VENKATESH BABU · Scheduled · 3 SVs")
        precondition(SvAnalysisSelection(bucket: nil, avpKey: "k57abc", avpName: "VENKATESH BABU", count: 4).title
                     == "VENKATESH BABU · All · 4 SVs")
        precondition(SvAnalysisSelection(bucket: .pending, count: 1).title == "Fixed · 1 SV")
        precondition(SvAnalysisSelection(bucket: .cancelled, avpKey: "none", avpName: "No AVP", count: 1).id == "cancelled|none")

        // AVP chips: non-zero statuses only, in box order.
        precondition(SvAnalysisRules.chips(summary.avps[0].counts).map(\.title) == ["Scheduled 3", "Cancelled 1"])
        precondition(SvAnalysisRules.chips(SvAnalysisCounts()).isEmpty)

        // Row lines skip what is missing.
        precondition(SvAnalysisRules.phoneTimeLine(mobile: "8390644344", time: "09:30") == "8390644344 · 9:30 am")
        precondition(SvAnalysisRules.phoneTimeLine(mobile: nil, time: "15:00") == "3:00 pm")
        precondition(SvAnalysisRules.phoneTimeLine(mobile: " ", time: nil) == nil)
        precondition(SvAnalysisRules.staffLine(telecaller: "YOGESHWARI", avp: nil, gm: "AZEEM.MA") == "TC: YOGESHWARI · GM: AZEEM.MA")
        precondition(SvAnalysisRules.staffLine(telecaller: nil, avp: "", gm: nil) == nil)

        // Query items: day + optional project; the list adds bucket, AVP and a clamped limit.
        func pairs(_ items: [URLQueryItem]) -> [String] { items.map { "\($0.name)=\($0.value ?? "")" } }
        precondition(pairs(SvAnalysisRules.summaryQuery(date: "2026-12-07", projectId: nil)) == ["date=2026-12-07"])
        precondition(pairs(SvAnalysisRules.summaryQuery(date: "2026-12-07", projectId: " p1 ")) == ["date=2026-12-07", "projectId=p1"])
        precondition(pairs(SvAnalysisRules.listQuery(date: "2026-12-07", projectId: nil, bucket: .scheduled, avpKey: "k57abc", limit: 50))
                     == ["date=2026-12-07", "bucket=scheduled", "avpKey=k57abc", "limit=50"])
        precondition(pairs(SvAnalysisRules.listQuery(date: "2026-12-07", projectId: "p1", bucket: nil, avpKey: nil, limit: 999))
                     == ["date=2026-12-07", "projectId=p1", "limit=200"])

        // Load more: +50 up to the server's 200.
        precondition(SvAnalysisRules.nextLimit(after: 50) == 100)
        precondition(SvAnalysisRules.nextLimit(after: 180) == 200)
        precondition(SvAnalysisRules.nextLimit(after: 200) == nil)
        precondition(SvAnalysisRules.canLoadMore(hasMore: true, limit: 150))
        precondition(!SvAnalysisRules.canLoadMore(hasMore: true, limit: 200))
        precondition(!SvAnalysisRules.canLoadMore(hasMore: false, limit: 50))

        // Cache: per staff, day and project; oldest dropped past capacity.
        precondition(SvAnalysisRules.cacheKey(owner: "s1", date: "2026-12-07", projectId: nil) == "s1|2026-12-07|")
        precondition(SvAnalysisRules.cacheKey(owner: "s1", date: "2026-12-07", projectId: "p1")
                     != SvAnalysisRules.cacheKey(owner: "s2", date: "2026-12-07", projectId: "p1"))
        var cache = SvAnalysisMemoryCache<Int>(capacity: 2)
        cache.store(1, for: "a")
        cache.store(2, for: "b")
        cache.store(10, for: "a") // refreshed: now the newest
        cache.store(3, for: "c")
        precondition(cache.count == 2 && cache.value(for: "a") == 10 && cache.value(for: "b") == nil && cache.value(for: "c") == 3)

        // Project menu: named projects, sorted, each once.
        let options = SvAnalysisRules.projectOptions([
            (id: "p2", name: "Shanthi Nagar"), (id: "p1", name: "anna Nagar"), (id: "p3", name: " "),
            (id: "p1", name: "anna Nagar"), (id: "p4", name: nil)
        ])
        precondition(options.map(\.id) == ["p1", "p2"])
        precondition(SvAnalysisRules.projectLabel(projectId: nil, options: options) == "All projects")
        precondition(SvAnalysisRules.projectLabel(projectId: "p2", options: options) == "Shanthi Nagar")

        // Errors: status → message; a cancelled read shows nothing.
        precondition(SvAnalysisFailure.forStatus(200) == nil)
        precondition(SvAnalysisFailure.forStatus(401) == .sessionExpired)
        precondition(SvAnalysisFailure.forStatus(403) == .forbidden)
        precondition(SvAnalysisFailure.forStatus(400) == .failed && SvAnalysisFailure.forStatus(503) == .failed)
        precondition(SvAnalysisRules.message(for: SvAnalysisFailure.forbidden) == "You don't have access to Site Visit Analysis")
        precondition(SvAnalysisRules.message(for: SvAnalysisFailure.failed) == "Couldn't load. Pull to refresh.")
        precondition(SvAnalysisRules.message(for: URLError(.notConnectedToInternet)) == "Couldn't load. Pull to refresh.")
        precondition(SvAnalysisRules.message(for: CancellationError()) == nil)
        precondition(SvAnalysisRules.message(for: URLError(.cancelled)) == nil)

        print("SV Analysis decoding, IST days, times, titles, chips, queries, limits, cache, projects and errors: passed")
    }
}
