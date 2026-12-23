import AVFoundation
import Combine
import LiveKit
import SwiftUI

/// What to join: one chat (DM/group conversation or channel) and audio vs video.
struct ChatCallRequest: Identifiable, Equatable {
  let id = UUID()
  let channelId: String?
  let conversationId: String?
  let title: String
  let audioOnly: Bool
}

/// Body text of the "call started" message. Same as web and Android, so the
/// chat list preview reads the same everywhere.
enum ChatCallMessageText {
  static let video = "📹 Video call started"
  static let audio = "📞 Audio call started"
}

/// Only one call at a time across the app.
@MainActor
enum ChatCallState {
  static var isInCall = false
}

/// Chat audio / video call. Joins the same AIRIX (LiveKit) room as the web and
/// Android chat with a short-lived ticket from `POST /api/chat/calls/token`.
@MainActor
final class ChatCallModel: ObservableObject {
  enum Phase: Equatable {
    case connecting
    case connected
    case failed(String)
    case ended
  }

  let request: ChatCallRequest
  let room = Room()
  @Published private(set) var phase: Phase = .connecting
  @Published private(set) var revision = 0
  @Published private(set) var speakerOn: Bool
  @Published private(set) var connectedAt: Date?
  private var delegateProxy: Proxy?
  private var leaving = false

  init(request: ChatCallRequest) {
    self.request = request
    speakerOn = !request.audioOnly
  }

  func start(sessionToken: String?) async {
    guard let sessionToken else {
      phase = .failed("Please sign in again to join the call.")
      return
    }
    let micAllowed = await AVAudioApplication.requestRecordPermission()
    guard micAllowed else {
      phase = .failed("Allow microphone access in Settings to join calls.")
      return
    }
    var cameraAllowed = false
    if !request.audioOnly {
      cameraAllowed = await AVCaptureDevice.requestAccess(for: .video)
    }

    let ticket: ChatAPIService.ChatCallTicket
    do {
      ticket = try await ChatAPIService.fetchCallTicket(
        token: sessionToken,
        channelId: request.channelId,
        conversationId: request.conversationId,
        audioOnly: request.audioOnly
      )
    } catch {
      phase = .failed(error.localizedDescription.isEmpty ? "Could not start the call. Try again." : error.localizedDescription)
      return
    }
    guard !leaving else { return }

    let proxy = Proxy(model: self)
    delegateProxy = proxy
    room.add(delegate: proxy)
    AudioManager.shared.isSpeakerOutputPreferred = speakerOn
    do {
      try await room.connect(url: ticket.livekitUrl, token: ticket.token)
    } catch {
      phase = .failed("Could not join the call. Try again.")
      return
    }
    guard !leaving else {
      await room.disconnect()
      return
    }
    phase = .connected
    connectedAt = Date()
    _ = try? await room.localParticipant.setMicrophone(enabled: true)
    if !request.audioOnly, cameraAllowed {
      _ = try? await room.localParticipant.setCamera(enabled: true)
    }
    bump()
  }

  func leave() async {
    leaving = true
    phase = .ended
    await room.disconnect()
  }

  func toggleMic() async {
    let on = room.localParticipant.isMicrophoneEnabled()
    _ = try? await room.localParticipant.setMicrophone(enabled: !on)
    bump()
  }

  func toggleCamera() async {
    let on = room.localParticipant.isCameraEnabled()
    if !on, AVCaptureDevice.authorizationStatus(for: .video) != .authorized {
      guard await AVCaptureDevice.requestAccess(for: .video) else { return }
    }
    _ = try? await room.localParticipant.setCamera(enabled: !on)
    bump()
  }

  func flipCamera() async {
    guard let track = room.localParticipant.firstCameraVideoTrack as? LocalVideoTrack,
      let capturer = track.capturer as? CameraCapturer
    else { return }
    _ = try? await capturer.switchCameraPosition()
  }

  func toggleSpeaker() {
    speakerOn.toggle()
    AudioManager.shared.isSpeakerOutputPreferred = speakerOn
  }

  /// Remote people; on audio calls "You" is shown in the grid too.
  var gridParticipants: [Participant] {
    let remotes: [Participant] = room.remoteParticipants.values
      .sorted { ($0.name ?? "") < ($1.name ?? "") }
    return request.audioOnly ? [room.localParticipant] + remotes : remotes
  }

  var remoteCount: Int { room.remoteParticipants.count }

  fileprivate func bump() { revision &+= 1 }

  fileprivate func roomDisconnected() {
    guard !leaving else { return }
    phase = .ended
  }

  /// RoomDelegate callbacks arrive off the main actor; hop back before touching UI state.
  private final class Proxy: RoomDelegate, @unchecked Sendable {
    weak var model: ChatCallModel?
    init(model: ChatCallModel) { self.model = model }

    private func refresh() {
      Task { @MainActor [weak model] in model?.bump() }
    }

