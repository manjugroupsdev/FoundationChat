import Combine
import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ChannelsTabView: View {
  private enum ChannelFilter: String, CaseIterable, Identifiable {
    case all
    case created
    case manageable

    var id: String { rawValue }

    var title: String {
      switch self {
      case .all:
        return "All"
      case .created:
        return "Created"
      case .manageable:
        return "Manage"
      }
    }
  }

  @Environment(AuthStore.self) private var authStore

  let openChannelID: String?
  let onOpenChannelHandled: () -> Void

  @State private var channels: [ChannelSummary] = []
  @State private var navigationPath: [String] = []
  @State private var searchText = ""
  @State private var selectedFilter: ChannelFilter = .all
  @State private var isLoading = false
  @State private var errorMessage: String?
  @State private var isCreateSheetPresented = false

  private var visibleChannels: [ChannelSummary] {
    let sorted = channels.sorted { $0.lastMessageAt > $1.lastMessageAt }

    switch selectedFilter {
    case .all:
      return sorted
    case .created:
      guard let currentUser = authStore.viewer?.subject else { return [] }
      return sorted.filter { $0.createdByStackUserId == currentUser }
    case .manageable:
      return sorted.filter(\.canManage)
    }
  }

  var body: some View {
    NavigationStack(path: $navigationPath) {
      VStack(spacing: 10) {
        filtersBar
          .padding(.horizontal, 16)
          .padding(.top, 8)

        if isLoading, channels.isEmpty {
          ProgressView("Loading channels...")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
          ContentUnavailableView(
            "Could Not Load Channels",
            systemImage: "exclamationmark.triangle",
            description: Text(errorMessage)
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleChannels.isEmpty {
          ContentUnavailableView(
            "No channels yet",
            systemImage: "person.3"
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          List(visibleChannels) { channel in
            NavigationLink(value: channel.id) {
              VStack(alignment: .leading, spacing: 3) {
                Text(channel.name)
                  .font(.body.weight(.semibold))

                if let description = channel.description, !description.isEmpty {
                  Text(channel.lastMessageContent ?? description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                } else if let lastMessageContent = channel.lastMessageContent,
                  !lastMessageContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                  Text(lastMessageContent)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                } else {
                  Text("No messages yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
              }
              .padding(.vertical, 4)
            }
          }
          .listStyle(.plain)
        }
      }
      .navigationDestination(for: String.self) { channelID in
        ChannelChatView(channel: channelSummary(for: channelID))
      }
      .navigationTitle("Channels")
      .navigationBarTitleDisplayMode(.inline)
      .searchable(
        text: $searchText,
        placement: .navigationBarDrawer(displayMode: .always),
        prompt: "Search channels"
      )
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
      .toolbar {
        if authStore.isAdmin {
          ToolbarItem(placement: .navigationBarTrailing) {
            Button {
              isCreateSheetPresented = true
            } label: {
              Image(systemName: "plus")
            }
          }
        }
      }
      .sheet(isPresented: $isCreateSheetPresented) {
        CreateChannelSheet {
          await loadChannels()
        }
        .appFormActivity()
      }
      .task(id: "\(searchText)-\(selectedFilter.rawValue)") {
        await loadChannels()
      }
      .task(id: openChannelID) {
        guard let openChannelID else { return }
        await openChannelFromPush(channelID: openChannelID)
        onOpenChannelHandled()
      }
    }
  }

  private var filtersBar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(ChannelFilter.allCases) { filter in
          Button {
            selectedFilter = filter
          } label: {
            Text(filter.title)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(selectedFilter == filter ? .white : .primary)
              .padding(.horizontal, 12)
              .padding(.vertical, 8)
              .background(
                selectedFilter == filter
                  ? Color.blue
                  : Color(.systemGray5),
                in: Capsule()
              )
          }
          .buttonStyle(.plain)
        }
      }
    }
  }

  @MainActor
  private func loadChannels() async {
    isLoading = true
    errorMessage = nil

    do {
      channels = try await authStore.fetchChannels(search: searchText)
    } catch {
      channels = []
      errorMessage = error.localizedDescription
    }

    isLoading = false
  }

  private func channelSummary(for channelID: String) -> ChannelSummary {
    if let existing = channels.first(where: { $0.id == channelID }) {
      return existing
    }
    return ChannelSummary(
      _id: channelID,
      name: "Channel",
      slug: nil,
      description: nil,
      type: "public",
      createdBy: nil,
      isArchived: false,
      memberCount: 0,
      role: "member",
      muted: false,
      unreadCount: 0
    )
  }

  @MainActor
  private func openChannelFromPush(channelID: String) async {
    selectedFilter = .all
    if channels.first(where: { $0.id == channelID }) == nil {
      await loadChannels()
    }
    navigationPath = [channelID]
  }
}

struct ChannelChatView: View {
  @Environment(AuthStore.self) private var authStore
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @State private var isVisible = false
  let channel: ChannelSummary

  @State private var newMessage = ""
  @State private var messages: [ChannelChatMessage] = []
  @State private var errorMessage: String?
  @State private var isInviteSheetPresented = false
  @State private var isGroupInfoPresented = false
  @State private var activeCall: ChatCallRequest?
  @State private var isStartingCall = false
  @State private var isSendingMessage = false
  @State private var isJoiningChannel = false
  @State private var hasJoinedPublicChannel = false
  @State private var isEmojiPanelVisible = false
  @State private var pendingVoicePreviewURL: URL?
  @State private var pendingVoicePreviewDuration: TimeInterval?
  @State private var isAttachmentOptionsPresented = false
  @State private var isPhotoPickerPresented = false
  @State private var selectedPhotoItem: PhotosPickerItem?
  @State private var isCameraPresented = false
  @State private var capturedCameraImage: UIImage?
  @State private var isFileImporterPresented = false
  @State private var isLocationSheetPresented = false
  @State private var voiceRecorder: AVAudioRecorder?
  @State private var voiceRecordingURL: URL?
  @State private var isVoiceRecording = false
  @State private var voiceRecordingElapsed: TimeInterval = 0
  @State private var voiceRecordingTimerTask: Task<Void, Never>?
  @State private var voiceTypingTask: Task<Void, Never>?
  @State private var lastTypingSignalAt: Date?
  @State private var mentionUsers: [DirectoryUser] = []
  @State private var mentionSearchTask: Task<Void, Never>?
  @State private var messagesSubscription: AnyCancellable?
  @State private var pollingTask: Task<Void, Never>?
  @State private var lastPollTimestamp: Double = 0
  @FocusState private var isInputFocused: Bool

  private var shouldRefreshChannel: Bool {
    ScreenReadRefreshPolicy.canRefresh(
      isSelected: true, isVisible: isVisible, isForeground: scenePhase == .active
    )
  }

  private var needsJoin: Bool {
    channel.type?.lowercased() == "public"
      && (channel.role?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
      && !hasJoinedPublicChannel
  }

  private var channelDisplayTitle: String {
    channel.type?.lowercased() == "public" ? "#\(channel.name)" : channel.name
  }

  var body: some View {
    let currentUserStackUserId = authStore.viewer?.subject

    ZStack {
      ChatWallpaper()
        .ignoresSafeArea()

      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 8) {
            if messages.isEmpty {
              ContentUnavailableView(
                "No messages yet",
                systemImage: "message",
                description: Text("Start the conversation in \(channelDisplayTitle).")
              )
              .padding(.top, 40)
            } else {
              ForEach(messages) { message in
                if let callKind = message.callKind {
                  // "Call started" (web / Android / iOS) → Join card, not a bubble.
                  ChatCallMessageCard(
                    isAudio: callKind == "audio",
                    starter: message.senderStackUserId == currentUserStackUserId ? "You" : (message.senderName ?? "Someone"),
                    time: message.createdDate,
                    isMine: message.senderStackUserId == currentUserStackUserId,
                    onJoin: { openCall(audioOnly: callKind == "audio") }
                  )
                  .id(message.id)
                } else {
                  ChannelMessageRow(
                    message: message,
                    isMine: message.senderStackUserId == currentUserStackUserId
                  )
                  .id(message.id)
                }
              }
            }
          }
          .padding(.horizontal, 12)
          .padding(.top, 12)
          .padding(.bottom, 56)
        }
        .scrollContentBackground(.hidden)
        .onChange(of: messages.map(\.id)) { _, messageIDs in
          guard let lastID = messageIDs.last else { return }
          withAnimation(.snappy) {
            proxy.scrollTo(lastID, anchor: .bottom)
          }
        }
      }
    }
    .navigationTitle(channelDisplayTitle)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItemGroup(placement: .navigationBarTrailing) {
        if authStore.isAdmin {
          Button {
            isInviteSheetPresented = true
          } label: {
            Image(systemName: "plus")
          }
        }

        if !needsJoin {
          Button {
            Task { await startCall(audioOnly: true) }
          } label: {
            Image(systemName: "phone")
          }
          .accessibilityLabel("Audio call")
          .disabled(isStartingCall)

          Button {
            Task { await startCall(audioOnly: false) }
          } label: {
            Image(systemName: "video")
          }
          .accessibilityLabel("Video call")
          .disabled(isStartingCall)
        }

        Button {
          isGroupInfoPresented = true
        } label: {
          Image(systemName: "info.circle")
        }
      }
    }
    .fullScreenCover(item: $activeCall) { request in
      ChatCallView(request: request)
        .environment(authStore)
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      VStack(spacing: 0) {
        if needsJoin {
          joinChannelBar
        } else {
          if let mentionQuery = activeMentionQuery {
            MentionSuggestionsView(users: mentionSuggestions(for: mentionQuery), onSelect: insertMention)
          }

          ConversationDetailInputView(
            newMessage: $newMessage,
            isGenerating: $isSendingMessage,
            pendingVoicePreviewURL: $pendingVoicePreviewURL,
            isInputFocused: $isInputFocused,
            isVoiceRecording: isVoiceRecording,
            voiceRecordingElapsed: voiceRecordingElapsed,
            isEmojiPanelVisible: $isEmojiPanelVisible,
            onAddAttachment: {
              guard !isSendingMessage else { return }
              isInputFocused = false
              isEmojiPanelVisible = false
              isAttachmentOptionsPresented = true
            },
            onVoiceTap: {
              Task {
                await startVoiceRecording()
              }
            },
            onVoiceRelease: {
              Task {
                await finishVoiceRecordingForPreview()
              }
            },
            onCancelVoiceRecording: {
              cancelVoiceRecording()
            },
            onSendVoicePreview: {
              await sendVoicePreview()
            },
            onDiscardVoicePreview: {
              discardVoicePreview()
            },
            pendingVoicePreviewDuration: pendingVoicePreviewDuration,
            onSend: {
              await sendMessage()
            }
          )
        }
      }
    }
    .overlay(alignment: .top) {
      if let errorMessage {
        Text(errorMessage)
          .font(.footnote)
          .foregroundStyle(.red)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(.ultraThinMaterial, in: Capsule())
          .padding(.top, 6)
      }
    }
    .sheet(isPresented: $isInviteSheetPresented) {
      InviteMemberSheet(channelID: channel.id) {
        startMessagesSubscription()
      }
    }
    .sheet(isPresented: $isGroupInfoPresented) {
      NavigationStack {
        ConversationInfoView(
          source: .channel(id: channel.id, summary: channel),
          initialDisplayName: channelDisplayTitle,
          onChannelExited: {
            isGroupInfoPresented = false
            dismiss()
          }
        )
      }
    }
    .sheet(isPresented: $isAttachmentOptionsPresented) {
      ChannelAttachmentOptionsSheet(
        onPhotos: {
          isAttachmentOptionsPresented = false
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            isPhotoPickerPresented = true
          }
        },
        onCamera: {
          isAttachmentOptionsPresented = false
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            isCameraPresented = true
          }
        },
        onLocation: {
          isAttachmentOptionsPresented = false
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            isLocationSheetPresented = true
          }
        },
        onFiles: {
          isAttachmentOptionsPresented = false
          Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            isFileImporterPresented = true
          }
        }
      )
      .presentationDetents([.height(320)])
      .presentationDragIndicator(.hidden)
    }
    .sheet(isPresented: $isLocationSheetPresented) {
      ShareLocationSheet(
        onCancel: {
          isLocationSheetPresented = false
        },
        onShare: { payload in
          isLocationSheetPresented = false
          Task {
            await sendLocation(payload)
          }
        }
      )
      .presentationDetents([.height(360)])
      .presentationDragIndicator(.hidden)
    }
    .sheet(isPresented: $isCameraPresented) {
      ChannelCameraPicker(image: $capturedCameraImage)
        .ignoresSafeArea()
    }
    .photosPicker(
      isPresented: $isPhotoPickerPresented,
      selection: $selectedPhotoItem,
      matching: .any(of: [.images, .videos]),
      preferredItemEncoding: .automatic
    )
    .onChange(of: selectedPhotoItem) { _, newValue in
      guard let newValue else { return }
      Task { await handleSelectedMedia(newValue) }
    }
    .onChange(of: capturedCameraImage) { _, newValue in
      guard let newValue else { return }
      Task { await handleCapturedCameraImage(newValue) }
    }
    .fileImporter(
      isPresented: $isFileImporterPresented,
      allowedContentTypes: [.item],
      allowsMultipleSelection: true
    ) { result in
      Task { await handleImportedFile(result) }
    }
    .onAppear {
      isVisible = true
      isInputFocused = true
    }
    .task(id: shouldRefreshChannel) {
      stopChannelReads()
      guard shouldRefreshChannel else { return }
      startMessagesSubscription()
      startPolling()
    }
    .onChange(of: newMessage) { _, _ in
      scheduleMentionDirectoryLoad()
      sendTypingSignalIfNeeded()
    }
    .onDisappear {
      isVisible = false
      stopChannelReads()
      voiceTypingTask?.cancel()
      voiceTypingTask = nil
      cancelVoiceRecording()
      discardVoicePreview()
    }
    .toolbar(.hidden, for: .tabBar)
  }

  private var joinChannelBar: some View {
    VStack(spacing: 10) {
      Text("Join #\(channel.name) to send messages")
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(.secondary)

      Button {
        Task { await joinChannel() }
      } label: {
        HStack(spacing: 8) {
          if isJoiningChannel {
            ProgressView()
              .tint(.white)
          }
          Text(isJoiningChannel ? "Joining..." : "Join Channel")
            .font(.system(size: 17, weight: .semibold))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .background(Color(red: 0.05, green: 0.38, blue: 0.79), in: Capsule())
      }
      .buttonStyle(.plain)
      .disabled(isJoiningChannel)
    }
    .padding(.horizontal, 18)
    .padding(.top, 12)
    .padding(.bottom, 10)
    .background(.ultraThinMaterial)
  }

  @MainActor
  private func joinChannel() async {
    isJoiningChannel = true
    errorMessage = nil
    defer { isJoiningChannel = false }

    do {
      try await authStore.joinChannel(channelID: channel.id)
      hasJoinedPublicChannel = true
      startMessagesSubscription()
    } catch {
      errorMessage = "Could not join channel: \(error.localizedDescription)"
    }
  }

  @MainActor
  private func startPolling() {
    guard shouldRefreshChannel else { return }
    pollingTask?.cancel()
    pollingTask = Task {
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      while !Task.isCancelled && shouldRefreshChannel {
        do {
          let newMessages = try await authStore.pollMessages(channelId: channel.id, after: lastPollTimestamp)
          guard !Task.isCancelled, shouldRefreshChannel else { return }
          if !newMessages.isEmpty {
            let mapped = newMessages.map(ChannelChatMessage.init)
            for msg in mapped where !messages.contains(where: { $0.id == msg.id }) {
              messages.append(msg)
            }
            messages.sort(by: { $0.createdAt < $1.createdAt })
            if let last = newMessages.last?._creationTime {
              lastPollTimestamp = last
            }
          }
        } catch {
          // Ignore polling errors
        }
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
      }
    }
  }

  @MainActor
  private func startMessagesSubscription() {
    guard shouldRefreshChannel else { return }
    messagesSubscription?.cancel()
    do {
      messagesSubscription = try authStore
        .subscribeChannelMessages(channelID: channel.id)
        .receive(on: DispatchQueue.main)
        .sink(
          receiveCompletion: { completion in
            guard case .failure = completion else { return }
            Task { @MainActor in
              try? await Task.sleep(for: .seconds(1))
              startMessagesSubscription()
            }
          },
          receiveValue: { remoteMessages in
            messages = (remoteMessages ?? []).sorted(by: { $0.createdAt < $1.createdAt })
          }
        )
    } catch {
      messagesSubscription = nil
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(1))
        startMessagesSubscription()
      }
    }
  }

  @MainActor
  private func stopChannelReads() {
    messagesSubscription?.cancel()
    messagesSubscription = nil
    pollingTask?.cancel()
    pollingTask = nil
  }

  @MainActor
  private func sendMessage() async {
    let trimmed = newMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }

    isSendingMessage = true
    errorMessage = nil
    defer { isSendingMessage = false }

    do {
      _ = try await authStore.sendChannelMessage(
        channelID: channel.id,
        content: trimmed,
        mentionedStaffIds: mentionedStaffIds(in: trimmed)
      )
      newMessage = ""
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  @MainActor
  private func sendLocation(_ payload: ChatLocationPayload) async {
    isSendingMessage = true
    errorMessage = nil
    defer { isSendingMessage = false }

    do {
      let sentMessage = try await authStore.sendChannelMessage(
        channelID: channel.id,
        content: payload.encodedBody
      )
      appendOrReplace(sentMessage)
    } catch {
      errorMessage = "Failed to share location: \(error.localizedDescription)"
    }
  }

  @MainActor
  private func handleCapturedCameraImage(_ image: UIImage) async {
    defer { capturedCameraImage = nil }

    guard let jpegData = image.jpegData(compressionQuality: 0.9) else {
      errorMessage = "Failed to process captured photo."
      return
    }

    await sendAttachment(
      data: jpegData,
      fileName: "Camera-\(Int(Date().timeIntervalSince1970)).jpg",
      mimeType: "image/jpeg",
      attachmentType: "image"
    )
  }

  @MainActor
  private func handleSelectedMedia(_ item: PhotosPickerItem) async {
    defer { selectedPhotoItem = nil }

    do {
      guard let mediaData = try await item.loadTransferable(type: Data.self) else { return }
      let contentType = item.supportedContentTypes.first
      let isVideo = contentType?.conforms(to: .movie) == true
      let mimeType = contentType?.preferredMIMEType ?? (isVideo ? "video/mp4" : "image/jpeg")
      let fileExtension = contentType?.preferredFilenameExtension ?? (isVideo ? "mp4" : "jpg")
      let fileNamePrefix = isVideo ? "Video" : "Image"

      await sendAttachment(
        data: mediaData,
        fileName: "\(fileNamePrefix)-\(Int(Date().timeIntervalSince1970)).\(fileExtension)",
        mimeType: mimeType,
        attachmentType: isVideo ? "video" : "image"
      )
    } catch {
      errorMessage = "Failed to load selected media: \(error.localizedDescription)"
    }
  }

  @MainActor
  private func handleImportedFile(_ result: Result<[URL], any Error>) async {
    do {
      let urls = try result.get()
      for fileURL in Array(urls.prefix(5)) {
        let hasAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
          if hasAccess {
            fileURL.stopAccessingSecurityScopedResource()
          }
        }

        let fileData = try Data(contentsOf: fileURL)
        guard fileData.count <= 15 * 1024 * 1024 else {
          errorMessage = "\(fileURL.lastPathComponent) is larger than 15 MB."
          continue
        }

        let mimeType =
          UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType
          ?? "application/octet-stream"
        let attachmentType: String
        if mimeType.hasPrefix("image/") {
          attachmentType = "image"
        } else if mimeType.hasPrefix("video/") {
          attachmentType = "video"
        } else {
          attachmentType = "file"
        }

        await sendAttachment(
          data: fileData,
          fileName: fileURL.lastPathComponent,
          mimeType: mimeType,
          attachmentType: attachmentType
        )
      }
    } catch {
      errorMessage = "Failed to import file: \(error.localizedDescription)"
    }
  }

  @MainActor
  private func sendAttachment(
    data: Data,
    fileName: String,
    mimeType: String,
    attachmentType: String,
    caption: String = ""
  ) async {
    guard !data.isEmpty else { return }

    isSendingMessage = true
    errorMessage = nil
    defer { isSendingMessage = false }

    do {
      let storageId = try await authStore.uploadChatAttachmentData(data, mimeType: mimeType)
      let trimmedCaption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
      let sentMessage = try await authStore.sendChannelMessage(
        channelID: channel.id,
        content: trimmedCaption,
        mentionedStaffIds: trimmedCaption.isEmpty ? nil : mentionedStaffIds(in: trimmedCaption),
        attachments: [[
          "storageId": storageId,
          "fileName": fileName,
          "fileType": mimeType,
          "fileSize": data.count
        ]]
      )
      appendOrReplace(sentMessage)
    } catch {
      errorMessage = "Failed to upload attachment: \(error.localizedDescription)"
    }
  }

  @MainActor
  private func startVoiceRecording() async {
    guard !isVoiceRecording, pendingVoicePreviewURL == nil else { return }

    let granted = await requestMicrophonePermission()
    guard granted else {
      errorMessage = "Microphone permission is required to record voice messages."
      return
    }

    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker])
      try session.setActive(true)

      let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("Channel-Voice-\(Int(Date().timeIntervalSince1970)).m4a")
      let settings: [String: Any] = [
        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
        AVSampleRateKey: 44_100,
        AVNumberOfChannelsKey: 1,
        AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
      ]
      let recorder = try AVAudioRecorder(url: url, settings: settings)
      recorder.prepareToRecord()
      recorder.record()
      voiceRecorder = recorder
      voiceRecordingURL = url
      isVoiceRecording = true
      errorMessage = nil
      startVoiceRecordingTimer()
      startVoiceTypingBroadcast()
      isInputFocused = false
    } catch {
      errorMessage = "Failed to start voice recording: \(error.localizedDescription)"
    }
  }

  @MainActor
  private func finishVoiceRecordingForPreview() async {
    guard isVoiceRecording, let url = voiceRecordingURL else { return }
    voiceRecorder?.stop()
    voiceRecorder = nil
    voiceRecordingURL = nil
    isVoiceRecording = false
    stopVoiceRecordingTimer()
    stopVoiceTypingBroadcast()
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      let fileSize = attributes[.size] as? NSNumber
      guard fileSize?.intValue ?? 0 > 0 else {
        try? FileManager.default.removeItem(at: url)
        return
      }
      pendingVoicePreviewDuration = await audioDuration(for: url)
      pendingVoicePreviewURL = url
    } catch {
      try? FileManager.default.removeItem(at: url)
    }
  }

  @MainActor
  private func sendVoicePreview() async {
    guard let url = pendingVoicePreviewURL else { return }
    pendingVoicePreviewURL = nil
    pendingVoicePreviewDuration = nil

    do {
      let data = try Data(contentsOf: url)
      await sendAttachment(
        data: data,
        fileName: url.lastPathComponent,
        mimeType: "audio/m4a",
        attachmentType: "audio"
      )
      try? FileManager.default.removeItem(at: url)
    } catch {
      errorMessage = "Failed to send voice message: \(error.localizedDescription)"
    }
  }

  @MainActor
  private func discardVoicePreview() {
    let url = pendingVoicePreviewURL
    pendingVoicePreviewURL = nil
    pendingVoicePreviewDuration = nil
    if let url {
      try? FileManager.default.removeItem(at: url)
    }
  }

  @MainActor
  private func cancelVoiceRecording() {
    voiceRecorder?.stop()
    voiceRecorder = nil
    let url = voiceRecordingURL
    voiceRecordingURL = nil
    isVoiceRecording = false
    stopVoiceRecordingTimer()
    stopVoiceTypingBroadcast()
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    if let url {
      try? FileManager.default.removeItem(at: url)
    }
  }

  private func requestMicrophonePermission() async -> Bool {
    await withCheckedContinuation { continuation in
      AVAudioApplication.requestRecordPermission { granted in
        continuation.resume(returning: granted)
      }
    }
  }

  @MainActor
  private func startVoiceRecordingTimer() {
    voiceRecordingTimerTask?.cancel()
    voiceRecordingElapsed = 0
    let startDate = Date()
    voiceRecordingTimerTask = Task { @MainActor in
      while !Task.isCancelled {
        voiceRecordingElapsed = Date().timeIntervalSince(startDate)
        try? await Task.sleep(for: .milliseconds(200))
      }
    }
  }

  @MainActor
  private func stopVoiceRecordingTimer() {
    voiceRecordingTimerTask?.cancel()
    voiceRecordingTimerTask = nil
    voiceRecordingElapsed = 0
  }

  @MainActor
  private func startVoiceTypingBroadcast() {
    voiceTypingTask?.cancel()
    voiceTypingTask = Task { @MainActor in
      while !Task.isCancelled {
        do {
          try await authStore.setTypingIndicator(channelId: channel.id)
        } catch {
          // Typing status is best-effort while recording.
        }
        try? await Task.sleep(for: .seconds(3))
      }
    }
  }

  @MainActor
  private func stopVoiceTypingBroadcast() {
    voiceTypingTask?.cancel()
    voiceTypingTask = nil
  }

  private func audioDuration(for url: URL) async -> TimeInterval? {
    let asset = AVURLAsset(url: url)
    guard let duration = try? await asset.load(.duration) else { return nil }
    let seconds = CMTimeGetSeconds(duration)
    guard seconds.isFinite, seconds > 0 else { return nil }
    return seconds
  }

  private func sendTypingSignalIfNeeded() {
    guard isInputFocused else { return }
    guard !newMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    let now = Date()
    if let lastTypingSignalAt, now.timeIntervalSince(lastTypingSignalAt) < 2 {
      return
    }
    lastTypingSignalAt = now

    Task {
      try? await authStore.setTypingIndicator(channelId: channel.id)
    }
  }

  @MainActor
  private func appendOrReplace(_ message: ChannelChatMessage) {
    if let index = messages.firstIndex(where: { $0.id == message.id }) {
      messages[index] = message
    } else {
      messages.append(message)
    }
    messages.sort(by: { $0.createdAt < $1.createdAt })
  }

  private var activeMentionQuery: String? {
    guard let lastToken = newMessage.split(separator: " ", omittingEmptySubsequences: false).last,
      lastToken.hasPrefix("@")
    else { return nil }
    return String(lastToken.dropFirst())
  }

  private func mentionSuggestions(for query: String) -> [DirectoryUser] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let candidates = mentionUsers.filter { user in
      guard !trimmed.isEmpty else { return true }
      return user.displayName.lowercased().contains(trimmed)
        || (user.email?.lowercased().contains(trimmed) == true)
    }
    return Array(candidates.prefix(6))
  }

  @MainActor
  private func scheduleMentionDirectoryLoad() {
    guard activeMentionQuery != nil, mentionUsers.isEmpty else { return }
    mentionSearchTask?.cancel()
    mentionSearchTask = Task {
      do {
        let users = try await authStore.fetchDirectoryUsers(search: "")
        guard !Task.isCancelled else { return }
        mentionUsers = users
      } catch {
        mentionUsers = []
      }
    }
  }

  private func insertMention(_ user: DirectoryUser) {
    var parts = newMessage.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
    if parts.last?.hasPrefix("@") == true {
      parts.removeLast()
    }
    parts.append("@\(user.displayName)")
    newMessage = parts.joined(separator: " ") + " "
    isEmojiPanelVisible = false
    isInputFocused = true
  }

  private func mentionedStaffIds(in text: String) -> [String] {
    let lowerText = text.lowercased()
    return mentionUsers.compactMap { user in
      lowerText.contains("@\(user.displayName.lowercased())") ? user.stackUserId : nil
    }
  }

  // MARK: - Calls

  /// Posts the "call started" message (Join card for everyone), then opens the call.
  @MainActor
  private func startCall(audioOnly: Bool) async {
    guard !isStartingCall, activeCall == nil, !ChatCallState.isInCall,
      let token = authStore.currentSession?.token
    else { return }
    isStartingCall = true
    defer { isStartingCall = false }
    do {
      _ = try await ChatAPIService.sendMessage(
        token: token,
        channelId: channel.id,
        body: audioOnly ? ChatCallMessageText.audio : ChatCallMessageText.video,
        callKind: audioOnly ? "audio" : "video"
      )
    } catch {
      errorMessage = "Could not start the call. Check your internet and try again."
      return
    }
    openCall(audioOnly: audioOnly)
  }

  private func openCall(audioOnly: Bool) {
    guard activeCall == nil, !ChatCallState.isInCall else { return }
    activeCall = ChatCallRequest(
      channelId: channel.id,
      conversationId: nil,
      title: channelDisplayTitle,
      audioOnly: audioOnly
    )
  }
}

