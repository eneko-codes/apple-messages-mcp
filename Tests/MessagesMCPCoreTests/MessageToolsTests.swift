import Foundation
import Testing

@testable import MessagesMCPCore

/// Drives the tool layer end to end against `FakeMessageStore`. No test here opens
/// `chat.db`, and no test here sends anything: the send path is asserted against what the
/// double recorded, never against a message anyone received.
@Suite("Tool dispatch")
struct MessageToolsTests {

    private func call(
        _ name: String, _ arguments: [String: Value] = [:],
        store: FakeMessageStore = FakeMessageStore()
    ) async -> (text: String, isError: Bool) {
        let tools = MessageTools(store: store, calendar: Fixtures.calendar)
        let result = await tools.handle(.init(name: name, arguments: arguments))
        guard case .text(let text) = result.content.first else {
            return ("(no text content)", true)
        }
        return (text, result.isError)
    }

    private func stocked() -> FakeMessageStore {
        let store = FakeMessageStore()
        store.conversationsValue = [
            Fixtures.conversation(id: 1, name: "Alex Example", identifier: "+12125550101"),
            Fixtures.conversation(
                id: 2, name: "Invented Group", identifier: "chat123", isGroup: true,
                participants: ["+12125550101", "+12125550102"]),
        ]
        store.messagesValue = [
            Fixtures.message(id: 10, chatID: 1, text: "bring the bread", at: Fixtures.now),
            Fixtures.message(
                id: 11, chatID: 1, text: "on my way", fromMe: true,
                at: Fixtures.date(2026, 8, 8, 9, 0)),
            Fixtures.message(
                id: 12, chatID: 2, text: "photos from Sunday",
                at: Fixtures.date(2026, 8, 7, 20, 0), hasAttachments: true),
        ]
        store.attachmentsValue = [
            AttachmentRecord(
                messageID: 12, id: 99, path: "/invented/photo.heic",
                transferName: "photo.heic", uti: "public.heic", mimeType: "image/heic",
                totalBytes: 1024, isOutgoing: false, createdDate: Fixtures.now,
                existsOnDisk: true)
        ]
        return store
    }

    // MARK: Catalogue

    @Test("Every tool has a unique name, title and description")
    func catalogueIsWellFormed() {
        let tools = ToolCatalog.all()
        let names = tools.map(\.name)
        #expect(names.count == Set(names).count)
        for tool in tools {
            #expect(tool.description?.isEmpty == false, "\(tool.name) has no description")
            #expect(tool.title?.isEmpty == false, "\(tool.name) has no title")
        }
    }

    /// Claude Desktop's schema sanitiser drops a property whose `type` is a union and
    /// hands the model a bare `{}` instead. The fault stays invisible until a caller
    /// happens to use that field, so the whole catalogue is walked rather than reviewed.
    @Test("No property declares a union type")
    func noUnionTypesInSchemas() {
        for tool in ToolCatalog.all() {
            guard case .object(let schema) = tool.inputSchema,
                case .object(let properties)? = schema["properties"]
            else { continue }
            for (property, definition) in properties {
                guard case .object(let fields) = definition else { continue }
                if case .array = fields["type"] {
                    Issue.record("\(tool.name).\(property) declares a union type")
                }
            }
        }
    }

    @Test("Only messages_send is marked as a write, and as destructive and outward-facing")
    func annotationsAreHonest() {
        for tool in ToolCatalog.all() {
            let isRead = tool.name != ToolCatalog.sendName
            #expect(tool.annotations.readOnlyHint == isRead, "\(tool.name) is mis-annotated")
            #expect(tool.annotations.destructiveHint == !isRead, "\(tool.name) is mis-annotated")
            #expect(tool.annotations.openWorldHint == !isRead, "\(tool.name) is mis-annotated")
        }
    }

    // MARK: Access

    private static let readArguments: [(String, [String: Value])] = [
        (ToolCatalog.conversationsName, [:]),
        (ToolCatalog.conversationName, ["conversation_id": 1]),
        (ToolCatalog.searchName, ["query": "bread"]),
        (ToolCatalog.attachmentsName, ["message_ids": [12]]),
    ]

    @Test("Every read of the database is refused, with instructions, when the database cannot be opened")
    func readsRefusedWithoutFullDiskAccess() async {
        for access in [DatabaseAccess.denied, .missing(path: "/invented/chat.db"), .failed("disk I/O error")] {
            let store = stocked()
            store.accessValue = access
            for (tool, arguments) in Self.readArguments {
                let (text, isError) = await call(tool, arguments, store: store)
                #expect(isError, "\(tool)")
                #expect(text == ToolError.accessMessage(access), "\(tool)")
            }
        }
    }

