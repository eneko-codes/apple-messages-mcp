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
            ChosenFolders.tool(prefix: "messages"),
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

    private static func limit(_ things: String, range: ClosedRange<Int>, default def: Int) -> Value {
        integer("\(things) to return.", range: range, default: def)
    }

    private static let offset = integer(
        "Rows to skip.", range: Configuration.offsetRange, default: 0)

    private static let readOnly = Tool.Annotations(
        readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)

    private static let conversationID = "The id of the conversation."

    static let status = Tool(
        name: statusName,
        title: "Messages access status",
        description: "Reports whether this server can read the Messages database and control the Messages app.",
        inputSchema: object(properties: [:]),
        annotations: readOnly,
        effect: .read,
        on: "access")

    static let accounts = Tool(
        name: accountsName,
        title: "List accounts",
        description: "Lists the accounts Messages sends through, such as iMessage, SMS and RCS.",
        inputSchema: object(properties: [
            "limit": limit(
                "Accounts", range: Configuration.scriptingLimitRange,
                default: Configuration.defaultScriptingLimit),
            "offset": offset,
        ]),
        annotations: readOnly,
        effect: .read,
        on: "account")

    static let participants = Tool(
        name: participantsName,
        title: "List participants",
        description: "Lists the participants Messages knows, optionally those of one account or one chat.",
        inputSchema: object(properties: [
            "account_id": string("The id of an account to list the participants of."),
            "chat_id": string("The id of a chat to list the participants of."),
            "limit": limit(
                "Participants", range: Configuration.scriptingLimitRange,
                default: Configuration.defaultScriptingLimit),
            "offset": offset,
        ]),
        annotations: readOnly,
        effect: .read,
        on: "participant")

    static let chats = Tool(
        name: chatsName,
        title: "List chats",
        description: "Lists the chats of Messages, optionally those of one account.",
        inputSchema: object(properties: [
            "account_id": string("The id of an account to list the chats of."),
            "limit": limit(
                "Chats", range: Configuration.scriptingLimitRange,
                default: Configuration.defaultScriptingLimit),
            "offset": offset,
        ]),
        annotations: readOnly,
        effect: .read,
        on: "chat")

    static let fileTransfers = Tool(
        name: fileTransfersName,
        title: "List file transfers",
        description: "Lists the files Messages is sending or receiving, or holds.",
        inputSchema: object(properties: [
            "limit": limit(
                "File transfers", range: Configuration.scriptingLimitRange,
                default: Configuration.defaultScriptingLimit),
            "offset": offset,
        ]),
        annotations: readOnly,
        effect: .read,
        on: "file transfer")

    static let send = Tool(
        name: sendName,
        title: "Send a message",
        description: "Sends one text or one file through Messages to a participant or a chat that Messages lists.",
        inputSchema: object(
            properties: [
                "text": string("The message body, instead of file."),
                "file": string("Path of a file in a chosen folder, or of an attachment of Messages, to send instead of text."),
                "participant_id": string("The id of the participant to send to, instead of chat_id."),
                "chat_id": string("The id of the chat to send to, instead of participant_id."),
                "expected_name": string("The recipient's present name."),
                "confirm": boolean("True when the person agreed to send this message."),
            ],
            required: ["expected_name", "confirm"]),
        annotations: .init(
            readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: true),
        effect: .send,
        on: "recipient")

    static let conversations = Tool(
        name: conversationsName,
        title: "List conversations",
        description: "Lists the conversations of the Messages history, optionally by name or address.",
        inputSchema: object(properties: [
            "name_or_address_contains": string(
                "Text in the group name, the chat identifier or a participant's address."),
            "limit": limit(
                "Conversations", range: Configuration.conversationLimitRange,
                default: Configuration.defaultConversationLimit),
            "offset": offset,
        ]),
        annotations: readOnly,
        effect: .read,
        on: "conversation")

    static let conversation = Tool(
        name: conversationName,
        title: "Read a conversation",
        description: "Reads the messages of one conversation of the Messages history.",
        inputSchema: object(
            properties: [
                "conversation_id": identifier(conversationID),
                "limit": limit(
                    "Messages", range: Configuration.messageLimitRange,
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
        description: "Reads one message of the Messages history in full.",
        inputSchema: object(
            properties: [
                "message_id": identifier("The id of the message."),
                "character_offset": integer(
                    "Characters of the text to skip.",
                    range: Configuration.offsetRange, default: 0),
                "max_characters": integer(
                    "Characters of the text to return.", range: Configuration.messageWindowRange,
                    default: Configuration.defaultMessageWindow),
            ],
            required: ["message_id"]),
        annotations: readOnly,
        effect: .read,
        on: "message")

    static let search = Tool(
        name: searchName,
        title: "Search messages",
        description: "Searches the Messages history by text, address, conversation, date, service or direction.",
        inputSchema: object(properties: [
            "text_contains": string("Text in the message body or subject."),
            "participant_address": string("Phone number or email of the other party."),
            "conversation_id": identifier(conversationID),
            "from_date": string("Earliest message date."),
            "to_date": string("Latest message date."),
            "has_attachment": boolean("Whether the message has attachments."),
            "service": string("Service of the message: iMessage, SMS or RCS."),
            "from_me": boolean("Whether you sent the message."),
            "limit": limit(
                "Messages", range: Configuration.messageLimitRange,
                default: Configuration.defaultMessageLimit),
            "offset": offset,
        ]),
        annotations: readOnly,
        effect: .read,
        on: "message")

    static let attachments = Tool(
        name: attachmentsName,
        title: "List message attachments",
        description: "Lists the attachments of the given messages of the Messages history.",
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
                    "description": .string("The ids of the messages."),
                ]),
                "limit": limit(
                    "Attachments", range: Configuration.attachmentLimitRange,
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
        description: "Copies attachments of Messages into the folder the person chose last.",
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
                    "description": .string("The ids of the attachments."),
                ])
            ],
            required: ["attachment_ids"]),
        annotations: .init(
            readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false),
        effect: .create,
        on: "attachment copy")
}
