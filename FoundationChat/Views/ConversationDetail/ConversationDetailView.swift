import Combine
import AVFoundation
import AVKit
import CoreLocation
import PhotosUI
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ConversationDetailView: View {
  @Environment(\.modelContext) private var modelContext
  @Environment(\.dismiss) private var dismiss
  @Environment(AuthStore.self) private var authStore
  @Environment(\.scenePhase) private var scenePhase
  @State private var isVisible = false
  @Query private var allConversations: [Conversation]

  @State var newMessage: String = ""
  @State var conversation: Conversation
  @State var scrollPosition: ScrollPosition = .init()
  @State var isGenerating: Bool = false
  @State private var messagesSubscription: AnyCancellable?
  @State private var conversationStatusSubscription: AnyCancellable?
  @State private var typingPollTask: Task<Void, Never>?
  @State private var presencePollTask: Task<Void, Never>?
  @State private var typingExpiryTask: Task<Void, Never>?
  @State private var typingUsers: [TypingUser] = []
  @State private var otherParticipantPresence: UserPresenceInfo?
  @State private var remoteParticipants: [ConvexConversationParticipant] = []
  @State private var remoteOtherParticipant: ConvexConversationParticipant?
  @State private var lastTypingSignalAt: Date?
  @State private var lastMarkedSeenAt: Date?
  @State private var pollingTask: Task<Void, Never>?
  @State private var lastPollTimestamp: Double = 0
  @State private var isAttachmentOptionsPresented = false
  @State private var isPhotoPickerPresented = false
  @State private var selectedPhotoItem: PhotosPickerItem?
  @State private var isCameraPresented = false
  @State private var capturedCameraMedia: CapturedChatMedia?
  @State private var isFileImporterPresented = false
  @State private var activeDetailSheet: ActiveDetailSheet?
  @State private var activeCall: ChatCallRequest?
  @State private var isStartingCall = false
  @State private var callError: String?
  @State private var blockState = ChatAPIService.ChatBlockState()
  @State private var isBlockConfirmPresented = false
  @State private var isUpdatingBlock = false
  @State private var replyTarget: Message?
  @State private var pendingImageAttachment: PendingImageAttachment?
  @State private var messagesToForward: [Message] = []
  @State private var forwardableChannels: [ChannelSummary] = []
  @State private var reactionTarget: Message?
  @State private var messageInfoTarget: Message?
  @State private var emojiReactionPickerTarget: Message?
  @State private var selectedMessageIDs: Set<PersistentIdentifier> = []
  @State private var highlightedRemoteMessageID: String?
  @State private var voiceRecorder: AVAudioRecorder?
  @State private var voiceRecordingURL: URL?
  @State private var pendingVoicePreviewURL: URL?
  @State private var pendingVoicePreviewDuration: TimeInterval?
  @State private var isVoiceRecording = false
  @State private var voiceRecordingElapsed: TimeInterval = 0
  @State private var voiceRecordingTimerTask: Task<Void, Never>?
  @State private var voiceTypingTask: Task<Void, Never>?
  @State private var isEmojiPanelVisible = false
  @State private var isLocationSheetPresented = false
  @State private var mentionUsers: [DirectoryUser] = []
  @State private var mentionSearchTask: Task<Void, Never>?
  @FocusState var isInputFocused: Bool

  private var shouldRefreshChat: Bool {
    ScreenReadRefreshPolicy.canRefresh(
      isSelected: true, isVisible: isVisible, isForeground: scenePhase == .active
    )
  }

  enum ActiveDetailSheet: Identifiable {
    case media
    case search
    case info

    var id: String {
      switch self {
      case .media: return "media"
      case .search: return "search"
      case .info: return "info"
      }
    }
  }

  private var conversationTitle: String {
    if let participantDisplayName = conversation.participantDisplayName,
      !participantDisplayName.isEmpty
    {
      return participantDisplayName
    }

    if let remoteConversationID = conversation.remoteConversationID,
      let cachedName = ConversationUserCache.displayName(for: remoteConversationID)
    {
      return cachedName
    }

    if let summary = conversation.summary, !summary.isEmpty {
      return summary
    }

    return "Conversation"
  }

  private var conversationSubtitle: String {
    if !typingUsers.isEmpty {
      let verb = typingUsers.contains(where: isLikelyVoiceTyping) ? "recording voice" : "typing"
      return typingUsers.count == 1 ? "\(verb.capitalized)..." : "Several people are \(verb)..."
    }

    if let otherParticipantPresence {
      switch otherParticipantPresence.presenceStatus {
      case .online:
        return "Online"
      case .away, .busy:
        if let statusText = otherParticipantPresence.customStatusText?.trimmingCharacters(in: .whitespacesAndNewlines),
          !statusText.isEmpty
        {
          return statusText
        }
        return otherParticipantPresence.presenceStatus.displayName
      case .offline:
        if let lastSeenText = lastSeenText(from: otherParticipantPresence.lastHeartbeatAt) {
          return lastSeenText
        }
      }
    }

    if let lastSeen = conversation.otherParticipantLastReadAt {
      return "Last seen \(lastSeen.formatted(date: .omitted, time: .shortened))"
    }
    if otherParticipantStackUserId != nil {
      return "Last seen unavailable"
    }
    return "Direct message"
  }

  private var lastOutgoingMessage: Message? {
    let currentUserStackUserId = authStore.viewer?.subject
    return conversation.sortedMessages.last { message in
      if let currentUserStackUserId {
        return message.senderStackUserId == currentUserStackUserId
      }
      return message.role == .user
    }
  }

  var body: some View {
    let sortedMessages = conversation.sortedMessages

    return ZStack {
      ChatWallpaper()
        .ignoresSafeArea()

      VStack(spacing: 0) {
        if !selectedMessageIDs.isEmpty {
          messageSelectionHeader
        }

        ScrollView {
          LazyVStack(spacing: 12) {
            ForEach(Array(sortedMessages.enumerated()), id: \.element.id) { index, message in
              if shouldShowTimestamp(at: index, in: sortedMessages) {
                MessageTimestampDivider(date: message.timestamp)
                  .padding(.top, index == 0 ? 12 : 16)
              }

              if let callKind = message.callKind, !message.isDeleted {
                // "Call started" (web / Android / iOS) → Join card, not a bubble.
                ChatCallMessageCard(
                  isAudio: callKind == "audio",
                  starter: isOutgoingMessage(message) ? "You" : messageInfoSenderName(for: message),
                  time: message.timestamp,
                  isMine: isOutgoingMessage(message),
                  onJoin: { openCall(audioOnly: callKind == "audio") }
                )
                .id(message.id)
              } else {
              MessageView(
                message: message,
                otherParticipantLastReadAt: conversation.otherParticipantLastReadAt,
                isLastOutgoingMessage: message === lastOutgoingMessage,
                isHighlighted: message.remoteMessageID == highlightedRemoteMessageID,
                isSelected: selectedMessageIDs.contains(message.persistentModelID),
                isSelectionMode: !selectedMessageIDs.isEmpty,
                onReply: {
                  replyTarget = message
                  isInputFocused = true
                },
                onTapReplyPreview: {
                  scrollToRepliedMessage(from: message)
                },
                onShowReactions: {
                  guard message.remoteMessageID != nil, !message.isDeleted else { return }
                  withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    reactionTarget = message
                  }
                },
                onToggleSelection: {
                  toggleMessageSelection(message)
                },
                onRetrySend: {
                  Task {
                    await retryPendingMessage(message)
                  }
                }
              )
              .id(message.id)
              }
            }
          }
          .scrollTargetLayout()
          .padding(.top, 12)
          .padding(.bottom, 18)
        }
        .scrollIndicators(.hidden)
      }

      if let reactionTarget {
        MessageReactionOverlay(
          message: reactionTarget,
          isOutgoing: isOutgoingMessage(reactionTarget),
          onDismiss: {
            withAnimation(.easeOut(duration: 0.18)) {
              self.reactionTarget = nil
            }
          },
          onReply: {
            replyTarget = reactionTarget
            isInputFocused = true
            selectedMessageIDs.removeAll()
          },
          onForward: {
            messagesToForward = [reactionTarget]
            selectedMessageIDs.removeAll()
            Task { await loadForwardableChannels() }
          },
          onSelect: {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
              selectedMessageIDs = [reactionTarget.persistentModelID]
              self.reactionTarget = nil
            }
          },
          onCopy: {
            UIPasteboard.general.string = reactionTarget.content
            selectedMessageIDs.removeAll()
          },
          onInfo: {
            messageInfoTarget = reactionTarget
            selectedMessageIDs.removeAll()
          },
          onReact: { emoji in
            Task {
              await toggleReaction(emoji, for: reactionTarget)
            }
            selectedMessageIDs.removeAll()
          },
          onMoreEmojis: {
            let target = reactionTarget
            withAnimation(.easeOut(duration: 0.18)) {
              self.reactionTarget = nil
            }
            emojiReactionPickerTarget = target
            selectedMessageIDs.removeAll()
          },
          onDelete: {
            Task {
              await deleteMessage(reactionTarget)
            }
            selectedMessageIDs.removeAll()
          }
        )
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
        .zIndex(20)
      }
    }
    .onAppear {
      isVisible = true
      flushPendingOutbox()
      withAnimation {
        scrollPosition.scrollTo(edge: .bottom)
      }
    }
    .task(id: shouldRefreshChat) {
      stopChatReads()
      guard shouldRefreshChat else { return }
      startMessagesSubscription()
      startConversationStatusSubscription()
      startPolling()
      startTypingPolling()
      startPresencePolling()
      await loadBlockState()
    }
    .onDisappear {
      isVisible = false
      stopChatReads()
      typingExpiryTask?.cancel()
      typingExpiryTask = nil
      voiceTypingTask?.cancel()
      voiceTypingTask = nil
      typingUsers = []
    }
    .onChange(of: conversation.remoteConversationID) { _, _ in
      lastMarkedSeenAt = nil
      lastPollTimestamp = 0
      lastTypingSignalAt = nil
      typingUsers = []
      otherParticipantPresence = nil
      remoteParticipants = []
      remoteOtherParticipant = nil
      flushPendingOutbox()
      guard shouldRefreshChat else { return }
      startMessagesSubscription()
      startConversationStatusSubscription()
      startPolling()
      startTypingPolling()
      startPresencePolling()
    }
    .onChange(of: newMessage) { _, _ in
      scheduleMentionDirectoryLoad()
      sendTypingSignalIfNeeded()
    }
    .onChange(of: isInputFocused) { _, isFocused in
      guard isFocused else { return }
      scrollToBottomForKeyboard()
    }
    .simultaneousGesture(backSwipeGesture)
    .scrollDismissesKeyboard(.interactively)
    .scrollPosition($scrollPosition, anchor: .bottom)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      VStack(spacing: 0) {
        if let replyTarget {
          ReplyComposerPreview(
            message: replyTarget,
            senderName: replySenderName(for: replyTarget),
            onClose: { self.replyTarget = nil }
          )
        }

        if let mentionQuery = activeMentionQuery {
          MentionSuggestionsView(
            users: mentionSuggestions(for: mentionQuery),
            onSelect: insertMention
          )
        }

        if blockState.isBlocked {
          blockedChatBar
        } else {
          ConversationDetailInputView(
            newMessage: $newMessage,
            isGenerating: $isGenerating,
            pendingVoicePreviewURL: $pendingVoicePreviewURL,
            isInputFocused: $isInputFocused,
            isVoiceRecording: isVoiceRecording,
            voiceRecordingElapsed: voiceRecordingElapsed,
            isEmojiPanelVisible: $isEmojiPanelVisible,
            onAddAttachment: {
              guard !isGenerating else { return }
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
              isGenerating = true
              await streamNewMessage()
              isGenerating = false
            }
          )
        }
      }
    }
    .sheet(item: $activeDetailSheet) { sheet in
      conversationDetailSheet(for: sheet)
    }
    .sheet(
      isPresented: Binding(
        get: { !messagesToForward.isEmpty },
        set: { isPresented in
          if !isPresented {
            messagesToForward = []
          }
        }
      )
    ) {
      if !messagesToForward.isEmpty {
        ForwardMessageSheet(
          messages: messagesToForward,
          conversations: forwardableConversations,
          channels: forwardableChannels,
          currentConversationID: conversation.remoteConversationID,
          onCancel: {
            self.messagesToForward = []
          },
          onForward: { conversationTargets, channelTargets in
            await forward(messagesToForward, to: conversationTargets)
            await forward(messagesToForward, toChannels: channelTargets)
            self.messagesToForward = []
          }
        )
      }
    }
    .sheet(isPresented: $isAttachmentOptionsPresented) {
      AttachmentOptionsSheet(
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
        },
        onDismiss: {
          isAttachmentOptionsPresented = false
        }
      )
      .presentationDetents([.height(340)])
      .presentationDragIndicator(.hidden)
      .presentationBackground(.clear)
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
    .sheet(item: $messageInfoTarget) { message in
      MessageInfoSheet(
        message: message,
        senderName: messageInfoSenderName(for: message),
        isMine: isOutgoingMessage(message)
      )
      .presentationDetents([.height(390)])
      .presentationDragIndicator(.hidden)
    }
    .sheet(item: $emojiReactionPickerTarget) { message in
      EmojiReactionPickerSheet { emoji in
        Task {
          await toggleReaction(emoji, for: message)
        }
      }
    }
    .sheet(isPresented: $isCameraPresented) {
      ChatCameraPicker(media: $capturedCameraMedia)
        .ignoresSafeArea()
    }
    .fullScreenCover(item: $pendingImageAttachment) { attachment in
      ImageAttachmentPreviewView(
        attachment: attachment,
        recipientName: conversationTitle,
        onCancel: {
          pendingImageAttachment = nil
        },
        onSend: { editedData, caption in
          pendingImageAttachment = nil
          await sendAttachment(
            data: editedData,
            fileName: attachment.fileName,
            mimeType: attachment.mimeType,
            attachmentType: attachment.attachmentType,
            attachmentTitle: nil,
            attachmentDescription: nil,
            caption: caption
          )
        }
      )
    }
    .photosPicker(
      isPresented: $isPhotoPickerPresented,
      selection: $selectedPhotoItem,
      matching: .any(of: [.images, .videos]),
      preferredItemEncoding: .automatic
    )
    .onChange(of: selectedPhotoItem) { _, newValue in
      guard let newValue else { return }
      Task {
        await handleSelectedMedia(newValue)
      }
    }
    .onChange(of: capturedCameraMedia) { _, newValue in
      guard let newValue else { return }
      Task {
        await handleCapturedCameraMedia(newValue)
      }
    }
    .fileImporter(
      isPresented: $isFileImporterPresented,
      allowedContentTypes: [.item],
      allowsMultipleSelection: true
    ) { result in
      Task {
        await handleImportedFile(result)
      }
    }
    .navigationTitle(conversationTitle)
    .navigationBarTitleDisplayMode(.inline)
    .toolbarBackground(Color.appElevatedSurface, for: .navigationBar)
    .toolbarBackground(.visible, for: .navigationBar)
    .toolbar {
      if selectedMessageIDs.isEmpty {
        ToolbarItem(placement: .principal) {
          Button {
            isInputFocused = false
            activeDetailSheet = .info
          } label: {
            HStack(spacing: 10) {
              conversationAvatar
              VStack(spacing: 1) {
                Text(conversationTitle)
                  .font(.system(size: 18, weight: .semibold))
                  .foregroundStyle(Color.appPrimaryText)
                  .lineLimit(1)

                Text(conversationSubtitle)
                  .font(.system(size: 12, weight: .regular))
                  .foregroundStyle(typingUsers.isEmpty ? Color.appTertiaryText : Color(red: 0.05, green: 0.52, blue: 0.22))
                  .lineLimit(1)
              }
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(conversation.remoteConversationID == nil)
        }

        ToolbarItem(placement: .topBarTrailing) {
          HStack(spacing: 14) {
            if conversation.remoteConversationID != nil {
              Button {
                Task { await startCall(audioOnly: true) }
              } label: {
                Image(systemName: "phone")
              }
              .accessibilityLabel("Audio call")
              .disabled(blockState.isBlocked)
              Button {
                Task { await startCall(audioOnly: false) }
              } label: {
                Image(systemName: "video")
              }
              .accessibilityLabel("Video call")
              .disabled(blockState.isBlocked)
            }
            conversationOptionsMenu
          }
          .disabled(isStartingCall)
        }
      }
    }
    .toolbar(.hidden, for: .tabBar)
    .fullScreenCover(item: $activeCall) { request in
      ChatCallView(request: request)
        .environment(authStore)
    }
    .confirmationDialog(
      "Block \(conversationTitle)?",
      isPresented: $isBlockConfirmPresented,
      titleVisibility: .visible
    ) {
      Button("Block", role: .destructive) {
        Task { await updateBlock("block") }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Neither of you will be able to send messages or call in this chat. Old messages stay. You can unblock anytime.")
    }
    .alert("Call", isPresented: Binding(get: { callError != nil }, set: { if !$0 { callError = nil } })) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(callError ?? "")
    }
  }

  // MARK: - Block (one-to-one, web chat/blocks)

  private var blockedChatBar: some View {
    HStack(spacing: 12) {
      Image(systemName: "hand.raised.fill")
        .foregroundStyle(Color.appTertiaryText)
      Text(blockState.blockedByMe
        ? "You blocked \(conversationTitle)."
        : "You can't message or call \(conversationTitle). You were blocked.")
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(Color.appPrimaryText)
        .multilineTextAlignment(.center)
      if blockState.blockedByMe {
        Button("Unblock") {
          Task { await updateBlock("unblock") }
        }
        .font(.system(size: 14, weight: .semibold))
        .disabled(isUpdatingBlock)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, 16)
    .padding(.vertical, 14)
    .background(Color.appElevatedSurface)
  }

  /// One small request when the chat opens; groups come back canBlock = false.
  @MainActor
  private func loadBlockState() async {
    guard let remoteConversationID = conversation.remoteConversationID,
      let token = authStore.currentSession?.token
    else { return }
    if let state = try? await ChatAPIService.chatBlock(token: token, conversationId: remoteConversationID, action: "status") {
      blockState = state
    }
  }

  @MainActor
  private func updateBlock(_ action: String) async {
    guard !isUpdatingBlock,
      let remoteConversationID = conversation.remoteConversationID,
      let token = authStore.currentSession?.token
    else { return }
    isUpdatingBlock = true
    defer { isUpdatingBlock = false }
    do {
      blockState = try await ChatAPIService.chatBlock(token: token, conversationId: remoteConversationID, action: action)
    } catch {
      callError = action == "block" ? "Couldn't block. Try again." : "Couldn't unblock. Try again."
    }
  }

  // MARK: - Calls

  /// Posts the "call started" message (Join card for everyone), then opens the call.
  @MainActor
  private func startCall(audioOnly: Bool) async {
    guard !isStartingCall, activeCall == nil, !ChatCallState.isInCall,
      let remoteConversationID = conversation.remoteConversationID,
      let token = authStore.currentSession?.token
    else { return }
    if blockState.isBlocked {
      callError = blockState.blockedByMe ? "You blocked this person. Unblock to call." : "You can't call this person."
      return
    }
    isStartingCall = true
    defer { isStartingCall = false }
    do {
      _ = try await ChatAPIService.sendMessage(
        token: token,
        conversationId: remoteConversationID,
        body: audioOnly ? ChatCallMessageText.audio : ChatCallMessageText.video,
        callKind: audioOnly ? "audio" : "video"
      )
    } catch {
      callError = "Could not start the call. Check your internet and try again."
      return
    }
    openCall(audioOnly: audioOnly)
  }

  private func openCall(audioOnly: Bool) {
    guard activeCall == nil, !ChatCallState.isInCall,
      let remoteConversationID = conversation.remoteConversationID
    else { return }
    activeCall = ChatCallRequest(
      channelId: nil,
      conversationId: remoteConversationID,
      title: conversationTitle,
      audioOnly: audioOnly
    )
  }

  private var conversationAvatar: some View {
    Circle()
      .fill(
        LinearGradient(
          colors: [
            Color(red: 0.92, green: 0.80, blue: 0.71),
            Color(red: 0.70, green: 0.48, blue: 0.28)
          ],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        )
      )
      .frame(width: 32, height: 32)
      .overlay(
        Text(String(conversationTitle.prefix(1)).uppercased())
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(Color.appPrimaryText)
      )
      .overlay(alignment: .bottomTrailing) {
        if let otherParticipantPresence {
          PresenceIndicatorView(status: otherParticipantPresence.presenceStatus, size: 10)
            .offset(x: 1, y: 1)
        }
      }
  }

  private var conversationOptionsMenu: some View {
    Menu {
      Button {
        isInputFocused = false
        activeDetailSheet = .search
      } label: {
        Label("Search Messages", systemImage: "magnifyingglass")
      }

      Button {
        isInputFocused = false
        activeDetailSheet = .media
      } label: {
        Label("Media, Files & Links", systemImage: "photo.on.rectangle")
      }

      Button {
        isInputFocused = false
        activeDetailSheet = .info
      } label: {
        Label("Conversation Info", systemImage: "info.circle")
      }

      if blockState.canBlock {
        if blockState.blockedByMe {
          Button {
            Task { await updateBlock("unblock") }
          } label: {
            Label("Unblock", systemImage: "hand.raised.slash")
          }
        } else {
          Button(role: .destructive) {
            isBlockConfirmPresented = true
          } label: {
            Label("Block", systemImage: "hand.raised")
          }
        }
      }
    } label: {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 18, weight: .medium))
    }
    .disabled(conversation.remoteConversationID == nil)
  }

  private var messageSelectionHeader: some View {
    HStack(spacing: 12) {
      Button {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
          selectedMessageIDs.removeAll()
          reactionTarget = nil
        }
      } label: {
        Text("Cancel")
          .font(.system(size: 16, weight: .medium))
          .foregroundStyle(Color(red: 0.05, green: 0.42, blue: 0.82))
          .padding(.horizontal, 14)
          .frame(height: 40)
          .background(Color.appFieldBackground, in: Capsule())
      }
      .buttonStyle(.plain)

      Text("\(selectedMessageIDs.count) selected")
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(Color.appPrimaryText)
        .frame(maxWidth: .infinity)

      Menu {
        Button {
          replyToSelectedMessage()
        } label: {
          Label("Reply", systemImage: "arrowshape.turn.up.left")
        }
        .disabled(selectedMessages.count != 1)

        Button {
          copySelectedMessages()
        } label: {
          Label("Copy", systemImage: "doc.on.doc")
        }
        .disabled(selectedMessages.allSatisfy { $0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })

        Button {
          forwardSelectedMessages()
        } label: {
          Label("Forward", systemImage: "arrowshape.turn.up.right")
        }
        .disabled(selectedMessages.isEmpty || selectedMessages.allSatisfy(\.isDeleted))

        Button {
          showInfoForSelectedMessage()
        } label: {
          Label("Info", systemImage: "info.circle")
        }
        .disabled(selectedMessages.count != 1)

        Button {
          showReactionsForSelectedMessage()
        } label: {
          Label("React", systemImage: "face.smiling")
        }
        .disabled(selectedMessages.count != 1 || selectedMessages.first?.remoteMessageID == nil)

        Button(role: .destructive) {
          Task { await deleteSelectedMessages() }
        } label: {
          Label("Delete", systemImage: "trash")
        }
        .disabled(selectedMessages.isEmpty)
      } label: {
        Image(systemName: "ellipsis")
          .font(.system(size: 18, weight: .bold))
          .foregroundStyle(Color(red: 0.05, green: 0.42, blue: 0.82))
          .frame(width: 40, height: 40)
          .background(Color.appFieldBackground, in: Circle())
      }
      .buttonStyle(.plain)
    }
    .padding(.horizontal, 14)
    .padding(.top, 10)
    .padding(.bottom, 12)
    .background(Color.appElevatedSurface)
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(Color.appSeparator)
        .frame(height: 1)
    }
    .transition(.move(edge: .top).combined(with: .opacity))
  }

  @ViewBuilder
  private func conversationDetailSheet(for sheet: ActiveDetailSheet) -> some View {
    if let remoteID = conversation.remoteConversationID {
      NavigationStack {
        switch sheet {
        case .media:
          ConversationMediaView(conversationID: remoteID, title: conversationTitle)
            .toolbar {
              ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { activeDetailSheet = nil }
              }
            }
        case .search:
          ConversationSearchView(
            conversationID: remoteID,
            title: conversationTitle,
            onSelectMessage: { message in
              highlightAndScroll(to: message.id)
            }
          )
            .toolbar {
              ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { activeDetailSheet = nil }
              }
            }
        case .info:
          ConversationInfoView(
            source: .conversation(id: remoteID),
            initialDisplayName: conversationTitle
          )
          .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
              Button("Done") { activeDetailSheet = nil }
            }
          }
        }
      }
    }
  }

  private func shouldShowTimestamp(at index: Int, in messages: [Message]) -> Bool {
    guard messages.indices.contains(index) else { return false }
    if index == 0 { return true }

    let previousTimestamp = messages[index - 1].timestamp
    let currentTimestamp = messages[index].timestamp
    return !Calendar.current.isDate(previousTimestamp, inSameDayAs: currentTimestamp)
  }

  private func scrollToBottomForKeyboard() {
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(80))
      withAnimation(.easeOut(duration: 0.22)) {
        scrollPosition.scrollTo(edge: .bottom)
      }

      try? await Task.sleep(for: .milliseconds(240))
      withAnimation(.easeOut(duration: 0.18)) {
        scrollPosition.scrollTo(edge: .bottom)
      }
    }
  }

  private var selectedMessages: [Message] {
    conversation.sortedMessages.filter { selectedMessageIDs.contains($0.persistentModelID) }
  }

  private var forwardableConversations: [Conversation] {
    allConversations
      .filter { conversation in
        guard let remoteID = conversation.remoteConversationID?.trimmingCharacters(in: .whitespacesAndNewlines) else {
          return false
        }
        return !remoteID.isEmpty
      }
      .sorted { $0.lastMessageTimestamp > $1.lastMessageTimestamp }
  }

  private func toggleMessageSelection(_ message: Message) {
    guard !message.isDeleted else { return }
    withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
      if selectedMessageIDs.contains(message.persistentModelID) {
        selectedMessageIDs.remove(message.persistentModelID)
      } else {
        selectedMessageIDs.insert(message.persistentModelID)
      }

      if selectedMessageIDs.isEmpty {
        reactionTarget = nil
      }
    }
  }

  private func replyToSelectedMessage() {
    guard let message = selectedMessages.first, selectedMessages.count == 1 else { return }
    replyTarget = message
    isInputFocused = true
    selectedMessageIDs.removeAll()
    reactionTarget = nil
  }

  private func copySelectedMessages() {
    let copiedText = selectedMessages
      .map(\.content)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .joined(separator: "\n")

    guard !copiedText.isEmpty else { return }
    UIPasteboard.general.string = copiedText
    selectedMessageIDs.removeAll()
    reactionTarget = nil
  }

  private func forwardSelectedMessages() {
    let messages = selectedMessages.filter { !$0.isDeleted }
    guard !messages.isEmpty else { return }
    messagesToForward = messages
    selectedMessageIDs.removeAll()
    reactionTarget = nil
    Task { await loadForwardableChannels() }
  }

  /// Lazily load the staff's channels so the forward picker can offer channel
  /// targets (parity with Android, whose forward picker lists DMs + channels).
  /// Best-effort: if the fetch fails the picker simply shows conversations only.
  @MainActor
  private func loadForwardableChannels() async {
    guard forwardableChannels.isEmpty else { return }
    if let channels = try? await authStore.fetchChannels() {
      forwardableChannels = channels
    }
  }

  private func showReactionsForSelectedMessage() {
    guard
      let message = selectedMessages.first,
      selectedMessages.count == 1,
      message.remoteMessageID != nil
    else { return }

    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
      reactionTarget = message
    }
  }

  private func showInfoForSelectedMessage() {
    guard selectedMessages.count == 1, let message = selectedMessages.first else { return }
    selectedMessageIDs.removeAll()
    reactionTarget = nil
    messageInfoTarget = message
  }

  @MainActor
  private func deleteSelectedMessages() async {
    let messages = selectedMessages
    guard !messages.isEmpty else { return }

    selectedMessageIDs.removeAll()
    reactionTarget = nil

    for message in messages {
      await deleteMessage(message)
    }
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

  private func sendTypingSignalIfNeeded() {
    guard
      let remoteConversationID = conversation.remoteConversationID,
      isInputFocused,
      !newMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }

    let now = Date()
    if let lastTypingSignalAt, now.timeIntervalSince(lastTypingSignalAt) < 2 {
      return
    }
    lastTypingSignalAt = now

    Task {
      try? await authStore.setTypingIndicator(conversationId: remoteConversationID)
    }

    typingExpiryTask?.cancel()
    typingExpiryTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(4))
      if newMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        lastTypingSignalAt = nil
      }
    }
  }

  @MainActor
  private func startTypingPolling() {
    guard shouldRefreshChat, let remoteConversationID = conversation.remoteConversationID else { return }
    typingPollTask?.cancel()
    typingPollTask = Task { @MainActor in
      while !Task.isCancelled && shouldRefreshChat {
        do {
          let users = try await authStore.fetchTypingUsers(conversationId: remoteConversationID)
          typingUsers = users.filter { $0.stackUserId != authStore.viewer?.subject }
        } catch {
          typingUsers = []
        }
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
      }
    }
  }

  @MainActor
  private func startPresencePolling() {
    guard shouldRefreshChat else { return }
    presencePollTask?.cancel()
    presencePollTask = Task { @MainActor in
      await refreshConversationPresence()
      while !Task.isCancelled && shouldRefreshChat {
        do { try await Task.sleep(for: .seconds(15)) } catch { return }
        guard !Task.isCancelled, shouldRefreshChat else { return }
        await refreshConversationPresence()
      }
    }
  }

  @MainActor
  private func refreshConversationPresence() async {
    guard !Task.isCancelled, shouldRefreshChat else { return }
    if remoteParticipants.isEmpty, let remoteConversationID = conversation.remoteConversationID {
      if let summary = try? await authStore.fetchConversation(conversationID: remoteConversationID) {
        remoteParticipants = summary.participants ?? []
        remoteOtherParticipant = summary.otherParticipant
        if let lastRead = summary.otherParticipantLastReadDate {
          conversation.otherParticipantLastReadAt = lastRead
        }
        cacheConversationUserData(from: summary)
      }
    }

    guard !Task.isCancelled, shouldRefreshChat, let otherParticipantStackUserId else { return }
    do {
      otherParticipantPresence = try await authStore.fetchPresence(for: [otherParticipantStackUserId]).first
    } catch {
      otherParticipantPresence = nil
    }
  }

  private var otherParticipantStackUserId: String? {
    let currentUserID = authStore.viewer?.subject
    if let remoteOtherParticipant, !remoteOtherParticipant.stackUserId.isEmpty {
      return remoteOtherParticipant.stackUserId
    }

    if let participant = remoteParticipants.first(where: { participant in
      guard let currentUserID else { return true }
      return participant.stackUserId != currentUserID
    }) {
      return participant.stackUserId
    }

    return conversation.sortedMessages
      .map(\.senderStackUserId)
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { senderID in
        guard !senderID.isEmpty else { return false }
        guard let currentUserID else { return true }
        return senderID != currentUserID
      }
  }

  private func lastSeenText(from rawTimestamp: Double) -> String? {
    guard rawTimestamp > 0 else { return nil }
    let seconds = rawTimestamp > 10_000_000_000 ? rawTimestamp / 1000 : rawTimestamp
    let date = Date(timeIntervalSince1970: seconds)
    if Calendar.current.isDateInToday(date) {
      return "Last seen today at \(date.formatted(date: .omitted, time: .shortened))"
    }
    if Calendar.current.isDateInYesterday(date) {
      return "Last seen yesterday at \(date.formatted(date: .omitted, time: .shortened))"
    }
    return "Last seen \(date.formatted(date: .abbreviated, time: .shortened))"
  }

  private func isLikelyVoiceTyping(_ user: TypingUser) -> Bool {
    guard let expiresAt = user.expiresAt, expiresAt > 0 else { return false }
    let expiresAtMilliseconds = expiresAt > 10_000_000_000 ? expiresAt : expiresAt * 1000
    return expiresAtMilliseconds - Date().timeIntervalSince1970 * 1000 > 8_000
  }

  private var backSwipeGesture: some Gesture {
    DragGesture(minimumDistance: 18, coordinateSpace: .global)
      .onEnded { value in
        let startsNearLeadingEdge = value.startLocation.x < 32
        let movesRight = value.translation.width > 86
        let mostlyHorizontal = abs(value.translation.width) > abs(value.translation.height) * 1.6

        if startsNearLeadingEdge && movesRight && mostlyHorizontal {
          dismiss()
        }
      }
  }
}

