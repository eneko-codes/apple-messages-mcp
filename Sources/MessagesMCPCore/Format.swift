import Foundation

public struct Format: Sendable {
    let calendar: Calendar

    public init(calendar: Calendar) {
        self.calendar = calendar
    }

    static func pad(_ text: String, to width: Int) -> String {
        let shortfall = width - text.count
        return shortfall > 0 ? text + String(repeating: " ", count: shortfall) : text
    }

    static func block(_ rows: [(String, String?)]) -> String {
        let present = rows.compactMap { label, value -> (String, String)? in
            guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return (label, value)
        }
        guard let width = present.map(\.0.count).max() else { return "" }
        let indent = String(repeating: " ", count: width + 3)
        return present.map { label, value in
            let wrapped = value.split(separator: "\n", omittingEmptySubsequences: false)
                .joined(separator: "\n" + indent)
            return "  \(pad(label, to: width)) \(wrapped)"
        }.joined(separator: "\n")
    }

    static func flattened(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ⏎ ")
    }

    static func oneLine(_ text: String, width: Int) -> String {
        let flattened = flattened(text)
        guard flattened.count > width else { return flattened }
        return String(flattened.prefix(width - 1)) + "…"
    }

    static func isClipped(_ record: MessageRecord) -> Bool {
        flattened(body(of: record)).count > Configuration.textWidth
    }

    static let clippedNotice = Notice.clipped(
        field: "Text", width: Configuration.textWidth, tool: ToolCatalog.messageName)

    static func senderName(_ record: MessageRecord) -> String { flattened(who(record)) }

    func messageName(_ record: MessageRecord) -> String {
        "\(Self.senderName(record)), \(timestampWithYear(record.date))"
    }

    func messageDetail(_ detail: MessageDetail, text: String) -> String {
        let record = detail.message
        var lines = [
            Self.block([
                ("message", "\(record.id)"),
                ("sender", record.isFromMe ? "me" : record.handle.map(Self.flattened)),
                ("sent", timestampWithYear(record.date) + " (" + calendar.timeZone.identifier + ")"),
                ("edited", record.dateEdited.map { timestampWithYear($0) }),
                ("subject", record.subject.map(Self.flattened)),
                (
                    "conversation",
                    record.chatID.map { "\(record.chatLabel.map(Self.flattened) ?? "(no name)") (id \($0))" }
                ),
            ])
        ]
        for attachment in detail.attachments {
            lines.append(
                "  attachment \(attachment.transferName ?? "(no name)") (id \(attachment.id))"
                    + (attachment.existsOnDisk ? "" : ", not on this Mac"))
        }
        lines.append("")
        lines.append(text)
        return lines.joined(separator: "\n")
    }

    static let participantFilterNotice =
        "participant_address matches the other party recorded on a message, which is absent on your own messages in a group chat: pass conversation_id to search a whole group thread."

    static func nothing(_ none: String, matching: Int) -> String {
        matching == 0 ? none : "(nothing at this offset)"
    }

