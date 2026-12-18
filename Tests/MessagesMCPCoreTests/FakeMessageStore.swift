import Foundation

@testable import MessagesMCPCore

actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

final class FakeMessageStore: MessageStore, @unchecked Sendable {

    var accessValue: DatabaseAccess = .granted
    var conversationsValue: [Conversation] = []
    var messagesValue: [MessageRecord] = []
    var attachmentsValue: [AttachmentRecord] = []
    var exportResultsValue: [AttachmentExportResult]?
    var readsWriteAheadLog: Bool? = true

    var failure: (any Error)?

    var scanCeiling: Int?

    var holds = false
    let held = Gate()

    private func pause() async {
        if holds { await held.wait() }
    }

    private(set) var exportedIDs: [[Int64]] = []
    private(set) var lastFilter: MessageFilter?

    func access() -> DatabaseAccess { accessValue }

    func status() async throws -> StoreStatus {
        if let failure { throw failure }
        return StoreStatus(
            access: accessValue,
            databasePath: "/invented/chat.db",
            readsWriteAheadLog: readsWriteAheadLog,
            dateUnit: .nanoseconds,
            conversationCount: conversationsValue.count,
            messageCount: messagesValue.count,
            attachmentCount: attachmentsValue.count,
            newestMessageDate: messagesValue.compactMap(\.date).max())
    }

    func conversations(query: String?, limit: Int, offset: Int) async throws -> ConversationPage {
        if let failure { throw failure }
        var matched = conversationsValue
        if let query = query?.lowercased(), !query.isEmpty {
            matched = matched.filter {
                ($0.displayName ?? "").lowercased().contains(query)
                    || $0.chatIdentifier.lowercased().contains(query)
                    || $0.participants.contains { $0.lowercased().contains(query) }
            }
        }
        let page = matched.dropFirst(offset).prefix(limit)
        return ConversationPage(conversations: Array(page), total: matched.count)
    }

    func conversation(id: Int64, limit: Int, offset: Int) async throws -> MessagePage {
        if let failure { throw failure }
        let matched = messagesValue.filter { $0.chatID == id }
        guard !matched.isEmpty || conversationsValue.contains(where: { $0.id == id }) else {
            throw ToolError.conversationNotFound(id: id)
        }
        let page = matched.dropFirst(offset).prefix(limit)
        return MessagePage(
            messages: Array(page), scanned: matched.count, total: matched.count)
    }

    func search(_ filter: MessageFilter, limit: Int, offset: Int) async throws -> MessagePage {
        await pause()
        if let failure { throw failure }
        lastFilter = filter

        var dates = MessageFilter()
        dates.from = filter.from
        dates.to = filter.to
        let readable = messagesValue.filter { record in
            if let chatID = filter.chatID, record.chatID != chatID { return false }
            if let participant = filter.participant?.lowercased(),
                !(record.handle ?? "").lowercased().contains(participant)
            { return false }
            if let hasAttachment = filter.hasAttachment, record.hasAttachments != hasAttachment {
                return false
            }
            if let fromMe = filter.fromMe, record.isFromMe != fromMe { return false }
            return dates.accepts(record)
        }

        let ceiling = scanCeiling ?? filter.scanCeiling
        let wanted = offset + limit + 1
        var scanned = 0
        var matched = 0
        var page: [MessageRecord] = []
        var oldest: Date?
        for record in readable.prefix(ceiling) {
            scanned += 1
            oldest = record.date ?? oldest
            guard filter.accepts(record) else { continue }
            matched += 1
            if matched > offset, page.count < limit { page.append(record) }
            if matched == wanted { break }
        }
        let hasMore = matched == wanted
        return MessagePage(
            messages: page, scanned: scanned, hitScanCeiling: !hasMore && scanned == ceiling,
            total: hasMore ? nil : matched, hasMore: hasMore, oldestScanned: oldest)
    }

    func message(id: Int64) async throws -> MessageDetail? {
        if let failure { throw failure }
        guard let found = messagesValue.first(where: { $0.id == id }) else { return nil }
        return MessageDetail(message: found, attachments: attachmentsValue.filter { $0.messageID == id })
    }

    func attachments(messageIDs: [Int64]) async throws -> [AttachmentRecord] {
        if let failure { throw failure }
        return attachmentsValue.filter { messageIDs.contains($0.messageID) }
    }

    func exportAttachments(attachmentIDs: [Int64], deadline: Date) async throws
        -> [AttachmentExportResult]
    {
        await pause()
        if let failure { throw failure }
        exportedIDs.append(attachmentIDs)
        if let exportResultsValue { return exportResultsValue }
        return attachmentIDs.map {
            AttachmentExportResult(
                attachmentID: $0, name: "invented-\($0).heic",
                outcome: .exported(destination: "/Users/user/Downloads/invented-\($0).heic"))
        }
    }
}