enum ConversationUserCache {
  private static let key = "FoundationChat.ConversationUserCache.displayNames"

  static func displayName(for conversationID: String) -> String? {
    let cache = UserDefaults.standard.dictionary(forKey: key) as? [String: String]
    let value = cache?[conversationID]?.trimmingCharacters(in: .whitespacesAndNewlines)
    return value?.isEmpty == false ? value : nil
  }

  static func setDisplayName(_ displayName: String, for conversationID: String) {
    let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }

    var cache = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    cache[conversationID] = trimmed
    UserDefaults.standard.set(cache, forKey: key)
  }
}

struct MentionSuggestionsView: View {
  let users: [DirectoryUser]
  let onSelect: (DirectoryUser) -> Void

  var body: some View {
    if !users.isEmpty {
      VStack(spacing: 0) {
        ForEach(users) { user in
          Button {
            onSelect(user)
          } label: {
            HStack(spacing: 10) {
              AvatarPlaceholder(initials: initials(for: user.displayName))
                .frame(width: 36, height: 36)
                .scaleEffect(36 / 52)

              VStack(alignment: .leading, spacing: 1) {
                Text(user.displayName)
                  .font(.system(size: 14, weight: .semibold))
                  .foregroundStyle(.primary)
                if let email = user.email, !email.isEmpty {
                  Text(email)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
              }

              Spacer()
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
          }
          .buttonStyle(.plain)
        }
      }
      .background(Color.appElevatedSurface)
      .overlay(alignment: .top) {
        Rectangle().fill(Color.appSeparator).frame(height: 1)
      }
    }
  }

  private func initials(for name: String) -> String {
    let parts = name.split(whereSeparator: { !$0.isLetter }).prefix(2)
    let initials = String(parts.compactMap(\.first)).uppercased()
    return initials.isEmpty ? "U" : initials
  }
}

private struct MessageTimestampDivider: View {
  let date: Date

  private static let formatter: DateFormatter = {
    let formatter = CachedDateFormatters.formatter("d MMM yyyy")
    return formatter
  }()

  private static func title(for date: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(date) {
      return "Today"
    }
    if calendar.isDateInYesterday(date) {
      return "Yesterday"
    }
    return formatter.string(from: date)
  }

  var body: some View {
    Text(Self.title(for: date))
      .font(.system(size: 12, weight: .medium))
      .foregroundStyle(Color.appSecondaryText)
      .padding(.horizontal, 14)
      .padding(.vertical, 5)
      .background(Color.appElevatedSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .stroke(Color.appSeparator, lineWidth: 1)
      )
      .frame(maxWidth: .infinity)
  }
}

private struct AttachmentOptionsSheet: View {
  let onPhotos: () -> Void
  let onCamera: () -> Void
  let onLocation: () -> Void
  let onFiles: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      AttachmentOptionRow(
        icon: "photo.on.rectangle.angled",
        tint: Color(red: 0.66, green: 0.25, blue: 0.95),
        title: "Photos or videos",
        action: onPhotos
      )

      AttachmentOptionRow(
        icon: "camera.fill",
        tint: Color(red: 0.02, green: 0.70, blue: 0.48),
        title: "Camera",
        action: onCamera
      )

      AttachmentOptionRow(
        icon: "location.fill",
        tint: Color(red: 0.06, green: 0.50, blue: 0.95),
        title: "Location",
        action: onLocation
      )

      AttachmentOptionRow(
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

private struct AttachmentOptionRow: View {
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

private struct ReplyComposerPreview: View {
  let message: Message
  let senderName: String
  let onClose: () -> Void

  private var previewText: String {
    let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.isEmpty { return text }
    if message.attachementMimeType?.hasPrefix("image/") == true || message.attachementType == "image" {
      return "Photo"
    }
    if let fileName = message.attachementFileName, !fileName.isEmpty {
      return fileName
    }
    return "Attachment"
  }

  var body: some View {
    HStack(spacing: 10) {
      RoundedRectangle(cornerRadius: 2, style: .continuous)
        .fill(Color(red: 0.05, green: 0.38, blue: 0.79))
        .frame(width: 4, height: 34)

      VStack(alignment: .leading, spacing: 3) {
        Text(senderName)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Color(red: 0.05, green: 0.38, blue: 0.79))
          .lineLimit(1)

        Text(previewText)
          .font(.system(size: 13, weight: .regular))
          .foregroundStyle(Color.appSecondaryText)
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      Button(action: onClose) {
        Image(systemName: "xmark")
          .font(.system(size: 12, weight: .bold))
          .foregroundStyle(Color.appSecondaryText)
          .frame(width: 28, height: 28)
          .background(Color.appFieldBackground, in: Circle())
      }
      .buttonStyle(.plain)
    }
    .padding(.horizontal, 16)
    .frame(height: 54)
    .background(Color.appElevatedSurface)
    .overlay(alignment: .top) {
      Rectangle()
        .fill(Color.appSeparator)
        .frame(height: 1)
    }
  }
}

private struct PendingImageAttachment: Identifiable {
  let id = UUID()
  let data: Data
  let fileName: String
  let mimeType: String
  let attachmentType: String
  let image: UIImage?
  let previewURL: URL?

  var isVideo: Bool {
    attachmentType == "video" || mimeType.hasPrefix("video/")
  }

  var displayKind: String {
    isVideo ? "Video" : "Photo"
  }
}

private struct CapturedChatMedia: Equatable {
  let id = UUID()
  let data: Data
  let fileName: String
  let mimeType: String
  let attachmentType: String
  let image: UIImage?

  static func == (lhs: CapturedChatMedia, rhs: CapturedChatMedia) -> Bool {
    lhs.id == rhs.id
  }
}

private struct ImageAttachmentPreviewView: View {
  let attachment: PendingImageAttachment
  let recipientName: String
  let onCancel: () -> Void
  let onSend: (Data, String) async -> Void

  @State private var caption = ""
  @State private var isSending = false
  @State private var workingImage: UIImage?
  @State private var workingData: Data
  @State private var isCropPresented = false
  @State private var statusMessage: String?
  @State private var previewPlayer: AVPlayer?
  @State private var keyboardHeight: CGFloat = 0
  @FocusState private var isCaptionFocused: Bool

  init(
    attachment: PendingImageAttachment,
    recipientName: String,
    onCancel: @escaping () -> Void,
    onSend: @escaping (Data, String) async -> Void
  ) {
    self.attachment = attachment
    self.recipientName = recipientName
    self.onCancel = onCancel
    self.onSend = onSend
    _workingImage = State(initialValue: attachment.image)
    _workingData = State(initialValue: attachment.data)
  }

  var body: some View {
    GeometryReader { proxy in
      ZStack {
        Color.black
          .ignoresSafeArea(.container)

        VStack(spacing: 0) {
          previewHeader(topInset: max(proxy.safeAreaInsets.top, 44))

          GeometryReader { imageProxy in
            previewMedia
              .frame(width: imageProxy.size.width, height: imageProxy.size.height)
              .clipped()
          }

          previewTools
        }

        if let statusMessage {
          VStack {
            Text(statusMessage)
              .font(.footnote.weight(.semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 14)
              .padding(.vertical, 9)
              .background(Color.appSurface.opacity(0.16), in: Capsule())
              .padding(.top, max(proxy.safeAreaInsets.top, 44) + 72)
            Spacer()
          }
          .transition(.move(edge: .top).combined(with: .opacity))
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        previewComposer
      }
    }
    .preferredColorScheme(.dark)
    .simultaneousGesture(backDismissGesture)
    .fullScreenCover(isPresented: $isCropPresented) {
      if let workingImage {
        ImageCropEditorView(
          image: workingImage,
          onCancel: {
            isCropPresented = false
          },
          onDone: { croppedImage in
            self.workingImage = croppedImage
            workingData = encodedData(for: croppedImage)
            isCropPresented = false
            showStatus("Crop applied")
          }
        )
      }
    }
    .onAppear {
      prepareVideoPreviewIfNeeded()
    }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notification in
      updateKeyboardHeight(from: notification)
    }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
      withAnimation(.easeOut(duration: 0.22)) {
        keyboardHeight = 0
      }
    }
    .onDisappear {
      previewPlayer?.pause()
      previewPlayer = nil
    }
  }

  @ViewBuilder
  private var previewMedia: some View {
    if let workingImage {
      Image(uiImage: workingImage)
        .resizable()
        .scaledToFit()
    } else if let previewPlayer {
      VideoPlayer(player: previewPlayer)
        .onAppear {
          previewPlayer.play()
        }
    } else {
      VStack(spacing: 12) {
        Image(systemName: "video")
          .font(.system(size: 42, weight: .regular))
        Text("Video preview")
          .font(.system(size: 15, weight: .medium))
      }
      .foregroundStyle(.white.opacity(0.72))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func previewHeader(topInset: CGFloat) -> some View {
    HStack(spacing: 12) {
      Button(action: onCancel) {
        Image(systemName: "xmark")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: 44, height: 44)
          .background(Color.appSurface.opacity(0.16), in: Circle())
      }
      .buttonStyle(.plain)
      .disabled(isSending)

      VStack(alignment: .leading, spacing: 2) {
        Text(recipientName)
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(.white)
          .lineLimit(1)

        Text(attachment.displayKind)
          .font(.system(size: 12, weight: .regular))
          .foregroundStyle(.white.opacity(0.68))
      }

      Spacer()
    }
    .padding(.horizontal, 16)
    .padding(.top, topInset + 8)
    .padding(.bottom, 10)
    .background(.ultraThinMaterial.opacity(0.35))
  }

  private var previewComposer: some View {
    HStack(spacing: 12) {
      HStack(spacing: 10) {
        Image(systemName: attachment.isVideo ? "video" : "photo")
          .font(.system(size: 18, weight: .regular))
          .foregroundStyle(.white.opacity(0.86))

        TextField("Add a caption...", text: $caption, axis: .vertical)
          .font(.system(size: 16, weight: .regular))
          .foregroundStyle(.white)
          .tint(.white)
          .lineLimit(1...4)
          .focused($isCaptionFocused)
      }
      .padding(.horizontal, 16)
      .frame(minHeight: 52)
      .background(Color.appSurface.opacity(0.12), in: Capsule())

      Button {
        guard !isSending else { return }
        isSending = true
        Task {
          await onSend(workingData, caption.trimmingCharacters(in: .whitespacesAndNewlines))
          isSending = false
        }
      } label: {
        Group {
          if isSending {
            ProgressView()
              .tint(.white)
          } else {
            Image(systemName: "paperplane.fill")
              .font(.system(size: 19, weight: .semibold))
          }
        }
        .foregroundStyle(.white)
        .frame(width: 54, height: 54)
        .background(Color(red: 0.05, green: 0.70, blue: 0.32), in: Circle())
      }
      .buttonStyle(.plain)
      .disabled(isSending)
    }
    .padding(.horizontal, 16)
    .padding(.top, 12)
    .padding(.bottom, keyboardHeight > 0 ? keyboardHeight + 10 : 18)
    .background(.ultraThinMaterial.opacity(0.45))
    .animation(.easeOut(duration: 0.22), value: keyboardHeight)
  }

  private var previewTools: some View {
    HStack(spacing: 14) {
      PreviewToolButton(icon: "square.and.arrow.down", title: "Save") {
        guard let workingImage else { return }
        UIImageWriteToSavedPhotosAlbum(workingImage, nil, nil, nil)
        showStatus("Saved to Photos")
      }
      .disabled(workingImage == nil)
      .opacity(workingImage == nil ? 0.42 : 1)

      PreviewToolButton(icon: "crop", title: "Crop") {
        guard workingImage != nil else { return }
        isCropPresented = true
      }
      .disabled(workingImage == nil)
      .opacity(workingImage == nil ? 0.42 : 1)

      PreviewToolButton(icon: "pencil.tip", title: "Draw", isEnabled: false) {}
      PreviewToolButton(icon: "textformat", title: "Text", isEnabled: false) {}
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(.ultraThinMaterial.opacity(0.35))
  }

  private func encodedData(for image: UIImage) -> Data {
    if attachment.mimeType == "image/png", let data = image.pngData() {
      return data
    }
    return image.jpegData(compressionQuality: 0.9) ?? workingData
  }

  private func prepareVideoPreviewIfNeeded() {
    guard attachment.isVideo, previewPlayer == nil, let previewURL = attachment.previewURL else { return }
    previewPlayer = AVPlayer(url: previewURL)
  }

  private func showStatus(_ message: String) {
    withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
      statusMessage = message
    }

    Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.5))
      guard statusMessage == message else { return }
      withAnimation(.easeOut(duration: 0.2)) {
        statusMessage = nil
      }
    }
  }

  private func updateKeyboardHeight(from notification: Notification) {
    guard
      let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    else { return }
    let screenHeight = UIScreen.main.bounds.height
    let height = max(0, screenHeight - frame.minY)
    withAnimation(.easeOut(duration: 0.22)) {
      keyboardHeight = height
    }
  }

  private var backDismissGesture: some Gesture {
    DragGesture(minimumDistance: 18, coordinateSpace: .local)
      .onEnded { value in
        guard !isSending else { return }
        guard value.startLocation.x < 44 else { return }
        guard value.translation.width > 90, abs(value.translation.height) < 80 else { return }
        onCancel()
      }
  }
}

private struct PreviewToolButton: View {
  let icon: String
  let title: String
  var isEnabled = true
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      VStack(spacing: 4) {
        Image(systemName: icon)
          .font(.system(size: 17, weight: .semibold))
          .frame(width: 34, height: 34)
          .background(Color.appSurface.opacity(0.13), in: Circle())
        Text(title)
          .font(.system(size: 11, weight: .medium))
      }
      .foregroundStyle(.white.opacity(0.86))
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.plain)
    .disabled(!isEnabled)
    .opacity(isEnabled ? 1 : 0.42)
  }
}

private struct ImageCropEditorView: View {
  let image: UIImage
  let onCancel: () -> Void
  let onDone: (UIImage) -> Void

