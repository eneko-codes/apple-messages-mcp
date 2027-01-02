import Foundation
import Testing

@testable import MessagesMCPCore

@Suite("Tool dispatch")
struct MessageToolsTests {

    private func output(
        _ name: String, _ arguments: [String: Value] = [:],
        store: FakeMessageStore = FakeMessageStore(),
        scripting: FakeMessagesScripting = FakeMessagesScripting(), home: URL = UserHome.url,
        folders: ChosenFolders = ChosenFolders(paths: [], canWrite: true)
    ) async -> ToolOutput {
        let tools = MessageTools(
            store: store, scripting: scripting, calendar: Fixtures.calendar, home: home, folders: folders)
        return await tools.handle(.init(name: name, arguments: arguments))
    }

    private func call(
        _ name: String, _ arguments: [String: Value] = [:],
        store: FakeMessageStore = FakeMessageStore(),
        scripting: FakeMessagesScripting = FakeMessagesScripting(), home: URL = UserHome.url,
        folders: ChosenFolders = ChosenFolders(paths: [], canWrite: true)
    ) async -> (text: String, isError: Bool) {
        let result = await output(name, arguments, store: store, scripting: scripting, home: home, folders: folders)
        guard case .text(let text) = result.content.first else {
            return ("(no text content)", true)
        }
        return (text, result.isError)
    }

    private func invented(_ folders: [String]) throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("apple-messages-mcp-home-\(UUID().uuidString)")
        for folder in folders {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
        }
        return home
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

    @Test("Only messages_send and messages_export_attachments are marked as writes, and only the send is destructive and outward-facing")
    func annotationsAreHonest() {
        for tool in ToolCatalog.all() {
            let writes = [ToolCatalog.sendName, ToolCatalog.exportName, "messages_choose_folder"].contains(tool.name)
            let sends = tool.name == ToolCatalog.sendName
            #expect(tool.annotations.readOnlyHint == !writes, "\(tool.name) is mis-annotated")
            #expect(tool.annotations.destructiveHint == sends, "\(tool.name) is mis-annotated")
            #expect(tool.annotations.openWorldHint == sends, "\(tool.name) is mis-annotated")
        }
    }

    @Test("Every database tool is in the catalogue, and the status and the send are not database tools")
    func databaseToolsAreCatalogued() {
        let names = Set(ToolCatalog.all().map(\.name))
        #expect(ToolCatalog.databaseNames.isSubset(of: names))
        #expect(ToolCatalog.databaseNames.isDisjoint(with: [ToolCatalog.statusName, ToolCatalog.sendName]))
    }

    private static let readArguments: [(String, [String: Value])] = [
        (ToolCatalog.conversationsName, [:]),
        (ToolCatalog.conversationName, ["conversation_id": 1]),
        (ToolCatalog.searchName, ["text_contains": "bread"]),
        (ToolCatalog.attachmentsName, ["message_ids": [12]]),
        (ToolCatalog.exportName, ["attachment_ids": [99]]),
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

    @Test("messages_status reports the database's counts and the state of Automation")
    func statusReportsTheMachine() async {
        let store = stocked()
        let scripting = FakeMessagesScripting()
        let (text, isError) = await call(ToolCatalog.statusName, store: store, scripting: scripting)
        #expect(!isError)
        #expect(line("conversations", in: text) == "2")
        #expect(line("messages", in: text) == "3")
        #expect(line("attachments", in: text) == "1")
        #expect(line("access", in: text) == "granted; the Messages database is readable.")
        #expect(line("state", in: text) == "Messages is running and automation is permitted.")
        #expect(line("opened", in: text) == "read-only, through the write-ahead log (never writes)")

        store.readsWriteAheadLog = false
        #expect(
            line("opened", in: await call(ToolCatalog.statusName, store: store).text)
                == "read-only and immutable: no write-ahead log exists, so nothing has it open (never writes)")

        for state: ScriptingAvailability in [.notRunning, .automationDenied, .consentNotGranted, .notInstalled] {
            scripting.availabilityValue = state
            let reported = await call(ToolCatalog.statusName, store: store, scripting: scripting)
            #expect(!reported.isError)
            #expect(reported.text.hasSuffix(ToolError.availabilityMessage(state)), "\(state)")
        }
    }

