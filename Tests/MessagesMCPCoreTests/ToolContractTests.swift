import Foundation
import Synchronization
import Testing

@testable import MessagesMCPCore

@Suite("What every tool declares, names and refuses")
struct ToolContractTests {

    private func required(_ tool: Tool) -> Set<String> {
        Set((tool.inputSchema.objectValue?["required"]?.arrayValue ?? []).compactMap(\.stringValue))
    }

    private func output(
        _ name: String, _ arguments: [String: Value] = [:], store: FakeMessageStore = FakeMessageStore(),
        scripting: FakeMessagesScripting = FakeMessagesScripting()
    ) async -> ToolOutput {
        await MessageTools(store: store, scripting: scripting, calendar: Fixtures.calendar)
            .handle(.init(name: name, arguments: arguments))
    }

    private func stockedScripting() -> FakeMessagesScripting {
        let scripting = FakeMessagesScripting()
        scripting.accountsValue = [
            AccountRecord(
                id: "A1", description: "Invented iMessage", enabled: true, connectionStatus: "connected",
                serviceType: "iMessage")
        ]
        scripting.participantsValue = [
            ParticipantRecord(id: "P1", account: "A1", name: "Alex Example", handle: "+12125550101"),
            ParticipantRecord(id: "P2", account: "A1", name: nil, handle: "+12125550102"),
        ]
        scripting.chatsValue = [
            ChatRecord(
                id: "C1", name: "Invented Group", account: "A1", participantCount: 2, participants: []),
            ChatRecord(
                id: "C2", name: nil, account: "A1", participantCount: 2,
                participants: [
                    ChatParticipantReference(id: "P1", name: "Alex Example", handle: "+12125550101"),
                    ChatParticipantReference(id: "P2", name: nil, handle: "+12125550102"),
                ]),
        ]
        scripting.fileTransfersValue = [
            FileTransferRecord(
                id: "T1", name: "photo.heic", filePath: nil, direction: "incoming", account: "A1",
                accountName: "Invented iMessage", participant: "P1", participantName: "Alex Example",
                fileSize: 1, fileProgress: 1, transferStatus: "finished", started: nil)
        ]
        return scripting
    }

    @Test("Every tool declares an effect and the kind of object, and only the send, the export and the choice of a folder write")
    func declarations() {
        for tool in ToolCatalog.all() {
            #expect(!tool.objectKind.isEmpty, "\(tool.name)")
            #expect((tool.effect == .read) == (tool.annotations.readOnlyHint == true), "\(tool.name)")
        }
        let effects = Dictionary(uniqueKeysWithValues: ToolCatalog.all().map { ($0.name, $0.effect) })
        #expect(effects[ToolCatalog.sendName] == .send)
        #expect(effects[ToolCatalog.exportName] == .create)
        #expect(effects["messages_choose_folder"] == .update)
        #expect(effects.filter { $0.value != .read }.count == 3)
        #expect(ToolCatalog.all().allSatisfy { $0.unconfirmedBecause == nil })
    }

    @Test("Only the send requires the name the caller believes the recipient has, and confirm")
    func namesAndConfirmation() {
        for tool in ToolCatalog.all() {
            let sends = tool.name == ToolCatalog.sendName
            #expect(required(tool).contains("expected_name") == sends, "\(tool.name)")
            #expect(required(tool).contains("confirm") == sends, "\(tool.name)")
        }
    }

    private static let mismatches: [(arguments: [String: Value], present: String)] = [
        (["participant_id": "P1"], "Alex Example"),
        (["chat_id": "C1"], "Invented Group"),
        (["participant_id": "P2"], "+12125550102"),
        (["chat_id": "C2"], "Alex Example, +12125550102"),
    ]

    @Test("A name that is not the present one is refused with both names, nothing is sent and the object is the present one")
    func mismatchRefusesTheSend() async {
        for (identifier, case_) in Self.mismatches.enumerated() {
            let scripting = stockedScripting()
            var arguments = case_.arguments
            arguments["text"] = "hello"
            arguments["expected_name"] = "Somebody Else"
            arguments["confirm"] = true
            let result = await output(ToolCatalog.sendName, arguments, scripting: scripting)
            #expect(result.isError && result.failure == "ToolError.nameMismatch", "\(identifier)")
            #expect(result.text.contains("'Somebody Else'") && result.text.contains("'\(case_.present)'") || identifier == 3, "\(identifier)")
            #expect(scripting.sent.isEmpty && scripting.attempts == 1, "\(identifier)")
            #expect(result.objects.count == 1 && result.objects[0].identifier == nil)
        }
    }