  @State private var scale: CGFloat = 1
  @State private var lastScale: CGFloat = 1
  @State private var offset: CGSize = .zero
  @State private var lastOffset: CGSize = .zero

  var body: some View {
    GeometryReader { proxy in
      let cropSize = cropSize(in: proxy.size)

      VStack(spacing: 0) {
        HStack {
          Button {
            onCancel()
          } label: {
            Text("Cancel")
              .frame(minWidth: 72, minHeight: 44, alignment: .leading)
          }
          .buttonStyle(.plain)
          .foregroundStyle(.white)
          .contentShape(Rectangle())

          Spacer()

          Text("Crop")
            .font(.headline)
            .foregroundStyle(.white)

          Spacer()

          Button {
            if let croppedImage = renderCroppedImage(cropSize: cropSize) {
              onDone(croppedImage)
            } else {
              onCancel()
            }
          } label: {
            Text("Done")
              .fontWeight(.semibold)
              .frame(minWidth: 72, minHeight: 44, alignment: .trailing)
          }
          .buttonStyle(.plain)
          .foregroundStyle(Color(red: 0.2, green: 0.7, blue: 1))
          .contentShape(Rectangle())
        }
        .padding(.horizontal, 18)
        .padding(.top, max(proxy.safeAreaInsets.top, 44) + 6)
        .padding(.bottom, 16)
        .background(Color.black.opacity(0.92))
        .zIndex(2)

        Spacer(minLength: 20)

        CropCanvasView(
          image: image,
          scale: scale,
          offset: offset,
          cropSize: cropSize,
          showsGrid: true
        )
        .gesture(dragGesture)
        .simultaneousGesture(magnificationGesture)

        Spacer(minLength: 20)

        Text("Pinch to zoom and drag to reposition")
          .font(.footnote)
          .foregroundStyle(.white.opacity(0.72))
          .padding(.bottom, proxy.safeAreaInsets.bottom + 20)
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
      .background(Color.black.ignoresSafeArea())
    }
    .preferredColorScheme(.dark)
  }

  private var dragGesture: some Gesture {
    DragGesture()
      .onChanged { value in
        offset = CGSize(
          width: lastOffset.width + value.translation.width,
          height: lastOffset.height + value.translation.height
        )
      }
      .onEnded { _ in
        lastOffset = offset
      }
  }

  private var magnificationGesture: some Gesture {
    MagnificationGesture()
      .onChanged { value in
        scale = min(max(lastScale * value, 1), 5)
      }
      .onEnded { _ in
        lastScale = scale
      }
  }

  private func cropSize(in size: CGSize) -> CGFloat {
    max(220, min(size.width - 32, size.height - 230, 420))
  }

  @MainActor
  private func renderCroppedImage(cropSize: CGFloat) -> UIImage? {
    let renderer = ImageRenderer(
      content: CropCanvasView(
        image: image,
        scale: scale,
        offset: offset,
        cropSize: cropSize,
        showsGrid: false
      )
    )
    renderer.scale = UIScreen.main.scale
    return renderer.uiImage
  }
}

private struct CropCanvasView: View {
  let image: UIImage
  let scale: CGFloat
  let offset: CGSize
  let cropSize: CGFloat
  let showsGrid: Bool

