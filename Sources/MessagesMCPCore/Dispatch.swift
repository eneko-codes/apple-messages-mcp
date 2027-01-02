import Foundation
import Synchronization

public struct ToolReply: Sendable {
    public var text: String
    public var objects: [TouchedObject]
    public var count: Int?

    public init(_ text: String, objects: [TouchedObject], count: Int? = nil) {
        self.text = text
        self.objects = objects
        self.count = count
    }
}

final class Subject: Sendable {
    private let held = Mutex<[TouchedObject]>([])
    var objects: [TouchedObject] { held.withLock { $0 } }
    func set(_ objects: [TouchedObject]) { held.withLock { $0 = objects } }
}

struct SendRequest: Sendable {
    var content: OutgoingContent
    var target: SendTarget
    var expectedName: String
}

public struct MessageTools: ToolHandler {
    @TaskLocal static var subject: Subject?

    private let store: any MessageStore
    private let scripting: any MessagesScripting
    private let calendar: Calendar
    private let format: Format
    private let timeout: Duration
    private let home: URL
    private let folders: ChosenFolders

    public static let defaultTimeout = Duration.seconds(50)

    public init(
        store: any MessageStore, scripting: any MessagesScripting,
        calendar: Calendar = .current, timeout: Duration = MessageTools.defaultTimeout,
        home: URL = UserHome.url, folders: ChosenFolders = .shared
    ) {
        self.store = store
        self.scripting = scripting
        self.calendar = calendar
        self.format = Format(calendar: calendar)
        self.timeout = timeout
        self.home = home
        self.folders = folders
    }

    public func handle(_ parameters: ToolCall) async -> ToolOutput {
        let started = ContinuousClock.now
        let subject = Subject()
        let trail = FinderAlias.Trail()
        let outcome = await Self.$subject.withValue(subject) {
            await FinderAlias.$trail.withValue(trail) {
                await ToolStandard.$noticesAddedLater.withValue({ trail.notices }) {
                    await Deadline.run(within: timeout) {
                        do {
                            return Result<ToolReply, any Error>.success(try await run(parameters))
                        } catch {
                            return .failure(error)
                        }
                    }
                }
            }
        }
        switch outcome {
        case .success(let reply)?:
            return ToolOutput(text: ToolStandard.withNotices(trail.notices, reply.text), objects: reply.objects, count: reply.count)
        case .failure(let error)?:
            return failure(error, tool: parameters.name, since: started, objects: subject.objects, notices: trail.notices)
        case nil:
            let effect: TimeoutEffect =
                switch parameters.name {
                case ToolCatalog.sendName: .sends
                case ToolCatalog.accountsName, ToolCatalog.participantsName, ToolCatalog.chatsName,
                    ToolCatalog.fileTransfersName: .dictionaryReads
                case ToolCatalog.exportName: .exports
                default: .reads
                }
            return failure(
                ToolError.timedOut(
                    seconds: Double(timeout.components.seconds)
                        + Double(timeout.components.attoseconds) / 1e18,
                    effect: effect),
                tool: parameters.name, since: started, objects: subject.objects, notices: trail.notices)
        }
    }

    private func failure(
        _ error: any Error, tool: String, since started: ContinuousClock.Instant,
        objects: [TouchedObject], notices: [String]
    ) -> ToolOutput {
        Diagnostics.toolFailed(tool, error: error, since: started)
        let known = error as? ToolError ?? ToolError.storeFailure(error.localizedDescription)
        return ToolOutput(failure: Diagnostics.kind(of: known), text: ToolStandard.withNotices(notices, known.message), objects: objects)
    }

    private func concerning(_ objects: TouchedObject...) {
        Self.subject?.set(objects)
    }

