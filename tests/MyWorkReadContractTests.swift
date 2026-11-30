import Foundation

@main
struct MyWorkReadContractTests {
    static func main() throws {
        func refused(_ operation: () throws -> Void) {
            do { try operation(); preconditionFailure("Expected invalid data") } catch { }
        }
        let query = try MyWorkReadQuery(startDayKey: "2026-11-30", endDayKey: "2026-11-30")
        precondition(MyWorkReadContract.canOpen(effectiveAdmin: false, permissions: ["telecaller.externalLeads.viewOwn"]))
        precondition(!MyWorkReadContract.canOpen(effectiveAdmin: false, permissions: ["telecaller.calls", "telecaller.externalLeads.viewAll", "telecaller.myWork.readOwn"]))
        precondition(MyWorkReadContract.canOpen(effectiveAdmin: true, permissions: []))
        precondition(MyWorkReadFailure.from(status: 200, code: nil, message: "FORBIDDEN", retryAfter: nil, now: Date()).kind == .forbidden)
        precondition(MyWorkReadFailure.from(status: 200, code: nil, message: "unauthorized", retryAfter: nil, now: Date()).kind == .authentication)
        let limited = MyWorkReadFailure.from(status: 429, code: nil, message: "private diagnostics", retryAfter: "10", now: Date(timeIntervalSince1970: 1))
        precondition(limited.retryAt == Date(timeIntervalSince1970: 11))
        precondition(!limited.localizedDescription.contains("private diagnostics"))
        precondition(MyWorkReadFailure.from(status: 503, code: nil, message: nil, retryAfter: "Thu, 01 Jan 1970 00:00:10 GMT", now: Date(timeIntervalSince1970: 1)).retryAt == Date(timeIntervalSince1970: 10))
        precondition(MyWorkReadFailure.from(status: 429, code: nil, message: nil, retryAfter: "-5", now: Date()).retryAt == nil)
        precondition(MyWorkReadFailure.from(status: 429, code: nil, message: nil, retryAfter: "invalid", now: Date()).retryAt == nil)
        let args = try query.mission(page: 1, nowMs: 1000)
        precondition(args["pageSize"] as? Int == 30)
        precondition(args["stage"] as? String == "yet_to_call")
        precondition(args["viewerStaffId"] == nil && args["selectedStaffId"] == nil)
        refused { _ = try MyWorkReadQuery(startDayKey: "2026-02-30", endDayKey: "2026-11-30") }
        refused { _ = try MyWorkReadQuery(startDayKey: "2026-11-30", endDayKey: "2026-11-30", queue: "healthcare") }
        refused { _ = try query.mission(page: 0, nowMs: 1000) }
        let rows = try MyWorkReadContract.search(Data("""
            [{"id":"work-1","leadId":"mirror-lead","coreLeadId":"core-lead","workItemId":"durable-work","callId":"mirror-call","coreCallId":"core-call"}]
            """.utf8))
        precondition(rows.count == 1 && rows[0].id == "work-1")
        precondition(rows[0].leadId == "mirror-lead" && rows[0].coreLeadId == "core-lead")
        precondition(rows[0].workItemId == "durable-work")
        precondition(rows[0].callId == "mirror-call" && rows[0].coreCallId == "core-call")
        for body in ["{}", "null", "[{\"id\":42}]", "[{\"id\":\"\"}]"] {
            refused { _ = try MyWorkReadContract.search(Data(body.utf8)) }
        }
        let page = try MyWorkReadContract.page(Data("""
            {"items":[],"page":1,"pageSize":30,"totalItems":91,"totalPages":4,"countsAvailable":false,"stageCounts":{"yet_to_call":91},"sourceComplete":false,"itemsCapped":true,"projectionPending":true,"rollupRefreshing":false}
            """.utf8))
        precondition(page.availableStageCounts == nil && page.totalItems == 91)
        precondition(!page.sourceComplete && page.itemsCapped && page.projectionPending)
        refused { _ = try MyWorkReadContract.page(Data("{\"items\":[]}".utf8)) }
        print("MyWorkReadContract: 27 assertions passed")
    }
}
