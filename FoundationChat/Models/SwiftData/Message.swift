import Foundation
import SwiftData

@Model
final class Message {
  var remoteMessageID: String?
  var senderStackUserId: String?
  var content: String
  var role: Role
  var timestamp: Date

  var attachementType: String?
  var attachementFileName: String?
  var attachementMimeType: String?
  var attachementFileSize: Int?
  var attachementTitle: String?
  var attachementDescription: String?
  var attachementThumbnail: String?
  var attachementURL: String?
  var attachementSummary: String?
  var replyToRemoteMessageID: String?
  var replyPreviewText: String?
  var replySenderName: String?
  var reactionSummary: String?
  var isDeleted: Bool = false
  var deliveryState: String?
  var deliveryError: String?
  var pendingConversationID: String?
  var pendingParentMessageID: String?
  var pendingMentionedStaffIds: String?
  /// "audio" / "video" when this is a chat call message (Join card); nil otherwise.
  var callKind: String?

  init(
    content: String, role: Role, timestamp: Date,
    remoteMessageID: String? = nil,
    senderStackUserId: String? = nil,
    attachementType: String? = nil,
    attachementFileName: String? = nil,
    attachementMimeType: String? = nil,
    attachementFileSize: Int? = nil,
    attachementTitle: String? = nil,
    attachementDescription: String? = nil,
    attachementThumbnail: String? = nil,
    attachementURL: String? = nil,
    replyToRemoteMessageID: String? = nil,
    replyPreviewText: String? = nil,
    replySenderName: String? = nil,
    reactionSummary: String? = nil,
    isDeleted: Bool = false,
    deliveryState: String? = nil,
    deliveryError: String? = nil,
    pendingConversationID: String? = nil,
    pendingParentMessageID: String? = nil,
    pendingMentionedStaffIds: String? = nil,
    callKind: String? = nil
  ) {
    self.remoteMessageID = remoteMessageID
    self.senderStackUserId = senderStackUserId
    self.content = content
    self.role = role
    self.timestamp = timestamp
    self.attachementType = attachementType
    self.attachementFileName = attachementFileName
    self.attachementMimeType = attachementMimeType
    self.attachementFileSize = attachementFileSize
    self.attachementTitle = attachementTitle
    self.attachementDescription = attachementDescription
    self.attachementThumbnail = attachementThumbnail
    self.attachementURL = attachementURL
    self.replyToRemoteMessageID = replyToRemoteMessageID
    self.replyPreviewText = replyPreviewText
    self.replySenderName = replySenderName
    self.reactionSummary = reactionSummary
    self.isDeleted = isDeleted
    self.deliveryState = deliveryState
    self.deliveryError = deliveryError
    self.pendingConversationID = pendingConversationID
    self.pendingParentMessageID = pendingParentMessageID
    self.pendingMentionedStaffIds = pendingMentionedStaffIds
    self.callKind = callKind
  }
}