    private func run(_ parameters: ToolCall) async throws -> ToolReply {
        guard let tool = ToolCatalog.all().first(where: { $0.name == parameters.name }) else {
            throw ToolError.unknownTool(parameters.name)
        }
        let taken = (tool.inputSchema.objectValue?["properties"]?.objectValue ?? [:]).keys.sorted()
        if let stray = (parameters.arguments ?? [:]).keys.sorted().first(where: { !taken.contains($0) }) {
            throw ToolError.unknownArgument(name: stray, tool: tool.name, taken: taken)
        }
        let arguments = Arguments(parameters.arguments, calendar: calendar)

        if tool.name == ToolCatalog.statusName {
            return ToolReply(
                format.status(
                    folders: folders,
                    try await store.status(), scripting: scripting.availability(),
                    binaryPath: Self.binaryPath),
                objects: [])
        }

        let request = tool.name == ToolCatalog.sendName ? try sendRequest(arguments) : nil

        if ToolCatalog.databaseNames.contains(tool.name) {
            let access = store.access()
            guard access.isUsable else { throw ToolError.notAuthorized(access) }
        } else {
            let availability = scripting.availability()
            guard !availability.blocksCalls else { throw ToolError.notAvailable(availability) }
        }

        switch tool.name {
        case ToolCatalog.accountsName: return try await accounts(arguments)
        case ToolCatalog.participantsName: return try await participants(arguments)
        case ToolCatalog.chatsName: return try await chats(arguments)
        case ToolCatalog.fileTransfersName: return try await fileTransfers(arguments)
        case ToolCatalog.conversationsName: return try await conversations(arguments)
        case ToolCatalog.conversationName: return try await conversation(arguments)
        case ToolCatalog.messageName: return try await message(arguments)
        case ToolCatalog.searchName: return try await search(arguments)
        case ToolCatalog.attachmentsName: return try await attachments(arguments)
        case ToolCatalog.sendName:
            guard let request else { throw ToolError.unknownTool(tool.name) }
            return try await send(request)
        case ToolCatalog.exportName: return try await export(arguments)
        default: throw ToolError.unknownTool(tool.name)
        }
    }

    private static func page<Row>(
        of rows: [Row], notices: ([Row]) -> [String], render: ([Row]) -> String
    ) -> (text: String, shown: [Row]) {
        var size = max(rows.count, 1)
        while true {
            let shown = Array(rows.prefix(size))
            let text = ToolStandard.withNotices(notices(shown), render(shown))
            if text.utf16.count <= ToolStandard.longestResult || size <= 1 { return (text, shown) }
            size /= 2
        }
    }

    private func conversations(_ arguments: Arguments) async throws -> ToolReply {
        let page = try arguments.page(
            defaultLimit: Configuration.defaultConversationLimit,
            limits: Configuration.conversationLimitRange)
        let query = try arguments.optionalString("name_or_address_contains")

        let found = try await store.conversations(query: query, limit: page.limit, offset: page.offset)
        let result = Self.page(of: found.conversations) { shown in
            arguments.notices + [
                Notice.page(
                    offset: page.offset, count: shown.count, total: found.total, things: "conversations")
            ].compactMap { $0 }
        } render: {
            format.conversations($0, total: found.total, query: query)
        }
        return ToolReply(
            result.text,
            objects: result.shown.map { TouchedObject(name: LogName.conversation($0), identifier: String($0.id)) })
    }

    private func conversation(_ arguments: Arguments) async throws -> ToolReply {
        let id = try arguments.requiredID("conversation_id")
        let page = try arguments.page(
            defaultLimit: Configuration.defaultMessageLimit, limits: Configuration.messageLimitRange)

        let found = try await store.conversation(id: id, limit: page.limit, offset: page.offset)
        let total = found.total ?? page.offset + found.messages.count
        let result = Self.page(of: found.messages) { shown in
            arguments.notices + [
                Notice.page(offset: page.offset, count: shown.count, total: total, things: "messages"),
                shown.contains(where: Format.isClipped) ? Format.clippedNotice : nil,
            ].compactMap { $0 }
        } render: {
            format.conversationPage($0, conversationID: id, total: total)
        }
        let name = LogName.safe(found.messages.first?.chatLabel.map(Format.flattened), "conversation")
        return ToolReply(
            result.text, objects: [TouchedObject(name: name, identifier: String(id))],
            count: result.shown.count)
    }

    private func message(_ arguments: Arguments) async throws -> ToolReply {
        let id = try arguments.requiredID("message_id")
        let offset = try arguments.int("character_offset", default: 0, in: Configuration.offsetRange)
        let limit = try arguments.int(
            "max_characters", default: Configuration.defaultMessageWindow, in: Configuration.messageWindowRange)
        guard let detail = try await store.message(id: id) else { throw ToolError.messageNotFound(id: id) }
        let window = ToolStandard.window(
            of: Format.body(of: detail.message), characterOffset: offset, maxCharacters: limit)
        let text = ToolStandard.withNotices(
            arguments.notices + [window.notice].compactMap { $0 }, format.messageDetail(detail, text: window.text))
        return ToolReply(
            text, objects: [TouchedObject(name: LogName.message(detail.message, calendar: calendar), identifier: String(id))])
    }

