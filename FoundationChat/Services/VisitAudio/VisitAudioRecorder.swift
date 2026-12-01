import AVFoundation
import Foundation

/// SV counselling session / CP meeting recording (Android `MeetingAudioRecorder`,
/// MMS-278/279). It runs in the background with no recording screen: the app's
/// `audio` background mode keeps the microphone open while the phone is locked
/// (iOS shows its orange microphone dot). The audio is saved as AAC in an ADTS
/// stream (.aac, like Android), which stays playable even if the app is killed
/// mid-recording; for the SV counselling it is also streamed to an Airix live
/// session so the text shows live in the Airix console.
///
/// One recording at a time, keyed `sv:<siteVisitId>` or `cp:<tripId>`. It
/// never starts during a phone call and never switches the app's audio off
/// while one is running. After a call or another in-app sound takes the
/// microphone it carries on; if it can't, the part recorded so far is kept and
/// returned by [stop]. The active one is remembered so a recording cut by an
/// app kill is still uploaded on the next launch ([recoverInterrupted]).
final class VisitAudioRecorder {
    static let shared = VisitAudioRecorder()

    struct Recording: Codable, Equatable, Sendable {
        let key: String
        let filePath: String
        let durationMs: Int64
        var fileURL: URL { URL(fileURLWithPath: filePath) }
    }

    static func svKey(_ siteVisitId: String) -> String { "sv:\(siteVisitId)" }
    static func cpKey(_ visitId: String) -> String { "cp:\(visitId)" }

    /// Longest recording, as on Android (the server refuses longer audio).
    static let maxDuration: TimeInterval = 4 * 60 * 60

    private var engine: AVAudioEngine?
    private var sink: VisitAudioSink?
    private(set) var activeKey: String?
    private var startedAt: Date?
    /// Stopped on its own (max duration, microphone lost): handed out by [stop].
    private var endedRecording: Recording?
    private var observers: [NSObjectProtocol] = []
    private var maxDurationTask: Task<Void, Never>?

    private static let defaultsKey = "visitAudioRecorder.active"

    private init() {}

    /// A phone call (CallKit, or the dialer's voice chat) owns the audio.
    static var isCallInProgress: Bool {
        if ModernDialerCallKitCoordinator.shared.hasActiveCall { return true }
        let mode = AVAudioSession.sharedInstance().mode
        return mode == .voiceChat || mode == .videoChat
    }

    func isRecording(_ key: String? = nil) -> Bool {
        guard let activeKey else { return false }
        return key == nil || key == activeKey
    }

    var elapsedMs: Int64 {
        guard let startedAt else { return 0 }
        return Int64(Date().timeIntervalSince(startedAt) * 1000)
    }

    /// Asks for the microphone once; true when it can record.
    static func requestMicPermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    static var micPermissionDenied: Bool {
        AVAudioApplication.shared.recordPermission == .denied
    }