    @Test("messages_status answers even when the database is unreachable, with the fix")
    func statusWorksWithoutAccess() async {
        let store = stocked()
        store.accessValue = .denied
        let (text, isError) = await call(ToolCatalog.statusName, store: store)
        #expect(!isError)
        #expect(text.hasSuffix(ToolError.accessMessage(.denied)))
        #expect(text.contains("  binary  \(MessageTools.binaryPath)"))
    }

    private func line(_ label: String, in text: String) -> String? {
        text.components(separatedBy: "\n").first { $0.hasPrefix("  \(label) ") }
            .map { String($0.dropFirst(label.count + 2)).trimmingCharacters(in: .whitespaces) }
    }

    @Test("messages_status reports the database's counts and whether the send shortcut is installed")
    func statusReportsTheMachine() async {
        let store = stocked()
        let (text, isError) = await call(ToolCatalog.statusName, store: store)
        #expect(!isError)
        #expect(line("conversations", in: text) == "2")
        #expect(line("messages", in: text) == "3")
        #expect(line("attachments", in: text) == "1")
        #expect(line("access", in: text) == "Full Disk Access granted; the Messages database is readable.")
        #expect(line("shortcut required", in: text) == "\(Configuration.sendShortcutName) · installed")
        #expect(line("opened", in: text) == "read-only, through the write-ahead log (never writes)")

        store.readsWriteAheadLog = false
        #expect(
            line("opened", in: await call(ToolCatalog.statusName, store: store).text)
                == "read-only and immutable: no write-ahead log exists, so nothing has it open (never writes)")