  var body: some View {
    ZStack {
      Color.black

      Image(uiImage: image)
        .resizable()
        .scaledToFill()
        .frame(width: cropSize, height: cropSize)
        .scaleEffect(scale)
        .offset(offset)

      if showsGrid {
        cropOverlay
      }
    }
    .frame(width: cropSize, height: cropSize)
    .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 2, style: .continuous)
        .stroke(Color.white.opacity(0.92), lineWidth: 1.5)
    )
  }

  private var cropOverlay: some View {
    ZStack {
      ForEach([cropSize / 3, cropSize * 2 / 3], id: \.self) { position in
        Rectangle()
          .fill(Color.appSurface.opacity(0.45))
          .frame(width: 1)
          .offset(x: position - cropSize / 2)

        Rectangle()
          .fill(Color.appSurface.opacity(0.45))
          .frame(height: 1)
          .offset(y: position - cropSize / 2)
      }
    }
  }
}

private struct ForwardMessageSheet: View {
  let messages: [Message]
  let conversations: [Conversation]
  let channels: [ChannelSummary]
  let currentConversationID: String?
  let onCancel: () -> Void
  let onForward: ([Conversation], [ChannelSummary]) async -> Void

  @State private var searchText = ""
  @State private var selectedConversationIDs: Set<String> = []
  @State private var selectedChannelIDs: Set<String> = []
  @State private var isForwarding = false

  private var filteredConversations: [Conversation] {
    let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !trimmedSearch.isEmpty else { return conversations }

    return conversations.filter { conversation in
      [
        conversation.participantDisplayName,
        conversation.summary,
        conversation.sortedMessages.last?.content
      ]
      .compactMap { $0?.lowercased() }
      .joined(separator: " ")
      .contains(trimmedSearch)
    }
  }

  private var filteredChannels: [ChannelSummary] {
    let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !trimmedSearch.isEmpty else { return channels }
    return channels.filter { $0.name.lowercased().contains(trimmedSearch) }
  }

  private var selectedConversations: [Conversation] {
    conversations.filter { conversation in
      guard let remoteID = conversation.remoteConversationID else { return false }
      return selectedConversationIDs.contains(remoteID)
    }
  }

  private var selectedChannels: [ChannelSummary] {
    channels.filter { selectedChannelIDs.contains($0.id) }
  }

  private var hasSelection: Bool {
    !selectedConversationIDs.isEmpty || !selectedChannelIDs.isEmpty
  }

  private var previewText: String {
    guard messages.count == 1, let message = messages.first else {
      return "\(messages.count) messages"
    }
    let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.isEmpty { return text }
    if message.attachementMimeType?.hasPrefix("image/") == true || message.attachementType == "image" {
      return "Photo"
    }
    if message.attachementMimeType?.hasPrefix("video/") == true || message.attachementType == "video" {
      return "Video"
    }
    if message.attachementType == "audio" {
      return "Voice message"
    }
    return message.attachementFileName ?? "Message"
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          HStack(spacing: 10) {
            Image(systemName: "arrowshape.turn.up.right.fill")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(Color(red: 0.05, green: 0.38, blue: 0.79))
              .frame(width: 30, height: 30)
              .background(Color.adaptiveTint(red: 0.91, green: 0.95, blue: 1.0), in: Circle())

            Text(previewText)
              .font(.system(size: 14, weight: .regular))
              .foregroundStyle(Color.appSecondaryText)
              .lineLimit(2)
          }
          .padding(.vertical, 4)
        }