    private func search(_ arguments: Arguments) async throws -> ToolReply {
        var filter = MessageFilter()
        filter.query = try arguments.optionalString("text_contains")
        filter.participant = try arguments.optionalString("participant_address")
        filter.chatID = try arguments.optionalID("conversation_id")
        let from = try arguments.optionalDate("from_date")
        let to = try arguments.optionalDate("to_date")
        if let from, let to, to.end <= from.date { throw ToolError.endBeforeStart }
        filter.from = from?.date
        filter.to = to?.end
        filter.hasAttachment = try arguments.optionalBool("has_attachment")
        filter.service = try arguments.optionalString("service")
        filter.fromMe = try arguments.optionalBool("from_me")
        filter.scanCeiling = Configuration.scanLimit

        let page = try arguments.page(
            defaultLimit: Configuration.defaultMessageLimit, limits: Configuration.messageLimitRange)

        let found = try await store.search(filter, limit: page.limit, offset: page.offset)
        let result = Self.page(of: found.messages) { shown in
            var notices = arguments.notices
            if found.hitScanCeiling { notices.append(scanStopped(found)) }
            let position: String? =
                found.hitScanCeiling && !found.hasMore
                ? Self.reachedPosition(offset: page.offset, count: shown.count, total: found.total ?? 0)
                : Notice.page(
                    offset: page.offset, count: shown.count, total: found.hasMore ? nil : found.total,
                    things: "messages")
            notices.append(
                contentsOf: [position, shown.contains(where: Format.isClipped) ? Format.clippedNotice : nil]
                    .compactMap { $0 })
            return notices
        } render: {
            format.searchResults($0, page: found, filter: filter)
        }
        var seen = Set<Int64>()
        let conversations = result.shown.compactMap { record -> TouchedObject? in
            guard let chatID = record.chatID, seen.insert(chatID).inserted else { return nil }
            return TouchedObject(
                name: LogName.safe(record.chatLabel.map(Format.flattened), "conversation"), identifier: String(chatID))
        }
        return ToolReply(result.text, objects: conversations, count: result.shown.count)
    }

    static func reachedPosition(offset: Int, count: Int, total: Int) -> String? {
        guard offset > 0 || count < total else { return nil }
        guard count > 0 else {
            return "Showing 0 of the \(total) messages found before the scan stopped: offset=\(offset) is past the last of them."
        }
        return "Showing \(offset + 1)–\(offset + count) of the \(total) messages found before the scan stopped."
    }

    private func scanStopped(_ found: MessagePage) -> String {
        let narrowBy =
            found.oldestScanned.map {
                "to_date=\(DateParsing.roundTrip($0, calendar: calendar)) with offset=0 to go on from "
                    + "the oldest message scanned, or by participant_address or conversation_id"
            } ?? "to_date, participant_address or conversation_id"
        return Notice.scanStopped(after: found.scanned, things: "messages", narrowBy: narrowBy)
    }

    private func attachments(_ arguments: Arguments) async throws -> ToolReply {
        let ids = try arguments.requiredIDs("message_ids", atMost: Configuration.maximumMessageIDs)
        let page = try arguments.page(
            defaultLimit: Configuration.defaultAttachmentLimit,
            limits: Configuration.attachmentLimitRange)

        let all = try await store.attachments(messageIDs: ids)
            .sorted { ($0.messageID, $0.id) < ($1.messageID, $1.id) }
        var shown: [AttachmentRecord] = []
        let text = ToolStandard.page(
            of: all, limit: page.limit, offset: page.offset, things: "attachments",
            notices: arguments.notices
        ) { rows in
            shown = rows
            return format.attachments(rows, total: all.count, requested: Set(ids).count)
        }
        return ToolReply(
            text,
            objects: shown.map {
                TouchedObject(name: LogName.safe($0.transferName, "attachment"), identifier: String($0.id))
            })
    }

    private func scriptingListing<Row: Sendable & Equatable>(
        _ read: ScriptingPage<Row>, page: (limit: Int, offset: Int), things: String, key: String,
        arguments: Arguments, unread: @escaping (Row) -> Bool, extraNotices: ([Row]) -> [String] = { _ in [] },
        object: @escaping (Row) -> TouchedObject, value: @escaping (Row) -> Value
    ) -> ToolReply {
        let result = Self.page(of: read.rows) { shown in
            var notices = arguments.notices
            if read.reachedDeadline {
                notices.append(
                    Notice.partial(
                        after: read.rows.count, things: things,
                        narrowBy: "a lower limit; call again with offset=\(page.offset + read.rows.count)"))
            }
            if !(read.reachedDeadline && shown.isEmpty) {
                notices.append(
                    contentsOf: [
                        Notice.page(
                            offset: page.offset, count: shown.count, total: read.total, things: things)
                    ].compactMap { $0 })
            }
            let unreadRows = shown.filter(unread).count
            return notices + (unreadRows > 0 ? [Format.unreadNotice(rows: unreadRows)] : [])
                + extraNotices(shown)
        } render: {
            format.listing(key, $0.map(value), total: read.total)
        }
        return ToolReply(result.text, objects: result.shown.map(object))
    }

