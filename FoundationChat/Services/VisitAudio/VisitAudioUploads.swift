import Foundation

/// Uploads SV counselling / CP meeting recordings in the background (Android
/// `MeetingAudioUploadWorker`, MMS-278/279): the file goes to storage, then it
/// is saved on the SV (`siteVisits/sessionAudio`) or the CP trip
/// (`geotrack/visit/meeting-audio`), which queues the transcript + AI summary.
///
/// Jobs are kept in UserDefaults, so a failed upload (no network, app closed)
/// is retried on the next app start / return to the foreground.
final class VisitAudioUploads {
    static let shared = VisitAudioUploads()

    enum Kind: String, Codable, Sendable { case sv, cp }

    struct Job: Codable, Equatable, Sendable {
        let kind: Kind
        let targetId: String
        let filePath: String
        let durationMs: Int64?
        let arrivalPhotoStorageId: String?
        var attempts: Int
    }

    private static let defaultsKey = "visitAudioUploads.pending"
    private static let maxAttempts = 8
    private var running = false
    private var token: String?

    private init() {}

    /// Queues a finished recording ("sv:<id>" or "cp:<tripId>") and uploads it.
    func enqueue(_ recording: VisitAudioRecorder.Recording, token: String?, arrivalPhotoStorageId: String? = nil) {
        guard let job = Self.job(for: recording, arrivalPhotoStorageId: arrivalPhotoStorageId) else { return }
        var jobs = pending
        jobs.removeAll { $0.kind == job.kind && $0.targetId == job.targetId && $0.filePath == job.filePath }
        jobs.append(job)
        pending = jobs
        resume(token: token)
    }

    /// App start / foreground: picks up a recording cut by an app kill, then
    /// retries anything still waiting.
    func resume(token: String?) {
        if let token, !token.isEmpty { self.token = token }
        if let interrupted = VisitAudioRecorder.shared.recoverInterrupted(),
           let job = Self.job(for: interrupted, arrivalPhotoStorageId: nil) {
            pending = pending + [job]
        }
        guard !running, self.token != nil, !pending.isEmpty else { return }
        running = true
        Task { await process() }
    }

    /// "sv:<id>" → SV session audio, "cp:<id>" → CP meeting audio.
    nonisolated static func job(for recording: VisitAudioRecorder.Recording, arrivalPhotoStorageId: String?) -> Job? {
        let parts = recording.key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let kind = Kind(rawValue: parts[0]), !parts[1].isEmpty else { return nil }
        return Job(
            kind: kind,
            targetId: parts[1],
            filePath: recording.filePath,
            durationMs: recording.durationMs > 0 ? recording.durationMs : nil,
            arrivalPhotoStorageId: arrivalPhotoStorageId,
            attempts: 0
        )
    }

    private var pending: [Job] {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey) else { return [] }
            return (try? JSONDecoder().decode([Job].self, from: data)) ?? []
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
            } else if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: Self.defaultsKey)
            }
        }
    }

    private func process() async {
        defer { running = false }
        while let job = pending.first, let token {
            let url = URL(fileURLWithPath: job.filePath)
            guard let data = try? Data(contentsOf: url), !data.isEmpty else {
                drop(job)
                continue
            }
            do {
                let storageId = try await MobileStorageService.upload(
                    token: token,
                    data: data,
                    fileName: url.lastPathComponent,
                    contentType: "audio/aac",
                    purpose: .mobileGeneric,
                    attempts: 2
                )
                switch job.kind {
                case .sv:
                    try await MarketingConvexAPIService.saveSiteVisitSessionAudio(
                        token: token,
                        request: SiteVisitSessionAudioRequest(id: job.targetId, storageId: storageId, durationMs: job.durationMs)
                    )
                case .cp:
                    try await MarketingConvexAPIService.saveCpMeetingAudio(
                        token: token,
                        request: CpMeetingAudioRequest(
                            visitId: job.targetId,
                            storageId: storageId,
                            durationMs: job.durationMs,
                            arrivalPhotoStorageId: job.arrivalPhotoStorageId
                        )
                    )
                }
                drop(job)
            } catch where MarketingConvexAPIService.isRouteMissing(error) {
                // An older server can't store visit recordings: nothing to retry.
                drop(job)
            } catch {
                // Keep it for the next start / foreground; give up after a few tries.
                var jobs = pending
                if let index = jobs.firstIndex(of: job) {
                    jobs[index].attempts += 1
                    if jobs[index].attempts >= Self.maxAttempts {
                        try? FileManager.default.removeItem(at: url)
                        jobs.remove(at: index)
                    }
                    pending = jobs
                }
                return
            }
        }
    }

    private func drop(_ job: Job) {
        try? FileManager.default.removeItem(atPath: job.filePath)
        pending = pending.filter { $0 != job }
    }
}