        Section("Forward to") {
          ForEach(filteredConversations, id: \.persistentModelID) { conversation in
            Button {
              toggle(conversation)
            } label: {
              HStack(spacing: 12) {
                Circle()
                  .fill(Color(red: 0.87, green: 0.91, blue: 0.98))
                  .frame(width: 38, height: 38)
                  .overlay {
                    Text(String(title(for: conversation).prefix(1)).uppercased())
                      .font(.system(size: 15, weight: .semibold))
                      .foregroundStyle(Color(red: 0.05, green: 0.38, blue: 0.79))
                  }

                VStack(alignment: .leading, spacing: 3) {
                  Text(title(for: conversation))
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                  Text(subtitle(for: conversation))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer()

                Image(systemName: isSelected(conversation) ? "checkmark.circle.fill" : "circle")
                  .font(.system(size: 22, weight: .semibold))
                  .foregroundStyle(isSelected(conversation) ? Color(red: 0.05, green: 0.38, blue: 0.79) : Color.secondary.opacity(0.45))
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }

        if !filteredChannels.isEmpty {
          Section("Channels") {
            ForEach(filteredChannels, id: \.id) { channel in
              Button {
                toggle(channel)
              } label: {
                HStack(spacing: 12) {
                  Circle()
                    .fill(Color(red: 0.87, green: 0.91, blue: 0.98))
                    .frame(width: 38, height: 38)
                    .overlay {
                      Image(systemName: "number")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(red: 0.05, green: 0.38, blue: 0.79))
                    }

                  VStack(alignment: .leading, spacing: 3) {
                    Text(channel.name)
                      .font(.system(size: 16, weight: .medium))
                      .foregroundStyle(.primary)
                      .lineLimit(1)

                    Text(subtitle(for: channel))
                      .font(.system(size: 12))
                      .foregroundStyle(.secondary)
                      .lineLimit(1)
                  }

                  Spacer()

                  Image(systemName: isSelected(channel) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(isSelected(channel) ? Color(red: 0.05, green: 0.38, blue: 0.79) : Color.secondary.opacity(0.45))
                }
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
            }
          }
        }
      }
      .searchable(
        text: $searchText,
        placement: .navigationBarDrawer(displayMode: .always),
        prompt: "Search chats"
      )
      .navigationTitle(messages.count == 1 ? "Forward Message" : "Forward Messages")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Cancel", action: onCancel)
            .disabled(isForwarding)
        }

        ToolbarItem(placement: .topBarTrailing) {
          Button {
            isForwarding = true
            Task {
              await onForward(selectedConversations, selectedChannels)
              isForwarding = false
            }
          } label: {
            if isForwarding {
              ProgressView()
            } else {
              Text("Send")
                .fontWeight(.semibold)
            }
          }
          .disabled(!hasSelection || isForwarding)
        }
      }
    }
  }

  private func title(for conversation: Conversation) -> String {
    conversation.participantDisplayName ?? conversation.summary ?? "Conversation"
  }

  private func subtitle(for conversation: Conversation) -> String {
    if conversation.remoteConversationID == currentConversationID {
      return "Current chat"
    }
    return conversation.sortedMessages.last?.content.nilIfBlank ?? "Direct message"
  }

  private func subtitle(for channel: ChannelSummary) -> String {
    let type = channel.type?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !type.isEmpty else { return "Channel" }
    return type.prefix(1).uppercased() + String(type.dropFirst())
  }

  private func isSelected(_ conversation: Conversation) -> Bool {
    guard let remoteID = conversation.remoteConversationID else { return false }
    return selectedConversationIDs.contains(remoteID)
  }

  private func isSelected(_ channel: ChannelSummary) -> Bool {
    selectedChannelIDs.contains(channel.id)
  }

  private func toggle(_ conversation: Conversation) {
    guard let remoteID = conversation.remoteConversationID else { return }
    if selectedConversationIDs.contains(remoteID) {
      selectedConversationIDs.remove(remoteID)
    } else {
      selectedConversationIDs.insert(remoteID)
    }
  }

  private func toggle(_ channel: ChannelSummary) {
    if selectedChannelIDs.contains(channel.id) {
      selectedChannelIDs.remove(channel.id)
    } else {
      selectedChannelIDs.insert(channel.id)
    }
  }
}

private struct MessageReactionOverlay: View {
  let message: Message
  let isOutgoing: Bool
  let onDismiss: () -> Void
  let onReply: () -> Void
  let onForward: () -> Void
  let onSelect: () -> Void
  let onCopy: () -> Void
  let onInfo: () -> Void
  let onReact: (String) -> Void
  let onMoreEmojis: () -> Void
  let onDelete: () -> Void

  var body: some View {
    ZStack {
      Rectangle()
        .fill(.regularMaterial)
        .ignoresSafeArea()
        .onTapGesture(perform: onDismiss)

      Color.black.opacity(0.18)
        .ignoresSafeArea()
        .allowsHitTesting(false)

      VStack(spacing: 12) {
        ReactionPreviewBubble(message: message, isOutgoing: isOutgoing)
          .transition(.scale(scale: 0.96).combined(with: .opacity))

        ReactionActionMenu(
          message: message,
          reactions: decodedReactions,
          onReply: {
            onReply()
            onDismiss()
          },
          onForward: {
            onForward()
            onDismiss()
          },
          onSelect: {
            onSelect()
            onDismiss()
          },
          onCopy: {
            onCopy()
            onDismiss()
          },
          onInfo: {
            onInfo()
            onDismiss()
          },
          onReact: { emoji in
            onReact(emoji)
            onDismiss()
          },
          onMoreEmojis: onMoreEmojis,
          onDelete: {
            onDelete()
            onDismiss()
          },
          onDismiss: onDismiss
        )
      }
      .padding(.horizontal, 16)
      .frame(maxWidth: .infinity)
    }
    .transition(.opacity)
  }

  private var decodedReactions: [MessageReactionInfo] {
    guard let summary = message.reactionSummary, !summary.isEmpty else { return [] }
    return summary.split(separator: "|").compactMap { item in
      let parts = item.split(separator: ",", omittingEmptySubsequences: false)
      guard parts.count >= 3, let count = Int(parts[1]) else { return nil }
      return MessageReactionInfo(emoji: String(parts[0]), count: count, hasReacted: parts[2] == "1")
    }
  }
}

private extension String {
  var nilIfBlank: String? {
    let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

private struct ReactionActionMenu: View {
  let message: Message
  let reactions: [MessageReactionInfo]
  let onReply: () -> Void
  let onForward: () -> Void
  let onSelect: () -> Void
  let onCopy: () -> Void
  let onInfo: () -> Void
  let onReact: (String) -> Void
  let onMoreEmojis: () -> Void
  let onDelete: () -> Void
  let onDismiss: () -> Void

  private let quickEmojis = ["❤️", "👍", "😂", "😮", "😢", "🙏"]

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        ForEach(quickEmojis, id: \.self) { emoji in
          Button {
            onReact(emoji)
          } label: {
            Text(emoji)
              .font(.system(size: 24))
              .frame(width: 34, height: 34)
              .background(reactions.first(where: { $0.emoji == emoji })?.hasReacted == true ? Color.white.opacity(0.22) : Color.clear, in: Circle())
          }
          .buttonStyle(.plain)
        }

        Button {
          onMoreEmojis()
        } label: {
          Image(systemName: "plus")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(Color.appSurface.opacity(0.16), in: Circle())
        }
        .buttonStyle(.plain)
      }
      .padding(.bottom, 10)

      ReactionActionRow(icon: "arrowshape.turn.up.left", title: "Reply", tint: .white, action: onReply)
      ReactionActionRow(icon: "arrowshape.turn.up.right", title: "Forward", tint: .white, action: onForward)
      ReactionActionRow(icon: "checkmark.circle", title: "Select", tint: .white, action: onSelect)
      ReactionActionRow(icon: "info.circle", title: "Info", tint: .white, action: onInfo)
      ReactionActionRow(icon: "doc.on.doc", title: "Copy", tint: .white, action: onCopy)
        .disabled(message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .opacity(message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
      ForEach(reactions.filter(\.hasReacted)) { reaction in
        ReactionActionRow(icon: "minus.circle", title: "Remove \(reaction.emoji)", tint: .white, action: { onReact(reaction.emoji) })
      }
      ReactionActionRow(icon: "trash", title: "Delete", tint: Color(red: 1.0, green: 0.36, blue: 0.45), action: onDelete)
    }
    .padding(.horizontal, 26)
    .padding(.vertical, 16)
    .frame(maxWidth: 290)
    .background(Color.black.opacity(0.66), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    .shadow(color: .black.opacity(0.2), radius: 24, y: 12)
  }
}

private struct ReactionActionRow: View {
  let icon: String
  let title: String
  let tint: Color
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 18) {
        Image(systemName: icon)
          .font(.system(size: 18, weight: .regular))
          .frame(width: 24)

        Text(title)
          .font(.system(size: 18, weight: .regular))

        Spacer(minLength: 0)
      }
      .foregroundStyle(tint)
      .frame(height: 44)
    }
    .buttonStyle(.plain)
  }
}

private struct ReactionPreviewBubble: View {
  let message: Message
  let isOutgoing: Bool

  private var previewText: String {
    let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.isEmpty { return text }
    if message.attachementMimeType?.hasPrefix("image/") == true || message.attachementType == "image" {
      return "Photo"
    }
    if let fileName = message.attachementFileName, !fileName.isEmpty {
      return fileName
    }
    return "Message"
  }

  var body: some View {
    Text(previewText)
      .font(.system(size: 15, weight: .regular))
      .foregroundStyle(isOutgoing ? .white : Color.appPrimaryText)
      .lineLimit(4)
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .frame(maxWidth: 260, alignment: .leading)
      .background(isOutgoing ? Color(red: 0.05, green: 0.38, blue: 0.79) : Color.appSurface)
      .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .stroke(isOutgoing ? Color.white.opacity(0.16) : Color.appSeparator, lineWidth: 1)
      )
      .shadow(color: .black.opacity(0.2), radius: 18, y: 8)
      .frame(maxWidth: .infinity, alignment: isOutgoing ? .trailing : .leading)
      .padding(.horizontal, 28)
  }
}

private struct MessageInfoSheet: View {
  let message: Message
  let senderName: String
  let isMine: Bool
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section {
          VStack(alignment: .leading, spacing: 8) {
            Text(previewText)
              .font(.system(size: 16, weight: .semibold))
              .lineLimit(4)
            if let error = message.deliveryError, message.deliveryState == "failed" {
              Text(error)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.red)
            }
          }
          .padding(.vertical, 4)
        }

        Section("Details") {
          infoRow("Sender", isMine ? "You" : senderName)
          infoRow("Sent", message.timestamp.formatted(date: .abbreviated, time: .shortened))
          infoRow("Status", statusText)
          infoRow("Replies", message.replyToRemoteMessageID == nil ? "No reply" : "Reply message")
          infoRow("Attachments", attachmentCountText)
        }
      }
      .navigationTitle("Message Info")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
  }

  private var previewText: String {
    if message.isDeleted { return "This message was deleted" }
    if ChatLocationPayload(messageBody: message.content) != nil { return "Location" }
    let content = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
    if !content.isEmpty { return content }
    if let title = message.attachementTitle, !title.isEmpty { return title }
    if let fileName = message.attachementFileName, !fileName.isEmpty { return fileName }
    return "Message"
  }

  private var statusText: String {
    if message.isDeleted { return "Deleted" }
    if message.deliveryState == "failed" { return "Not sent" }
    if message.deliveryState == "pending" || message.remoteMessageID == nil { return "Pending" }
    return "Delivered"
  }

  private var attachmentCountText: String {
    let hasAttachment = message.attachementType != nil
      || message.attachementMimeType != nil
      || message.attachementURL != nil
      || message.attachementFileName != nil
    return hasAttachment ? "1" : "0"
  }

  private func infoRow(_ title: String, _ value: String) -> some View {
    HStack {
      Text(title)
        .foregroundStyle(.secondary)
      Spacer()
      Text(value)
        .multilineTextAlignment(.trailing)
    }
  }
}

extension ConversationDetailView {
  @MainActor
  private func handleCapturedCameraMedia(_ media: CapturedChatMedia) async {
    defer { capturedCameraMedia = nil }

    pendingImageAttachment = PendingImageAttachment(
      data: media.data,
      fileName: media.fileName,
      mimeType: media.mimeType,
      attachmentType: media.attachmentType,
      image: media.image,
      previewURL: localAttachmentPreviewURL(data: media.data, fileName: media.fileName)
    )
  }