    @Test("The scripting tools are refused, with the fix, when Messages cannot be driven, and the database ones still answer")
    func scriptingRefusedWithoutAutomation() async {
        for state: ScriptingAvailability in [.notRunning, .automationDenied, .notInstalled] {
            let scripting = FakeMessagesScripting()
            scripting.availabilityValue = state
            for tool in [ToolCatalog.accountsName, ToolCatalog.participantsName, ToolCatalog.chatsName, ToolCatalog.fileTransfersName] {
                let (text, isError) = await call(tool, scripting: scripting)
                #expect(isError, "\(tool)")
                #expect(text == ToolError.availabilityMessage(state), "\(tool)")
            }
            let send = await call(
                ToolCatalog.sendName,
                ["text": "hello", "participant_id": "p1", "expected_name": "Invented recipient", "confirm": true], scripting: scripting)
            #expect(send.isError)
            #expect(send.text == ToolError.availabilityMessage(state))
            #expect(scripting.sent.isEmpty)
            #expect(await !call(ToolCatalog.conversationsName, store: stocked(), scripting: scripting).isError)
        }
    }

    @Test("Consent not yet asked does not block a call, so that the first event can raise the dialog")
    func consentPendingDoesNotBlock() async {
        let scripting = FakeMessagesScripting()
        scripting.availabilityValue = .consentNotGranted
        #expect(await !call(ToolCatalog.accountsName, scripting: scripting).isError)
    }

