import Foundation
import Observation

/// One SV's counselling after the client's QR scan (Android
/// SiteVisitOverviewFragment, MMS-278): Start Counselling → the recording runs
/// in the background (live text to Airix) → Outcome stops and uploads it →
/// Booking / Not Booking, with the AI suggestion line. Used by the SV page and
/// by the QR scan screen.
@Observable
final class SvCounsellingController {
    let siteVisitId: String
    private(set) var startedOnServer = false
    private(set) var stoppedOnServer = false
    private(set) var startedHere = false
    private(set) var isBusy = false
    /// The server has no counselling recording yet (older server): the outcome
    /// opens straight away, as before, and nothing is recorded.
    private(set) var legacyServer = false
    /// Booking / Not Booking are showing (Outcome was tapped, recording saved).
    var choicesOpen = false
    private(set) var aiLine: String?
    private(set) var aiSuggestion: SvAiSuggestion?
    private var aiTask: Task<Void, Never>?

    init(siteVisitId: String) {
        self.siteVisitId = siteVisitId
    }

    /// Counselling stamps from the server (it may run on the Site Incharge's phone).
    func sync(startedAt: Int64?, stoppedAt: Int64?) {
        if startedAt != nil { startedOnServer = true }
        if stoppedAt != nil { stoppedOnServer = true }
    }

    var recordingHere: Bool {
        VisitAudioRecorder.shared.isRecording(VisitAudioRecorder.svKey(siteVisitId))
    }

    var started: Bool { startedOnServer || startedHere || recordingHere }
    var stopped: Bool { stoppedOnServer && !recordingHere }

    func step(outcomeOpen: Bool, qrScannedIn: Bool) -> SvCounsellingGate.Step {
        SvCounsellingGate.step(
            outcomeOpen: outcomeOpen,
            qrScannedIn: qrScannedIn && !legacyServer,
            started: started,
            stopped: stopped,
            choicesOpen: choicesOpen
        )
    }

    /// Start Counselling (Site Incharge): microphone → Airix live session →
    /// recording → server stamp. Returns a message to show, or nil.
    func start(token: String) async -> String? {
        guard !isBusy, !started, !legacyServer else { return nil }
        isBusy = true
        defer { isBusy = false }
        // The server stamp first: an older server without the counselling
        // recording means the outcome opens now, as before, with no recording.
        var startSaved = false
        do {
            try await MarketingConvexAPIService.startSiteVisitCounselling(token: token, id: siteVisitId)
            startedOnServer = true
            startSaved = true
        } catch where MarketingConvexAPIService.isRouteMissing(error) {
            legacyServer = true
            choicesOpen = true
            return nil
        } catch is URLError {
            // Offline: record anyway; the start is saved again at Outcome.
            startSaved = false
        } catch MarketingAPIError.serverBusy {
            startSaved = false
        } catch {
            // The server refused (not allowed / not scanned): don't record.
            return error.localizedDescription
        }
        let micAllowed = await VisitAudioRecorder.requestMicPermission()
        guard !VisitAudioRecorder.isCallInProgress else {
            startedHere = true
            _ = await saveStop(token: token)
            return "A call is in progress, so this counselling is not recorded."
        }
        var socket: AirixLiveSocket?
        if micAllowed, let url = await Self.liveSessionURL(token: token, id: siteVisitId) {
            let id = siteVisitId
            socket = AirixLiveSocket(url: url, renew: { await Self.liveSessionURL(token: token, id: id) })
        }
        let recording = micAllowed && VisitAudioRecorder.shared.start(
            key: VisitAudioRecorder.svKey(siteVisitId),
            live: socket
        )
        if !recording { socket?.cancel() }
        startedHere = true
        var message: String?
        if !startSaved, !(await saveStart(token: token)) {
            message = "Couldn't save the counselling start. Check the connection."
        }
        if !recording {
            message = micAllowed
                ? "The recording didn't start. The outcome opens without audio."
                : "Microphone is off, so this counselling is not recorded."
            _ = await saveStop(token: token)
        }
        return message
    }

    /// Outcome: stops this phone's recording (it uploads in the background),
    /// then Booking / Not Booking show. False if the stop couldn't be saved.
    func stopForOutcome(token: String) async -> Bool {
        if stopped || legacyServer {
            choicesOpen = true
            startAiPolling(token: token)
            return true
        }
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        finishRecording(token: token)
        let saved = await saveStop(token: token)
        if saved {
            choicesOpen = true
            startAiPolling(token: token)
        }
        return saved
    }

    /// Stops this SV's recording on this phone (if any) and queues the upload.
    func finishRecording(token: String?) {
        if let recording = VisitAudioRecorder.shared.stop(key: VisitAudioRecorder.svKey(siteVisitId)) {
            VisitAudioUploads.shared.enqueue(recording, token: token)
        }
    }

    /// Fetches the AI suggestion every 5 s for up to ~3 min. Never blocks the
    /// outcome: staff can pick by hand any time.
    func startAiPolling(token: String) {
        guard aiTask == nil else { return }
        let id = siteVisitId
        aiTask = Task { [weak self] in
            for _ in 0..<36 {
                var response: SvAiSuggestionResponse?
                do {
                    response = try await MarketingConvexAPIService.getSiteVisitAiSuggestion(token: token, id: id)
                } catch where MarketingConvexAPIService.isRouteMissing(error) {
                    return
                } catch {
                    response = nil
                }
                guard let self, !Task.isCancelled else { return }
                if let response, response.success == true {
                    if response.status == "disabled" {
                        aiLine = nil
                        return
                    }
                    aiLine = SvCounsellingGate.aiSuggestionLine(
                        status: response.status,
                        suggestedOutcome: response.suggestion?.suggestedOutcome,
                        confidence: response.suggestion?.confidence
                    )
                    if response.status == "completed" {
                        aiSuggestion = response.suggestion
                        return
                    }
                    if response.status == "failed" { return }
                }
                try? await Task.sleep(for: .seconds(5))
            }
            if let self, self.aiSuggestion == nil {
                aiLine = "AI suggestion isn't ready yet. You can pick the outcome yourself."
            }
        }
    }

    func cancelPolling() {
        aiTask?.cancel()
        aiTask = nil
    }

    private func saveStart(token: String) async -> Bool {
        if startedOnServer || legacyServer { return true }
        do {
            try await MarketingConvexAPIService.startSiteVisitCounselling(token: token, id: siteVisitId)
            startedOnServer = true
            return true
        } catch where MarketingConvexAPIService.isRouteMissing(error) {
            legacyServer = true
            return true
        } catch {
            return false
        }
    }

    private func saveStop(token: String) async -> Bool {
        if stoppedOnServer || legacyServer { return true }
        guard await saveStart(token: token) else { return false }
        if legacyServer { return true }
        do {
            try await MarketingConvexAPIService.stopSiteVisitCounselling(token: token, id: siteVisitId)
            stoppedOnServer = true
            return true
        } catch where MarketingConvexAPIService.isRouteMissing(error) {
            legacyServer = true
            return true
        } catch {
            return false
        }
    }

    /// The Airix live session URL, or nil (switched off / slow / failing):
    /// the recording never waits more than a few seconds for it.
    nonisolated static func liveSessionURL(token: String, id: String) async -> URL? {
        await withTaskGroup(of: URL?.self) { group in
            group.addTask { try? await MarketingConvexAPIService.createSiteVisitLiveSession(token: token, id: id) }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