    /// Starts recording [key]; false when the microphone can't start (a call
    /// is in progress, busy, or not allowed). [live] also gets the audio as
    /// 16 kHz PCM16.
    func start(key: String, live: AirixLiveSocket? = nil) -> Bool {
        if let activeKey { return activeKey == key }
        guard !Self.isCallInProgress, Self.activateSession() else { return false }
        endedRecording = nil
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            Self.deactivateSession()
            return false
        }
        let url = Self.directory().appendingPathComponent(
            "\(key.replacingOccurrences(of: ":", with: "-"))-\(Int(Date().timeIntervalSince1970)).aac"
        )
        guard let sink = VisitAudioSink(fileURL: url, inputFormat: format, live: live) else {
            Self.deactivateSession()
            return false
        }
        VisitAudioSink.install(on: input, format: format, sink: sink)
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            sink.close()
            try? FileManager.default.removeItem(at: url)
            Self.deactivateSession()
            return false
        }
        self.engine = engine
        self.sink = sink
        activeKey = key
        let now = Date()
        startedAt = now
        UserDefaults.standard.set(
            ["key": key, "path": url.path, "startedAt": now.timeIntervalSince1970],
            forKey: Self.defaultsKey
        )
        observe(engine)
        maxDurationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.maxDuration))
            guard !Task.isCancelled, let self, self.activeKey == key else { return }
            self.endedRecording = self.finish()
        }
        return true
    }

    /// Stops [key] (any when nil) and returns the saved file, or nil. A
    /// recording that already stopped on its own is returned here once.
    func stop(key: String? = nil) -> Recording? {
        if activeKey == nil, let ended = endedRecording, key == nil || key == ended.key {
            endedRecording = nil
            return ended
        }
        guard let active = activeKey, key == nil || key == active else { return nil }
        return finish()
    }

    /// A recording cut by an app kill (nothing is recording now): returns it
    /// once so it can still be uploaded.
    func recoverInterrupted() -> Recording? {
        guard activeKey == nil,
              let saved = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) else { return nil }
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        guard let key = saved["key"] as? String, let path = saved["path"] as? String else { return nil }
        let url = URL(fileURLWithPath: path)
        guard Self.fileHasAudio(url) else { return nil }
        let started = saved["startedAt"] as? Double ?? 0
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? 0
        let duration = started > 0 && modified > started ? Int64((modified - started) * 1000) : 0
        return Recording(key: key, filePath: path, durationMs: duration)
    }

    // MARK: - Private

    /// Ends the active recording and returns what was saved.
    private func finish() -> Recording? {
        guard let active = activeKey else { return nil }
        maxDurationTask?.cancel()
        maxDurationTask = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        let url = sink?.close()
        let duration = elapsedMs
        engine = nil
        sink = nil
        activeKey = nil
        startedAt = nil
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        Self.deactivateSession()
        guard let url else { return nil }
        guard Self.fileHasAudio(url) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return Recording(key: active, filePath: url.path, durationMs: duration)
    }

    /// A call ended, or another in-app sound changed the audio setup: carry on
    /// recording. If the microphone can't be got back, keep what was recorded.
    private func observe(_ engine: AVAudioEngine) {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw == AVAudioSession.InterruptionType.ended.rawValue else { return }
            MainActor.assumeIsolated { self?.resume() }
        })
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.activeKey != nil else { return }
                self.endedRecording = self.finish()
            }
        })
    }

    private func resume() {
        guard let engine, let sink, activeKey != nil, !engine.isRunning else { return }
        // During a call the call keeps the microphone; try again when it ends.
        guard !Self.isCallInProgress else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard sink.accepts(format), Self.activateSession() else {
            // The microphone changed in a way the file can't take: keep the part so far.
            endedRecording = finish()
            return
        }
        input.removeTap(onBus: 0)
        VisitAudioSink.install(on: input, format: format, sink: sink)
        engine.prepare()
        if (try? engine.start()) == nil {
            endedRecording = finish()
        }
    }

    @discardableResult
    static func activateSession() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
            try session.setActive(true)
            return true
        } catch {
            return false
        }
    }

    /// Never switch the app's audio off while a call (or the other recorder) uses it.
    static func deactivateSession() {
        guard !isCallInProgress else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private static func directory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("VisitAudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated static func fileHasAudio(_ url: URL) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        return size > 0
    }
}

/// Receives the microphone buffers on the audio thread: writes them to the
/// AAC file and, when there is a live session, sends 16 kHz PCM16 to Airix.
/// Kept off the main actor: the tap runs on a real-time audio thread; the
/// file is guarded by a lock because [close] runs on the main thread.
nonisolated final class VisitAudioSink: @unchecked Sendable {
    let fileURL: URL?
    private let lock = NSLock()
    private var file: AVAudioFile?
    private let fileSampleRate: Double
    private let fileChannels: AVAudioChannelCount
    private let live: AirixLiveSocket?
    private let converter: AVAudioConverter?
    private let pcmFormat: AVAudioFormat?

    /// [fileURL] nil: live text only (the Not Booking "Record").
    init?(fileURL: URL?, inputFormat: AVAudioFormat, live: AirixLiveSocket?) {
        self.fileURL = fileURL
        self.live = live
        fileSampleRate = inputFormat.sampleRate
        fileChannels = inputFormat.channelCount
        if let fileURL {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: inputFormat.sampleRate,
                AVNumberOfChannelsKey: inputFormat.channelCount,
                AVEncoderBitRateKey: 32_000,
            ]
            guard let file = try? AVAudioFile(
                forWriting: fileURL,
                settings: settings,
                commonFormat: inputFormat.commonFormat,
                interleaved: inputFormat.isInterleaved
            ) else { return nil }
            self.file = file
        }
        if live != nil,
           let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
           let converter = AVAudioConverter(from: inputFormat, to: pcm) {
            pcmFormat = pcm
            self.converter = converter
        } else {
            pcmFormat = nil
            converter = nil
        }
        if fileURL == nil && converter == nil { return nil }
    }

    static func install(on node: AVAudioInputNode, format: AVAudioFormat, sink: VisitAudioSink) {
        node.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            sink.process(buffer)
        }
    }

    /// The microphone format still matches the file (after a route change).
    func accepts(_ format: AVAudioFormat) -> Bool {
        format.sampleRate == fileSampleRate && format.channelCount == fileChannels
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        if let file { try? file.write(from: buffer) }
        lock.unlock()
        guard let live, let converter, let pcmFormat,
              let data = Self.pcm16(buffer, converter: converter, format: pcmFormat) else { return }
        live.sendPCM(data)
    }

    /// Finishes the file (and the live session); returns the file URL.
    @discardableResult
    func close() -> URL? {
        lock.lock()
        file?.close()
        file = nil
        lock.unlock()
        live?.end()
        return fileURL
    }

    private static func pcm16(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, format: AVAudioFormat) -> Data? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let channel = out.int16ChannelData else { return nil }
        return Data(bytes: channel[0], count: Int(out.frameLength) * MemoryLayout<Int16>.size)
    }
}