private struct ChannelAttachmentOptionsSheet: View {
  let onPhotos: () -> Void
  let onCamera: () -> Void
  let onLocation: () -> Void
  let onFiles: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      ChannelAttachmentOptionRow(
        icon: "photo.on.rectangle.angled",
        tint: Color(red: 0.66, green: 0.25, blue: 0.95),
        title: "Photos or videos",
        action: onPhotos
      )

      ChannelAttachmentOptionRow(
        icon: "camera.fill",
        tint: Color(red: 0.02, green: 0.70, blue: 0.48),
        title: "Camera",
        action: onCamera
      )

      ChannelAttachmentOptionRow(
        icon: "location.fill",
        tint: Color(red: 0.06, green: 0.50, blue: 0.95),
        title: "Location",
        action: onLocation
      )

      ChannelAttachmentOptionRow(
        icon: "doc",
        tint: Color(red: 0.05, green: 0.45, blue: 1.0),
        title: "Attach a file",
        action: onFiles
      )
    }
    .padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .top)
  }
}

private struct ChannelAttachmentOptionRow: View {
  let icon: String
  let tint: Color
  let title: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 18) {
        Image(systemName: icon)
          .font(.system(size: 25, weight: .regular))
          .foregroundStyle(tint)
          .frame(width: 46, height: 46)

        Text(title)
          .font(.system(size: 24, weight: .regular))
          .foregroundStyle(Color.appPrimaryText)

        Spacer()
      }
      .padding(.horizontal, 30)
      .frame(height: 72)
    }
    .buttonStyle(.plain)
  }
}