    static func plural(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    func timestamp(_ date: Date?) -> String {
        guard let date else { return "(no date)" }
        return DateParsing.day(date, calendar: calendar) + " "
            + DateParsing.time(date, calendar: calendar)
    }

    func timestampWithYear(_ date: Date?) -> String {
        guard let date else { return "(no date)" }
        return DateParsing.dayWithYear(date, calendar: calendar) + " "
            + DateParsing.time(date, calendar: calendar)
    }

    static func placeholder(for record: MessageRecord) -> String {
        if record.hasAttachments { return "(attachment only)" }
        if record.associatedMessageType != 0 {
            return "(reaction or edit marker, type \(record.associatedMessageType))"
        }
        return "(no text — rich payload, sticker or app message)"
    }

    static func body(of record: MessageRecord) -> String {
        guard let text = record.text, !text.isEmpty else { return placeholder(for: record) }
        return text
    }

    public func status(
        folders: ChosenFolders,
        _ status: StoreStatus, scripting: ScriptingAvailability, binaryPath: String
    ) -> String {
        var lines = ["apple-messages-mcp \(MessagesMCPServer.version)"]

        lines.append("")
        lines.append("READ · local Messages database (and attachments to export)")
        lines.append(
            Self.block([
                ("access", ToolError.accessMessage(status.access).split(separator: "\n").first.map(String.init)),
                ("database", status.databasePath),
                ("opened", status.readsWriteAheadLog.map {
                    $0 ? "read-only, through the write-ahead log (never writes)"
                        : "read-only and immutable: no write-ahead log exists, so nothing has it open (never writes)"
                }),
                ("date unit", status.dateUnit?.rawValue),
                ("conversations", status.conversationCount.map(String.init)),
                ("messages", status.messageCount.map(String.init)),
                ("attachments", status.attachmentCount.map(String.init)),
                ("newest", status.newestMessageDate.map { timestampWithYear($0) }),
                ("write-ahead log", status.walBytes.map { "\($0) bytes, read on every call" }),
            ]))

        lines.append("")
        lines.append("SCRIPTING · Messages, through Apple events")
        lines.append(
            Self.block([
                ("state", ToolError.availabilityMessage(scripting).split(separator: "\n").first.map(String.init)),
                ("gated by", "each tool's permission switch in Claude Desktop"),
            ]))

        lines.append("")
        lines.append("FILES · to send, and attachments to export")
        lines.append("  \(folders.summary) messages_choose_folder lets the person choose one.")

        lines.append("")
        lines.append("LIMITS")
        func page(_ fallback: Int, _ range: ClosedRange<Int>) -> String {
            "\(fallback) by default, \(range.upperBound) at most"
        }
        lines.append(
            Self.block([
                ("conversations per page", page(Configuration.defaultConversationLimit, Configuration.conversationLimitRange)),
                ("messages per page", page(Configuration.defaultMessageLimit, Configuration.messageLimitRange)),
                ("attachments per page", page(Configuration.defaultAttachmentLimit, Configuration.attachmentLimitRange)),
                ("accounts, participants, chats and file transfers per page", page(Configuration.defaultScriptingLimit, Configuration.scriptingLimitRange)),
                ("text shown per message", "\(Configuration.textWidth) characters"),
                ("scan ceiling", "\(Configuration.scanLimit) messages per search"),
                ("max send length", "\(Configuration.maximumSendCharacters) characters"),
                ("attachments per export", "\(Configuration.maximumExportIDs) at most"),
                ("call deadline", "\(MessageTools.defaultTimeout.components.seconds) seconds"),
            ]))

        lines.append("")
        lines.append("  binary  \(binaryPath)")

        if !status.access.isUsable {
            lines.append("")
            lines.append(ToolError.accessMessage(status.access))
        }
        if scripting != .ready {
            lines.append("")
            lines.append(ToolError.availabilityMessage(scripting))
        }
        return lines.joined(separator: "\n")
    }

    public func conversations(_ rows: [Conversation], total: Int, query: String?) -> String {
        let scope = query.map { " matching \"\(ToolStandard.echo($0))\"" } ?? ""
        let header = "Conversations\(scope): \(total), ordered by latest message (newest first), then highest id."
        guard !rows.isEmpty else {
            let none =
                query == nil
                ? "Messages holds no conversations."
                : "Nothing matched. messages_list_conversations with no query lists them all."
            return header + "\n" + Self.nothing(none, matching: total)
        }

        let whenWidth = rows.map { timestamp($0.lastMessageDate).count }.max() ?? 0
        let labels = rows.map { Self.flattened($0.label) }
        let labelWidth = min(labels.map(\.count).max() ?? 0, Configuration.labelColumnWidth)

        var lines = [header]
        for (conversation, label) in zip(rows, labels) {
            var line = Self.pad(timestamp(conversation.lastMessageDate), to: whenWidth)
            line += "  " + Self.pad(label, to: labelWidth)
            line += "  " + (conversation.isGroup ? "group" : "1:1  ")
            line += "  " + Self.pad("\(conversation.messageCount) msg", to: 10)
            if conversation.unreadCount > 0 { line += "  \(conversation.unreadCount) unread" }
            if let service = conversation.serviceName, !service.isEmpty { line += "  \(service)" }
            line += "  id=\(conversation.id)"
            if let name = conversation.displayName, !name.isEmpty, !conversation.participants.isEmpty {
                line += "  with " + conversation.participants.joined(separator: ", ")
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    public func conversationPage(_ rows: [MessageRecord], conversationID: Int64, total: Int) -> String {
        let label = rows.first?.chatLabel.map { Self.flattened($0) }
        let header =
            "\(label ?? "conversation \(conversationID)") · id=\(conversationID) · "
            + "\(Self.plural(total, "message")), ordered newest first, then highest id."

        guard !rows.isEmpty else {
            return header + "\n" + Self.nothing("This conversation has no messages.", matching: total)
        }

        var lines = [header]
        let whenWidth = rows.map { timestamp($0.date).count }.max() ?? 0
        let whoWidth = Self.senderColumn(rows)

        for record in rows {
            var line = Self.pad(timestamp(record.date), to: whenWidth)
            line += "  " + Self.pad(Self.who(record), to: whoWidth)
            line += "  " + Self.oneLine(Self.body(of: record), width: Configuration.textWidth)
            if record.hasAttachments { line += "  📎" }
            if record.dateEdited != nil { line += "  (edited)" }
            lines.append(line + "  id=\(record.id)")
        }
        return lines.joined(separator: "\n")
    }

    static func who(_ record: MessageRecord) -> String {
        if record.isFromMe { return "me" }
        return record.handle.map { flattened($0) } ?? "them"
    }

    static func senderColumn(_ rows: [MessageRecord]) -> Int {
        min(rows.map { who($0).count }.max() ?? 0, Configuration.senderColumnWidth)
    }

    public func searchResults(_ rows: [MessageRecord], page: MessagePage, filter: MessageFilter) -> String {
        var criteria: [String] = []
        if let query = filter.query { criteria.append("text \"\(ToolStandard.echo(query))\"") }
        if let participant = filter.participant {
            criteria.append("with \(ToolStandard.echo(participant))")
        }
        if let chatID = filter.chatID { criteria.append("in conversation \(chatID)") }
        if let from = filter.from {
            criteria.append("from \(DateParsing.roundTrip(from, calendar: calendar))")
        }
        if let to = filter.to {
            criteria.append("before \(DateParsing.roundTrip(to, calendar: calendar))")
        }
        if let hasAttachment = filter.hasAttachment {
            criteria.append(hasAttachment ? "with attachments" : "without attachments")
        }
        if let service = filter.service { criteria.append("service \(ToolStandard.echo(service))") }
        if let fromMe = filter.fromMe { criteria.append(fromMe ? "sent by me" : "received") }

        var scan = "Scanned \(Self.plural(page.scanned, "message"))"
        if let oldest = page.oldestScanned {
            scan += " back to \(DateParsing.roundTrip(oldest, calendar: calendar))"
        }
        var lines = [
            "Messages: \(rows.count) shown · "
                + (criteria.isEmpty ? "no filters" : criteria.joined(separator: " · "))
                + " · times in \(calendar.timeZone.identifier)",
            "\(scan). Ordered newest first, then highest id.",
        ]

        guard !rows.isEmpty else {
            lines.append(Self.nothing("No messages matched.", matching: page.hasMore ? 1 : page.total ?? 0))
            if filter.participant != nil, filter.chatID == nil {
                lines.append(Self.participantFilterNotice)
            }
            return lines.joined(separator: "\n")
        }

        let whenWidth = rows.map { timestampWithYear($0.date).count }.max() ?? 0
        let whoWidth = Self.senderColumn(rows)

        for record in rows {
            var line = Self.pad(timestampWithYear(record.date), to: whenWidth)
            line += "  " + Self.pad(Self.who(record), to: whoWidth)
            if let label = record.chatLabel, !label.isEmpty {
                line += "  [" + Self.flattened(label) + (record.chatID.map { " · conversation \($0)" } ?? "") + "]"
            }
            line += "  " + Self.oneLine(Self.body(of: record), width: Configuration.textWidth)
            if record.hasAttachments { line += "  📎" }
            lines.append(line + "  id=\(record.id)")
        }
        return lines.joined(separator: "\n")
    }

    public func attachments(_ rows: [AttachmentRecord], total: Int, requested: Int) -> String {
        let header =
            "Attachments: \(total) on \(Self.plural(requested, "message")) given, "
            + "ordered by message id, then attachment id."
        guard !rows.isEmpty else {
            let none = requested == 1
                ? "That message has no attachment." : "None of those messages has an attachment."
            return header + "\n" + Self.nothing(none, matching: total)
        }

        var lines = [header]
        for record in rows {
            let size = record.totalBytes > 0 ? Self.bytes(record.totalBytes) : "size unknown"
            var fields: [(String, String?)] = [
                ("attachment", String(record.id)),
                ("message", String(record.messageID)),
                ("name", record.transferName),
                ("type", [record.mimeType, record.uti].compactMap { $0 }.joined(separator: " · ")),
                ("size", size),
                ("direction", record.isOutgoing ? "sent" : "received"),
                ("created", record.createdDate.map { timestampWithYear($0) }),
                ("path", record.path),
            ]
            if !record.existsOnDisk {
                fields.append(("on disk", "NO — the file is gone or offloaded to iCloud"))
            }
            lines.append("")
            lines.append(Self.block(fields))
        }
        return lines.joined(separator: "\n")
    }

    static func bytes(_ count: Int64) -> String {
        let units = ["B", "KB", "MB", "GB"]
        var value = Double(count)
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024
            index += 1
        }
        return index == 0
            ? "\(count) B" : String(format: "%.1f %@", value, units[index])
    }

    public func sent(_ receipt: SendReceipt) -> String {
        let body: String? = if case .text(let text) = receipt.content { text } else { nil }
        let widest = max(body?.count ?? 0, 1)
        return ToolStandard.fitting(widest) { size in
            var notices: [String] = []
            let what: (String, String?)
            switch receipt.content {
            case .text(let text):
                let shown = String(text.prefix(size))
                if shown.count < text.count {
                    notices.append(
                        "Text: characters 1–\(shown.count) of \(text.count). All of it was "
                            + "sent; the rest is the text given in the call.")
                }
                what = ("text", shown)
            case .file(let path):
                what = ("file", path)
            }
            var lines = ["Sent to \(Self.flattened(receipt.recipientName)). This cannot be recalled."]
            lines.append("")
            lines.append(
                Self.block([
                    ("to", "\(Self.flattened(receipt.recipientName)) (\(receipt.target.kind) \(receipt.target.id))"),
                    what,
                ]))
            lines.append("")
            lines.append(
                "Messages accepted the send command. Whether the message was delivered was not read back; "
                    + "the conversation in Messages shows it once Messages has written it.")
            return ToolStandard.withNotices(notices, lines.joined(separator: "\n"))
        }
    }

    static let participantsNotice = """
        Each chat shows its first \(Configuration.participantsPerChat) participants; \
        messages_list_participants with chat_id lists all of them.
        """

    public func exported(_ results: [AttachmentExportResult]) -> String {
        var lines: [String] = []
        for result in results {
            let label = result.name.map { " (\(Self.flattened($0)))" } ?? ""
            let head = "attachment \(result.attachmentID)\(label)"
            switch result.outcome {
            case .exported(let destination):
                lines.append("\(head): copied to \(destination)")
            case .notOnThisMac(let reason):
                lines.append("\(head): NOT COPIED, \(reason)")
            case .refused(let reason):
                lines.append("\(head): REFUSED, \(reason)")
            case .unknownID:
                lines.append("\(head): NOT COPIED, the database holds no attachment with this id")
            case .failed(let reason):
                lines.append("\(head): FAILED, \(ToolError.detail(reason))")
            case .notReached:
                lines.append("\(head): NOT REACHED, the time limit passed first")
            }
        }
        let copied = results.filter { if case .exported = $0.outcome { true } else { false } }.count
        return "Copied \(copied) of \(results.count), never over an existing file.\n\n"
            + lines.joined(separator: "\n")
    }

    static func json(_ value: Value) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8)
        else { return "null" }
        return text
    }

    func isoDate(_ date: Date?) -> Value {
        guard let date else { return .null }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = calendar.timeZone
        return .string(formatter.string(from: date))
    }

    static func text(_ text: String?) -> Value { text.map(Value.string) ?? .null }

    static func unreadEntry(_ unread: [String: Int]) -> [String: Value] {
        unread.isEmpty ? [:] : ["unread": .object(unread.mapValues { .int($0) })]
    }

    static func unreadNotice(rows: Int) -> String {
        "\(rows) \(rows == 1 ? "row has" : "rows have") properties that could not be read: each has an 'unread' object naming "
            + "the property and the Apple event error number, and the property is null only "
            + "because it was not read."
    }

    static func value(_ account: AccountRecord) -> Value {
        .object(
            [
                "id": text(account.id), "description": text(account.description),
                "enabled": .bool(account.enabled),
                "connectionStatus": .string(account.connectionStatus),
                "serviceType": .string(account.serviceType),
            ].merging(unreadEntry(account.unread)) { $1 })
    }

    static func value(_ participant: ParticipantRecord) -> Value {
        .object(
            [
                "id": text(participant.id), "account": text(participant.account),
                "name": text(participant.name), "handle": text(participant.handle),
                "firstName": text(participant.firstName), "lastName": text(participant.lastName),
                "fullName": text(participant.fullName),
            ].merging(unreadEntry(participant.unread)) { $1 })
    }

    static func value(_ chat: ChatRecord) -> Value {
        .object(
            [
                "id": text(chat.id), "name": text(chat.name), "account": text(chat.account),
                "accountName": text(chat.accountName),
                "participantCount": .int(chat.participantCount),
                "participants": .array(
                    chat.participants.map {
                        ["id": text($0.id), "name": text($0.name), "handle": text($0.handle)]
                    }),
            ].merging(unreadEntry(chat.unread)) { $1 })
    }

    func value(_ transfer: FileTransferRecord) -> Value {
        .object(
            [
                "id": Self.text(transfer.id), "name": Self.text(transfer.name),
                "filePath": Self.text(transfer.filePath), "direction": .string(transfer.direction),
                "account": Self.text(transfer.account), "accountName": Self.text(transfer.accountName),
                "participant": Self.text(transfer.participant),
                "participantName": Self.text(transfer.participantName),
                "fileSize": .int(transfer.fileSize), "fileProgress": .int(transfer.fileProgress),
                "transferStatus": .string(transfer.transferStatus), "started": isoDate(transfer.started),
            ].merging(Self.unreadEntry(transfer.unread)) { $1 })
    }

    func listing(_ key: String, _ rows: [Value], total: Int) -> String {
        Self.json([key: .array(rows), "total": .int(total)])
    }
}