  @MainActor
  private func handleSelectedMedia(_ item: PhotosPickerItem) async {
    do {
      guard let mediaData = try await item.loadTransferable(type: Data.self) else { return }
      let contentType = item.supportedContentTypes.first
      let isVideo = contentType?.conforms(to: .movie) == true
      let attachmentType = isVideo ? "video" : "image"
      let mimeType = contentType?.preferredMIMEType ?? (isVideo ? "video/mp4" : "image/jpeg")
      let fileExtension = contentType?.preferredFilenameExtension ?? (isVideo ? "mp4" : "jpg")
      let fileNamePrefix = isVideo ? "Video" : "Image"
      let fileName = "\(fileNamePrefix)-\(Int(Date().timeIntervalSince1970)).\(fileExtension)"

      if !isVideo, let image = UIImage(data: mediaData) {
        let uploadData = image.chatCompressedJPEGData() ?? mediaData
        let fileName = "\(fileNamePrefix)-\(Int(Date().timeIntervalSince1970)).jpg"
        pendingImageAttachment = PendingImageAttachment(
          data: uploadData,
          fileName: fileName,
          mimeType: "image/jpeg",
          attachmentType: attachmentType,
          image: image,
          previewURL: localAttachmentPreviewURL(data: uploadData, fileName: fileName)
        )
        selectedPhotoItem = nil
        return
      }

      pendingImageAttachment = PendingImageAttachment(
        data: mediaData,
        fileName: fileName,
        mimeType: mimeType,
        attachmentType: attachmentType,
        image: nil,
        previewURL: localAttachmentPreviewURL(data: mediaData, fileName: fileName)
      )
    } catch {
      conversation.messages.append(
        Message(
          content: "Failed to load selected media: \(error.localizedDescription)",
          role: .system,
          timestamp: Date()
        )
      )
      try? modelContext.save()
    }

    selectedPhotoItem = nil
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
          conversation.messages.append(
            Message(
              content: "\(fileURL.lastPathComponent) is larger than 15 MB.",
              role: .system,
              timestamp: Date()
            )
          )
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

        if urls.count == 1, attachmentType == "image", let image = UIImage(data: fileData) {
          pendingImageAttachment = PendingImageAttachment(
            data: fileData,
            fileName: fileURL.lastPathComponent,
            mimeType: mimeType,
            attachmentType: attachmentType,
            image: image,
            previewURL: localAttachmentPreviewURL(data: fileData, fileName: fileURL.lastPathComponent)
          )
          return
        }

        if urls.count == 1, attachmentType == "video" {
          pendingImageAttachment = PendingImageAttachment(
            data: fileData,
            fileName: fileURL.lastPathComponent,
            mimeType: mimeType,
            attachmentType: attachmentType,
            image: nil,
            previewURL: localAttachmentPreviewURL(data: fileData, fileName: fileURL.lastPathComponent)
          )
          return
        }

        await sendAttachment(
          data: fileData,
          fileName: fileURL.lastPathComponent,
          mimeType: mimeType,
          attachmentType: attachmentType,
          attachmentTitle: attachmentType == "file" ? fileURL.lastPathComponent : nil,
          attachmentDescription: nil
        )
      }
    } catch {
      conversation.messages.append(
        Message(
          content: "Failed to import file: \(error.localizedDescription)",
          role: .system,
          timestamp: Date()
        )
      )
      try? modelContext.save()
    }
  }

  @MainActor
  private func startVoiceRecording() async {
    guard !isVoiceRecording, pendingVoicePreviewURL == nil else { return }

    let granted = await requestMicrophonePermission()
    guard granted else {
      conversation.messages.append(
        Message(
          content: "Microphone permission is required to record voice messages.",
          role: .system,
          timestamp: Date()
        )
      )
      try? modelContext.save()
      return
    }

    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker])
      try session.setActive(true)

      let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("Voice-\(Int(Date().timeIntervalSince1970)).m4a")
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
      startVoiceRecordingTimer()
      startVoiceTypingBroadcast()
      isInputFocused = false
    } catch {
      conversation.messages.append(
        Message(
          content: "Failed to start voice recording: \(error.localizedDescription)",
          role: .system,
          timestamp: Date()
        )
      )
      try? modelContext.save()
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
    let duration = pendingVoicePreviewDuration
    pendingVoicePreviewURL = nil
    pendingVoicePreviewDuration = nil

    do {
      let data = try Data(contentsOf: url)
      guard !data.isEmpty else { return }
      await sendAttachment(
        data: data,
        fileName: url.lastPathComponent,
        mimeType: "audio/m4a",
        attachmentType: "audio",
        attachmentTitle: "Voice message",
        attachmentDescription: duration.map { "duration:\($0)" }
      )
      try? FileManager.default.removeItem(at: url)
    } catch {
      conversation.messages.append(
        Message(
          content: "Failed to send voice message: \(error.localizedDescription)",
          role: .system,
          timestamp: Date()
        )
      )
      try? modelContext.save()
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
    guard let remoteConversationID = conversation.remoteConversationID else { return }
    voiceTypingTask?.cancel()
    voiceTypingTask = Task { @MainActor in
      while !Task.isCancelled {
        do {
          try await authStore.setTypingIndicator(conversationId: remoteConversationID)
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

  @MainActor
  private func sendAttachment(
    data: Data,
    fileName: String,
    mimeType: String,
    attachmentType: String,
    attachmentTitle: String?,
    attachmentDescription: String?,
    caption: String = ""
  ) async {
    guard let remoteConversationID = conversation.remoteConversationID else {
      conversation.messages.append(
        Message(
          content: "Unable to attach file before conversation is ready.",
          role: .system,
          timestamp: Date()
        )
      )
      try? modelContext.save()
      return
    }

    let messageContent = caption.trimmingCharacters(in: .whitespacesAndNewlines)
    let localPreviewURL = localAttachmentPreviewURL(data: data, fileName: fileName)
    let localPlaceholderMessage = Message(
      content: messageContent,
      role: .user,
      timestamp: Date(),
      senderStackUserId: authStore.viewer?.subject,
      attachementType: attachmentType,
      attachementFileName: fileName,
      attachementMimeType: mimeType,
      attachementFileSize: data.count,
      attachementTitle: attachmentTitle,
      attachementDescription: attachmentDescription,
      attachementURL: localPreviewURL?.absoluteString,
      deliveryState: "pending",
      pendingConversationID: remoteConversationID
    )
    conversation.messages.append(localPlaceholderMessage)
    try? modelContext.save()

    do {
      let storageId = try await authStore.uploadChatAttachmentData(data, mimeType: mimeType)
      let savedMessage = try await authStore.sendMessage(
        conversationID: remoteConversationID,
        role: .user,
        content: messageContent,
        attachmentType: attachmentType,
        attachmentStorageId: storageId,
        attachmentFileName: fileName,
        attachmentMimeType: mimeType,
        attachmentFileSize: data.count,
        attachmentTitle: attachmentTitle,
        attachmentDescription: attachmentDescription
      )
      sync(savedMessage: savedMessage, into: localPlaceholderMessage)
    } catch {
      localPlaceholderMessage.deliveryState = "failed"
      localPlaceholderMessage.deliveryError = "Failed to upload attachment: \(error.localizedDescription)"
    }

    withAnimation {
      scrollPosition.scrollTo(edge: .bottom)
    }
    try? modelContext.save()
  }

  @MainActor
  private func forward(_ messages: [Message], to targets: [Conversation]) async {
    for message in messages where !message.isDeleted {
      await forward(message, to: targets)
    }
  }

  @MainActor
  private func forward(_ message: Message, to targets: [Conversation]) async {
    guard !message.isDeleted, !targets.isEmpty else { return }

    for target in targets {
      guard let targetConversationID = target.remoteConversationID?.trimmingCharacters(in: .whitespacesAndNewlines),
        !targetConversationID.isEmpty
      else { continue }

      let content = message.content == "This message was deleted" ? "" : message.content
      let localForward = Message(
        content: content,
        role: .user,
        timestamp: Date(),
        senderStackUserId: authStore.viewer?.subject,
        attachementType: message.attachementType,
        attachementFileName: message.attachementFileName,
        attachementMimeType: message.attachementMimeType,
        attachementFileSize: message.attachementFileSize,
        attachementTitle: message.attachementTitle,
        attachementDescription: message.attachementDescription,
        attachementThumbnail: message.attachementThumbnail,
        attachementURL: message.attachementURL
      )
      target.messages.append(localForward)
      try? modelContext.save()

      do {
        if let attachmentData = try await forwardedAttachmentData(from: message),
          let fileName = message.attachementFileName,
          let mimeType = message.attachementMimeType ?? message.attachementType
        {
          let storageId = try await authStore.uploadChatAttachmentData(
            attachmentData,
            mimeType: mimeType
          )
          let savedMessage = try await authStore.sendMessage(
            conversationID: targetConversationID,
            role: .user,
            content: content,
            attachmentType: message.attachementType,
            attachmentStorageId: storageId,
            attachmentFileName: fileName,
            attachmentMimeType: mimeType,
            attachmentFileSize: attachmentData.count,
            attachmentTitle: message.attachementTitle,
            attachmentDescription: message.attachementDescription
          )
          sync(savedMessage: savedMessage, into: localForward)
        } else {
          let savedMessage = try await authStore.sendMessage(
            conversationID: targetConversationID,
            role: .user,
            content: content
          )
          sync(savedMessage: savedMessage, into: localForward)
        }
      } catch {
        target.messages.removeAll(where: { $0 === localForward })
        if target === conversation {
          conversation.messages.append(
            Message(
              content: "Failed to forward message: \(error.localizedDescription)",
              role: .system,
              timestamp: Date()
            )
          )
        }
      }
    }

    withAnimation {
      scrollPosition.scrollTo(edge: .bottom)
    }
    try? modelContext.save()
  }

  private func forward(_ messages: [Message], toChannels targets: [ChannelSummary]) async {
    guard !targets.isEmpty else { return }
    for message in messages where !message.isDeleted {
      await forward(message, toChannels: targets)
    }
  }

  @MainActor
  private func forward(_ message: Message, toChannels targets: [ChannelSummary]) async {
    guard !message.isDeleted, !targets.isEmpty else { return }

    let content = message.content == "This message was deleted" ? "" : message.content

    for channel in targets {
      do {
        if let attachmentData = try await forwardedAttachmentData(from: message),
          let fileName = message.attachementFileName,
          let mimeType = message.attachementMimeType ?? message.attachementType
        {
          let storageId = try await authStore.uploadChatAttachmentData(
            attachmentData,
            mimeType: mimeType
          )
          _ = try await authStore.sendChannelMessage(
            channelID: channel.id,
            content: content,
            attachments: [[
              "storageId": storageId,
              "fileName": fileName,
              "fileType": mimeType,
              "fileSize": attachmentData.count
            ]]
          )
        } else {
          _ = try await authStore.sendChannelMessage(
            channelID: channel.id,
            content: content
          )
        }
      } catch {
        // Surface the failure in the current thread, mirroring the
        // conversation-forward error path. Channel threads live in a
        // separate view, so there is no local echo to roll back.
        conversation.messages.append(
          Message(
            content: "Failed to forward message: \(error.localizedDescription)",
            role: .system,
            timestamp: Date()
          )
        )
        try? modelContext.save()
      }
    }
  }

  private func forwardedAttachmentData(from message: Message) async throws -> Data? {
    guard
      message.attachementType != nil || message.attachementMimeType != nil,
      let rawURL = message.attachementURL,
      let url = URL(string: rawURL)
    else { return nil }

    if url.isFileURL {
      return try Data(contentsOf: url)
    }

    let (data, response) = try await URLSession.shared.data(from: url)
    if let httpResponse = response as? HTTPURLResponse,
      !(200..<300).contains(httpResponse.statusCode)
    {
      return nil
    }
    return data
  }

  @MainActor
  private func startConversationStatusSubscription() {
    guard shouldRefreshChat else { return }
    guard let remoteConversationID = conversation.remoteConversationID else { return }

    conversationStatusSubscription?.cancel()
    do {
      conversationStatusSubscription = try authStore
        .subscribeConversations()
        .receive(on: DispatchQueue.main)
        .sink(
          receiveCompletion: { completion in
            guard case .failure = completion else { return }
            Task { @MainActor in
              try? await Task.sleep(for: .seconds(1))
              startConversationStatusSubscription()
            }
          },
          receiveValue: { remoteConversations in
            guard
              let remoteConversation = remoteConversations?.first(where: {
                $0.id == remoteConversationID
              })
            else { return }
            conversation.unreadCount = remoteConversation.unreadCountValue
            conversation.otherParticipantLastReadAt = remoteConversation.otherParticipantLastReadDate
            remoteParticipants = remoteConversation.participants ?? []
            remoteOtherParticipant = remoteConversation.otherParticipant
            cacheConversationUserData(from: remoteConversation)
            Task { @MainActor in
              await refreshConversationPresence()
            }
            try? modelContext.save()
          }
        )
    } catch {
      conversationStatusSubscription = nil
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(1))
        startConversationStatusSubscription()
      }
    }
  }

  @MainActor
  private func startMessagesSubscription() {
    guard shouldRefreshChat else { return }
    guard let remoteConversationID = conversation.remoteConversationID else { return }

    messagesSubscription?.cancel()
    do {
      messagesSubscription = try authStore
        .subscribeMessages(conversationID: remoteConversationID)
        .receive(on: DispatchQueue.main)
        .sink(
          receiveCompletion: { completion in
            guard case let .failure(error) = completion else { return }
            conversation.messages.append(
              Message(
                content: "Failed to load messages: \(error.localizedDescription)",
                role: .system,
                timestamp: Date()
              )
            )
            try? modelContext.save()
            Task { @MainActor in
              try? await Task.sleep(for: .seconds(1))
              startMessagesSubscription()
            }
          },
          receiveValue: { remoteMessages in
            guard let messages = remoteMessages else { return }
            applyRemoteMessages(messages)
            markConversationAsSeenIfNeeded(messages)
            try? modelContext.save()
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
  private func startPolling() {
    guard shouldRefreshChat, let remoteConversationID = conversation.remoteConversationID else { return }
    pollingTask?.cancel()
    pollingTask = Task { @MainActor in
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      while !Task.isCancelled && shouldRefreshChat {
        if let token = authStore.currentSession?.token,
           await ChatPollingBackoff.shared.isLimited(token: token) {
          do { try await Task.sleep(for: .seconds(3)) } catch { return }
          continue
        }
        guard !Task.isCancelled, shouldRefreshChat else { return }
        do {
          let latestMessages = try await authStore.fetchMessages(conversationID: remoteConversationID)
          guard !Task.isCancelled, shouldRefreshChat else { return }
          let previousCount = conversation.messages.count
          applyRemoteMessages(latestMessages)
          markConversationAsSeenIfNeeded(latestMessages)
          if conversation.messages.count > previousCount {
            withAnimation {
              scrollPosition.scrollTo(edge: .bottom)
            }
            try? modelContext.save()
          }
        } catch {
          guard !Task.isCancelled, shouldRefreshChat else { return }
          do {
            let newMessages = try await authStore.pollMessages(conversationId: remoteConversationID, after: lastPollTimestamp)
            if !newMessages.isEmpty {
              applyRemoteMessages(newMessages)
              markConversationAsSeenIfNeeded(newMessages)
              if let last = newMessages.last?._creationTime {
                lastPollTimestamp = last
              }
              try? modelContext.save()
            }
          } catch {
            // Keep the open chat usable if the network has a transient failure.
          }
        }
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
      }
    }
  }

  @MainActor
  private func stopChatReads() {
    messagesSubscription?.cancel()
    messagesSubscription = nil
    conversationStatusSubscription?.cancel()
    conversationStatusSubscription = nil
    pollingTask?.cancel()
    pollingTask = nil
    typingPollTask?.cancel()
    typingPollTask = nil
    presencePollTask?.cancel()
    presencePollTask = nil
  }

  private func streamNewMessage() async {
    let userInput = newMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !userInput.isEmpty else { return }

    let parentMessage = replyTarget
    let parentMessageId = parentMessage?.remoteMessageID
    let parentPreview = parentMessage.map { replyPreviewText(for: $0) }
    let parentSenderName = parentMessage.map { replySenderName(for: $0) }

    let localUserMessage = Message(
      content: userInput,
      role: .user,
      timestamp: Date(),
      senderStackUserId: authStore.viewer?.subject,
      replyToRemoteMessageID: parentMessageId,
      replyPreviewText: parentPreview,
      replySenderName: parentSenderName,
      deliveryState: "pending",
      pendingConversationID: conversation.remoteConversationID,
      pendingParentMessageID: parentMessageId,
      pendingMentionedStaffIds: mentionedStaffIds(in: userInput).joined(separator: ",")
    )
    conversation.messages.append(localUserMessage)
    try? modelContext.save()
    newMessage = ""
    replyTarget = nil
    lastTypingSignalAt = nil
    typingExpiryTask?.cancel()

    if let remoteConversationID = conversation.remoteConversationID {
      do {
        let savedMessage = try await authStore.sendMessage(
          conversationID: remoteConversationID,
          role: .user,
          content: userInput,
          parentMessageId: parentMessageId,
          mentionedStaffIds: mentionedStaffIds(in: userInput)
        )
        sync(savedMessage: savedMessage, into: localUserMessage)
      } catch {
        localUserMessage.deliveryState = "failed"
        localUserMessage.deliveryError = error.localizedDescription
        try? modelContext.save()
        return
      }
    }

    withAnimation {
      scrollPosition.scrollTo(edge: .bottom)
    }
    try? modelContext.save()
  }

  @MainActor
  private func sendLocation(_ payload: ChatLocationPayload) async {
    let body = payload.encodedBody
    let localMessage = Message(
      content: body,
      role: .user,
      timestamp: Date(),
      senderStackUserId: authStore.viewer?.subject,
      deliveryState: "pending",
      pendingConversationID: conversation.remoteConversationID
    )
    conversation.messages.append(localMessage)
    try? modelContext.save()

    guard let remoteConversationID = conversation.remoteConversationID else {
      localMessage.deliveryState = "failed"
      localMessage.deliveryError = "Conversation is not ready."
      try? modelContext.save()
      return
    }

    do {
      let savedMessage = try await authStore.sendMessage(
        conversationID: remoteConversationID,
        role: .user,
        content: body
      )
      sync(savedMessage: savedMessage, into: localMessage)
    } catch {
      localMessage.deliveryState = "failed"
      localMessage.deliveryError = error.localizedDescription
    }

    withAnimation {
      scrollPosition.scrollTo(edge: .bottom)
    }
    try? modelContext.save()
  }

  @MainActor
  private func flushPendingOutbox() {
    let pendingMessages = conversation.sortedMessages.filter { message in
      message.role == .user
        && message.remoteMessageID == nil
        && (message.deliveryState == "pending" || message.deliveryState == "failed")
        && message.attachementType == nil
        && message.attachementMimeType == nil
        && message.attachementURL == nil
    }
    guard !pendingMessages.isEmpty else { return }

    Task { @MainActor in
      for message in pendingMessages {
        await retryPendingMessage(message)
      }
    }
  }

  @MainActor
  private func retryPendingMessage(_ message: Message) async {
    guard message.remoteMessageID == nil, message.role == .user else { return }
    guard let remoteConversationID = message.pendingConversationID ?? conversation.remoteConversationID else {
      message.deliveryState = "failed"
      message.deliveryError = "Conversation is not ready."
      try? modelContext.save()
      return
    }

    message.deliveryState = "pending"
    message.deliveryError = nil
    try? modelContext.save()

    do {
      if let attachmentData = localAttachmentData(from: message),
        let fileName = message.attachementFileName,
        let attachmentType = message.attachementType,
        let mimeType = message.attachementMimeType ?? message.attachementType
      {
        let storageId = try await authStore.uploadChatAttachmentData(
          attachmentData,
          mimeType: mimeType
        )
        let savedMessage = try await authStore.sendMessage(
          conversationID: remoteConversationID,
          role: .user,
          content: message.content,
          attachmentType: attachmentType,
          attachmentStorageId: storageId,
          attachmentFileName: fileName,
          attachmentMimeType: mimeType,
          attachmentFileSize: attachmentData.count,
          attachmentTitle: message.attachementTitle,
          attachmentDescription: message.attachementDescription,
          parentMessageId: message.pendingParentMessageID ?? message.replyToRemoteMessageID,
          mentionedStaffIds: pendingMentionIds(from: message.pendingMentionedStaffIds)
        )
        sync(savedMessage: savedMessage, into: message)
        try? modelContext.save()
        return
      }

      let savedMessage = try await authStore.sendMessage(
        conversationID: remoteConversationID,
        role: .user,
        content: message.content,
        parentMessageId: message.pendingParentMessageID ?? message.replyToRemoteMessageID,
        mentionedStaffIds: pendingMentionIds(from: message.pendingMentionedStaffIds)
      )
      sync(savedMessage: savedMessage, into: message)
    } catch {
      message.deliveryState = "failed"
      message.deliveryError = error.localizedDescription
    }
    try? modelContext.save()
  }

  private func localAttachmentData(from message: Message) -> Data? {
    guard let rawURL = message.attachementURL,
      let url = URL(string: rawURL),
      url.isFileURL
    else { return nil }
    return try? Data(contentsOf: url)
  }

  private func pendingMentionIds(from csv: String?) -> [String]? {
    guard let csv else { return nil }
    let ids = csv.split(separator: ",").map(String.init).filter { !$0.isEmpty }
    return ids.isEmpty ? nil : ids
  }

  private func applyRemoteMessages(_ remoteMessages: [ConvexChatMessage]) {
    var existingByRemoteID: [String: Message] = [:]
    for message in conversation.messages {
      if let remoteMessageID = message.remoteMessageID {
        existingByRemoteID[remoteMessageID] = message
      }
    }

    let sortedRemoteMessages = remoteMessages.sorted(by: { $0.createdAt < $1.createdAt })
    let remoteIDsInPage = Set(sortedRemoteMessages.map(\.id))
    var ordered: [Message] = []
    for remoteMessage in sortedRemoteMessages {
      if let localMessage = existingByRemoteID[remoteMessage.id] {
        apply(remoteMessage, to: localMessage)
        ordered.append(localMessage)
      } else if let pendingLocalMessage = pendingLocalMessage(matching: remoteMessage) {
        apply(remoteMessage, to: pendingLocalMessage)
        ordered.append(pendingLocalMessage)
      } else {
        let parent = parentMessage(for: remoteMessage.parentMessageId)
        ordered.append(
          Message(
            content: remoteMessage.content,
            role: remoteMessage.role.appRole,
            timestamp: remoteMessage.timestamp,
            remoteMessageID: remoteMessage.id,
            senderStackUserId: remoteMessage.senderStackUserId,
            attachementType: remoteMessage.attachmentType,
            attachementFileName: remoteMessage.attachmentFileName,
            attachementMimeType: remoteMessage.attachmentMimeType,
            attachementFileSize: remoteMessage.attachmentFileSize,
            attachementTitle: remoteMessage.attachmentTitle,
            attachementDescription: remoteMessage.attachmentDescription,
            attachementThumbnail: remoteMessage.attachmentThumbnail,
            attachementURL: remoteMessage.attachmentUrl,
            replyToRemoteMessageID: remoteMessage.parentMessageId,
            replyPreviewText: parent.map { replyPreviewText(for: $0) },
            replySenderName: parent.map { replySenderName(for: $0) },
            reactionSummary: encodeReactions(remoteMessage.reactions ?? []),
            isDeleted: remoteMessage.isDeleted == true,
            callKind: remoteMessage.callKind
          )
        )
        if let localMessage = ordered.last, remoteMessage.isDeleted == true {
          clearDeletedMessagePayload(localMessage)
        }
      }
    }

    if let lastCreationTime = sortedRemoteMessages.last?._creationTime {
      lastPollTimestamp = max(lastPollTimestamp, lastCreationTime)
    }

    let cachedRemoteMessagesOutsidePage = conversation.messages.filter { message in
      guard let remoteMessageID = message.remoteMessageID else { return false }
      return !remoteIDsInPage.contains(remoteMessageID)
    }
    let unsyncedMessages = conversation.messages.filter {
      $0.remoteMessageID == nil && $0.role == .user
    }
    conversation.messages = (cachedRemoteMessagesOutsidePage + ordered + unsyncedMessages)
      .sorted { $0.timestamp < $1.timestamp }
  }

  private func cacheConversationUserData(from remoteConversation: ConvexConversationSummary) {
    guard let displayName = remoteConversation.otherParticipant?.displayName,
      !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }

    ConversationUserCache.setDisplayName(displayName, for: remoteConversation.id)

    if conversation.participantDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
      conversation.participantDisplayName = displayName
    }
    if conversation.summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
      conversation.summary = displayName
    }
  }

  private func sync(savedMessage: ConvexChatMessage, into localMessage: Message) {
    apply(savedMessage, to: localMessage)
    removeDuplicateRemoteMessages(keeping: localMessage)
  }

  private func pendingLocalMessage(matching remoteMessage: ConvexChatMessage) -> Message? {
    conversation.messages.first { message in
      guard message.remoteMessageID == nil, message.role == .user else { return false }
      guard message.content == remoteMessage.content else { return false }
      guard message.replyToRemoteMessageID == remoteMessage.parentMessageId else { return false }

      let remoteSender = remoteMessage.senderStackUserId
      if !remoteSender.isEmpty,
        let localSender = message.senderStackUserId,
        !localSender.isEmpty,
        localSender != remoteSender
      {
        return false
      }

      let isSameAttachment = message.attachementType == remoteMessage.attachmentType
        && message.attachementFileName == remoteMessage.attachmentFileName
      guard isSameAttachment else { return false }

      return abs(message.timestamp.timeIntervalSince(remoteMessage.timestamp)) < 120
    }
  }

  private func removeDuplicateRemoteMessages(keeping keptMessage: Message) {
    guard let remoteMessageID = keptMessage.remoteMessageID else { return }
    conversation.messages.removeAll { message in
      message !== keptMessage && message.remoteMessageID == remoteMessageID
    }
  }

  private func apply(_ remoteMessage: ConvexChatMessage, to localMessage: Message) {
    let isDeleted = remoteMessage.isDeleted == true
    localMessage.remoteMessageID = remoteMessage.id
    localMessage.senderStackUserId = remoteMessage.senderStackUserId
    localMessage.role = remoteMessage.role.appRole
    localMessage.timestamp = remoteMessage.timestamp
    localMessage.isDeleted = isDeleted
    localMessage.deliveryState = nil
    localMessage.deliveryError = nil
    localMessage.pendingConversationID = nil
    localMessage.pendingParentMessageID = nil
    localMessage.pendingMentionedStaffIds = nil
    localMessage.callKind = remoteMessage.callKind

    if isDeleted {
      clearDeletedMessagePayload(localMessage)
      return
    }

    localMessage.content = remoteMessage.content
    localMessage.attachementType = remoteMessage.attachmentType
    localMessage.attachementFileName = remoteMessage.attachmentFileName
    localMessage.attachementMimeType = remoteMessage.attachmentMimeType
    localMessage.attachementFileSize = remoteMessage.attachmentFileSize
    localMessage.attachementTitle = remoteMessage.attachmentTitle
    if remoteMessage.attachmentDescription != nil || localMessage.attachementDescription == nil {
      localMessage.attachementDescription = remoteMessage.attachmentDescription
    }
    localMessage.attachementThumbnail = remoteMessage.attachmentThumbnail
    localMessage.attachementURL = remoteMessage.attachmentUrl
    localMessage.replyToRemoteMessageID = remoteMessage.parentMessageId
    localMessage.reactionSummary = encodeReactions(remoteMessage.reactions ?? [])
    if let parent = parentMessage(for: remoteMessage.parentMessageId) {
      localMessage.replyPreviewText = replyPreviewText(for: parent)
      localMessage.replySenderName = replySenderName(for: parent)
    } else {
      localMessage.replyPreviewText = nil
      localMessage.replySenderName = nil
    }
  }

  private func clearDeletedMessagePayload(_ message: Message) {
    if let attachmentURLString = message.attachementURL,
      let attachmentURL = URL(string: attachmentURLString)
    {
      VoiceDurationCache.removeDuration(for: attachmentURL)
    }
    message.content = "This message was deleted"
    message.attachementType = nil
    message.attachementFileName = nil
    message.attachementMimeType = nil
    message.attachementFileSize = nil
    message.attachementTitle = nil
    message.attachementDescription = nil
    message.attachementThumbnail = nil
    message.attachementURL = nil
    message.replyToRemoteMessageID = nil
    message.replyPreviewText = nil
    message.replySenderName = nil
    message.reactionSummary = nil
  }

  private func isOutgoingMessage(_ message: Message) -> Bool {
    guard let currentUserStackUserId = authStore.viewer?.subject else {
      return message.role == .user
    }
    return message.senderStackUserId == currentUserStackUserId
  }

  private func encodeReactions(_ reactions: [MessageReactionInfo]) -> String? {
    let normalized = reactions
      .filter { $0.count > 0 }
      .map { "\($0.emoji),\($0.count),\($0.hasReacted ? "1" : "0")" }
    return normalized.isEmpty ? nil : normalized.joined(separator: "|")
  }

  private func decodedReactions(from message: Message) -> [MessageReactionInfo] {
    guard let summary = message.reactionSummary, !summary.isEmpty else { return [] }
    return summary.split(separator: "|").compactMap { item in
      let parts = item.split(separator: ",", omittingEmptySubsequences: false)
      guard parts.count >= 3, let count = Int(parts[1]) else { return nil }
      return MessageReactionInfo(
        emoji: String(parts[0]),
        count: count,
        hasReacted: parts[2] == "1"
      )
    }
  }

  private func localAttachmentPreviewURL(data: Data, fileName: String) -> URL? {
    let safeFileName = fileName.replacingOccurrences(of: "/", with: "-")
    let previewURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("FoundationChatAttachment-\(UUID().uuidString)-\(safeFileName)")
    do {
      try data.write(to: previewURL, options: [.atomic])
      return previewURL
    } catch {
      return nil
    }
  }

  @MainActor
  private func toggleReaction(_ emoji: String, for message: Message) async {
    guard let remoteMessageID = message.remoteMessageID else { return }

    let previousSummary = message.reactionSummary
    let existing = decodedReactions(from: message)
    let hadReacted = existing.first(where: { $0.emoji == emoji })?.hasReacted == true
    let previousUserReactionEmojis = existing.filter(\.hasReacted).map(\.emoji)
    message.reactionSummary = encodeReactions(replaceMyReaction(with: hadReacted ? nil : emoji, in: existing))
    try? modelContext.save()

    do {
      for existingEmoji in previousUserReactionEmojis {
        try await authStore.removeMessageReaction(
          messageId: remoteMessageID,
          messageSource: "dm",
          emoji: existingEmoji
        )
      }

      if !hadReacted {
        try await authStore.addMessageReaction(
          messageId: remoteMessageID,
          messageSource: "dm",
          emoji: emoji
        )
      }

      let reactions = try await authStore.fetchMessageReactions(
        messageId: remoteMessageID,
        messageSource: "dm"
      )
      message.reactionSummary = encodeReactions(reactions)
      try? modelContext.save()
    } catch {
      message.reactionSummary = previousSummary
      try? modelContext.save()
    }
  }

  private func replaceMyReaction(
    with emoji: String?,
    in reactions: [MessageReactionInfo]
  ) -> [MessageReactionInfo] {
    var updated = reactions.compactMap { reaction -> MessageReactionInfo? in
      guard reaction.hasReacted else { return reaction }
      let nextCount = max(0, reaction.count - 1)
      guard nextCount > 0 else { return nil }
      return MessageReactionInfo(emoji: reaction.emoji, count: nextCount, hasReacted: false)
    }

    guard let emoji else { return updated }

    if let index = updated.firstIndex(where: { $0.emoji == emoji }) {
      let old = updated[index]
      updated[index] = MessageReactionInfo(
        emoji: emoji,
        count: old.count + 1,
        hasReacted: true
      )
    } else {
      updated.append(MessageReactionInfo(emoji: emoji, count: 1, hasReacted: true))
    }
    return updated
  }

  @MainActor
  private func deleteMessage(_ message: Message) async {
    guard !message.isDeleted else { return }

    guard let remoteMessageID = message.remoteMessageID else {
      conversation.messages.removeAll { $0 === message }
      try? modelContext.save()
      return
    }

    let previousContent = message.content
    let previousAttachmentType = message.attachementType
    let previousAttachmentFileName = message.attachementFileName
    let previousAttachmentMimeType = message.attachementMimeType
    let previousAttachmentTitle = message.attachementTitle
    let previousAttachmentDescription = message.attachementDescription
    let previousAttachmentThumbnail = message.attachementThumbnail
    let previousAttachmentURL = message.attachementURL
    let previousReplyToRemoteMessageID = message.replyToRemoteMessageID
    let previousReplyPreviewText = message.replyPreviewText
    let previousReplySenderName = message.replySenderName
    let previousReactionSummary = message.reactionSummary

    message.isDeleted = true
    clearDeletedMessagePayload(message)
    try? modelContext.save()

    do {
      try await authStore.deleteMessage(messageId: remoteMessageID)
    } catch {
      message.isDeleted = false
      message.content = previousContent
      message.attachementType = previousAttachmentType
      message.attachementFileName = previousAttachmentFileName
      message.attachementMimeType = previousAttachmentMimeType
      message.attachementTitle = previousAttachmentTitle
      message.attachementDescription = previousAttachmentDescription
      message.attachementThumbnail = previousAttachmentThumbnail
      message.attachementURL = previousAttachmentURL
      message.replyToRemoteMessageID = previousReplyToRemoteMessageID
      message.replyPreviewText = previousReplyPreviewText
      message.replySenderName = previousReplySenderName
      message.reactionSummary = previousReactionSummary
      try? modelContext.save()
    }
  }

  @MainActor
  private func scrollToRepliedMessage(from message: Message) {
    guard
      let parent = parentMessage(for: message.replyToRemoteMessageID),
      let parentRemoteMessageID = parent.remoteMessageID
    else { return }

    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
      scrollPosition.scrollTo(id: parent.id, anchor: .center)
      highlightedRemoteMessageID = parentRemoteMessageID
    }

    Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.4))
      if highlightedRemoteMessageID == parentRemoteMessageID {
        withAnimation(.easeOut(duration: 0.25)) {
          highlightedRemoteMessageID = nil
        }
      }
    }
  }

  @MainActor
  private func highlightAndScroll(to remoteMessageID: String) {
    guard let target = conversation.messages.first(where: { $0.remoteMessageID == remoteMessageID }) else {
      highlightedRemoteMessageID = remoteMessageID
      return
    }

    highlightedRemoteMessageID = remoteMessageID
    withAnimation(.snappy) {
      scrollPosition.scrollTo(id: target.id, anchor: .center)
    }
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(2))
      if highlightedRemoteMessageID == remoteMessageID {
        highlightedRemoteMessageID = nil
      }
    }
  }

  private func parentMessage(for remoteMessageID: String?) -> Message? {
    guard let remoteMessageID else { return nil }
    return conversation.messages.first { $0.remoteMessageID == remoteMessageID }
  }

  private func replySenderName(for message: Message) -> String {
    if let currentUser = authStore.viewer?.subject {
      return message.senderStackUserId == currentUser ? "You" : conversationTitle
    }
    if message.role == .user {
      return "You"
    }
    return conversationTitle
  }

  private func messageInfoSenderName(for message: Message) -> String {
    replySenderName(for: message)
  }

  private func replyPreviewText(for message: Message) -> String {
    let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.isEmpty { return text }
    if message.attachementMimeType?.hasPrefix("image/") == true || message.attachementType == "image" {
      return "Photo"
    }
    if let fileName = message.attachementFileName, !fileName.isEmpty {
      return fileName
    }
    return "Attachment"
  }

  @MainActor
  private func markConversationAsSeenIfNeeded(_ remoteMessages: [ConvexChatMessage]) {
    guard
      let remoteConversationID = conversation.remoteConversationID,
      let currentUserStackUserId = authStore.viewer?.subject
    else { return }

    let latestIncomingDate = remoteMessages
      .filter { $0.senderStackUserId != currentUserStackUserId }
      .map(\.timestamp)
      .max()

    guard let latestIncomingDate else { return }
    if let lastMarkedSeenAt, latestIncomingDate <= lastMarkedSeenAt {
      return
    }

    conversation.unreadCount = 0
    lastMarkedSeenAt = latestIncomingDate

    Task {
      do {
        try await authStore.markConversationSeen(
          conversationID: remoteConversationID,
          readAt: latestIncomingDate
        )
      } catch {
        // Keep UI responsive; next subscription update will retry.
      }
    }
  }
}

