import Foundation

/// The catalogue is the authorisation surface: a tool that is not listed here cannot be
/// called, and the name it is listed under is the label on the permission switch in
/// Claude Desktop. Names follow one rule across the owner's servers: the app, then the
/// verb, then the object when it is not the app's own thing, so a write is never spelled
/// like a read.
public enum ToolCatalog {

    public static let statusName = "messages_status"
    public static let conversationsName = "messages_list_conversations"
    public static let conversationName = "messages_get_conversation"
    public static let searchName = "messages_search"
    public static let attachmentsName = "messages_list_attachments"
    public static let sendName = "messages_send"

    public static func all() -> [Tool] {
        [status, conversations, conversation, search, attachments, send]
    }

    // MARK: Schema helpers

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

    /// Every property here declares one scalar `type`, never a union such as
    /// `["string", "null"]`. Claude Desktop's schema sanitiser drops a property whose
    /// `type` is an array and hands the model a bare `{}` instead; an untyped array is
    /// then serialised to a string before it leaves the client and rejected on arrival.
    /// Found in the sibling contacts server. A test walks the whole catalogue to keep
    /// unions out.
    private static func string(_ description: String) -> Value {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func boolean(_ description: String) -> Value {
        .object(["type": .string("boolean"), "description": .string(description)])
    }

    /// A `default` is advertised only where omitting the argument really means that value.
    /// An id has none: leaving one out means "no filter", or is refused.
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

    /// Said by both tools whose rows carry a message's text.
    private static let clippedText = """
        A message's text is shown on one line of at most \(Configuration.textWidth) \
        characters; when a longer one was clipped the first lines of the result say so, and \
        no tool of this server reads one message in full
        """

    // MARK: Reads

    static let status = Tool(
        name: statusName,
        title: "Messages access status",
        description: """
            Checks whether this server can read the Messages database and whether the send \
            shortcut exists. It reads no messages.

            Returns both states, the limits the other tools work to, and the exact path of \
            the binary to add to Full Disk Access.
            """,
        inputSchema: object(properties: [:]),
        annotations: readOnly)

    static let conversations = Tool(
        name: conversationsName,
        title: "List conversations",
        description: """
            Lists conversations; 'query' keeps those whose name, identifier or participants \
            contain a text. A conversation's id is chat.ROWID in the local database: it \
            means nothing on another Mac and can change if Messages is restored from a \
            backup.

            Returns \(Configuration.defaultConversationLimit) conversations to a page, the \
            one with the newest message first, each with its name and participants, \
            whether it is a group, its message count, unread count, service and id.
            """,
        inputSchema: object(properties: [
            "query": string(
                "Optional text matched against the group name, the chat identifier and "
                    + "the participants' addresses."),
            "limit": limit(
                "conversations", range: Configuration.conversationLimitRange,
                default: Configuration.defaultConversationLimit),
            "offset": offset,
        ]),
        annotations: readOnly)

    static let conversation = Tool(
        name: conversationName,
        title: "Read a conversation",
        description: """
            Reads the messages of one conversation by its id.

            Returns \(Configuration.defaultMessageLimit) messages to a page, newest first, \
            each with its timestamp, sender, text and message id. \(clippedText). A message \
            with no text (a sticker, a shared location, an app payload) is shown as such.
            """,
        inputSchema: object(
            properties: [
                "conversation_id": identifier("Id returned by messages_list_conversations."),
                "limit": limit(
                    "messages", range: Configuration.messageLimitRange,
                    default: Configuration.defaultMessageLimit),
                "offset": offset,
            ],
            required: ["conversation_id"]),
        annotations: readOnly)

    static let search = Tool(
        name: searchName,
        title: "Search messages",
        description: """
            Finds messages across every conversation. The filters combine with AND: query, \
            participant, conversation_id, from_date and to_date (both included), \
            has_attachment, service and from_me. Text is matched after each body is \
            decoded, because macOS stores it in a binary blob that SQL cannot look inside, \
            so one call reads at most \(Configuration.scanLimit) messages, newest first; \
            every filter but 'query' narrows what is read.

            Returns \(Configuration.defaultMessageLimit) messages to a page, newest first, \
            each with its timestamp, sender, conversation, text and message id. \
            \(clippedText).
            """,
        inputSchema: object(properties: [
            "query": string("Text to find in the message body or subject, ignoring case."),
            "participant": string(
                "A phone number or email, as Messages addresses it. Matches the other "
                    + "party recorded on the message, which for a group chat is absent "
                    + "on your own messages — use conversation_id for a whole group "
                    + "thread."),
            "conversation_id": identifier(
                "Restrict to one conversation, using an id from messages_list_conversations."),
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
        annotations: readOnly)

    static let attachments = Tool(
        name: attachmentsName,
        title: "List message attachments",
        description: """
            Lists what is attached to the given messages. It never copies or opens an \
            attachment.

            Returns \(Configuration.defaultAttachmentLimit) attachments to a page, in \
            message id order, each with file name, type, size, direction, creation date, \
            the path on disk and whether the file is still there: an old attachment is \
            offloaded to iCloud and leaves its row behind.

            Refuses more than \(Configuration.maximumMessageIDs) message ids in one call.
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
        annotations: readOnly)

    // MARK: The one write

    static let send = Tool(
        name: sendName,
        title: "Send a message",
        description: """
            Sends one iMessage or SMS by running the configured shortcut. It cannot be \
            undone: there is no recall, and the recipient may read it at once. It writes \
            nothing to the Messages database, which this server only reads. Nothing but \
            this tool's own permission switch in Claude Desktop gates it: there is no list \
            of allowed recipients.

            Returns a receipt: the recipient, the text sent, and the first \
            \(Configuration.shortcutOutputWidth) characters of what the shortcut printed, \
            which cannot be read again.

            Refuses a call without confirm=true, which states that the person has seen the \
            recipient and the exact text and agreed to send it.
            """,
        inputSchema: object(
            properties: [
                "recipient": string(
                    "Phone number or email, exactly as Messages addresses it, at most "
                        + "\(Configuration.maximumRecipientCharacters) characters."),
                "text": string(
                    "The message body, sent exactly as given. At most "
                        + "\(Configuration.maximumSendCharacters) characters; a longer one is refused."),
                "confirm": boolean("Must be true. Without it the call is refused."),
            ],
            required: ["recipient", "text", "confirm"]),
        annotations: .init(
            readOnlyHint: false,
            // Irreversible and outward-facing. Nothing is deleted, but the client
            // should treat it with the same weight.
            destructiveHint: true, idempotentHint: false, openWorldHint: true)
    )
}