    private func accounts(_ arguments: Arguments) async throws -> ToolReply {
        let page = try arguments.page(
            defaultLimit: Configuration.defaultScriptingLimit,
            limits: Configuration.scriptingLimitRange)
        let read = try await scripting.accounts(offset: page.offset, limit: page.limit)
        return scriptingListing(
            read, page: page, things: "accounts", key: "accounts", arguments: arguments,
            unread: { !$0.unread.isEmpty },
            object: { TouchedObject(name: LogName.safe($0.description, "account")) },
            value: Format.value)
    }

    private func participants(_ arguments: Arguments) async throws -> ToolReply {
        let accountID = try arguments.optionalString(
            "account_id", atMost: Configuration.maximumScriptingIdentifierCharacters)
        let chatID = try arguments.optionalString(
            "chat_id", atMost: Configuration.maximumScriptingIdentifierCharacters)
        if accountID != nil, chatID != nil {
            throw ToolError.badArgument(
                name: "chat_id", reason: "give account_id or chat_id, not both")
        }
        let page = try arguments.page(
            defaultLimit: Configuration.defaultScriptingLimit,
            limits: Configuration.scriptingLimitRange)
        let read = try await scripting.participants(
            accountID: accountID, chatID: chatID, offset: page.offset, limit: page.limit)
        return scriptingListing(
            read, page: page, things: "participants", key: "participants", arguments: arguments,
            unread: { !$0.unread.isEmpty },
            object: { TouchedObject(name: LogName.safe($0.name, "participant")) },
            value: Format.value)
    }

    private func chats(_ arguments: Arguments) async throws -> ToolReply {
        let accountID = try arguments.optionalString(
            "account_id", atMost: Configuration.maximumScriptingIdentifierCharacters)
        let page = try arguments.page(
            defaultLimit: Configuration.defaultScriptingLimit,
            limits: Configuration.scriptingLimitRange)
        let read = try await scripting.chats(
            accountID: accountID, offset: page.offset, limit: page.limit)
        return scriptingListing(
            read, page: page, things: "chats", key: "chats", arguments: arguments,
            unread: { !$0.unread.isEmpty },
            extraNotices: { shown in
                shown.contains { $0.participantCount > $0.participants.count }
                    ? [Format.participantsNotice] : []
            },
            object: {
                TouchedObject(name: LogName.safe($0.name, "chat"))
            },
            value: Format.value)
    }

    private func fileTransfers(_ arguments: Arguments) async throws -> ToolReply {
        let page = try arguments.page(
            defaultLimit: Configuration.defaultScriptingLimit,
            limits: Configuration.scriptingLimitRange)
        let read = try await scripting.fileTransfers(offset: page.offset, limit: page.limit)
        return scriptingListing(
            read, page: page, things: "file transfers", key: "fileTransfers",
            arguments: arguments, unread: { !$0.unread.isEmpty },
            object: { TouchedObject(name: LogName.safe($0.name, "file transfer"), identifier: $0.id) },
            value: format.value)
    }

    private func sendRequest(_ arguments: Arguments) throws -> SendRequest {
        let text = try arguments.optionalBody("text")
        let file = try arguments.optionalString("file", atMost: Configuration.maximumPathCharacters)
        let participantID = try arguments.optionalString(
            "participant_id", atMost: Configuration.maximumScriptingIdentifierCharacters)
        let chatID = try arguments.optionalString(
            "chat_id", atMost: Configuration.maximumScriptingIdentifierCharacters)
        let expectedName = try arguments.requiredString("expected_name", atMost: Configuration.maximumNameCharacters)

        let target: SendTarget
        switch (participantID, chatID) {
        case (let id?, nil): target = .participant(id)
        case (nil, let id?): target = .chat(id)
        default:
            throw ToolError.badArgument(
                name: "participant_id", reason: "give exactly one of participant_id and chat_id")
        }
        concerning(TouchedObject(name: LogName.safe(expectedName, "recipient")))

        let content: OutgoingContent
        switch (text, file) {
        case (let text?, nil):
            guard text.count <= Configuration.maximumSendCharacters else {
                throw ToolError.messageTooLong(
                    characters: text.count, maximum: Configuration.maximumSendCharacters)
            }
            content = .text(text)
        case (nil, let file?):
            content = .file(path: try Self.sendableFile(file, home: home, folders: folders))
        default:
            throw ToolError.badArgument(
                name: "text", reason: "give exactly one of text and file")
        }

        guard try arguments.bool("confirm") else {
            throw ToolError.confirmationRequired(action: "Sending a message")
        }
        return SendRequest(content: content, target: target, expectedName: expectedName)
    }