private extension UIImage {
  func chatCompressedJPEGData(maxEdge: CGFloat = 1800, quality: CGFloat = 0.78) -> Data? {
    let largestEdge = max(size.width, size.height)
    guard largestEdge > 0 else { return jpegData(compressionQuality: quality) }
    let scale = min(1, maxEdge / largestEdge)
    let targetSize = CGSize(width: size.width * scale, height: size.height * scale)

    if scale >= 1 {
      return jpegData(compressionQuality: quality)
    }

    let renderer = UIGraphicsImageRenderer(size: targetSize)
    let resizedImage = renderer.image { _ in
      draw(in: CGRect(origin: .zero, size: targetSize))
    }
    return resizedImage.jpegData(compressionQuality: quality)
  }
}

private struct ChatCameraPicker: UIViewControllerRepresentable {
  @Binding var media: CapturedChatMedia?
  @Environment(\.dismiss) private var dismiss

  func makeCoordinator() -> Coordinator {
    Coordinator(self)
  }

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.delegate = context.coordinator
    picker.allowsEditing = false
    let sourceType: UIImagePickerController.SourceType = UIImagePickerController.isSourceTypeAvailable(.camera)
      ? .camera
      : .photoLibrary
    picker.sourceType = sourceType
    let availableMediaTypes = UIImagePickerController.availableMediaTypes(for: sourceType) ?? []
    let supportedMediaTypes = [UTType.image.identifier, UTType.movie.identifier]
      .filter { availableMediaTypes.contains($0) }
    if !supportedMediaTypes.isEmpty {
      picker.mediaTypes = supportedMediaTypes
    }
    picker.videoQuality = .typeMedium
    picker.videoMaximumDuration = 90
    return picker
  }

  func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

  final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
    private let parent: ChatCameraPicker

    init(_ parent: ChatCameraPicker) {
      self.parent = parent
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
      let timestamp = Int(Date().timeIntervalSince1970)
      let mediaType = info[.mediaType] as? String

      if mediaType == UTType.movie.identifier, let videoURL = info[.mediaURL] as? URL,
        let videoData = try? Data(contentsOf: videoURL)
      {
        let fileExtension = videoURL.pathExtension.isEmpty ? "mov" : videoURL.pathExtension
        parent.media = CapturedChatMedia(
          data: videoData,
          fileName: "Camera-\(timestamp).\(fileExtension)",
          mimeType: UTType(filenameExtension: fileExtension)?.preferredMIMEType ?? "video/quicktime",
          attachmentType: "video",
          image: nil
        )
      } else if let selectedImage = info[.originalImage] as? UIImage,
        let jpegData = selectedImage.chatCompressedJPEGData()
      {
        parent.media = CapturedChatMedia(
          data: jpegData,
          fileName: "Camera-\(timestamp).jpg",
          mimeType: "image/jpeg",
          attachmentType: "image",
          image: selectedImage
        )
      }
      parent.dismiss()
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
      parent.dismiss()
    }
  }
}

#Preview {
  @Previewable var conversation: Conversation = .init(
    messages: [
      .init(
        content: "Hello world",
        role: .user,
        timestamp: Date()),
      .init(
        content: "How may I asist you today?",
        role: .assistant,
        timestamp: Date())
    ],
    summary: "A preview conversation")
  ConversationDetailView(conversation: conversation)
}
