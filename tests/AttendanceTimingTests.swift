import Foundation

@main
struct AttendanceTimingTests {
    @MainActor static func main() {
        var now = 0.0
        var records: [AttendanceTimingRecord] = []
        let timing = AttendanceTiming(.punchIn, now: { now }, emit: { records.append($0) })
        timing.begin(.attendanceCheck)
        now = 40
        timing.begin(.uploadWait)
        now = 140
        timing.begin(.punchAPI)
        now = 1_140
        timing.finish(.failed)
        timing.finish(.success)
        timing.begin(.confirmation)
        precondition(records.count == 1)
        precondition(records[0].durationMs == 1_140)
        precondition(records[0].outcome == .failed)
        precondition(records[0].stages == ["attendance_check": 40, "upload_wait": 100, "punch_api": 1_000])

        let location = AttendanceTiming(.location, now: { now }, emit: { records.append($0) })
        location.begin(.permission)
        now += 50
        location.begin(.gps)
        now += 80
        location.finish(.denied)
        precondition(records[1].stages == ["permission": 50, "gps": 80])
        precondition(records[1].flow == .location)
        print("Attendance stage durations, failure propagation and one-shot recording: passed")
    }
}