    nonisolated func room(_ room: Room, participantDidConnect participant: RemoteParticipant) { refresh() }
    nonisolated func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) { refresh() }
    nonisolated func room(_ room: Room, didUpdateSpeakingParticipants participants: [Participant]) { refresh() }
    nonisolated func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) { refresh() }
    nonisolated func room(_ room: Room, participant: RemoteParticipant, didUnsubscribeTrack publication: RemoteTrackPublication) { refresh() }
    nonisolated func room(_ room: Room, participant: Participant, trackPublication: TrackPublication, didUpdateIsMuted isMuted: Bool) { refresh() }
    nonisolated func room(_ room: Room, participant: LocalParticipant, didPublishTrack publication: LocalTrackPublication) { refresh() }
    nonisolated func room(_ room: Room, didUpdateConnectionState connectionState: ConnectionState, from oldConnectionState: ConnectionState) { refresh() }
    nonisolated func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
      Task { @MainActor [weak model] in model?.roomDisconnected() }
    }
  }
}

extension Participant {
  /// Fixed id for a call tile. LiveKit's `Participant` hashes its whole live
  /// state (mic, speaking, tracks), so it changes mid-call and must never be a
  /// SwiftUI `ForEach` id: that crashed the app as soon as a mic turned on.
  var callTileID: ObjectIdentifier { ObjectIdentifier(self) }
}

struct ChatCallView: View {
  @Environment(AuthStore.self) private var authStore
  @Environment(\.dismiss) private var dismiss
  @StateObject private var model: ChatCallModel
  @State private var confirmLeave = false

  init(request: ChatCallRequest) {
    _model = StateObject(wrappedValue: ChatCallModel(request: request))
  }

  var body: some View {
    ZStack {
      LinearGradient(
        colors: [Color(red: 0.04, green: 0.29, blue: 0.66), Color(red: 0.04, green: 0.15, blue: 0.31), Color(red: 0.03, green: 0.05, blue: 0.10)],
        startPoint: .top, endPoint: .bottom
      )
      .ignoresSafeArea()

      VStack(spacing: 0) {
        header
        stage
        controls
      }
    }
    .preferredColorScheme(.dark)
    .task {
      ChatCallState.isInCall = true
      UIApplication.shared.isIdleTimerDisabled = true
      await model.start(sessionToken: authStore.currentSession?.token)
    }
    .onDisappear {
      ChatCallState.isInCall = false
      UIApplication.shared.isIdleTimerDisabled = false
      Task { await model.leave() }
    }
    .onChange(of: model.phase) { _, phase in
      if phase == .ended { dismiss() }
    }
    .confirmationDialog("Leave the call?", isPresented: $confirmLeave, titleVisibility: .visible) {
      Button("Leave", role: .destructive) { leave() }
      Button("Stay", role: .cancel) {}
    }
  }

  // MARK: - Pieces

