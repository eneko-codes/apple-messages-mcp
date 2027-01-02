import Foundation

public struct SystemMessageStore: MessageStore {

    private let databasePath: String
    private let exporter: AttachmentExporter
    private let folders: ChosenFolders

    public static var defaultDatabasePath: String { ChatDatabase.defaultPath }

    public init(databasePath: String = SystemMessageStore.defaultDatabasePath, folders: ChosenFolders = .shared) {
        self.init(
            databasePath: databasePath, attachmentsRoot: AttachmentExporter.defaultAttachmentsRoot,
            folders: folders)
    }

    init(databasePath: String, attachmentsRoot: URL, folders: ChosenFolders) {
        self.databasePath = databasePath
        self.exporter = AttachmentExporter(attachmentsRoot: attachmentsRoot)
        self.folders = folders
    }

    public func access() -> DatabaseAccess {
        ChatDatabase.probeAccess(path: databasePath)
    }

    private func open() throws -> ChatDatabase {
        let database = try ChatDatabase(path: databasePath)
        try database.verifySchema()
        return database
    }

    public func status() async throws -> StoreStatus {
        let access = access()
        guard access.isUsable else {
            return StoreStatus(access: access, databasePath: databasePath)
        }

        let database = try open()
        return try database.read {
            let newest = try database.newestRawDate()
            return StoreStatus(
                access: .granted,
                databasePath: databasePath,
                readsWriteAheadLog: database.readsWriteAheadLog,
                dateUnit: newest.map(AppleAbsoluteTime.unit(ofRawValue:)),
                conversationCount: try database.count(of: "chat"),
                messageCount: try database.count(of: "message"),
                attachmentCount: try database.count(of: "attachment"),
                newestMessageDate: newest.flatMap(AppleAbsoluteTime.date(fromRawValue:)),
                walBytes: try walBytes())
        }
    }

    public func conversations(query: String?, limit: Int, offset: Int) async throws
        -> ConversationPage
    {
        let database = try open()
        let all = try database.read { try database.conversations() }
        var matches = all
        if let needle = query, !needle.isEmpty {
            matches = all.filter { conversation in
                conversation.label.localizedCaseInsensitiveContains(needle)
                    || conversation.chatIdentifier.localizedCaseInsensitiveContains(needle)
                    || conversation.participants.contains {
                        $0.localizedCaseInsensitiveContains(needle)
                    }
            }
        }
        matches.sort {
            let (first, second) = ($0.lastMessageDate ?? .distantPast, $1.lastMessageDate ?? .distantPast)
            return first == second ? $0.id > $1.id : first > second
        }
        let page = matches.dropFirst(offset).prefix(limit)
        return ConversationPage(conversations: Array(page), total: matches.count)
    }

    public func conversation(id: Int64, limit: Int, offset: Int) async throws -> MessagePage {
        let database = try open()
        return try database.read {
            guard try database.conversationExists(id: id) else {
                throw ToolError.conversationNotFound(id: id)
            }
            let total = try database.messageCount(inConversation: id)
            let rows = try database.messages(inConversation: id, limit: limit, offset: offset)
            let label = try database.chatLabels(ids: [id])[id]
            return MessagePage(
                messages: rows.map { $0.labelled(label) },
                scanned: rows.count, hitScanCeiling: false, total: total)
        }
    }

    public func search(_ filter: MessageFilter, limit: Int, offset: Int) async throws
        -> MessagePage
    {
        let database = try open()
        return try database.read {
            if let chatID = filter.chatID, try !database.conversationExists(id: chatID) {
                throw ToolError.conversationNotFound(id: chatID)
            }

            let handleIDs = try filter.participant.map { try database.handleIDs(matching: $0) }
            let wanted = offset + limit + 1
            var matched = 0
            var page: [MessageRecord] = []
            var oldestScanned: Date?

            let scan = try database.scanMessages(
                chatID: filter.chatID, handleIDs: handleIDs, service: filter.service,
                hasAttachment: filter.hasAttachment, fromMe: filter.fromMe,
                from: filter.from, to: filter.to, ceiling: filter.scanCeiling
            ) { record in
                oldestScanned = record.date ?? oldestScanned
                if filter.accepts(record) {
                    matched += 1
                    if matched > offset, page.count < limit { page.append(record) }
                }
                return matched < wanted
            }

            let hasMore = matched == wanted
            let labels = try database.chatLabels(ids: page.compactMap(\.chatID))
            return MessagePage(
                messages: page.map { $0.labelled($0.chatID.flatMap { labels[$0] }) },
                scanned: scan.scanned, hitScanCeiling: scan.hitCeiling,
                total: hasMore ? nil : matched, hasMore: hasMore, oldestScanned: oldestScanned)
        }
    }

    public func message(id: Int64) async throws -> MessageDetail? {
        let database = try open()
        return try database.read {
            guard let record = try database.message(id: id) else { return nil }
            let label = try record.chatID.flatMap { try database.chatLabels(ids: [$0])[$0] }
            return MessageDetail(
                message: record.labelled(label), attachments: try database.attachments(messageIDs: [id]))
        }
    }

    public func attachments(messageIDs: [Int64]) async throws -> [AttachmentRecord] {
        let database = try open()
        return try database.read { try database.attachments(messageIDs: messageIDs) }
    }

    private func walBytes() throws -> Int64? {
        let path = databasePath + "-wal"
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return (attributes[.size] as? NSNumber)?.int64Value
    }

    public func exportAttachments(attachmentIDs: [Int64], deadline: Date) async throws
        -> [AttachmentExportResult]
    {
        guard let folder = folders.destination else { throw ToolError.noFolderChosen }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue
        else { throw ToolError.chosenFolderMissing(path: folder.path) }

        let database = try open()
        let found = try database.read { try database.attachments(attachmentIDs: attachmentIDs) }
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var results: [AttachmentExportResult] = []
        for identifier in attachmentIDs {
            guard let record = byID[identifier] else {
                results.append(
                    AttachmentExportResult(attachmentID: identifier, name: nil, outcome: .unknownID))
                continue
            }
            let outcome: AttachmentExportOutcome =
                Date() < deadline ? exporter.export(record, into: folder) : .notReached
            results.append(
                AttachmentExportResult(
                    attachmentID: identifier, name: record.transferName, outcome: outcome))
        }
        return results
    }
}