    private func send(_ request: SendRequest) async throws -> ToolReply {
        let receipt: SendReceipt
        do {
            receipt = try await scripting.send(
                request.content, to: request.target, expectedName: request.expectedName)
        } catch ToolError.nameMismatch(let kind, let expected, let present) {
            concerning(TouchedObject(name: LogName.safe(present, "recipient")))
            throw ToolError.nameMismatch(kind: kind, expected: expected, present: present)
        }
        let recipient = TouchedObject(name: LogName.safe(receipt.recipientName, "recipient"))
        concerning(recipient)
        return ToolReply(format.sent(receipt), objects: [recipient])
    }

    static let attachmentsFolder = "Library/Messages/Attachments"

    static func sendableFile(
        _ given: String, home: URL = UserHome.url, folders: ChosenFolders = .shared
    ) throws -> String {
        let path = UserHome.expandingTilde(in: given)
        guard path.hasPrefix("/") else {
            throw ToolError.fileNotSendable(given: given, reason: "is not an absolute path")
        }
        let attachments = home.appendingPathComponent(attachmentsFolder, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL.path
        func found(_ path: String) -> String {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        }
        func isSendable(_ path: String) -> Bool { path.hasPrefix(attachments + "/") || folders.contains(path) }
        let resolved: URL
        do {
            let original = try FinderAlias.following(path) { candidate in
                let real = found(candidate)
                return FinderAlias.processCanRead(candidate) && (real == attachments || isSendable(real))
            }
            resolved = URL(fileURLWithPath: found(original))
        } catch let problem as FinderAlias.Problem {
            throw ToolError.aliasNotFollowed(problem)
        }
        guard isSendable(resolved.path) else {
            throw ToolError.fileOutsideFolders(
                reason: folders.refusal(path: resolved.path, prefix: "messages"))
        }
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: resolved.path, isDirectory: &isDirectory) else {
            throw ToolError.fileNotSendable(given: given, reason: "does not exist, or this server cannot see it")
        }
        guard !isDirectory.boolValue else {
            throw ToolError.fileNotSendable(given: given, reason: "is a folder, not a file")
        }
        let attributes = try? manager.attributesOfItem(atPath: resolved.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular else {
            throw ToolError.fileNotSendable(given: given, reason: "is not a regular file")
        }
        guard (attributes?[.referenceCount] as? NSNumber)?.intValue ?? 1 <= 1 else {
            throw ToolError.fileNotSendable(given: given, reason: "has more than one link, so it may be a file from elsewhere")
        }
        return resolved.path
    }

    private func export(_ arguments: Arguments) async throws -> ToolReply {
        let requested = try arguments.requiredIDs(
            "attachment_ids", atMost: Configuration.maximumExportIDs)
        var seen = Set<Int64>()
        let ids = requested.filter { seen.insert($0).inserted }
        let results = try await store.exportAttachments(
            attachmentIDs: ids,
            deadline: Date(timeIntervalSinceNow: TimeInterval(Configuration.exportSeconds)))
        let unreached = results.filter { $0.outcome == .notReached }.map(\.attachmentID)
        let notices =
            arguments.notices
            + (unreached.isEmpty
                ? []
                : [
                    Notice.partial(
                        after: results.count - unreached.count, things: "attachments",
                        narrowBy: "attachment_ids, passing only "
                            + unreached.map(String.init).joined(separator: ", "))
                ])
        let copied = results.compactMap { result -> TouchedObject? in
            guard case .exported = result.outcome else { return nil }
            return TouchedObject(
                name: LogName.safe(result.name, "attachment"), identifier: String(result.attachmentID))
        }
        return ToolReply(
            ToolStandard.withNotices(notices, format.exported(results)), objects: copied)
    }

    static var binaryPath: String {
        CommandLine.arguments.first.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            ?? "(unknown)"
    }
}