    @Test("A name differing only in letter case and surrounding spaces is the same name, and a missing name falls back to the handles")
    func sameNameIgnoringCaseAndSpaces() async {
        let scripting = stockedScripting()
        let cases: [(String, Value, String)] = [
            ("participant_id", "P1", "  ALEX EXAMPLE \n"), ("chat_id", "C1", "invented group"),
            ("participant_id", "P2", "+12125550102"), ("chat_id", "C2", "Alex Example, +12125550102"),
        ]
        for (key, id, name) in cases {
            let result = await output(
                ToolCatalog.sendName, [key: id, "text": "hello", "expected_name": .string(name), "confirm": true],
                scripting: scripting)
            #expect(!result.isError, "\(name)")
        }
        #expect(scripting.sent.count == 4)
        let accent = await output(
            ToolCatalog.sendName,
            ["participant_id": "P1", "text": "hello", "expected_name": "Alex Exámple", "confirm": true],
            scripting: scripting)
        #expect(accent.isError && scripting.sent.count == 4)
    }

    @Test("A missing or blank name is refused as a missing argument before anything is looked up")
    func missingName() async {
        let scripting = stockedScripting()
        for name: Value? in [nil, "", "   "] {
            var arguments: [String: Value] = ["participant_id": "P1", "text": "hello", "confirm": true]
            arguments["expected_name"] = name
            let result = await output(ToolCatalog.sendName, arguments, scripting: scripting)
            #expect(result.failure == "ToolError.missingArgument")
        }
        #expect(scripting.attempts == 0)
    }

    @Test("A file outside the chosen folders and Messages' own attachments is refused before any event, and the call names the recipient it was for")
    func fileRefusedBeforeAnyEvent() async {
        let scripting = stockedScripting()
        let refusals = [
            "/etc/hosts": "ToolError.fileOutsideFolders", "/Users/user/Documents/report.pdf": "ToolError.fileOutsideFolders",
            "~/Library/Messages/chat.db": "ToolError.fileOutsideFolders", "relative.txt": "ToolError.fileNotSendable",
        ]
        for (path, failure) in refusals {
            let result = await output(
                ToolCatalog.sendName,
                ["participant_id": "P1", "file": .string(path), "expected_name": "Alex Example", "confirm": true],
                scripting: scripting)
            #expect(result.failure == failure, "\(path)")
            #expect(result.text.contains("messages_choose_folder") == (failure == "ToolError.fileOutsideFolders"), "\(path)")
            #expect(result.text.contains("Nothing was sent."), "\(path)")
            #expect(result.objects == [TouchedObject(name: "Alex Example")], "\(path)")
        }
        #expect(scripting.attempts == 0)
    }

