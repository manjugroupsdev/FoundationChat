import AVFoundation
import Foundation

/// The Not Booking remarks "Record" (Android `LiveDictation`, MMS-279): the
/// microphone goes to a short Airix live session and the text comes back as
/// the staff talks, in Tamil, Tanglish or English (Airix writes it in English
/// letters). Nothing is saved to a file. [onText] gets the whole text so far;
/// [onFinished] runs once with an error message or nil.
final class LiveDictationSession {
    private var engine: AVAudioEngine?
    private var sink: VisitAudioSink?
    private var socket: AirixLiveSocket?

    var isActive: Bool { engine != nil }

    /// False (and [onFinished] with the reason) when the microphone can't start.
    @discardableResult
    func start(
        url: URL,
        onText: @escaping @MainActor @Sendable (String) -> Void,
        onFinished: @escaping @MainActor @Sendable (String?) -> Void
    ) -> Bool {
        stopEngine()
        let socket = AirixLiveSocket(
            url: url,
            onText: { text in Task { @MainActor in onText(text) } },
            onFinished: { error in Task { @MainActor in onFinished(error) } }
        )
        // Never take the microphone from a call, or from a running recording.
        guard !VisitAudioRecorder.isCallInProgress, !VisitAudioRecorder.shared.isRecording(),
              VisitAudioRecorder.activateSession() else {
            socket.cancel()
            onFinished("The microphone is busy. Close other recordings and try again.")
            return false
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let sink = VisitAudioSink(fileURL: nil, inputFormat: format, live: socket) else {
            socket.cancel()
            onFinished("The microphone is busy. Close other recordings and try again.")
            return false
        }
        VisitAudioSink.install(on: input, format: format, sink: sink)
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            socket.cancel()
            onFinished("The microphone is busy. Close other recordings and try again.")
            return false
        }
        self.engine = engine
        self.sink = sink
        self.socket = socket
        return true
    }

    /// Stop talking: the last words are written, then the session closes.
    func stop() {
        stopEngine()
        sink?.close()
        sink = nil
        socket = nil
    }

    /// Screen closed: stop everything now.
    func cancel() {
        stopEngine()
        socket?.cancel()
        sink = nil
        socket = nil
    }

    private func stopEngine() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        if !VisitAudioRecorder.shared.isRecording() {
            VisitAudioRecorder.deactivateSession()
        }
    }
}