private struct ChannelCameraPicker: UIViewControllerRepresentable {
  @Binding var image: UIImage?
  @Environment(\.dismiss) private var dismiss

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.delegate = context.coordinator
    picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
    picker.allowsEditing = false
    return picker
  }

  func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
    let parent: ChannelCameraPicker

    init(parent: ChannelCameraPicker) {
      self.parent = parent
    }

    func imagePickerController(
      _ picker: UIImagePickerController,
      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      parent.image = info[.originalImage] as? UIImage
      parent.dismiss()
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
      parent.dismiss()
    }
  }
}

private struct ChannelMessageRow: View {
  let message: ChannelChatMessage
  let isMine: Bool

  var body: some View {
    VStack(alignment: isMine ? .trailing : .leading, spacing: 4) {
      if !isMine {
        Text(message.senderName ?? "Unknown")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
      }

      if !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        if let payload = ChatLocationPayload(messageBody: message.content) {
          ChatLocationCard(payload: payload, isOutgoing: isMine)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
              isMine ? Color.blue : Color(.systemGray5),
              in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
        } else {
          Text(message.content)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .foregroundStyle(isMine ? .white : .primary)
            .background(
              isMine ? Color.blue : Color(.systemGray5),
              in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
        }
      }

      if message.attachmentType != nil || message.attachmentFileName != nil {
        MessageAttachementView(message: attachmentMessage, isOutgoing: isMine)
          .frame(maxWidth: 260, alignment: isMine ? .trailing : .leading)
      }

      if let reactions = message.reactions?.filter({ $0.count > 0 }), !reactions.isEmpty {
        HStack(spacing: 3) {
          ForEach(reactions.prefix(3)) { reaction in
            Text(reaction.emoji)
              .font(.system(size: 12))
          }
          let total = reactions.reduce(0) { $0 + $1.count }
          if total > 1 {
            Text("\(total)")
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(Color.appSecondaryText)
          }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Color.appSurface, in: Capsule())
        .overlay(Capsule().stroke(Color.appSeparator, lineWidth: 1))
      }

      Text(message.createdDate.formatted(date: .omitted, time: .shortened))
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
    .padding(.vertical, 2)
  }

  private var attachmentMessage: Message {
    Message(
      content: "",
      role: isMine ? .user : .assistant,
      timestamp: message.createdDate,
      remoteMessageID: message.id,
      senderStackUserId: message.senderStackUserId,
      attachementType: message.attachmentType,
      attachementFileName: message.attachmentFileName,
      attachementMimeType: message.attachmentMimeType,
      attachementFileSize: message.attachmentFileSize,
      attachementURL: message.attachmentUrl,
      isDeleted: message.isDeleted == true
    )
  }
}

struct CreateChannelSheet: View {
  @Environment(AuthStore.self) private var authStore
  @Environment(\.dismiss) private var dismiss