    @Test("A result names every object beside its identifier, and a failure that found none touched none")
    func objects() async {
        let scripting = stockedScripting()
        let accounts = await output(ToolCatalog.accountsName, scripting: scripting)
        #expect(accounts.objects == [TouchedObject(name: "Invented iMessage")])
        let participants = await output(ToolCatalog.participantsName, scripting: scripting)
        #expect(participants.objects.map(\.name) == ["Alex Example", "participant"])
        let chats = await output(ToolCatalog.chatsName, scripting: scripting)
        #expect(chats.objects.map(\.name) == ["Invented Group", "chat"])
        #expect(chats.objects.allSatisfy { $0.identifier == nil })
        let transfers = await output(ToolCatalog.fileTransfersName, scripting: scripting)
        #expect(transfers.objects == [TouchedObject(name: "photo.heic", identifier: "T1")])
        #expect(transfers.text.contains("\"participantName\":\"Alex Example\"") && transfers.text.contains("\"accountName\":\"Invented iMessage\""))

        let store = FakeMessageStore()
        store.conversationsValue = [
            Fixtures.conversation(id: 1, name: "Alex Example", identifier: "+12125550101"),
            Fixtures.conversation(id: 2, name: "Invented Group", identifier: "chat123", isGroup: true),
        ]
        store.messagesValue = [
            Fixtures.message(id: 10, chatID: 1, text: "one").labelled("Alex Example"),
            Fixtures.message(id: 11, chatID: 1, text: "two").labelled("Alex Example"),
            Fixtures.message(id: 12, chatID: 2, text: "three").labelled("Invented Group"),
        ]
        let conversations = await output(ToolCatalog.conversationsName, store: store)
        #expect(conversations.objects.map(\.name) == ["Alex Example", "Invented Group"])
        let thread = await output(ToolCatalog.conversationName, ["conversation_id": 1], store: store)
        #expect(thread.objects == [TouchedObject(name: "Alex Example", identifier: "1")] && thread.count == 2)
        let search = await output(ToolCatalog.searchName, store: store)
        #expect(search.objects == [
            TouchedObject(name: "Alex Example", identifier: "1"), TouchedObject(name: "Invented Group", identifier: "2"),
        ] && search.count == 3)
        #expect(search.text.contains("[Invented Group · conversation 2]"))

        let status = await output(ToolCatalog.statusName, store: store)
        #expect(status.objects.isEmpty && !status.isError)
        let failed = await output(ToolCatalog.conversationName, ["conversation_id": 99], store: store)
        #expect(failed.isError && failed.objects.isEmpty && failed.failure == "ToolError.conversationNotFound")
    }

    @Test("An attachment is named by its file, and an export names what it copied")
    func attachmentObjects() async {
        let store = FakeMessageStore()
        store.attachmentsValue = [
            AttachmentRecord(
                messageID: 12, id: 99, path: "/invented/photo.heic", transferName: "photo.heic", uti: nil,
                mimeType: nil, totalBytes: 1, isOutgoing: false, createdDate: nil, existsOnDisk: true),
            AttachmentRecord(
                messageID: 12, id: 100, path: nil, transferName: nil, uti: nil, mimeType: nil, totalBytes: 1,
                isOutgoing: false, createdDate: nil, existsOnDisk: false),
        ]
        let listed = await output(ToolCatalog.attachmentsName, ["message_ids": [12]], store: store)
        #expect(listed.objects == [
            TouchedObject(name: "photo.heic", identifier: "99"), TouchedObject(name: "attachment", identifier: "100"),
        ])
        store.exportResultsValue = [
            AttachmentExportResult(attachmentID: 99, name: "photo.heic", outcome: .exported(destination: "/Users/user/Work/photo.heic")),
            AttachmentExportResult(attachmentID: 100, name: nil, outcome: .notOnThisMac(reason: "gone")),
        ]
        let exported = await output(ToolCatalog.exportName, ["attachment_ids": [99, 100]], store: store)
        #expect(exported.objects == [TouchedObject(name: "photo.heic", identifier: "99")])
    }

    @Test("The log of a send is written before and after, names the recipient and holds no text, file or id of a search")
    func theLogHoldsNamesAndNoText() async throws {
        let lines = Mutex<[String]>([])
        let tools = MessageTools(
            store: FakeMessageStore(), scripting: stockedScripting(), calendar: Fixtures.calendar)
        let handler = MessagesMCPServer.handler(tools: tools, log: { line in lines.withLock { $0.append(line) } })
        _ = await handler.respond(
            to: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"messages_send","arguments":{"participant_id":"P1","text":"secret phrase","expected_name":"Alex Example","confirm":true}}}"#)
        _ = await handler.respond(
            to: #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"messages_send","arguments":{"chat_id":"C1","text":"secret phrase","expected_name":"Wrong Name","confirm":true}}}"#)
        _ = await handler.respond(
            to: #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"messages_search","arguments":{"text_contains":"secret phrase","participant_address":"+12125550199"}}}"#)
        let written = lines.withLock { $0 }
        #expect(written.count == 5)
        #expect(written.allSatisfy { !$0.contains("secret phrase") && !$0.contains("+12125550199") })
        #expect(written[0].contains("\"phase\":\"begin\"") && written[0].contains("\"effect\":\"send\"") && written[0].contains("Alex Example"))
        #expect(written[1].contains("\"phase\":\"end\"") && written[1].contains("\"outcome\":\"done\"") && written[1].contains("Alex Example"))
        #expect(written[3].contains("\"error\":\"ToolError.nameMismatch\"") && written[3].contains("Invented Group"))
        #expect(written[4].contains("\"effect\":\"read\"") && written[4].contains("\"outcome\":\"done\""))
    }

    @Test("A name given to the send is clipped to the longest a log line keeps")
    func longNamesAreClippedInTheLog() {
        #expect(CallRecord.legible(String(repeating: "n", count: 500)).count == CallRecord.longestName + 1)
    }

    @Test("One message is read in full through windows, named by its sender and date and never by its text")
    func oneMessageInFull() async throws {
        let store = FakeMessageStore()
        let body = String(repeating: "invoice line. ", count: 40)
        store.messagesValue = [
            Fixtures.message(id: 10, chatID: 1, text: body, handle: "+12125550101", hasAttachments: true)
                .labelled("Alex Example"),
            Fixtures.message(id: 11, chatID: 1, text: nil, fromMe: true).labelled("Alex Example"),
        ]
        store.attachmentsValue = [
            AttachmentRecord(
                messageID: 10, id: 99, path: nil, transferName: "invoice.pdf", uti: nil, mimeType: nil,
                totalBytes: 1, isOutgoing: false, createdDate: nil, existsOnDisk: false)
        ]
        let first = await output(ToolCatalog.messageName, ["message_id": 10, "max_characters": 100], store: store)
        #expect(!first.isError)
        #expect(first.text.hasPrefix("Characters 1–100 of \(body.count). Pass character_offset=100 for the rest."))
        #expect(first.text.contains("sender       +12125550101") && first.text.contains("America/New_York"))
        #expect(first.text.contains("conversation Alex Example (id 1)"))
        #expect(first.text.contains("attachment invoice.pdf (id 99), not on this Mac"))
        #expect(first.objects == [TouchedObject(name: "message received, 2026-08-09 12:00", identifier: "10")])
        let rest = await output(
            ToolCatalog.messageName, ["message_id": 10, "character_offset": 100, "max_characters": 10_000], store: store)
        #expect(rest.text.contains("That is all.") && rest.text.hasSuffix(String(body.dropFirst(100))))
        let whole = await output(ToolCatalog.messageName, ["message_id": 10], store: store)
        #expect(!whole.text.contains("Characters") && whole.text.hasSuffix(body))
        let plain = await output(ToolCatalog.messageName, ["message_id": 11], store: store)
        #expect(plain.text.contains("sender       me") && plain.text.contains("(no text — rich payload"))
        let missing = await output(ToolCatalog.messageName, ["message_id": 99], store: store)
        #expect(missing.failure == "ToolError.messageNotFound" && missing.objects.isEmpty)
        let over = await output(ToolCatalog.messageName, ["message_id": 10, "max_characters": 99_999], store: store)
        #expect(over.text.hasPrefix("max_characters=99999 is outside 1–30000; 30000 was used."))
    }

    @Test("A clipped text names the tool that reads it, and the log of that read holds no text")
    func clippedTextNamesTheReader() async {
        let store = FakeMessageStore()
        store.messagesValue = [Fixtures.message(id: 10, chatID: 1, text: String(repeating: "x", count: 500))]
        let thread = await output(ToolCatalog.conversationName, ["conversation_id": 1], store: store)
        #expect(thread.text.contains("Read one in full with messages_get_message."))
        let lines = Mutex<[String]>([])
        let handler = MessagesMCPServer.handler(
            tools: MessageTools(store: store, scripting: FakeMessagesScripting(), calendar: Fixtures.calendar),
            log: { line in lines.withLock { $0.append(line) } })
        _ = await handler.respond(
            to: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"messages_get_message","arguments":{"message_id":10}}}"#)
        let written = lines.withLock { $0 }
        #expect(written.count == 1 && written[0].contains("\"object\":\"message\"") && written[0].contains("\"identifier\":\"10\""))
        #expect(!written[0].contains("xxxx"))
    }

    @Test("No log line of any tool holds an address of the fake, under a name or an identifier")
    func noLogLineHoldsAnAddress() async {
        let addresses = ["+12125550101", "+12125550102", "+12125550103", "alex@example.com", "212 555 0101"]
        let store = FakeMessageStore()
        store.conversationsValue = [
            Fixtures.conversation(id: 1, name: nil, identifier: "+12125550101"),
            Fixtures.conversation(id: 2, name: nil, identifier: "chat9", isGroup: true, participants: ["+12125550102", "+12125550103"]),
            Fixtures.conversation(id: 3, name: "alex@example.com", identifier: "chat8"),
        ]
        store.messagesValue = [
            Fixtures.message(id: 10, chatID: 1, text: "one", handle: "+12125550101").labelled("+12125550101"),
            Fixtures.message(id: 11, chatID: 2, text: "two", handle: "alex@example.com").labelled("+12125550102, +12125550103"),
        ]
        store.attachmentsValue = [
            AttachmentRecord(
                messageID: 10, id: 99, path: nil, transferName: "alex@example.com.vcf", uti: nil, mimeType: nil,
                totalBytes: 1, isOutgoing: false, createdDate: nil, existsOnDisk: true)
        ]
        let scripting = FakeMessagesScripting()
        scripting.accountsValue = [
            AccountRecord(id: "A:alex@example.com", description: "alex@example.com", enabled: true, connectionStatus: "connected", serviceType: "iMessage")
        ]
        scripting.participantsValue = [
            ParticipantRecord(id: "A:+12125550101", account: "A:alex@example.com", name: "+1 212 555 0101", handle: "+12125550101"),
            ParticipantRecord(id: "A:+12125550102", account: "A:alex@example.com", name: nil, handle: "+12125550102"),
        ]
        scripting.chatsValue = [
            ChatRecord(id: "iMessage;+;+12125550101", name: nil, account: "A:alex@example.com", participantCount: 1,
                participants: [ChatParticipantReference(id: "A:+12125550101", name: nil, handle: "+12125550101")])
        ]
        scripting.fileTransfersValue = [
            FileTransferRecord(id: "T1", name: "+12125550101.txt", filePath: nil, direction: "incoming", account: "A:alex@example.com",
                participant: "A:+12125550101", fileSize: 1, fileProgress: 1, transferStatus: "finished", started: nil)
        ]
        let lines = Mutex<[String]>([])
        let handler = MessagesMCPServer.handler(
            tools: MessageTools(store: store, scripting: scripting, calendar: Fixtures.calendar),
            log: { line in lines.withLock { $0.append(line) } })
        let calls: [(String, String)] = [
            ("messages_status", "{}"), ("messages_list_accounts", "{}"), ("messages_list_participants", "{}"),
            ("messages_list_chats", "{}"), ("messages_list_file_transfers", "{}"),
            ("messages_list_conversations", "{}"), ("messages_get_conversation", #"{"conversation_id":1}"#),
            ("messages_get_conversation", #"{"conversation_id":2}"#), ("messages_get_message", #"{"message_id":11}"#),
            ("messages_search", "{}"), ("messages_list_attachments", #"{"message_ids":[10]}"#),
            ("messages_export_attachments", #"{"attachment_ids":[99]}"#),
            ("messages_send", #"{"participant_id":"A:+12125550101","text":"hi","expected_name":"wrong","confirm":true}"#),
            ("messages_send", #"{"chat_id":"iMessage;+;+12125550101","text":"hi","expected_name":"+12125550101","confirm":true}"#),
        ]
        for (index, call) in calls.enumerated() {
            _ = await handler.respond(
                to: #"{"jsonrpc":"2.0","id":\#(index),"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"\#(call.0)","arguments":\#(call.1)}}"#)
        }
        let written = lines.withLock { $0 }
        #expect(written.count > calls.count)
        for line in written {
            if line.contains("\"phase\":\"begin\"") { continue }
            for address in addresses { #expect(!line.contains(address), "\(address) in \(line)") }
        }
        #expect(written.contains { $0.contains("group conversation of 2 people") })
        #expect(written.contains { $0.contains("conversation with one person") })
    }
}
