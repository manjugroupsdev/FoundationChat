import Foundation

@main
struct AttendancePunchLogReadTests {
    @MainActor static func main() async throws {
        for staff in [nil, "", " ", "staff&other=1"] as [String?] {
            precondition(AttendancePunchLogRead.Target(staffID: staff, date: "2026-12-02") == nil)
        }
        for date in [nil, "", "2026-02-30", "2026-12-02extra", "2026-12-02\n", "٢٠٢٦-١٢-٠٢", "0000-01-01"] as [String?] {
            precondition(AttendancePunchLogRead.Target(staffID: "staff-b", date: date) == nil)
        }
        let target = AttendancePunchLogRead.Target(staffID: "staff-b", date: "2026-12-01")!
        precondition(AttendancePunchLogRead.Target(staffID: "staff-b", date: "2024-02-29") != nil)
        precondition(AttendancePunchLogRead.Target(staffID: "staff-b", date: "2026-02-29") == nil)
        precondition(target.path == "/api/hr/attendance/day-sessions?date=2026-12-01&staffId=staff-b")
        let viewer = AttendancePunchLogRead.Viewer(staffID: "a", token: "synthetic", backend: "https://example.test")!
        precondition(viewer.matches(staffID: "a", token: "synthetic", backend: "https://example.test"))
        precondition(!viewer.matches(staffID: "b", token: "synthetic", backend: "https://example.test"))
        precondition(!viewer.matches(staffID: "a", token: "new", backend: "https://example.test"))
        precondition(!viewer.matches(staffID: "a", token: "synthetic", backend: "https://other.test"))
        precondition(!String(describing: viewer).contains("synthetic"))
        var calls = 0
        let empty: [Int] = try await AttendancePunchLogRead.read(isCurrent: { true }) { calls += 1; return [] }
        precondition(empty.isEmpty && calls == 1)
        do {
            let _: [Int] = try await AttendancePunchLogRead.read(isCurrent: { false }) { calls += 1; return [] }
            preconditionFailure("Stale request must not start")
        } catch is CancellationError { }
        precondition(calls == 1)
        var current = true
        do {
            let _: [Int] = try await AttendancePunchLogRead.read(isCurrent: { current }) {
                await Task.yield()
                current = false
                return [1]
            }
            preconditionFailure("A reply for an old actor/selection must not publish")
        } catch is CancellationError { }
        enum Refusal: Error { case denied }
        do {
            let _: [Int] = try await AttendancePunchLogRead.read(isCurrent: { true }) { throw Refusal.denied }
            preconditionFailure("Failures must remain failures")
        } catch Refusal.denied { }
        try AttendancePunchLogRead.requireSuccess(true)
        do {
            try AttendancePunchLogRead.requireSuccess(false)
            preconditionFailure("An HTTP-200 business refusal is not an empty day")
        } catch is AttendancePunchLogRead.Refused { }
        print("AttendancePunchLogReadTests passed")
    }
}
