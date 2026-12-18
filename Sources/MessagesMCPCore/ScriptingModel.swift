import Foundation

public enum ScriptingAvailability: Sendable, Equatable {
    case ready
    case notInstalled
    case notRunning
    case automationDenied
    case consentNotGranted

    public var blocksCalls: Bool {
        switch self {
        case .ready, .consentNotGranted: return false
        case .notInstalled, .notRunning, .automationDenied: return true
        }
    }
}

public struct AccountRecord: Sendable, Equatable {
    public let id: String?
    public let description: String?
    public let enabled: Bool
    public let connectionStatus: String
    public let serviceType: String
    public let unread: [String: Int]

    public init(
        id: String?, description: String?, enabled: Bool, connectionStatus: String,
        serviceType: String, unread: [String: Int] = [:]
    ) {
        self.unread = unread
        self.id = id
        self.description = description
        self.enabled = enabled
        self.connectionStatus = connectionStatus
        self.serviceType = serviceType
    }
}

public struct ParticipantRecord: Sendable, Equatable {
    public let id: String?
    public let account: String?
    public let accountName: String?
    public let name: String?
    public let handle: String?
    public let firstName: String?
    public let lastName: String?
    public let fullName: String?
    public let unread: [String: Int]

    public init(
        id: String?, account: String? = nil, accountName: String? = nil, name: String? = nil,
        handle: String? = nil, firstName: String? = nil, lastName: String? = nil,
        fullName: String? = nil, unread: [String: Int] = [:]
    ) {
        self.unread = unread
        self.id = id
        self.account = account
        self.accountName = accountName
        self.name = name
        self.handle = handle
        self.firstName = firstName
        self.lastName = lastName
        self.fullName = fullName
    }
}

public struct ChatParticipantReference: Sendable, Equatable {
    public let id: String?
    public let name: String?
    public let handle: String?

    public init(id: String?, name: String? = nil, handle: String?) {
        self.id = id
        self.name = name
        self.handle = handle
    }
}

public struct ChatRecord: Sendable, Equatable {
    public let id: String?
    public let name: String?
    public let account: String?
    public let accountName: String?
    public let participantCount: Int
    public let participants: [ChatParticipantReference]
    public let unread: [String: Int]

    public init(
        id: String?, name: String?, account: String?, accountName: String? = nil,
        participantCount: Int, participants: [ChatParticipantReference],
        unread: [String: Int] = [:]
    ) {
        self.unread = unread
        self.id = id
        self.name = name
        self.account = account
        self.accountName = accountName
        self.participantCount = participantCount
        self.participants = participants
    }
}

public struct FileTransferRecord: Sendable, Equatable {
    public let id: String?
    public let name: String?
    public let filePath: String?
    public let direction: String
    public let account: String?
    public let accountName: String?
    public let participant: String?
    public let participantName: String?
    public let fileSize: Int
    public let fileProgress: Int
    public let transferStatus: String
    public let started: Date?
    public let unread: [String: Int]

    public init(
        id: String?, name: String?, filePath: String?, direction: String, account: String?,
        accountName: String? = nil, participant: String?, participantName: String? = nil,
        fileSize: Int, fileProgress: Int, transferStatus: String, started: Date?,
        unread: [String: Int] = [:]
    ) {
        self.unread = unread
        self.id = id
        self.name = name
        self.filePath = filePath
        self.direction = direction
        self.account = account
        self.accountName = accountName
        self.participant = participant
        self.participantName = participantName
        self.fileSize = fileSize
        self.fileProgress = fileProgress
        self.transferStatus = transferStatus
        self.started = started
    }
}

public struct ScriptingPage<Row: Sendable & Equatable>: Sendable, Equatable {
    public let rows: [Row]
    public let total: Int
    public let reachedDeadline: Bool

    public init(rows: [Row], total: Int, reachedDeadline: Bool = false) {
        self.rows = rows
        self.total = total
        self.reachedDeadline = reachedDeadline
    }
}

public enum SendTarget: Sendable, Equatable {
    case participant(String)
    case chat(String)

    public var kind: String {
        switch self {
        case .participant: return "participant"
        case .chat: return "chat"
        }
    }

    public var id: String {
        switch self {
        case .participant(let id), .chat(let id): return id
        }
    }
}

public enum OutgoingContent: Sendable, Equatable {
    case text(String)
    case file(path: String)
}

public struct SendReceipt: Sendable, Equatable {
    public let target: SendTarget
    public let recipientName: String
    public let content: OutgoingContent

    public init(target: SendTarget, recipientName: String, content: OutgoingContent) {
        self.target = target
        self.recipientName = recipientName
        self.content = content
    }
}

public enum Naming {
    public static func same(_ expected: String, _ present: String) -> Bool {
        let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return trimmed(expected).caseInsensitiveCompare(trimmed(present)) == .orderedSame
    }
}
