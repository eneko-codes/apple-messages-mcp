import Foundation

public enum ToolCatalog {

    public static let statusName = "messages_status"
    public static let accountsName = "messages_list_accounts"
    public static let participantsName = "messages_list_participants"
    public static let chatsName = "messages_list_chats"
    public static let fileTransfersName = "messages_list_file_transfers"
    public static let conversationsName = "messages_list_conversations"
    public static let conversationName = "messages_get_conversation"
    public static let messageName = "messages_get_message"
    public static let searchName = "messages_search"
    public static let attachmentsName = "messages_list_attachments"
    public static let sendName = "messages_send"
    public static let exportName = "messages_export_attachments"

    public static func all() -> [Tool] {
        [
            status, accounts, participants, chats, fileTransfers, send, conversations, conversation,
            message, search, attachments, export,
        ]
    }

    public static let databaseNames: Set<String> = [
        conversationsName, conversationName, messageName, searchName, attachmentsName, exportName,
    ]

    private static func object(properties: [String: Value], required: [String] = []) -> Value {
        var schema: [String: Value] = [
            "type": .string("object"),
            "properties": .object(properties),
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        schema["additionalProperties"] = .bool(false)
        return .object(schema)
    }

    private static func string(_ description: String) -> Value {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func boolean(_ description: String) -> Value {
        .object(["type": .string("boolean"), "description": .string(description)])
    }

    private static func integer(
        _ description: String, range: ClosedRange<Int>, default def: Int? = nil
    ) -> Value {
        var schema: [String: Value] = [
            "type": .string("integer"), "description": .string(description),
            "minimum": .int(range.lowerBound), "maximum": .int(range.upperBound),
        ]
        if let def { schema["default"] = .int(def) }
        return .object(schema)
    }

    private static func identifier(_ description: String) -> Value {
        integer(description, range: Configuration.identifierRange)
    }

    private static let dateHelp = """
        Accepts 2026-08-12 (whole day), 2026-08-12T09:00 (local time), or \
        2026-08-12T09:00:00+02:00 (explicit offset).
        """

    private static func limit(_ things: String, range: ClosedRange<Int>, default def: Int) -> Value {
        integer("Maximum number of \(things) in one page.", range: range, default: def)
    }

    private static let offset = integer(
        """
        Number of rows to skip. A result that does not hold every row says, in its first \
        lines, the offset to pass for the next page.
        """, range: Configuration.offsetRange, default: 0)

    private static let readOnly = Tool.Annotations(
        readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)

    private static let scriptingNote = """
        Messages must be running; this server never launches it. A property Messages would not give is \
        null, and the row's 'unread' object names it with the Apple event error number.
        """

    private static let conversationID = "Id returned by messages_list_conversations, the row id of the conversation in the Messages database. It means nothing on another Mac."

    static let status = Tool(
        name: statusName,
        title: "Messages access status",
        description: """
            Checks the two things this server needs: access to the Messages database, which macOS \
            gives only by hand in System Settings, and Automation permission to control Messages. \
            It reads no message text and sends no Apple event; the database is opened only to \
            count its rows.

            Returns text: the database access state with its path and how it was opened, how many \
            conversations, messages and attachments it holds, the date of its newest message, the \
            Automation state for Messages, the limits the other tools work to, and the exact path \
            of the binary that needs access to ~/Library/Messages.
            """,
        inputSchema: object(properties: [:]),
        annotations: readOnly,
        effect: .read,
        on: "access")

    static let accounts = Tool(
        name: accountsName,
        title: "List accounts",
        description: """
            Lists Messages' accounts, the iMessage, SMS and RCS services this Mac can send through, \
            by Apple events as Messages' scripting dictionary defines them. \(scriptingNote)

            Returns JSON {accounts, total}, \(Configuration.defaultScriptingLimit) accounts to a page, \
            in the order Messages gives them. Each account holds Messages' own properties: id, \
            description (the account's name in Account preferences), enabled, connectionStatus \
            (disconnecting, connected, connecting or disconnected) and serviceType (SMS, iMessage or RCS).
            """,
        inputSchema: object(properties: [
            "limit": limit(
                "accounts", range: Configuration.scriptingLimitRange,
                default: Configuration.defaultScriptingLimit),
            "offset": offset,
        ]),
        annotations: readOnly,
        effect: .read,
        on: "account")

    static let participants = Tool(
        name: participantsName,
        title: "List participants",
        description: """
            Lists the participants Messages knows, the people and addresses a message can be sent \
            to, by Apple events as Messages' scripting dictionary defines them. account_id keeps \
            those of one account and chat_id those of one chat; give at most one. \(scriptingNote)

            Returns JSON {participants, total}, \(Configuration.defaultScriptingLimit) participants to \
            a page, in the order Messages gives them. Each participant holds: id, account (the id of \
            its account), accountName (that account's description), name (as Messages shows it in \
            its participant list), handle (the phone number or email), and firstName, lastName and \
            fullName from the person's Contacts card, null when there is none.
            """,
        inputSchema: object(properties: [
            "account_id": string("Id returned by messages_list_accounts. Keeps the participants of that account."),
            "chat_id": string("Id returned by messages_list_chats. Keeps the participants of that chat."),
            "limit": limit(
                "participants", range: Configuration.scriptingLimitRange,
                default: Configuration.defaultScriptingLimit),
            "offset": offset,
        ]),
        annotations: readOnly,
        effect: .read,
        on: "participant")

    static let chats = Tool(
        name: chatsName,
        title: "List chats",
        description: """
            Lists Messages' chats by Apple events as its scripting dictionary defines them; \
            account_id keeps those of one account. \(scriptingNote)

            Returns JSON {chats, total}, \(Configuration.defaultScriptingLimit) chats to a page, in \
            the order Messages gives them. Each chat holds: id, name (as Messages shows it in its \
            chat list, null when it holds none), account (the id of its account), accountName (that \
            account's description), participantCount and participants (the first \
            \(Configuration.participantsPerChat), each with id, name and handle).
            """,
        inputSchema: object(properties: [
            "account_id": string("Id returned by messages_list_accounts. Keeps the chats of that account."),
            "limit": limit(
                "chats", range: Configuration.scriptingLimitRange,
                default: Configuration.defaultScriptingLimit),
            "offset": offset,
        ]),
        annotations: readOnly,
        effect: .read,
        on: "chat")

    static let fileTransfers = Tool(
        name: fileTransfersName,
        title: "List file transfers",
        description: """
            Lists the files Messages is sending or receiving, or holds, by Apple events as its \
            scripting dictionary defines them. \(scriptingNote)

            Returns JSON {fileTransfers, total}, \(Configuration.defaultScriptingLimit) file transfers \
            to a page, in the order Messages gives them. Each holds: id, name, filePath, direction \
            (incoming or outgoing), account (id) and accountName, participant (id) and \
            participantName, fileSize and fileProgress (bytes), transferStatus (preparing, waiting, \
            transferring, finalizing, finished or failed) and started (ISO 8601, this Mac's time zone).
            """,
        inputSchema: object(properties: [
            "limit": limit(
                "file transfers", range: Configuration.scriptingLimitRange,
                default: Configuration.defaultScriptingLimit),
            "offset": offset,
        ]),
        annotations: readOnly,
        effect: .read,
        on: "file transfer")

    static let send = Tool(
        name: sendName,
        title: "Send a message",
        description: """
            Sends one text or one file with Messages' own send command to a participant or a chat \
            that Messages already lists. IT CANNOT BE UNDONE: there is no recall, and the recipient \
            may read it at once. A new phone number or address cannot be addressed. A file is sent \
            only from ~/Downloads or from Messages' own attachment folder, \
            ~/Library/Messages/Attachments. One send event is given and never repeated, so a \
            time-out or an error reply leaves it unknown whether the message went out. This server \
            writes nothing to the Messages database; Messages records the message itself.

            Returns a receipt in words: who received it, by name and id, what was sent (the text, or \
            the path of the file), that Messages accepted the send command, and that delivery was not \
            read back.

            Refuses, before any event is sent: a call without confirm=true; an expected_name that \
            differs from the recipient's present name, answering with the present one; an id that \
            names no participant or chat, or several; a file outside the two folders, a folder, a \
            link that leads out of them or a file with more than one link; and a call while \
            Messages is not running.
            """,
        inputSchema: object(
            properties: [
                "text": string(
                    "The message body, sent exactly as given; give this or file. At most "
                        + "\(Configuration.maximumSendCharacters) characters; a longer one is refused."),
                "file": string(
                    "Path of a regular file in ~/Downloads, or of an attachment inside "
                        + "~/Library/Messages/Attachments, to send, absolute or starting with ~/; give this or "
                        + "text. At most "
                        + "\(Configuration.maximumPathCharacters) characters."),
                "participant_id": string(
                    "Id returned by messages_list_participants; give this or chat_id."),
                "chat_id": string("Id returned by messages_list_chats; give this or participant_id."),
                "expected_name": string(
                    "The recipient's present name as Messages shows it: for a participant, the name "
                        + "messages_list_participants returns, or its handle when name is null; for a chat, "
                        + "the name messages_list_chats returns, or when that is null the names of its "
                        + "participants (each one's name, else its handle) joined with \", \". Nothing is sent when the present name differs; letter "
                        + "case and surrounding spaces are ignored. Two recipients can share a name: the id says which one, this only checks it."),
                "confirm": boolean(
                    "Must be true, and only once the person has seen the recipient and the exact text or "
                        + "file. Without it the call is refused."),
            ],
            required: ["expected_name", "confirm"]),
        annotations: .init(
            readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: true),
        effect: .send,
        on: "recipient")

    static let conversations = Tool(
        name: conversationsName,
        title: "List conversations",
        description: """
            Lists the conversations of Messages' history, read from its private database, \
            ~/Library/Messages/chat.db, which has no public interface; its schema is Apple's and can \
            change between macOS releases. A conversation's id is the row id of its chat there. \
            name_or_address_contains keeps those whose name, identifier or a participant's address \
            contains a text.

            Returns \(Configuration.defaultConversationLimit) conversations to a page, the one with the \
            newest message first. Each line holds: the date of its newest message, its label (the group \
            name, else the participants' addresses), group or 1:1, its message count, its unread count \
            (shown only when it is above zero), service and id, then the participants' addresses \
            when the label is a group name.
            """,
        inputSchema: object(properties: [
            "name_or_address_contains": string(
                "Text matched, ignoring case, anywhere in the group name, the chat identifier or a "
                    + "participant's address."),
            "limit": limit(
                "conversations", range: Configuration.conversationLimitRange,
                default: Configuration.defaultConversationLimit),
            "offset": offset,
        ]),
        annotations: readOnly,
        effect: .read,
        on: "conversation")

    static let conversation = Tool(
        name: conversationName,
        title: "Read a conversation",
        description: """
            Reads the messages of one conversation from Messages' private database, \
            ~/Library/Messages/chat.db.

            Returns \(Configuration.defaultMessageLimit) messages to a page, newest first, under a first \
            line that names the conversation with its id and message count. Each message line holds: its \
            timestamp (this Mac's time zone), the sender (me, or the address), its text, 📎 when it has \
            attachments, (edited) when it was edited, and its message id. A message \
            with no text (a sticker, a shared location, an app payload) is shown as such.
            """,
        inputSchema: object(
            properties: [
                "conversation_id": identifier(conversationID),
                "limit": limit(
                    "messages", range: Configuration.messageLimitRange,
                    default: Configuration.defaultMessageLimit),
                "offset": offset,
            ],
            required: ["conversation_id"]),
        annotations: readOnly,
        effect: .read,
        on: "conversation")

    static let message = Tool(
        name: messageName,
        title: "Read one message",
        description: """
            Reads one message in full from Messages' private database, ~/Library/Messages/chat.db. The \
            database holds no contact names, so the sender is me or the address.

            Returns text: a header with the message id, the sender (me, or the address), the date and time \
            with this Mac's time zone, the edit date and subject when there are any, the conversation's \
            label and id, and the message's attachments by file name and attachment id, then a window of \
            the message's text of at most max_characters characters (\(Configuration.defaultMessageWindow) \
            by default) from character_offset. A message with no text (a sticker, a shared location, an \
            app payload, a reaction) is shown as what it is.
            """,
        inputSchema: object(
            properties: [
                "message_id": identifier(
                    "Message id from messages_get_conversation or messages_search, the row id of the message in the Messages database."),
                "character_offset": integer(
                    "Number of characters of the text to skip. A result that does not hold all of it says the offset to pass for the rest.",
                    range: Configuration.offsetRange, default: 0),
                "max_characters": integer(
                    "Most characters of the text to return.", range: Configuration.messageWindowRange,
                    default: Configuration.defaultMessageWindow),
            ],
            required: ["message_id"]),
        annotations: readOnly,
        effect: .read,
        on: "message")

    static let search = Tool(
        name: searchName,
        title: "Search messages",
        description: """
            Finds messages across every conversation in Messages' private database, \
            ~/Library/Messages/chat.db. The filters combine with AND. Text is matched after each body \
            is decoded, because macOS stores it in a binary blob that SQL cannot look inside, so one \
            call reads at most \(Configuration.scanLimit) messages, newest first; every filter but \
            text_contains narrows what is read.

            Returns \(Configuration.defaultMessageLimit) messages to a page, newest first. Each line \
            holds: its timestamp with year (this Mac's time zone), the sender (me, or the address), \
            the conversation's label, its text, 📎 when it has attachments, the conversation id and \
            the message id.
            """,
        inputSchema: object(properties: [
            "text_contains": string("Text to find in the message body or subject, ignoring case."),
            "participant_address": string(
                "A phone number or email, as Messages addresses it, compared after normalising it. "
                    + "Matches the other party recorded on the message, which for a group chat is absent "
                    + "on your own messages; use conversation_id for a whole group thread."),
            "conversation_id": identifier(
                "Restrict to one conversation. " + conversationID),
            "from_date": string(
                "Earliest message date, inclusive. Alone, it runs to the newest message. \(dateHelp)"),
            "to_date": string(
                "Latest message date, inclusive: it covers the whole day, minute or second "
                    + "it names. Alone, it runs from the oldest message. \(dateHelp)"),
            "has_attachment": boolean("True for messages with attachments, false for without."),
            "service": string(
                "The service a message went through, as Messages records it and ignoring "
                    + "case: \"iMessage\", \"SMS\" or \"RCS\". A value Messages never "
                    + "recorded matches nothing."),
            "from_me": boolean("True for messages you sent, false for received."),
            "limit": limit(
                "messages", range: Configuration.messageLimitRange,
                default: Configuration.defaultMessageLimit),
            "offset": offset,
        ]),
        annotations: readOnly,
        effect: .read,
        on: "message")

    static let attachments = Tool(
        name: attachmentsName,
        title: "List message attachments",
        description: """
            Lists what is attached to the given messages, from Messages' private database, \
            ~/Library/Messages/chat.db. It never copies or opens an attachment.

            Returns \(Configuration.defaultAttachmentLimit) attachments to a page, in message id order. \
            Each holds: its attachment id, the message id, file name, type, size, direction (sent or \
            received), creation date, the path on disk, and whether the file is still there: an old \
            attachment is offloaded to iCloud and leaves its row behind.
            """,
        inputSchema: object(
            properties: [
                "message_ids": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("integer"),
                        "minimum": .int(Configuration.identifierRange.lowerBound),
                        "maximum": .int(Configuration.identifierRange.upperBound),
                    ]),
                    "minItems": .int(1),
                    "maxItems": .int(Configuration.maximumMessageIDs),
                    "description": .string(
                        "Message ids from messages_get_conversation or messages_search, at most "
                            + "\(Configuration.maximumMessageIDs) in one call."),
                ]),
                "limit": limit(
                    "attachments", range: Configuration.attachmentLimitRange,
                    default: Configuration.defaultAttachmentLimit),
                "offset": offset,
            ],
            required: ["message_ids"]),
        annotations: readOnly,
        effect: .read,
        on: "attachment")

    static let export = Tool(
        name: exportName,
        title: "Export attachments",
        description: """
            Copies attachments out of Messages into ~/Downloads, directly and with the name each has; \
            when a file of that name is already there it adds a number before the extension \
            ("photo 2.heic"). It never overwrites. Each copy is first written under a hidden name in \
            ~/Downloads, compared in size with its source and then moved to its final name. Messages' \
            own files are left as they are, and only files inside ~/Library/Messages/Attachments are \
            copied. A call takes at most \(Configuration.maximumExportIDs) ids. The attachments are found in \
            Messages' private database, ~/Library/Messages/chat.db.

            Returns one line per id: the attachment id and name, and the path of the copy or why there \
            is none. An attachment whose file is not on this Mac (offloaded to iCloud, or deleted) is \
            reported by id and not copied.
            """,
        inputSchema: object(
            properties: [
                "attachment_ids": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("integer"),
                        "minimum": .int(Configuration.identifierRange.lowerBound),
                        "maximum": .int(Configuration.identifierRange.upperBound),
                    ]),
                    "minItems": .int(1),
                    "maxItems": .int(Configuration.maximumExportIDs),
                    "description": .string(
                        "Attachment ids from messages_list_attachments, at most "
                            + "\(Configuration.maximumExportIDs) in one call."),
                ])
            ],
            required: ["attachment_ids"]),
        annotations: .init(
            readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false),
        effect: .create,
        on: "attachment copy")
}