  let onCreated: () async -> Void

  @State private var name = ""
  @State private var description = ""
  @State private var isSubmitting = false
  @State private var errorMessage: String?

  var body: some View {
    NavigationStack {
      Form {
        Section("New Channel") {
          TextField("Channel name", text: $name)
          TextField("Description (optional)", text: $description, axis: .vertical)
            .lineLimit(3, reservesSpace: true)
        }

        if let errorMessage {
          Section {
            Text(errorMessage)
              .foregroundStyle(.red)
          }
        }
      }
      .navigationTitle("Create Channel")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(isSubmitting ? "Creating..." : "Create") {
            Task {
              await create()
            }
          }
          .disabled(isSubmitting || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
    }
  }

  @MainActor
  private func create() async {
    isSubmitting = true
    errorMessage = nil
    defer { isSubmitting = false }

    do {
      _ = try await authStore.createChannel(name: name, description: description)
      await onCreated()
      dismiss()
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}

struct InviteMemberSheet: View {
  @Environment(AuthStore.self) private var authStore
  @Environment(\.dismiss) private var dismiss

  let channelID: String
  let excludedMemberIds: Set<String>
  let onInvited: () async -> Void

  init(
    channelID: String,
    excludedMemberIds: Set<String> = [],
    onInvited: @escaping () async -> Void
  ) {
    self.channelID = channelID
    self.excludedMemberIds = excludedMemberIds
    self.onInvited = onInvited
  }

  @State private var searchText = ""
  @State private var users: [DirectoryUser] = []
  @State private var isLoading = false
  @State private var errorMessage: String?
  @State private var invitingUserID: String?

  var body: some View {
    NavigationStack {
      VStack(spacing: 10) {
        if isLoading, users.isEmpty {
          ProgressView("Loading users...")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
          ContentUnavailableView(
            "Could Not Load Users",
            systemImage: "exclamationmark.triangle",
            description: Text(errorMessage)
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if users.isEmpty {
          ContentUnavailableView("No users found", systemImage: "person.2")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          List(users) { user in
            Button {
              Keyboard.dismiss() // MMS-288
              Task { await invite(user) }
            } label: {
              HStack {
                Text(user.displayName)
                  .foregroundStyle(.primary)
                Spacer()
                if invitingUserID == user.id {
                  ProgressView()
                }
              }
            }
            .buttonStyle(.plain)
            .disabled(invitingUserID != nil)
          }
          .listStyle(.plain)
        }
      }
      .navigationTitle("Invite Member")
      .navigationBarTitleDisplayMode(.inline)
      .searchable(
        text: $searchText,
        placement: .navigationBarDrawer(displayMode: .always),
        prompt: "Search users"
      )
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close") {
            dismiss()
          }
        }
      }
      .task(id: searchText) {
        await loadUsers()
      }
    }
  }

  @MainActor
  private func loadUsers() async {
    isLoading = true
    errorMessage = nil
    do {
      users = try await authStore.fetchDirectoryUsers(search: searchText)
        .filter { !excludedMemberIds.contains($0.stackUserId) && !excludedMemberIds.contains($0.id) }
    } catch {
      users = []
      errorMessage = error.localizedDescription
    }
    isLoading = false
  }

  @MainActor
  private func invite(_ user: DirectoryUser) async {
    invitingUserID = user.id
    errorMessage = nil
    defer { invitingUserID = nil }

    do {
      _ = try await authStore.inviteMember(
        channelID: channelID,
        memberStackUserID: user.stackUserId
      )
      await onInvited()
      dismiss()
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}

#Preview {
  ChannelsTabView(openChannelID: nil, onOpenChannelHandled: {})
    .environment(AuthStore())
}
