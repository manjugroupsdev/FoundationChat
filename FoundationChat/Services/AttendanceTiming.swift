import Foundation

nonisolated struct AttendanceTimingRecord: Sendable {
    enum Flow: String, Sendable { case location, selfie, punchIn = "punch_in", punchOut = "punch_out", refresh }
    enum Stage: String, Sendable {
        case permission, gps, photoPreparation = "photo_preparation", photoUpload = "photo_upload"
        case uploadWait = "upload_wait", attendanceCheck = "attendance_check", punchAPI = "punch_api"
        case confirmation, tracking, refresh
    }
    enum Outcome: String, Sendable { case success, failed, offline, alreadyRecorded = "already_recorded", cancelled, denied }
    let flow: Flow
    let outcome: Outcome
    let durationMs: Int
    let stages: [String: Int]
}

/// Main-actor flow recorder: monotonic durations, fixed labels, no punch data.
/// The existing reporter applies sampling, deduplication and queue limits.
@MainActor
final class AttendanceTiming {
    private let now: () -> Double
    private let emit: (AttendanceTimingRecord) -> Void
    private let flow: AttendanceTimingRecord.Flow
    private let started: Double
    private var active: (AttendanceTimingRecord.Stage, Double)?
    private var stages: [String: Int] = [:]
    private var finished = false

    init(_ flow: AttendanceTimingRecord.Flow,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime * 1_000 },
         emit: @escaping (AttendanceTimingRecord) -> Void) {
        self.flow = flow
        self.now = now
        self.emit = emit
        self.started = now()
    }

    func begin(_ stage: AttendanceTimingRecord.Stage) {
        guard !finished else { return }
        closeStage()
        active = (stage, now())
    }

    private func closeStage() {
        if let (stage, start) = active { stages[stage.rawValue, default: 0] += max(0, Int(now() - start)) }
        active = nil
    }

    func finish(_ outcome: AttendanceTimingRecord.Outcome) {
        guard !finished else { return }
        finished = true
        closeStage()
        emit(AttendanceTimingRecord(flow: flow, outcome: outcome,
            durationMs: max(0, Int(now() - started)), stages: stages))
    }
}
