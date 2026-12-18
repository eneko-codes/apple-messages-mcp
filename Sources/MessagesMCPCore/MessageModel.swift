import Foundation

public enum DatabaseAccess: Sendable, Equatable {
    case granted
    case denied
    case missing(path: String)
    case failed(String)

    public var isUsable: Bool { self == .granted }
}

public struct Conversation: Sendable, Equatable {
    public let id: Int64
    public let chatIdentifier: String
    public let displayName: String?
    public let serviceName: String?
    public let isGroup: Bool
    public let participants: [String]
    public let lastMessageDate: Date?
    public let messageCount: Int
    public let unreadCount: Int

    public init(
        id: Int64, chatIdentifier: String, displayName: String?,
        serviceName: String?, isGroup: Bool, participants: [String], lastMessageDate: Date?,
        messageCount: Int, unreadCount: Int
    ) {
        self.id = id
        self.chatIdentifier = chatIdentifier
        self.displayName = displayName
        self.serviceName = serviceName
        self.isGroup = isGroup
        self.participants = participants
        self.lastMessageDate = lastMessageDate
        self.messageCount = messageCount
        self.unreadCount = unreadCount
    }

    public var label: String {
        if let displayName, !displayName.isEmpty { return displayName }
        if participants.isEmpty { return chatIdentifier }
        return participants.joined(separator: ", ")
    }
}

public struct ConversationPage: Sendable, Equatable {
    public let conversations: [Conversation]
    public let total: Int

    public init(conversations: [Conversation], total: Int) {
        self.conversations = conversations
        self.total = total
    }
}

public struct MessageRecord: Sendable, Equatable {
    public let id: Int64
    public let date: Date?
    public let dateEdited: Date?
    public let isFromMe: Bool
    public let handle: String?
    public let subject: String?
    public let text: String?
    public let hasAttachments: Bool
    public let chatID: Int64?
    public let chatLabel: String?
    public let associatedMessageType: Int

    public init(
        id: Int64, date: Date?, dateEdited: Date? = nil, isFromMe: Bool,
        handle: String? = nil, subject: String? = nil, text: String?,
        hasAttachments: Bool = false, chatID: Int64? = nil, chatLabel: String? = nil,
        associatedMessageType: Int = 0
    ) {
        self.id = id
        self.date = date
        self.dateEdited = dateEdited
        self.isFromMe = isFromMe
        self.handle = handle
        self.subject = subject
        self.text = text
        self.hasAttachments = hasAttachments
        self.chatID = chatID
        self.chatLabel = chatLabel
        self.associatedMessageType = associatedMessageType
    }

    public func labelled(_ label: String?) -> MessageRecord {
        MessageRecord(
            id: id, date: date, dateEdited: dateEdited, isFromMe: isFromMe,
            handle: handle, subject: subject, text: text, hasAttachments: hasAttachments,
            chatID: chatID, chatLabel: label, associatedMessageType: associatedMessageType)
    }
}

public struct MessageDetail: Sendable, Equatable {
    public let message: MessageRecord
    public let attachments: [AttachmentRecord]

    public init(message: MessageRecord, attachments: [AttachmentRecord]) {
        self.message = message
        self.attachments = attachments
    }
}

public struct MessagePage: Sendable, Equatable {
    public let messages: [MessageRecord]
    public let scanned: Int
    public let hitScanCeiling: Bool
    public let total: Int?
    public let hasMore: Bool
    public let oldestScanned: Date?

    public init(
        messages: [MessageRecord], scanned: Int = 0, hitScanCeiling: Bool = false,
        total: Int? = nil, hasMore: Bool = false, oldestScanned: Date? = nil
    ) {
        self.messages = messages
        self.scanned = scanned
        self.hitScanCeiling = hitScanCeiling
        self.total = total
        self.hasMore = hasMore
        self.oldestScanned = oldestScanned
    }
}

public struct MessageFilter: Sendable, Equatable {
    public var query: String?
    public var participant: String?
    public var chatID: Int64?
    public var from: Date?
    public var to: Date?
    public var hasAttachment: Bool?
    public var service: String?
    public var fromMe: Bool?
    public var scanCeiling: Int = Configuration.scanLimit

    public init() {}

    public func accepts(_ record: MessageRecord) -> Bool {
        if from != nil || to != nil {
            guard let date = record.date else { return false }
            if let from, date < from { return false }
            if let to, date >= to { return false }
        }
        if let query, !query.isEmpty {
            let searchable = [record.text, record.subject].compactMap { $0 }
            guard searchable.contains(where: { $0.localizedCaseInsensitiveContains(query) })
            else { return false }
        }
        return true
    }
}

public struct AttachmentRecord: Sendable, Equatable {
    public let messageID: Int64
    public let id: Int64
    public let path: String?
    public let transferName: String?
    public let uti: String?
    public let mimeType: String?
    public let totalBytes: Int64
    public let isOutgoing: Bool
    public let createdDate: Date?
    public let existsOnDisk: Bool

    public init(
        messageID: Int64, id: Int64, path: String?, transferName: String?,
        uti: String?, mimeType: String?, totalBytes: Int64, isOutgoing: Bool, createdDate: Date?,
        existsOnDisk: Bool
    ) {
        self.messageID = messageID
        self.id = id
        self.path = path
        self.transferName = transferName
        self.uti = uti
        self.mimeType = mimeType
        self.totalBytes = totalBytes
        self.isOutgoing = isOutgoing
        self.createdDate = createdDate
        self.existsOnDisk = existsOnDisk
    }
}

public struct StoreStatus: Sendable, Equatable {
    public let access: DatabaseAccess
    public let databasePath: String
    public let readsWriteAheadLog: Bool?
    public let dateUnit: AppleTimeUnit?
    public let conversationCount: Int?
    public let messageCount: Int?
    public let attachmentCount: Int?
    public let newestMessageDate: Date?
    public let walBytes: Int64?

    public init(
        access: DatabaseAccess, databasePath: String, readsWriteAheadLog: Bool? = nil,
        dateUnit: AppleTimeUnit? = nil,
        conversationCount: Int? = nil, messageCount: Int? = nil, attachmentCount: Int? = nil,
        newestMessageDate: Date? = nil, walBytes: Int64? = nil
    ) {
        self.access = access
        self.databasePath = databasePath
        self.readsWriteAheadLog = readsWriteAheadLog
        self.dateUnit = dateUnit
        self.conversationCount = conversationCount
        self.messageCount = messageCount
        self.attachmentCount = attachmentCount
        self.newestMessageDate = newestMessageDate
        self.walBytes = walBytes
    }
}
