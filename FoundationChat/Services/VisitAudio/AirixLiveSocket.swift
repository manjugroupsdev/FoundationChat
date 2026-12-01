import Foundation

/// One Airix live session over a WebSocket (Android `LiveTranscriptStreamer` +
/// `LiveDictation`, MMS-278/279). The phone sends 16 kHz mono PCM16 frames:
///   {"type":"audio","audio":"<base64>","sampleRate":16000}
/// and `{"type":"end"}` when the talk is over. Airix answers `ready`,
/// `partial`, `segment`, `ended` and `error` events.
///
/// - SV counselling: the text shows live in the Airix console; [renew] fetches
///   a fresh session URL from our server after a dropped connection.
/// - Not Booking "Record": [onText] gets the whole text so far after every
///   change and [onFinished] runs once, with an error message or nil.
/// Callbacks run on a background queue.
nonisolated final class AirixLiveSocket: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.manju.airix.live-socket")
    private let session: URLSession
    private let renew: (@Sendable () async -> URL?)?
    private let onText: (@Sendable (String) -> Void)?
    private let onFinished: (@Sendable (String?) -> Void)?
    private let finishGrace: TimeInterval

    private var task: URLSessionWebSocketTask?
    private var ready = false
    private var ending = false
    private var finished = false
    private var reconnects = 0
    private var pending: [String] = []
    private var transcript = DictationTranscript()
    private var finishTimer: DispatchWorkItem?

    private static let endFrame = #"{"type":"end"}"#
    private static let maxPendingFrames = 50
    private static let maxReconnects = 3

    init(
        url: URL,
        renew: (@Sendable () async -> URL?)? = nil,
        onText: (@Sendable (String) -> Void)? = nil,
        onFinished: (@Sendable (String?) -> Void)? = nil,
        finishGrace: TimeInterval = 4,
        session: URLSession = .shared
    ) {
        self.renew = renew
        self.onText = onText
        self.onFinished = onFinished
        self.finishGrace = finishGrace
        self.session = session
        queue.async { self.connect(url) }
    }

    /// 16 kHz mono PCM16 audio; held until Airix is ready.
    func sendPCM(_ pcm: Data) {
        guard !pcm.isEmpty else { return }
        let frame = #"{"type":"audio","audio":""# + pcm.base64EncodedString() + #"","sampleRate":16000}"#
        queue.async {
            guard !self.ending, !self.finished else { return }
            if self.ready, let task = self.task {
                task.send(.string(frame)) { _ in }
            } else {
                self.pending.append(frame)
                if self.pending.count > Self.maxPendingFrames {
                    self.pending.removeFirst(self.pending.count - Self.maxPendingFrames)
                }
            }
        }
    }

    /// Talk is over: Airix writes the last words, then the session closes.
    func end() {
        queue.async {
            guard !self.finished, !self.ending else { return }
            self.ending = true
            guard let task = self.task, self.ready else {
                self.closeAndFinish(nil)
                return
            }
            task.send(.string(Self.endFrame)) { _ in }
            let timer = DispatchWorkItem { self.closeAndFinish(nil) }
            self.finishTimer = timer
            self.queue.asyncAfter(deadline: .now() + self.finishGrace, execute: timer)
        }
    }

    /// Screen closed: stop now, no callbacks after this.
    func cancel() {
        queue.async {
            self.finished = true
            self.pending.removeAll()
            self.finishTimer?.cancel()
            self.task?.cancel(with: .goingAway, reason: nil)
            self.task = nil
        }
    }

    // MARK: - Private (on `queue`)

    private func connect(_ url: URL) {
        guard !finished else { return }
        ready = false
        let task = session.webSocketTask(with: url)
        self.task = task
        task.resume()
        receive(on: task)
    }

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard task === self.task else { return }
                switch result {
                case .success(let message):
                    self.handle(message, on: task)
                    if !self.finished { self.receive(on: task) }
                case .failure:
                    self.onLost()
                }
            }
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message, on task: URLSessionWebSocketTask) {
        let text: String
        switch message {
        case .string(let value): text = value
        case .data(let value): text = String(decoding: value, as: UTF8.self)
        @unknown default: return
        }
        guard let data = text.data(using: .utf8),
              let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        switch event["type"] as? String {
        case "ready":
            ready = true
            reconnects = 0
            let frames = pending
            pending.removeAll()
            for frame in frames { task.send(.string(frame)) { _ in } }
        case "partial", "segment":
            if transcript.apply(event) { onText?(transcript.text) }
        case "ended":
            closeAndFinish(nil)
        default:
            break
        }
    }

    private func onLost() {
        guard !finished else { return }
        if ending {
            closeAndFinish(nil)
            return
        }
        if let renew, reconnects < Self.maxReconnects {
            reconnects += 1
            ready = false
            task = nil
            Task {
                let next = await renew()
                self.queue.async {
                    guard !self.finished, !self.ending else { return }
                    if let next {
                        self.connect(next)
                    } else {
                        self.closeAndFinish(nil)
                    }
                }
            }
            return
        }
        closeAndFinish(transcript.isEmpty ? "Couldn't reach Airix. Check the internet and try again." : nil)
    }

    private func closeAndFinish(_ error: String?) {
        guard !finished else { return }
        finished = true
        finishTimer?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        transcript.finish()
        let text = transcript.text
        if !text.isEmpty { onText?(text) }
        onFinished?(error)
    }
}