        store.sendShortcut = .missing
        #expect(
            line("shortcut required", in: await call(ToolCatalog.statusName, store: store).text)
                == "\(Configuration.sendShortcutName) · NOT INSTALLED — messages_send will refuse")
        store.sendShortcut = .unknown("shortcuts list ended with exit status 3")
        #expect(
            line("shortcut required", in: await call(ToolCatalog.statusName, store: store).text)
                == "\(Configuration.sendShortcutName) · could not be checked: shortcuts list ended with exit status 3")
    }

    /// Sending goes through Shortcuts rather than the database, so it must keep working
    /// when Full Disk Access has never been granted.
    @Test("messages_send does not require database access")
    func sendWorksWithoutDatabaseAccess() async {
        let store = stocked()
        store.accessValue = .denied
        let (_, isError) = await call(
            ToolCatalog.sendName,
            [
                "recipient": .string("+12125550101"), "text": .string("hello"),
                "confirm": .bool(true),
            ],
            store: store)
        #expect(!isError)
        #expect(store.sent.count == 1)
    }

    // MARK: Reads

    @Test("messages_list_conversations reports what exists")
    func conversationsAreListed() async {
        let (text, isError) = await call(ToolCatalog.conversationsName, store: stocked())
        #expect(!isError)
        #expect(text.hasPrefix("Conversations: 2, ordered by latest message"))
        #expect(text.contains("Alex Example"))
        #expect(text.contains("Invented Group"))
        #expect(text.contains("id=2  with +12125550101, +12125550102"))
    }

    @Test("A conversation row shows its message count, its unread count when there is one, and its service")
    func conversationRowsShowTheirCounts() async {
        let store = FakeMessageStore()
        store.conversationsValue = [
            Conversation(
                id: 7, chatIdentifier: "+12125550107", displayName: "Unread", serviceName: "SMS",
                isGroup: false, participants: ["+12125550107"], lastMessageDate: Fixtures.now,
                messageCount: 12, unreadCount: 3),
            Conversation(
                id: 8, chatIdentifier: "+12125550108", displayName: "Read", serviceName: nil,
                isGroup: false, participants: ["+12125550108"], lastMessageDate: nil,
                messageCount: 1, unreadCount: 0),
        ]
        let rows = await call(ToolCatalog.conversationsName, store: store).text.components(separatedBy: "\n")
        let unread = rows.first { $0.contains("id=7") } ?? ""
        #expect(unread.hasPrefix("Sun 09 Aug 12:00  Unread  1:1    12 msg      3 unread  SMS  id=7"))
        let read = rows.first { $0.contains("id=8") } ?? ""
        #expect(read.hasPrefix("(no date)         Read    1:1    1 msg       id=8"))
    }

    @Test("A thread shows each message's day and time, and a search adds the year")
    func timestampsAreShown() async {
        let thread = await call(ToolCatalog.conversationName, ["conversation_id": 1], store: stocked())
        #expect(thread.text.components(separatedBy: "\n").contains { $0.hasPrefix("Sun 09 Aug 12:00  ") && $0.hasSuffix("id=10") })
        #expect(thread.text.components(separatedBy: "\n").contains { $0.hasPrefix("Sat 08 Aug 09:00  me") && $0.hasSuffix("id=11") })
        let search = await call(ToolCatalog.searchName, ["query": "bread"], store: stocked())
        #expect(search.text.components(separatedBy: "\n").contains { $0.hasPrefix("Sun 09 Aug 2026 12:00  ") && $0.hasSuffix("id=10") })
    }

    @Test("messages_list_conversations keeps only those whose name, identifier or participants hold 'query'")
    func conversationsAreFiltered() async {
        let store = stocked()
        let (text, isError) = await call(ToolCatalog.conversationsName, ["query": "invented g"], store: store)
        #expect(!isError)
        #expect(text.hasPrefix("Conversations matching \"invented g\": 1,"))
        #expect(text.contains("Invented Group") && !text.contains("Alex Example"))

        let none = await call(ToolCatalog.conversationsName, ["query": "nobody"], store: store)
        #expect(none.text.contains("Nothing matched. messages_list_conversations with no query lists them all."))
    }

    @Test("messages_get_conversation returns one thread")
    func conversationReturnsThread() async {
        let (text, isError) = await call(
            ToolCatalog.conversationName, ["conversation_id": .int(1)], store: stocked())
        #expect(!isError)
        #expect(text.contains("bring the bread"))
        #expect(!text.contains("photos from Sunday"))
    }

    @Test("A message with no text is shown as what it is, never as a blank")
    func messagesWithoutTextAreNamed() async {
        let store = stocked()
        store.messagesValue = [
            Fixtures.message(id: 20, chatID: 1, text: nil, hasAttachments: true),
            MessageRecord(
                id: 21, date: Fixtures.now, isFromMe: false, text: nil, chatID: 1,
                associatedMessageType: 2000),
            Fixtures.message(id: 22, chatID: 1, text: ""),
        ]
        let (text, isError) = await call(ToolCatalog.conversationName, ["conversation_id": 1], store: store)
        #expect(!isError)
        let rows = text.components(separatedBy: "\n")
        #expect(rows.contains { $0.contains("(attachment only)  📎  id=20") })
        #expect(rows.contains { $0.contains("(reaction or edit marker, type 2000)  id=21") })
        #expect(rows.contains { $0.contains("(no text — rich payload, sticker or app message)  id=22") })
    }

    @Test("An unknown conversation id says so rather than returning nothing")
    func unknownConversationIsNamed() async {
        let (text, isError) = await call(
            ToolCatalog.conversationName, ["conversation_id": .int(999)], store: stocked())
        #expect(isError)
        #expect(text.hasPrefix("No conversation exists with id 999.\n"))
    }

    @Test("messages_search passes every filter through to the store")
    func searchPassesFilters() async {
        let store = stocked()
        let (_, isError) = await call(
            ToolCatalog.searchName,
            [
                "query": "bread", "participant": "+12125550101", "conversation_id": 1,
                "from_date": "2026-08-01", "to_date": "2026-08-09", "has_attachment": false,
                "service": "iMessage", "from_me": false,
            ],
            store: store)
        #expect(!isError)
        let filter = store.lastFilter
        #expect(filter?.query == "bread")
        #expect(filter?.participant == "+12125550101")
        #expect(filter?.chatID == 1)
        #expect(filter?.from == Fixtures.date(2026, 8, 1))
        #expect(filter?.to == Fixtures.date(2026, 8, 10))
        #expect(filter?.hasAttachment == false)
        #expect(filter?.service == "iMessage")
        #expect(filter?.fromMe == false)
        #expect(filter?.scanCeiling == Configuration.scanLimit)
    }

    @Test("messages_list_attachments takes several ids at once")
    func attachmentsAcceptBulkIDs() async {
        let (text, isError) = await call(
            ToolCatalog.attachmentsName,
            ["message_ids": .array([.int(12), .int(10)])], store: stocked())
        #expect(!isError)
        #expect(text.hasPrefix("Attachments: 1 on 2 messages given"))
        #expect(text.contains("photo.heic"))
        #expect(!text.contains("on disk"))
    }

    @Test("An attachment whose file is gone is listed with that said, not as an error")
    func offloadedAttachmentIsReported() async {
        let store = stocked()
        store.attachmentsValue = [
            AttachmentRecord(
                messageID: 12, id: 99, path: "/invented/gone.heic", transferName: "gone.heic",
                uti: nil, mimeType: nil, totalBytes: 0, isOutgoing: true, createdDate: nil,
                existsOnDisk: false)
        ]
        let (text, isError) = await call(ToolCatalog.attachmentsName, ["message_ids": [12]], store: store)
        #expect(!isError)
        #expect(line("on disk", in: text) == "NO — the file is gone or offloaded to iCloud")
        #expect(line("size", in: text) == "size unknown")
        #expect(line("direction", in: text) == "sent")
    }

    @Test("An unknown tool name is refused")
    func unknownToolIsRefused() async {
        let (text, isError) = await call("messages_delete_everything", store: stocked())
        #expect(isError)
        #expect(text == "'messages_delete_everything' is not a tool of this server.")
    }

    @Test("An argument a tool does not take is refused with the ones it takes, and nothing is sent")
    func unknownArgumentIsRefused() async {
        let store = stocked()
        let search = await call(ToolCatalog.searchName, ["querry": "bread"], store: store)
        #expect(search.isError)
        #expect(
            search.text
                == "'querry' is not an argument of messages_search. It takes: conversation_id, from_date, "
                + "from_me, has_attachment, limit, offset, participant, query, service, to_date.")
        #expect(store.lastFilter == nil)

        let status = await call(ToolCatalog.statusName, ["verbose": true], store: store)
        #expect(status.text == "'verbose' is not an argument of messages_status. It takes no arguments.")

        let send = await call(
            ToolCatalog.sendName,
            ["recipient": "+12125550101", "text": "hello", "confirm": true, "cc": "+12125550102"],
            store: store)
        #expect(send.isError && send.text.hasPrefix("'cc' is not an argument of messages_send."))
        #expect(store.sent.isEmpty)
    }

    // MARK: The send gates

    @Test("A confirmed send goes through and the receipt repeats the recipient and the text")
    func sendReturnsAReceipt() async {
        let store = stocked()
        let (text, isError) = await call(
            ToolCatalog.sendName, ["recipient": "+12125550101", "text": "hello", "confirm": true],
            store: store)
        #expect(!isError)
        #expect(text.hasPrefix("Sent. This cannot be recalled.\n"))
        #expect(line("to", in: text) == "+12125550101")
        #expect(line("text", in: text) == "hello")
        #expect(line("via", in: text) == "shortcut \"\(Configuration.sendShortcutName)\"")
        #expect(store.sent.count == 1)
        #expect(store.sent.first?.shortcut == Configuration.sendShortcutName)
    }

    /// The tool's own permission switch in Claude Desktop and the confirmation are the
    /// guard, so a recipient nobody listed anywhere still goes through once confirmed.
    @Test("There is no recipient allow-list: any recipient goes through once confirmed")
    func anyRecipientIsAccepted() async {
        let store = stocked()
        let (_, isError) = await call(
            ToolCatalog.sendName,
            [
                "recipient": .string("+12125550199"), "text": .string("hello"),
                "confirm": .bool(true),
            ],
            store: store)
        #expect(!isError)
        #expect(store.sent.first?.recipient == "+12125550199")
    }

    @Test("Without confirm=true nothing is sent")
    func sendRequiresConfirmation() async {
        let store = stocked()
        for arguments: [String: Value] in [
            ["recipient": "+12125550101", "text": "hello"],
            ["recipient": "+12125550101", "text": "hello", "confirm": false],
        ] {
            let (text, isError) = await call(ToolCatalog.sendName, arguments, store: store)
            #expect(isError)
            #expect(text.hasPrefix("Sending a message requires confirm=true.\n"))
        }
        #expect(store.sent.isEmpty)
    }

    @Test("An empty recipient or a text of nothing but spaces is refused, and nothing is sent")
    func emptySendArgumentsAreRefused() async {
        let store = stocked()
        let recipient = await call(
            ToolCatalog.sendName, ["recipient": "  ", "text": "hello", "confirm": true], store: store)
        #expect(recipient.text == "Argument 'recipient' is not valid: it is empty")
        let text = await call(
            ToolCatalog.sendName, ["recipient": "+12125550101", "text": " \n ", "confirm": true], store: store)
        #expect(text.text == "Argument 'text' is not valid: it is empty")
        let missing = await call(ToolCatalog.sendName, ["text": "hello", "confirm": true], store: store)
        #expect(missing.text == "Missing required argument 'recipient'.")
        #expect(store.sent.isEmpty)
    }

    @Test("A participant matches however its number is spaced, but never by a guessed country code")
    func normalisationIgnoresFormatting() {
        #expect(ChatDatabase.normalizedAddress("+1 212 555 0101") == ChatDatabase.normalizedAddress("+12125550101"))
        #expect(ChatDatabase.normalizedAddress("+12125550101") != ChatDatabase.normalizedAddress("2125550101"))
        #expect(ChatDatabase.normalizedAddress(" Someone@Example.com ") == "someone@example.com")
    }

    @Test("A store failure is reported rather than swallowed")
    func storeFailureIsReported() async {
        let store = stocked()
        store.failure = ToolError.storeFailure("database is locked")
        let (text, isError) = await call(ToolCatalog.conversationsName, store: store)
        #expect(isError)
        #expect(text == "The Messages database returned an error: database is locked")
    }
}