final class FakeMessagesScripting: MessagesScripting, @unchecked Sendable {

    var availabilityValue = ScriptingAvailability.ready
    var accountsValue: [AccountRecord] = []
    var participantsValue: [ParticipantRecord] = []
    var chatsValue: [ChatRecord] = []
    var chatParticipants: [String: [String]] = [:]
    var fileTransfersValue: [FileTransferRecord] = []
    var failure: (any Error)?
    var holds = false
    let held = Gate()
    var reachedDeadline = false

    private(set) var sent: [(content: OutgoingContent, target: SendTarget)] = []
    private(set) var attempts = 0

    private func pause() async {
        if holds { await held.wait() }
    }

    func availability() -> ScriptingAvailability { availabilityValue }

    private func page<Row: Sendable & Equatable>(_ rows: [Row], offset: Int, limit: Int)
        -> ScriptingPage<Row>
    {
        ScriptingPage(
            rows: Array(rows.dropFirst(offset).prefix(limit)), total: rows.count,
            reachedDeadline: reachedDeadline)
    }

    func accounts(offset: Int, limit: Int) async throws -> ScriptingPage<AccountRecord> {
        await pause()
        if let failure { throw failure }
        return page(accountsValue, offset: offset, limit: limit)
    }

    func participants(accountID: String?, chatID: String?, offset: Int, limit: Int) async throws
        -> ScriptingPage<ParticipantRecord>
    {
        await pause()
        if let failure { throw failure }
        var rows = participantsValue
        if let accountID { rows = rows.filter { $0.account == accountID } }
        if let chatID {
            guard let members = chatParticipants[chatID] else {
                throw ToolError.containerNotFound(kind: "chat", id: chatID)
            }
            rows = rows.filter { $0.id.map(members.contains) ?? false }
        }
        return page(rows, offset: offset, limit: limit)
    }

    func chats(accountID: String?, offset: Int, limit: Int) async throws -> ScriptingPage<ChatRecord> {
        await pause()
        if let failure { throw failure }
        let rows = accountID.map { id in chatsValue.filter { $0.account == id } } ?? chatsValue
        return page(rows, offset: offset, limit: limit)
    }

    func fileTransfers(offset: Int, limit: Int) async throws -> ScriptingPage<FileTransferRecord> {
        await pause()
        if let failure { throw failure }
        return page(fileTransfersValue, offset: offset, limit: limit)
    }

    func presentName(of target: SendTarget) -> String {
        switch target {
        case .participant(let id):
            let found = participantsValue.first { $0.id == id }
            return found?.name ?? found?.handle ?? "Invented recipient"
        case .chat(let id):
            let found = chatsValue.first { $0.id == id }
            return found?.name ?? found?.participants.compactMap { $0.name ?? $0.handle }.joined(separator: ", ")
                ?? "Invented recipient"
        }
    }

    func send(_ content: OutgoingContent, to target: SendTarget, expectedName: String) async throws
        -> SendReceipt
    {
        attempts += 1
        await pause()
        if let failure { throw failure }
        let present = presentName(of: target)
        guard Naming.same(expectedName, present) else {
            throw ToolError.nameMismatch(kind: target.kind, expected: expectedName, present: present)
        }
        sent.append((content: content, target: target))
        return SendReceipt(target: target, recipientName: present, content: content)
    }
}

enum Fixtures {

    static let now = date(2026, 8, 9, 12, 0)

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0)
        -> Date
    {
        calendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    static func conversation(
        id: Int64, name: String?, identifier: String, isGroup: Bool = false,
        participants: [String] = []
    ) -> Conversation {
        Conversation(
            id: id, chatIdentifier: identifier,
            displayName: name, serviceName: "iMessage", isGroup: isGroup,
            participants: participants.isEmpty ? [identifier] : participants,
            lastMessageDate: now, messageCount: 2, unreadCount: 0)
    }

    static func message(
        id: Int64, chatID: Int64, text: String?, fromMe: Bool = false,
        handle: String = "+12125550101", at date: Date = now, hasAttachments: Bool = false
    ) -> MessageRecord {
        MessageRecord(
            id: id, date: date, isFromMe: fromMe, handle: handle, text: text,
            hasAttachments: hasAttachments, chatID: chatID, chatLabel: "Fixture chat")
    }
}

extension AppleAbsoluteTime {

    static func rawValue(from date: Date, unit: AppleTimeUnit) -> Int64 {
        let seconds = date.timeIntervalSince1970 - referenceOffset
        switch unit {
        case .seconds: return Int64(seconds.rounded())
        case .nanoseconds: return Int64((seconds * 1_000_000_000).rounded())
        }
    }
}