    @Test("The scripting tools and the send do not require database access")
    func scriptingWorksWithoutDatabaseAccess() async {
        let store = stocked()
        store.accessValue = .denied
        let scripting = FakeMessagesScripting()
        #expect(await !call(ToolCatalog.accountsName, store: store, scripting: scripting).isError)
        let (_, isError) = await call(
            ToolCatalog.sendName,
            ["text": "hello", "participant_id": "p1", "expected_name": "Invented recipient", "confirm": true], store: store,
            scripting: scripting)
        #expect(!isError)
        #expect(scripting.sent.count == 1)
    }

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
        let search = await call(ToolCatalog.searchName, ["text_contains": "bread"], store: stocked())
        #expect(search.text.components(separatedBy: "\n").contains { $0.hasPrefix("Sun 09 Aug 2026 12:00  ") && $0.hasSuffix("id=10") })
    }

    @Test("messages_list_conversations keeps only those whose name, identifier or participants hold the text")
    func conversationsAreFiltered() async {
        let store = stocked()
        let (text, isError) = await call(ToolCatalog.conversationsName, ["name_or_address_contains": "invented g"], store: store)
        #expect(!isError)
        #expect(text.hasPrefix("Conversations matching \"invented g\": 1,"))
        #expect(text.contains("Invented Group") && !text.contains("Alex Example"))

        let none = await call(ToolCatalog.conversationsName, ["name_or_address_contains": "nobody"], store: store)
        #expect(none.text.contains("Nothing matched."))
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
                "text_contains": "bread", "participant_address": "+12125550101", "conversation_id": 1,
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
                + "from_me, has_attachment, limit, offset, participant_address, service, text_contains, to_date.")
        #expect(store.lastFilter == nil)

        let status = await call(ToolCatalog.statusName, ["verbose": true], store: store)
        #expect(status.text == "'verbose' is not an argument of messages_status. It takes no arguments.")

        let scripting = FakeMessagesScripting()
        let send = await call(
            ToolCatalog.sendName,
            ["participant_id": "p1", "text": "hello", "expected_name": "Invented recipient", "confirm": true, "cc": "p2"],
            store: store, scripting: scripting)
        #expect(send.isError && send.text.hasPrefix("'cc' is not an argument of messages_send."))
        #expect(scripting.sent.isEmpty)
    }

    @Test("A confirmed send goes through and the receipt repeats the target and the text")
    func sendReturnsAReceipt() async {
        let scripting = FakeMessagesScripting()
        let (text, isError) = await call(
            ToolCatalog.sendName, ["participant_id": "p1", "text": "hello", "expected_name": "Invented recipient", "confirm": true],
            scripting: scripting)
        #expect(!isError)
        #expect(text.hasPrefix("Sent to Invented recipient. This cannot be recalled.\n"))
        #expect(line("to", in: text) == "Invented recipient (participant p1)")
        #expect(text.contains("Messages accepted the send command. Whether the message was delivered was not read back"))
        #expect(line("text", in: text) == "hello")
        #expect(scripting.sent.count == 1)
        #expect(scripting.sent.first?.target == .participant("p1"))
        #expect(scripting.sent.first?.content == .text("hello"))
    }

    @Test("A text can go to a chat, and a file of a chosen folder can go to either")
    func sendToChatsAndFiles() async throws {
        let scripting = FakeMessagesScripting()
        let home = try invented(["Work", "Documents"])
        defer { try? FileManager.default.removeItem(at: home) }
        let folders = ChosenFolders(
            paths: [home.appendingPathComponent("Work").resolvingSymlinksInPath().path], canWrite: true)
        let chat = await call(
            ToolCatalog.sendName,
            ["chat_id": "chat1", "text": "hi all", "expected_name": "Invented recipient", "confirm": true],
            scripting: scripting, home: home, folders: folders)
        #expect(!chat.isError)
        #expect(line("to", in: chat.text) == "Invented recipient (chat chat1)")

        let file = home.appendingPathComponent("Work/invented.txt").resolvingSymlinksInPath()
        try Data("invented".utf8).write(to: file)
        let outside = home.appendingPathComponent("Documents/invented.txt")
        try Data("invented".utf8).write(to: outside)

        let sent = await call(
            ToolCatalog.sendName,
            ["participant_id": "p1", "file": .string(file.path), "expected_name": "Invented recipient", "confirm": true],
            scripting: scripting, home: home, folders: folders)
        #expect(!sent.isError)
        #expect(line("file", in: sent.text) == file.path)
        #expect(scripting.sent.last?.content == .file(path: file.path))
        #expect(scripting.sent.count == 2)

        let bad = [
            home.appendingPathComponent("Work").path, home.appendingPathComponent("Work/absent.txt").path,
            "relative.txt", outside.path,
        ]
        for path in bad {
            let refused = await output(
                ToolCatalog.sendName,
                ["participant_id": "p1", "file": .string(path), "expected_name": "Invented recipient", "confirm": true],
                scripting: scripting, home: home, folders: folders)
            #expect(refused.isError, "\(path)")
            #expect(refused.text.contains("Nothing was sent."), "\(path)")
            #expect(refused.failure?.hasPrefix("ToolError.") == true, "\(path)")
        }
        #expect(scripting.sent.count == 2)
    }

    @Test("Without confirm=true nothing is sent")
    func sendRequiresConfirmation() async {
        let scripting = FakeMessagesScripting()
        for arguments: [String: Value] in [
            ["participant_id": "p1", "text": "hello", "expected_name": "Invented recipient"],
            ["participant_id": "p1", "text": "hello", "expected_name": "Invented recipient", "confirm": false],
        ] {
            let (text, isError) = await call(ToolCatalog.sendName, arguments, scripting: scripting)
            #expect(isError)
            #expect(text.hasPrefix("Sending a message requires confirm=true.\n"))
        }
        #expect(scripting.sent.isEmpty)
    }

    @Test("A send needs exactly one content and exactly one target, and a text that is not blank")
    func sendArgumentsAreExact() async {
        let scripting = FakeMessagesScripting()
        let name: Value = "Invented recipient"
        let cases: [([String: Value], String)] = [
            (["participant_id": "p1", "expected_name": name, "confirm": true], "Argument 'text' is not valid: give exactly one of text and file"),
            (["participant_id": "p1", "text": "a", "file": "/tmp/a", "expected_name": name, "confirm": true], "Argument 'text' is not valid: give exactly one of text and file"),
            (["text": "hello", "expected_name": name, "confirm": true], "Argument 'participant_id' is not valid: give exactly one of participant_id and chat_id"),
            (["text": "hello", "participant_id": "p1", "chat_id": "c1", "expected_name": name, "confirm": true], "Argument 'participant_id' is not valid: give exactly one of participant_id and chat_id"),
            (["text": " \n ", "participant_id": "p1", "expected_name": name, "confirm": true], "Argument 'text' is not valid: it is empty"),
            (["text": "hello", "participant_id": "  ", "expected_name": name, "confirm": true], "Argument 'participant_id' is not valid: give exactly one of participant_id and chat_id"),
            (["text": "hello", "participant_id": "p1", "confirm": true], "Missing required argument 'expected_name'."),
            (["text": "hello", "participant_id": "p1", "expected_name": "  ", "confirm": true], "Missing required argument 'expected_name'."),
        ]
        for (arguments, expected) in cases {
            let (text, isError) = await call(ToolCatalog.sendName, arguments, scripting: scripting)
            #expect(isError)
            #expect(text == expected)
        }
        #expect(scripting.sent.isEmpty)
    }

    @Test("A send to something Messages does not list is reported, and says nothing was sent")
    func sendTargetMissing() async {
        let scripting = FakeMessagesScripting()
        scripting.failure = ToolError.sendTargetNotFound(kind: "participant", id: "p9")
        let (text, isError) = await call(
            ToolCatalog.sendName, ["participant_id": "p9", "text": "hello", "expected_name": "Nobody", "confirm": true],
            scripting: scripting)
        #expect(isError)
        #expect(text.contains("Nothing was sent."))
        #expect(text.contains("messages_list_participants"))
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

    private func scriptingStock() -> FakeMessagesScripting {
        let scripting = FakeMessagesScripting()
        scripting.accountsValue = [
            AccountRecord(
                id: "acc-1", description: "Invented iMessage", enabled: true,
                connectionStatus: "connected", serviceType: "iMessage")
        ]
        scripting.participantsValue = (1...30).map {
            ParticipantRecord(
                id: "acc-1:+1212555\(String(format: "%04d", $0))", account: "acc-1",
                name: "Person \($0)", handle: "+1212555\(String(format: "%04d", $0))")
        }
        scripting.chatsValue = [
            ChatRecord(
                id: "chat-1", name: nil, account: "acc-1", participantCount: 12,
                participants: (1...10).map { ChatParticipantReference(id: "p\($0)", handle: "h\($0)") })
        ]
        scripting.chatParticipants = ["chat-1": ["acc-1:+12125550001"]]
        scripting.fileTransfersValue = [
            FileTransferRecord(
                id: "ft-1", name: "invented.heic", filePath: "/Users/user/Library/Messages/Attachments/a/invented.heic",
                direction: "incoming", account: "acc-1", participant: "p1", fileSize: 10, fileProgress: 10,
                transferStatus: "finished", started: Fixtures.now)
        ]
        return scripting
    }

    private func json(_ text: String) throws -> [String: Any] {
        let body = try #require(text.components(separatedBy: "\n\n").last)
        return try #require(
            try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
    }

    @Test("Accounts are returned as JSON with Messages' own property names")
    func accountsAreJSON() async throws {
        let (text, isError) = await call(ToolCatalog.accountsName, scripting: scriptingStock())
        #expect(!isError)
        let rows = try #require(try json(text)["accounts"] as? [[String: Any]])
        #expect(rows.first?["serviceType"] as? String == "iMessage")
        #expect(rows.first?["connectionStatus"] as? String == "connected")
        #expect(rows.first?["description"] as? String == "Invented iMessage")
        #expect(rows.first?["enabled"] as? Bool == true)
    }

    @Test("Participants page, filter by chat, and refuse an account and a chat together")
    func participantsPage() async throws {
        let scripting = scriptingStock()
        let first = await call(ToolCatalog.participantsName, ["limit": 10], scripting: scripting)
        #expect(first.text.hasPrefix("Showing 1–10 of 30 participants. Pass offset=10 for the next page.\n\n"))
        #expect(try #require(try json(first.text)["participants"] as? [Any]).count == 10)

        let chat = await call(ToolCatalog.participantsName, ["chat_id": "chat-1"], scripting: scripting)
        #expect(try #require(try json(chat.text)["participants"] as? [Any]).count == 1)

        let both = await call(
            ToolCatalog.participantsName, ["chat_id": "chat-1", "account_id": "acc-1"], scripting: scripting)
        #expect(both.isError)
        #expect(both.text == "Argument 'chat_id' is not valid: give account_id or chat_id, not both")

        scripting.failure = ToolError.containerNotFound(kind: "chat", id: "nope")
        let missing = await call(ToolCatalog.participantsName, ["chat_id": "nope"], scripting: scripting)
        #expect(missing.isError && missing.text.contains("messages_list_chats"))
    }

    @Test("A chat shows the first participants and says where the rest are")
    func chatsShowFewParticipants() async throws {
        let (text, isError) = await call(ToolCatalog.chatsName, scripting: scriptingStock())
        #expect(!isError)
        #expect(text.hasPrefix(Format.participantsNotice + "\n\n"))
        let rows = try #require(try json(text)["chats"] as? [[String: Any]])
        #expect(rows.first?["participantCount"] as? Int == 12)
        #expect((rows.first?["participants"] as? [Any])?.count == 10)
    }

    @Test("File transfers carry their dates in ISO 8601, and a listing cut by its deadline says so")
    func fileTransfersAndDeadline() async throws {
        let scripting = scriptingStock()
        scripting.reachedDeadline = true
        let (text, isError) = await call(ToolCatalog.fileTransfersName, scripting: scripting)
        #expect(!isError)
        #expect(text.hasPrefix("Partial: the time limit was reached after 1 file transfers."))
        let rows = try #require(try json(text)["fileTransfers"] as? [[String: Any]])
        #expect((rows.first?["started"] as? String)?.hasPrefix("2026-08-09T12:00:00") == true)
        #expect(rows.first?["transferStatus"] as? String == "finished")
    }

    @Test("messages_export_attachments reports every id and sends each one once")
    func exportReports() async {
        let store = stocked()
        store.exportResultsValue = [
            AttachmentExportResult(attachmentID: 99, name: "photo.heic", outcome: .exported(destination: "/Users/user/Work/photo.heic")),
            AttachmentExportResult(attachmentID: 100, name: "old.heic", outcome: .notOnThisMac(reason: "the file is not on this Mac")),
            AttachmentExportResult(attachmentID: 101, name: nil, outcome: .unknownID),
        ]
        let (text, isError) = await call(ToolCatalog.exportName, ["attachment_ids": [99, 100, 101, 99]], store: store)
        #expect(!isError)
        #expect(store.exportedIDs == [[99, 100, 101]])
        #expect(text.hasPrefix("Copied 1 of 3, never over an existing file."))
        #expect(text.contains("attachment 99 (photo.heic): copied to /Users/user/Work/photo.heic"))
        #expect(text.contains("attachment 100 (old.heic): NOT COPIED, the file is not on this Mac"))
        #expect(text.contains("attachment 101: NOT COPIED, the database holds no attachment with this id"))
    }

    @Test("A listing that ran out of time before its first row does not claim the offset is past the end")
    func deadlineBeforeFirstRow() async {
        let scripting = scriptingStock()
        scripting.reachedDeadline = true
        scripting.accountsValue = []
        let (text, isError) = await call(ToolCatalog.accountsName, ["offset": 3], scripting: scripting)
        #expect(!isError)
        #expect(text.hasPrefix("Partial: the time limit was reached after 0 accounts."))
        #expect(text.contains("offset=3"))
        #expect(!text.contains("That is all"))
    }

    @Test("An export names the ids it did not reach")
    func exportNamesUnreached() async {
        let store = stocked()
        store.exportResultsValue = [
            AttachmentExportResult(attachmentID: 5, name: "a", outcome: .exported(destination: "/Users/user/Work/a")),
            AttachmentExportResult(attachmentID: 6, name: "b", outcome: .notReached),
        ]
        let (text, _) = await call(ToolCatalog.exportName, ["attachment_ids": [5, 6]], store: store)
        #expect(text.hasPrefix("Partial: the time limit was reached after 1 attachments. Narrow by attachment_ids, passing only 6."))
    }

    @Test("The widest listings of the dictionary fit a result at their maximum limit")
    func scriptingListingsFitAtTheMaximum() async {
        let scripting = FakeMessagesScripting()
        let long = String(repeating: "x", count: 100)
        scripting.chatsValue = (0..<Configuration.scriptingLimitRange.upperBound).map { index in
            ChatRecord(
                id: "iMessage;+;chat\(index)\(long)", name: long, account: "acc-1\(long)",
                participantCount: 40,
                participants: (0..<10).map { ChatParticipantReference(id: "acc:+1212555\($0)\(long)", handle: "+1212555\($0)") })
        }
        let (text, isError) = await call(
            ToolCatalog.chatsName, ["limit": .int(Configuration.scriptingLimitRange.upperBound)], scripting: scripting)
        #expect(!isError)
        #expect(text.utf16.count <= ToolStandard.longestResult)
        #expect(text.contains("Pass offset="))
    }

    @Test("A send carries a file of a chosen folder or of the attachments folder and nothing else, whatever the link")
    func sendableFilesAreChosenOrAttachments() throws {
        let home = try invented(["Work", "Library/Messages/Attachments/aa", "Documents"])
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.resolvingSymlinksInPath()
        let folders = ChosenFolders(paths: [root.appendingPathComponent("Work").path], canWrite: true)
        let chosen = root.appendingPathComponent("Work/invented.txt")
        let attachment = root.appendingPathComponent("Library/Messages/Attachments/aa/invented.txt")
        let database = root.appendingPathComponent("Library/Messages/chat.db")
        let document = root.appendingPathComponent("Documents/invented.txt")
        for file in [chosen, attachment, database, document] { try Data("invented".utf8).write(to: file) }

        let inward = root.appendingPathComponent("Work/inward.txt")
        try FileManager.default.createSymbolicLink(at: inward, withDestinationURL: chosen)
        let outward = root.appendingPathComponent("Work/outward.txt")
        try FileManager.default.createSymbolicLink(at: outward, withDestinationURL: document)
        let toDatabase = root.appendingPathComponent("Work/database.txt")
        try FileManager.default.createSymbolicLink(at: toDatabase, withDestinationURL: database)
        let hard = root.appendingPathComponent("Work/hard.txt")
        try FileManager.default.linkItem(at: document, to: hard)

        #expect(try MessageTools.sendableFile(chosen.path, home: home, folders: folders) == chosen.path)
        #expect(try MessageTools.sendableFile(attachment.path, home: home, folders: folders) == attachment.path)
        #expect(try MessageTools.sendableFile(inward.path, home: home, folders: folders) == chosen.path)
        let none = ChosenFolders(paths: [], canWrite: true)
        #expect(try MessageTools.sendableFile(attachment.path, home: home, folders: none) == attachment.path)
        #expect(throws: ToolError.self) { try MessageTools.sendableFile(chosen.path, home: home, folders: none) }
        let folder = root.appendingPathComponent("Work")
        for refused in [document, database, outward, toDatabase, hard, folder, root.appendingPathComponent("Work/absent")] {
            #expect(throws: ToolError.self, "\(refused.lastPathComponent)") {
                try MessageTools.sendableFile(refused.path, home: home, folders: folders)
            }
        }
        #expect(throws: ToolError.self) { try MessageTools.sendableFile("Work/invented.txt", home: home, folders: folders) }
    }

    @Test("A dictionary listing pages, says when the offset is past its end, and an account narrows chats and participants")
    func scriptingListingsPage() async throws {
        let scripting = scriptingStock()
        let second = await call(ToolCatalog.participantsName, ["limit": 10, "offset": 10], scripting: scripting)
        #expect(second.text.hasPrefix("Showing 11–20 of 30 participants. Pass offset=20 for the next page.\n\n"))
        let last = await call(ToolCatalog.participantsName, ["limit": 10, "offset": 20], scripting: scripting)
        #expect(last.text.hasPrefix("Showing 21–30 of 30 participants. That is all.\n\n"))
        let past = await call(ToolCatalog.participantsName, ["offset": 30], scripting: scripting)
        #expect(!past.isError)
        #expect(past.text.hasPrefix("Showing 0 of 30 participants: offset=30 is past the end. That is all.\n\n"))

        scripting.chatsValue.append(
            ChatRecord(id: "chat-2", name: "Other", account: "acc-2", participantCount: 1, participants: []))
        let chats = await call(ToolCatalog.chatsName, ["account_id": "acc-2"], scripting: scripting)
        #expect(try #require(try json(chats.text)["chats"] as? [[String: Any]]).map { $0["id"] as? String } == ["chat-2"])
        let people = await call(ToolCatalog.participantsName, ["account_id": "acc-9"], scripting: scripting)
        #expect(try #require(try json(people.text)["participants"] as? [Any]).isEmpty)
    }

    @Test("A dictionary listing refuses a limit it cannot honour by moving it, and says so")
    func scriptingLimitIsMoved() async {
        let range = Configuration.scriptingLimitRange
        for tool in [ToolCatalog.accountsName, ToolCatalog.participantsName, ToolCatalog.chatsName, ToolCatalog.fileTransfersName] {
            let over = await call(tool, ["limit": .int(range.upperBound + 1)], scripting: scriptingStock())
            #expect(!over.isError, "\(tool)")
            #expect(over.text.hasPrefix("limit=\(range.upperBound + 1) is outside \(range.lowerBound)–\(range.upperBound); \(range.upperBound) was used."), "\(tool)")
            let wrong = await call(tool, ["limit": "ten"], scripting: scriptingStock())
            #expect(wrong.isError && wrong.text == "Argument 'limit' is not valid: a whole number was expected", "\(tool)")
        }
    }

    @Test("An identifier of the dictionary that is too long, or not text, is refused before Messages is asked")
    func scriptingIdentifiersAreChecked() async {
        let maximum = Configuration.maximumScriptingIdentifierCharacters
        let scripting = scriptingStock()
        for (tool, name) in [(ToolCatalog.participantsName, "account_id"), (ToolCatalog.participantsName, "chat_id"), (ToolCatalog.chatsName, "account_id")] {
            let long = await call(tool, [name: .string(String(repeating: "i", count: maximum + 1))], scripting: scripting)
            #expect(long.isError && long.text.contains("Argument '\(name)' is not valid: it is \(maximum + 1) characters"), "\(tool) \(name)")
            let number = await call(tool, [name: 5], scripting: scripting)
            #expect(number.isError && number.text == "Argument '\(name)' is not valid: text was expected", "\(tool) \(name)")
        }
    }

    @Test("An export takes its maximum number of ids and refuses one more, an empty list and an id outside its range")
    func exportIDsAreBounded() async {
        let maximum = Configuration.maximumExportIDs
        let store = stocked()
        let atMaximum = await call(ToolCatalog.exportName, ["attachment_ids": .array((1...maximum).map { .int($0) })], store: store)
        #expect(!atMaximum.isError)
        #expect(store.exportedIDs.last?.count == maximum)

        let over = await call(ToolCatalog.exportName, ["attachment_ids": .array((1...(maximum + 1)).map { .int($0) })], store: store)
        #expect(over.isError)
        #expect(over.text.contains("it holds \(maximum + 1) ids and one call takes at most \(maximum)"))
        let empty = await call(ToolCatalog.exportName, ["attachment_ids": []], store: store)
        #expect(empty.isError && empty.text.contains("Missing required argument 'attachment_ids'"))
        let ids = Configuration.identifierRange
        for id in [0, -1, ids.upperBound + 1] {
            let outside = await call(ToolCatalog.exportName, ["attachment_ids": [.int(id)]], store: store)
            #expect(outside.isError && outside.text.contains("an id, a whole number from \(ids.lowerBound) to \(ids.upperBound)"), "\(id)")
        }
        #expect(store.exportedIDs.count == 1)
    }

    @Test("A failed copy and an id Messages does not hold are reported on their own lines, and the rest are still copied")
    func exportReportsEachOutcome() async {
        let store = stocked()
        store.exportResultsValue = [
            AttachmentExportResult(attachmentID: 1, name: "a.txt", outcome: .refused(reason: "its path is not a regular file")),
            AttachmentExportResult(attachmentID: 2, name: "b.txt", outcome: .failed(reason: "disk full")),
            AttachmentExportResult(attachmentID: 3, name: "c.txt", outcome: .exported(destination: "/Users/user/Work/c.txt")),
        ]
        let (text, isError) = await call(ToolCatalog.exportName, ["attachment_ids": [1, 2, 3]], store: store)
        #expect(!isError)
        #expect(text.hasPrefix("Copied 1 of 3, never over an existing file."))
        #expect(text.contains("attachment 1 (a.txt): REFUSED, its path is not a regular file"))
        #expect(text.contains("attachment 2 (b.txt): FAILED, disk full"))
        #expect(text.contains("attachment 3 (c.txt): copied to /Users/user/Work/c.txt"))
    }
}