  private var header: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("\(model.request.audioOnly ? "Audio call" : "Video call") · \(model.request.title)")
        .font(.system(size: 20, weight: .semibold))
        .foregroundStyle(.white)
        .lineLimit(1)
      HStack(spacing: 8) {
        Text(statusText)
        if let start = model.connectedAt {
          Text(start, style: .timer)
        }
      }
      .font(.system(size: 13))
      .foregroundStyle(.white.opacity(0.7))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 20)
    .padding(.top, 12)
    .padding(.bottom, 12)
  }

  private var statusText: String {
    switch model.phase {
    case .connecting: return "Connecting…"
    case .failed(let message): return message
    case .ended: return "Call ended"
    case .connected:
      return model.remoteCount == 0 ? "Waiting for others…" : "\(model.remoteCount + 1) in call"
    }
  }

  @ViewBuilder
  private var stage: some View {
    let _ = model.revision
    ZStack(alignment: .bottomTrailing) {
      if case .failed(let message) = model.phase {
        VStack(spacing: 16) {
          Text(message)
            .multilineTextAlignment(.center)
            .foregroundStyle(.white.opacity(0.85))
          Button("Close") { dismiss() }
            .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        let people = model.gridParticipants
        if people.isEmpty {
          Text(model.phase == .connected ? "Waiting for others to join…" : "")
            .foregroundStyle(.white.opacity(0.7))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          grid(people)
        }

        if !model.request.audioOnly {
          localPreview
            .padding(12)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(.horizontal, 12)
  }

  private func grid(_ people: [Participant]) -> some View {
    let columns = people.count <= 2 ? 1 : 2
    let rows = stride(from: 0, to: people.count, by: columns).map { Array(people[$0..<min($0 + columns, people.count)]) }
    return VStack(spacing: 8) {
      ForEach(rows.indices, id: \.self) { index in
        HStack(spacing: 8) {
          ForEach(rows[index], id: \.callTileID) { person in
            tile(person)
          }
        }
      }
    }
  }

  private func tile(_ person: Participant) -> some View {
    let isLocal = person is LocalParticipant
    let name = isLocal ? "You" : (person.name?.isEmpty == false ? person.name! : person.identity?.stringValue ?? "Guest")
    let track = model.request.audioOnly ? nil : person.firstCameraVideoTrack
    return ZStack(alignment: .bottomLeading) {
      RoundedRectangle(cornerRadius: 16)
        .fill(Color.white.opacity(0.12))
      if let track {
        SwiftUIVideoView(track, layoutMode: .fill)
          .clipShape(RoundedRectangle(cornerRadius: 16))
      } else {
        Text(initials(name))
          .font(.system(size: 26, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: 84, height: 84)
          .background(Circle().fill(Color.white.opacity(0.2)))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      Text(person.isMicrophoneEnabled() ? name : "\(name)  🔇")
        .font(.system(size: 13))
        .foregroundStyle(.white)
        .shadow(radius: 2)
        .padding(10)
    }
    .overlay(
      RoundedRectangle(cornerRadius: 16)
        .stroke(person.isSpeaking ? Color.green : .clear, lineWidth: 3)
    )
  }

  @ViewBuilder
  private var localPreview: some View {
    let local = model.room.localParticipant
    ZStack {
      RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.4))
      if let track = local.firstCameraVideoTrack {
        SwiftUIVideoView(track, layoutMode: .fill, mirrorMode: .mirror)
          .clipShape(RoundedRectangle(cornerRadius: 12))
      } else {
        Text("Camera off")
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.7))
      }
    }
    .frame(width: 108, height: 152)
    .shadow(radius: 4)
  }

  private var controls: some View {
    let _ = model.revision
    let connected = model.phase == .connected
    let local = model.room.localParticipant
    let micOn = local.isMicrophoneEnabled()
    let cameraOn = local.isCameraEnabled()
    return HStack(alignment: .top) {
      control(micOn ? "Mute" : "Unmute", icon: micOn ? "mic.fill" : "mic.slash.fill", on: !micOn, enabled: connected) {
        Task { await model.toggleMic() }
      }
      if !model.request.audioOnly {
        control(cameraOn ? "Camera off" : "Camera on", icon: cameraOn ? "video.fill" : "video.slash.fill", on: !cameraOn, enabled: connected) {
          Task { await model.toggleCamera() }
        }
        control("Flip", icon: "arrow.triangle.2.circlepath.camera", on: false, enabled: connected && cameraOn) {
          Task { await model.flipCamera() }
        }
      }
      control(model.speakerOn ? "Speaker on" : "Speaker", icon: "speaker.wave.2.fill", on: model.speakerOn, enabled: true) {
        model.toggleSpeaker()
      }
      VStack(spacing: 8) {
        Button {
          if connected { confirmLeave = true } else { leave() }
        } label: {
          Image(systemName: "phone.down.fill")
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 64, height: 64)
            .background(Circle().fill(Color(red: 0.90, green: 0.28, blue: 0.30)))
        }
        .accessibilityLabel("Leave call")
        Text("Leave").font(.caption).foregroundStyle(.white.opacity(0.7))
      }
      .frame(maxWidth: .infinity)
    }
    .padding(.top, 20)
    .padding(.bottom, 16)
    .background(Color.black.opacity(0.25))
  }

  private func control(_ label: String, icon: String, on: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
    VStack(spacing: 8) {
      Button(action: action) {
        Image(systemName: icon)
          .font(.system(size: 22, weight: .semibold))
          .foregroundStyle(on ? Color(red: 0.04, green: 0.08, blue: 0.14) : .white)
          .frame(width: 64, height: 64)
          .background(Circle().fill(on ? Color.white : Color.white.opacity(0.15)))
      }
      .disabled(!enabled)
      .opacity(enabled ? 1 : 0.4)
      .accessibilityLabel(label)
      Text(label).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
    }
    .frame(maxWidth: .infinity)
  }

  private func leave() {
    Task {
      await model.leave()
      dismiss()
    }
  }

  private func initials(_ name: String) -> String {
    let parts = name.split(separator: " ").prefix(2)
    let value = parts.compactMap { $0.first.map { String($0).uppercased() } }.joined()
    return value.isEmpty ? "?" : value
  }
}

/// "X started an audio/video call" card with a Join button.
struct ChatCallMessageCard: View {
  let isAudio: Bool
  let starter: String
  let time: Date
  let isMine: Bool
  let onJoin: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: isAudio ? "phone.fill" : "video.fill")
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(Color(red: 0, green: 0.31, blue: 0.92))
        .frame(width: 40, height: 40)
        .background(Circle().fill(Color(red: 0.92, green: 0.95, blue: 1)))
      VStack(alignment: .leading, spacing: 2) {
        Text("\(starter) started \(isAudio ? "an audio call" : "a video call")")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(Color.appPrimaryText)
          .lineLimit(2)
        Text(time.formatted(date: .omitted, time: .shortened))
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      Button("Join", action: onJoin)
        .font(.system(size: 13, weight: .semibold))
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
    }
    .padding(12)
    .frame(maxWidth: 320)
    .background(RoundedRectangle(cornerRadius: 14).fill(Color.appElevatedSurface))
    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.appSeparator, lineWidth: 1))
    .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
    .padding(.horizontal, 12)
  }
}
