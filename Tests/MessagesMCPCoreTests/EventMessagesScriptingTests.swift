import Foundation
import Testing

@testable import MessagesMCPCore

private func callTool(
    _ scripting: EventMessagesScripting, _ tool: String, _ arguments: [String: Value] = [:],
    timeout: Duration = MessageTools.defaultTimeout
) async -> (text: String, isError: Bool) {
    let tools = MessageTools(
        store: FakeMessageStore(), scripting: scripting, calendar: Fixtures.calendar, timeout: timeout)
    let result = await tools.handle(.init(name: tool, arguments: arguments))
    return (result.text, result.isError)
}

func eventScripting(
    _ connection: FakeMessagesConnection, listingLimit: Duration = .seconds(30)
) -> EventMessagesScripting {
    EventMessagesScripting(connection: connection, eventTimeout: .seconds(1), listingLimit: listingLimit)
}

@Suite("Listings read through Apple events")
struct EventListingTests {

    @Test("A page reads one event per property for every row, never one per cell")
    func accountsAreBatched() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareAccounts(connection, ids: ["A1", "A2", "A3", "A4"])
        let page = try await eventScripting(connection).accounts(offset: 1, limit: 2)
        #expect(page.total == 4)
        #expect(page.rows.map(\.id) == ["A2", "A3"])
        #expect(page.rows[0].description == "Description A2")
        #expect(page.rows[0].enabled && page.rows[0].connectionStatus == "connected")
        #expect(page.rows[0].serviceType == "iMessage")
        #expect(connection.events.count == MessagesTerms.accountProperties.count)
        #expect(!page.reachedDeadline)
    }

    @Test("A page past the end holds no rows and reads nothing more than the ids")
    func pageBeyondTheEnd() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareAccounts(connection, ids: ["A1", "A2"])
        let page = try await eventScripting(connection).accounts(offset: 5, limit: 25)
        #expect(page.rows.isEmpty && page.total == 2)
        #expect(connection.events.count == 1)
    }

    @Test("No event of any listing uses a range of elements, which Messages' family of apps refuses")
    func noRanges() async throws {
        let connection = FakeMessagesConnection()
        let ids = (1...60).map { "A\($0)" }
        Scripted.prepareAccounts(connection, ids: ids)
        let page = try await eventScripting(connection).accounts(offset: 30, limit: 25)
        #expect(page.rows.count == 25 && page.rows.first?.id == "A31")
        for event in connection.events {
            if case .specifier(let target)? = event.directObject { #expect(!containsRange(target)) }
        }
    }

    @Test("A read that fails is an error naming the property and the number, never an empty value")
    func failedReadIsAnError() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareAccounts(connection, ids: ["A1"])
        connection.fail(
            Scripted.read(MessagesTerms.identifier, of: Scripted.every(MessagesTerms.account)),
            EventFailure(number: -10003, message: "access not allowed"))
        let outcome = await callTool(eventScripting(connection), ToolCatalog.accountsName)
        #expect(outcome.isError)
        #expect(outcome.text.contains("'id'") && outcome.text.contains("-10003"))
        #expect(!outcome.text.contains("\"accounts\""))
    }

    @Test("Only the missing value is empty, and it keeps its place among the rows that have a value")
    func missingValuesKeepTheirPlace() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareParticipants(
            connection, ids: ["P1", "P2", "P3"], accounts: [Scripted.account("A1"), nil, Scripted.account("A1")])
        let every = Scripted.every(MessagesTerms.participant)
        let table = MessagesTerms.participantProperties
        Scripted.answer(connection, table[2], of: every, Scripted.text("First", nil, "Third"))
        Scripted.prepareAccountIdentifier(connection, "A1")
        let page = try await eventScripting(connection).participants(accountID: nil, chatID: nil, offset: 0, limit: 10)
        #expect(page.rows.map(\.name) == ["First", nil, "Third"])
        #expect(page.rows.map(\.account) == ["A1", nil, "A1"])
    }

    @Test("A property of an object property is read from the object, resolved first, and read once per object")
    func objectPropertiesAreResolvedFirst() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareParticipants(
            connection, ids: ["P1", "P2", "P3"],
            accounts: [Scripted.account("A1"), Scripted.account("A2"), Scripted.account("A1")])
        Scripted.prepareAccountIdentifier(connection, "A1")
        Scripted.prepareAccountIdentifier(connection, "A2")
        let page = try await eventScripting(connection).participants(accountID: nil, chatID: nil, offset: 0, limit: 10)
        #expect(page.rows.map(\.account) == ["A1", "A2", "A1"])
        for event in connection.events {
            if case .specifier(let target)? = event.directObject { #expect(!isChained(target)) }
        }
        #expect(connection.sent(Scripted.read(MessagesTerms.identifier, of: Scripted.account("A1"))).count == 1)
    }

    @Test("A reply of a type nobody asked for is an error that gives its code and its length")
    func unknownTypeIsAnError() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareAccounts(connection, ids: ["A1"])
        Scripted.answer(
            connection, MessagesTerms.accountProperties[1], of: Scripted.every(MessagesTerms.account),
            [.data("zzzz", Data([1, 2, 3, 4, 5]))])
        let outcome = await callTool(eventScripting(connection), ToolCatalog.accountsName)
        #expect(outcome.isError && outcome.text.contains("5 bytes of type 'zzzz'"))
    }

    @Test("A column that comes back with another number of values than there are rows is an error")
    func misalignedColumn() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareAccounts(connection, ids: ["A1", "A2"])
        Scripted.answer(
            connection, MessagesTerms.accountProperties[2], of: Scripted.every(MessagesTerms.account),
            [.boolean(true)])
        await #expect(throws: ToolError.self) { try await eventScripting(connection).accounts(offset: 0, limit: 5) }
    }

    @Test("A single row may come back unwrapped, and a missing value for one row stays that row's")
    func singleRow() async throws {
        let connection = FakeMessagesConnection()
        let every = Scripted.every(MessagesTerms.account)
        connection.answer(Scripted.read(MessagesTerms.identifier, of: every), .text("A1"))
        connection.answer(Scripted.read(MessagesTerms.accountProperties[1], of: every), .missing)
        connection.answer(Scripted.read(MessagesTerms.accountProperties[2], of: every), .boolean(false))
        connection.answer(Scripted.read(MessagesTerms.accountProperties[3], of: every), .enumerated("dcon"))
        connection.answer(Scripted.read(MessagesTerms.accountProperties[4], of: every), .enumerated("srcs"))
        let page = try await eventScripting(connection).accounts(offset: 0, limit: 5)
        #expect(page.rows == [
            AccountRecord(id: "A1", description: nil, enabled: false, connectionStatus: "disconnected", serviceType: "RCS")
        ])
    }

    @Test("A column that fails as a whole is read per account, and the one account it fails for shows its error")
    func columnFailureBelongsToOneElement() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareAccounts(connection, ids: ["A1", "A2", "A3"])
        let every = Scripted.every(MessagesTerms.account)
        let service = MessagesTerms.accountProperties[4]
        connection.fail(Scripted.read(service, of: every), EventFailure(number: -10000, message: nil))
        Scripted.objects(connection, kind: MessagesTerms.account, [Scripted.account("A1"), Scripted.account("A2"), Scripted.account("A3")])
        connection.answer(Scripted.read(service, of: Scripted.account("A1")), .enumerated("sims"))
        connection.fail(Scripted.read(service, of: Scripted.account("A2")), EventFailure(number: -10000, message: nil))
        connection.answer(Scripted.read(service, of: Scripted.account("A3")), .enumerated("ssms"))
        let page = try await eventScripting(connection).accounts(offset: 0, limit: 5)
        #expect(page.rows.map(\.serviceType) == ["iMessage", "", "SMS"])
        #expect(page.rows.map(\.unread) == [[:], ["serviceType": -10000], [:]])
        #expect(page.rows.map(\.description) == ["Description A1", "Description A2", "Description A3"])
    }

    @Test("A row whose property could not be read says so in the tool's result, with the notice")
    func unreadIsShown() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareAccounts(connection, ids: ["A1"])
        let every = Scripted.every(MessagesTerms.account)
        let service = MessagesTerms.accountProperties[4]
        connection.fail(Scripted.read(service, of: every), EventFailure(number: -10000, message: nil))
        Scripted.objects(connection, kind: MessagesTerms.account, [Scripted.account("A1")])
        connection.fail(Scripted.read(service, of: Scripted.account("A1")), EventFailure(number: -10000, message: nil))
        let outcome = await callTool(eventScripting(connection), ToolCatalog.accountsName)
        #expect(!outcome.isError)
        #expect(outcome.text.contains("\"unread\":{\"serviceType\":-10000}"))
        #expect(outcome.text.contains("1 row has properties that could not be read"))
    }

    @Test("An empty collection is an empty page")
    func emptyCollection() async throws {
        let connection = FakeMessagesConnection()
        connection.answer(Scripted.read(MessagesTerms.identifier, of: Scripted.every(MessagesTerms.account)), .list([]))
        let page = try await eventScripting(connection).accounts(offset: 0, limit: 5)
        #expect(page.rows.isEmpty && page.total == 0)
    }

    @Test("An enumerator the dictionary does not list is shown by its code, not as an empty text")
    func unknownEnumerator() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareAccounts(connection, ids: ["A1"])
        Scripted.answer(
            connection, MessagesTerms.accountProperties[4], of: Scripted.every(MessagesTerms.account),
            [.enumerated("zzzz")])
        let page = try await eventScripting(connection).accounts(offset: 0, limit: 5)
        #expect(page.rows[0].serviceType == "zzzz")
    }

    @Test("Participants narrowed to an account are the application's participants whose account has that id")
    func participantsOfOneAccount() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareLookup(connection, kind: MessagesTerms.account, ids: ["A1", "A2"])
        Scripted.prepareParticipants(
            connection, ids: ["P1", "P2", "P3"],
            accounts: [Scripted.account("A1"), Scripted.account("A2"), Scripted.account("A1")])
        Scripted.prepareAccountIdentifier(connection, "A1")
        Scripted.prepareAccountIdentifier(connection, "A2")
        let page = try await eventScripting(connection).participants(accountID: "A1", chatID: nil, offset: 1, limit: 5)
        #expect(page.total == 2 && page.rows.map(\.id) == ["P3"])
        for event in connection.events {
            if case .specifier(let target)? = event.directObject { #expect(!isParticipantsOfAnAccount(target)) }
        }
    }

    @Test("Participants narrowed to an account that Messages does not list say so")
    func participantsOfMissingAccount() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareLookup(connection, kind: MessagesTerms.account, ids: ["A1"])
        await #expect(throws: ToolError.containerNotFound(kind: "account", id: "A9")) {
            try await eventScripting(connection).participants(accountID: "A9", chatID: nil, offset: 0, limit: 5)
        }
    }

    @Test("A participant listing narrowed to a chat reads the participants of that chat")
    func participantsOfOneChat() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareLookup(connection, kind: MessagesTerms.chat, ids: ["C1", "C2"])
        Scripted.prepareParticipants(connection, in: Scripted.chat("C2"), ids: ["P1"], accounts: [nil])
        let page = try await eventScripting(connection).participants(accountID: nil, chatID: "C2", offset: 0, limit: 5)
        #expect(page.rows.map(\.id) == ["P1"])
    }

    @Test("A listing narrowed to an account that does not exist says so")
    func containerNotFound() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareLookup(connection, kind: MessagesTerms.account, ids: ["A1"])
        await #expect(throws: ToolError.containerNotFound(kind: "account", id: "A9")) {
            try await eventScripting(connection).chats(accountID: "A9", offset: 0, limit: 5)
        }
    }

    @Test("Two accounts with one id are refused instead of the first being taken")
    func containerAmbiguous() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareLookup(connection, kind: MessagesTerms.account, ids: ["A1", "A1"])
        await #expect(throws: ToolError.ambiguousIdentifier(kind: "account", id: "A1", matches: 2)) {
            try await eventScripting(connection).chats(accountID: "A1", offset: 0, limit: 5)
        }
    }

    @Test("Chats come with the account's id, the count of their participants and the first ten of them")
    func chats() async throws {
        let connection = FakeMessagesConnection()
        let every = Scripted.every(MessagesTerms.chat)
        let table = MessagesTerms.chatProperties
        Scripted.answer(connection, table[0], of: every, Scripted.text("C1", "C2"))
        Scripted.answer(connection, table[1], of: every, Scripted.text("Invented Group", nil))
        Scripted.answer(connection, table[2], of: every, [.specifier(Scripted.account("A1")), .missing])
        Scripted.objects(connection, kind: MessagesTerms.chat, [Scripted.chat("C1"), Scripted.chat("C2")])
        Scripted.prepareAccountIdentifier(connection, "A1")
        let crowd = (1...12).map { "P\($0)" }
        let first = Scripted.chat("C1").every(MessagesTerms.participant)
        Scripted.answer(connection, MessagesTerms.identifier, of: first, crowd.map { .text($0) })
        Scripted.answer(connection, MessagesTerms.handle, of: first, crowd.map { .text("+1212555\($0)") })
        Scripted.answer(connection, MessagesTerms.name, of: first, crowd.map { .text("Person \($0)") })
        let second = Scripted.chat("C2").every(MessagesTerms.participant)
        Scripted.answer(connection, MessagesTerms.identifier, of: second, [])
        Scripted.answer(connection, MessagesTerms.handle, of: second, [])
        Scripted.answer(connection, MessagesTerms.name, of: second, [])
        let page = try await eventScripting(connection).chats(accountID: nil, offset: 0, limit: 5)
        #expect(page.total == 2)
        #expect(page.rows[0].account == "A1" && page.rows[0].name == "Invented Group")
        #expect(page.rows[0].participantCount == 12 && page.rows[0].participants.count == Configuration.participantsPerChat)
        #expect(page.rows[0].participants[0] == ChatParticipantReference(id: "P1", name: "Person P1", handle: "+1212555P1"))
        #expect(page.rows[0].accountName == "Description A1")
        #expect(page.rows[1].account == nil && page.rows[1].name == nil && page.rows[1].participantCount == 0)
    }

    @Test("A listing that runs out of time returns the rows it read and says it stopped")
    func deadline() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareParticipants(
            connection, ids: ["P1", "P2"], accounts: [Scripted.account("A1"), Scripted.account("A1")])
        Scripted.prepareAccountIdentifier(connection, "A1")
        let page = try await eventScripting(connection, listingLimit: .zero)
            .participants(accountID: nil, chatID: nil, offset: 0, limit: 10)
        #expect(page.rows.isEmpty && page.total == 2 && page.reachedDeadline)
    }

    @Test("A file transfer is read with its path, size, status and date, and the ids of what it names")
    func fileTransfers() async throws {
        let connection = FakeMessagesConnection()
        let every = Scripted.every(MessagesTerms.fileTransfer)
        let table = MessagesTerms.fileTransferProperties
        Scripted.answer(connection, table[0], of: every, Scripted.text("T1", "T2"))
        Scripted.answer(connection, table[1], of: every, Scripted.text("photo.heic", nil))
        Scripted.answer(connection, table[2], of: every, [.file("/Users/user/Pictures/photo.heic"), .missing])
        Scripted.answer(connection, table[3], of: every, [.enumerated("FTog"), .enumerated("FTic")])
        Scripted.answer(connection, table[4], of: every, [.specifier(Scripted.account("A1")), .missing])
        Scripted.answer(connection, table[5], of: every, [.specifier(.application.element(MessagesTerms.participant, 3)), .missing])
        Scripted.answer(connection, table[6], of: every, [.integer(5_000_000_000), .missing])
        Scripted.answer(connection, table[7], of: every, [.integer(12), .missing])
        Scripted.answer(connection, table[8], of: every, [.enumerated("FTsf"), .enumerated("FTse")])
        Scripted.answer(
            connection, table[9], of: every,
            [.date(Date(timeIntervalSince1970: 1_700_000_000)), .date(Date(timeIntervalSince1970: -62_135_596_800))])
        Scripted.prepareAccountIdentifier(connection, "A1")
        connection.answer(
            Scripted.read(MessagesTerms.identifier, of: .application.element(MessagesTerms.participant, 3)), .text("P1"))
        let page = try await eventScripting(connection).fileTransfers(offset: 0, limit: 5)
        #expect(page.rows[0].filePath == "/Users/user/Pictures/photo.heic" && page.rows[0].fileSize == 5_000_000_000)
        #expect(page.rows[0].direction == "outgoing" && page.rows[0].transferStatus == "finished")
        #expect(page.rows[0].account == "A1" && page.rows[0].participant == "P1")
        #expect(page.rows[0].started == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(page.rows[1].filePath == nil && page.rows[1].started == nil && page.rows[1].fileSize == 0)
        #expect(page.rows[1].direction == "incoming" && page.rows[1].transferStatus == "failed")
    }

    @Test("A time-out on a read is reported as one, and says nothing was changed")
    func readTimesOut() async throws {
        let connection = FakeMessagesConnection()
        connection.fail(
            Scripted.read(MessagesTerms.identifier, of: Scripted.every(MessagesTerms.account)),
            EventFailure(number: EventFailure.timedOut, message: nil))
        let outcome = await callTool(eventScripting(connection), ToolCatalog.accountsName)
        #expect(outcome.isError && outcome.text.contains("did not finish within 1 second"))
        #expect(outcome.text.contains("nothing was changed"))
        #expect(outcome.text.contains("account_id or chat_id") && outcome.text.contains("lower limit"))
        #expect(!outcome.text.contains("conversation_id") && !outcome.text.contains("from_date"))
    }

    @Test("A listing the call's deadline abandons is answered as a read that changed nothing")
    func listingDeadline() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareAccounts(connection, ids: ["A1"])
        connection.hold()
        let outcome = await callTool(
            eventScripting(connection), ToolCatalog.accountsName, timeout: .milliseconds(100))
        #expect(outcome.isError && outcome.text.contains("did not finish within 0.1 seconds"))
        #expect(outcome.text.contains("account_id or chat_id") && !outcome.text.contains("from_date"))
        connection.release()
    }

    @Test("A refusal of the permission while reading is reported as the permission, not as a failed read")
    func permissionRefusedWhileReading() async throws {
        let connection = FakeMessagesConnection()
        connection.fail(
            Scripted.read(MessagesTerms.identifier, of: Scripted.every(MessagesTerms.account)),
            EventFailure(number: EventFailure.permissionRefused, message: nil))
        connection.setAvailability(.automationDenied)
        let outcome = await callTool(eventScripting(connection), ToolCatalog.accountsName)
        #expect(outcome.isError && outcome.text.contains("Automation permission for Messages is denied"))
    }

    @Test("An event that was lost without a permission change is reported with its number")
    func lostEvent() async throws {
        let connection = FakeMessagesConnection()
        connection.fail(
            Scripted.read(MessagesTerms.identifier, of: Scripted.every(MessagesTerms.account)),
            EventFailure(number: EventFailure.connectionInvalid, message: nil))
        let outcome = await callTool(eventScripting(connection), ToolCatalog.accountsName)
        #expect(outcome.isError && outcome.text.contains("error -609"))
    }
}

@Suite("Sending through an Apple event")
struct EventSendTests {

    private func recipients(_ connection: FakeMessagesConnection, _ kind: Code, ids: [String]) {
        if kind == MessagesTerms.participant {
            Scripted.prepareParticipantRecipient(connection, ids: ids)
        } else {
            Scripted.prepareLookup(connection, kind: kind, ids: ids)
        }
    }

    @Test("A text goes in one send event to the participant that was looked up and read back")
    func sendsOnce() async throws {
        let connection = FakeMessagesConnection()
        recipients(connection, MessagesTerms.participant, ids: ["P1", "P2"])
        connection.answer("ichtsend \"hello\"", .missing)
        let receipt = try await eventScripting(connection).send(.text("hello"), to: .participant("P2"), expectedName: "Name P2")
        #expect(receipt.target == .participant("P2") && receipt.content == .text("hello"))
        let sends = connection.sentCommands()
        #expect(sends.count == 1)
        #expect(sends[0].directObject == .text("hello"))
        #expect(sends[0].parameter(MessagesTerms.Commands.send.parameter("to")) == .specifier(Scripted.recipient("P2")))
        #expect(connection.events.last?.eventID == "send")
    }

    @Test("A file goes as a file, to a chat")
    func sendsAFile() async throws {
        let connection = FakeMessagesConnection()
        recipients(connection, MessagesTerms.chat, ids: ["C1"])
        connection.answer("ichtsend file /Users/user/report.pdf", .missing)
        _ = try await eventScripting(connection).send(.file(path: "/Users/user/report.pdf"), to: .chat("C1"), expectedName: "Chat C1")
        let sends = connection.sentCommands()
        #expect(sends.count == 1 && sends[0].directObject == .file("/Users/user/report.pdf"))
        #expect(sends[0].parameter(MessagesTerms.Commands.send.parameter("to")) == .specifier(Scripted.chat("C1")))
    }

    @Test("An id held by two participants is refused before anything is sent")
    func ambiguousRecipient() async throws {
        let connection = FakeMessagesConnection()
        recipients(connection, MessagesTerms.participant, ids: ["P1", "P1"])
        let ambiguous = ToolError.ambiguousIdentifier(kind: "participant", id: "P1", matches: 2)
        await #expect(throws: ToolError.nothingSent(reason: ambiguous.message)) {
            try await eventScripting(connection).send(.text("hello"), to: .participant("P1"), expectedName: "Name P1")
        }
        #expect(connection.sentCommands().isEmpty)
    }

    @Test("An id Messages does not list is refused before anything is sent")
    func unresolvedRecipient() async throws {
        let connection = FakeMessagesConnection()
        recipients(connection, MessagesTerms.chat, ids: ["C1"])
        await #expect(throws: ToolError.sendTargetNotFound(kind: "chat", id: "C9")) {
            try await eventScripting(connection).send(.text("hello"), to: .chat("C9"), expectedName: "Chat C9")
        }
        #expect(connection.sentCommands().isEmpty)
    }

    @Test("A participant is reached by its handle inside its account, both taken from the one reading of the list")
    func participantByHandle() async throws {
        let connection = FakeMessagesConnection()
        let every = Scripted.every(MessagesTerms.participant)
        Scripted.answer(connection, MessagesTerms.identifier, of: every, Scripted.text("P1", "P2"))
        Scripted.answer(connection, MessagesTerms.handle, of: every, Scripted.text("+12125550101", "+12125550102"))
        Scripted.answer(
            connection, MessagesTerms.participantAccount, of: every,
            [.specifier(Scripted.account("A1")), .specifier(Scripted.account("A2"))])
        let target = Specifier.element(MessagesTerms.participant, .name("+12125550102"), Scripted.account("A2"))
        connection.answer(Scripted.read(MessagesTerms.identifier, of: target), .text("P2"))
        connection.answer(Scripted.read(MessagesTerms.name, of: target), .text("Name P2"))
        connection.answer("ichtsend \"hello\"", .missing)
        _ = try await eventScripting(connection).send(.text("hello"), to: .participant("P2"), expectedName: "Name P2")
        let sends = connection.sentCommands()
        #expect(sends.count == 1)
        #expect(sends[0].parameter(MessagesTerms.Commands.send.parameter("to")) == .specifier(target))
        #expect(connection.events.count == 6)
    }

    @Test("A participant whose handle in its account reads back as another id is refused, and nothing is sent")
    func participantReadBackDiffers() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareParticipantRecipient(connection, ids: ["P1", "P2"], readBack: ["P2": "P3"])
        do {
            _ = try await eventScripting(connection).send(.text("hello"), to: .participant("P2"), expectedName: "Name P2")
            Issue.record("a recipient that was never verified was sent to")
        } catch let error as ToolError {
            #expect(error.message.contains("by its handle in its account") && error.message.contains("another one"))
        }
        #expect(connection.sentCommands().isEmpty)
    }

    @Test("A participant that cannot be read back is refused with the error number, and nothing is sent")
    func participantUnreachable() async throws {
        let connection = FakeMessagesConnection()
        Scripted.prepareParticipantRecipient(connection, ids: ["P1"])
        connection.fail(
            Scripted.read(MessagesTerms.identifier, of: Scripted.recipient("P1")),
            EventFailure(number: -1728, message: nil))
        let outcome = await callTool(
            eventScripting(connection), ToolCatalog.sendName,
            ["participant_id": "P1", "text": "hello", "expected_name": "Name P1", "confirm": true])
        #expect(outcome.isError && outcome.text.contains("Nothing was sent") && outcome.text.contains("-1728"))
        #expect(connection.sentCommands().isEmpty)
    }

    @Test("A participant without a handle or an account is refused rather than reached another way")
    func participantWithoutHandle() async throws {
        let connection = FakeMessagesConnection()
        let every = Scripted.every(MessagesTerms.participant)
        Scripted.answer(connection, MessagesTerms.identifier, of: every, Scripted.text("P1"))
        Scripted.answer(connection, MessagesTerms.handle, of: every, [.missing])
        Scripted.answer(connection, MessagesTerms.participantAccount, of: every, [.specifier(Scripted.account("A1"))])
        await #expect(throws: ToolError.self) {
            try await eventScripting(connection).send(.text("hello"), to: .participant("P1"), expectedName: "Name P1")
        }
        #expect(connection.sentCommands().isEmpty)
    }

    @Test("A chat is reached by get by index, which was measured to work")
    func chatShape() async throws {
        let connection = FakeMessagesConnection()
        recipients(connection, MessagesTerms.chat, ids: ["C1"])
        connection.answer("ichtsend \"hello\"", .missing)
        _ = try await eventScripting(connection).send(.text("hello"), to: .chat("C1"), expectedName: "Chat C1")
        #expect(connection.events.count == 5)
    }

    @Test("A recipient that cannot be read says nothing was sent, with the property and the number")
    func lookupFails() async throws {
        let connection = FakeMessagesConnection()
        connection.fail(
            Scripted.read(MessagesTerms.identifier, of: Scripted.every(MessagesTerms.participant)),
            EventFailure(number: -1708, message: nil))
        let outcome = await callTool(
            eventScripting(connection), ToolCatalog.sendName,
            ["participant_id": "P1", "text": "hello", "expected_name": "Name P1", "confirm": true])
        #expect(outcome.isError && outcome.text.contains("Nothing was sent") && outcome.text.contains("-1708"))
        #expect(connection.sentCommands().isEmpty)
    }

    @Test("A send that times out says the message may have gone out and is never repeated")
    func sendTimesOut() async throws {
        let connection = FakeMessagesConnection()
        recipients(connection, MessagesTerms.participant, ids: ["P1"])
        connection.fail("ichtsend \"hello\"", EventFailure(number: EventFailure.timedOut, message: nil))
        let outcome = await callTool(
            eventScripting(connection), ToolCatalog.sendName,
            ["participant_id": "P1", "text": "hello", "expected_name": "Name P1", "confirm": true])
        #expect(outcome.isError && outcome.text.contains("THE MESSAGE MAY OR MAY NOT HAVE BEEN SENT"))
        #expect(!outcome.text.contains("was not sent"))
        #expect(connection.sentCommands().count == 1)
    }

    @Test("An error reply to the send says the message may have gone out, never that it was not sent")
    func sendRepliesWithAnError() async throws {
        for number in [-1708, -10000, -609, -600, -1728] {
            let connection = FakeMessagesConnection()
            recipients(connection, MessagesTerms.chat, ids: ["C1"])
            connection.fail("ichtsend \"hello\"", EventFailure(number: number, message: "invented failure"))
            let outcome = await callTool(
                eventScripting(connection), ToolCatalog.sendName, ["chat_id": "C1", "text": "hello", "expected_name": "Chat C1", "confirm": true])
            #expect(outcome.isError, "error \(number)")
            #expect(outcome.text.contains("MAY OR MAY NOT HAVE BEEN SENT") && outcome.text.contains("\(number)"))
            #expect(!outcome.text.contains("was not sent") && !outcome.text.contains("Nothing was sent"))
            #expect(connection.sentCommands().count == 1, "error \(number)")
        }
    }

    @Test("A refusal of the permission means the event never reached Messages, and is reported as that")
    func sendRefusedByPermission() async throws {
        let connection = FakeMessagesConnection()
        recipients(connection, MessagesTerms.chat, ids: ["C1"])
        connection.fail("ichtsend \"hello\"", EventFailure(number: EventFailure.permissionRefused, message: nil))
        await #expect(throws: ToolError.notAvailable(.automationDenied)) {
            try await eventScripting(connection).send(.text("hello"), to: .chat("C1"), expectedName: "Chat C1")
        }
    }

    @Test("A send abandoned before its event is given is never given afterwards")
    func cancelledBeforeTheEvent() async throws {
        let connection = FakeMessagesConnection()
        recipients(connection, MessagesTerms.participant, ids: ["P1"])
        connection.answer("ichtsend \"hello\"", .missing)
        connection.hold()
        let store = eventScripting(connection)
        let task = Task { try await store.send(.text("hello"), to: .participant("P1"), expectedName: "Name P1") }
        await connection.untilHeld()
        task.cancel()
        connection.release()
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(connection.sentCommands().isEmpty)
    }

    @Test("A tool call that hits its deadline during the lookup does not send afterwards")
    func deadlineDuringLookup() async throws {
        let connection = FakeMessagesConnection()
        recipients(connection, MessagesTerms.participant, ids: ["P1"])
        connection.answer("ichtsend \"hello\"", .missing)
        connection.hold()
        let outcome = await callTool(
            eventScripting(connection), ToolCatalog.sendName,
            ["participant_id": "P1", "text": "hello", "expected_name": "Name P1", "confirm": true], timeout: .milliseconds(150))
        #expect(outcome.isError && outcome.text.contains("MAY OR MAY NOT HAVE BEEN SENT"))
        #expect(connection.sentCommands().isEmpty)
        await connection.untilHeld()
        connection.release()
        await connection.untilIdle()
        #expect(connection.sentCommands().isEmpty)
    }

    @Test("A name that differs from the present one gives no send event, and the refusal carries both")
    func mismatchGivesNoEvent() async throws {
        let connection = FakeMessagesConnection()
        recipients(connection, MessagesTerms.participant, ids: ["P1"])
        connection.answer("ichtsend \"hello\"", .missing)
        await #expect(throws: ToolError.nameMismatch(kind: "participant", expected: "Somebody Else", present: "Name P1")) {
            try await eventScripting(connection).send(.text("hello"), to: .participant("P1"), expectedName: "Somebody Else")
        }
        #expect(connection.sentCommands().isEmpty)
        let outcome = await callTool(
            eventScripting(connection), ToolCatalog.sendName,
            ["participant_id": "P1", "text": "hello", "expected_name": "somebody else", "confirm": true])
        #expect(outcome.isError && outcome.text.contains("'Name P1'") && outcome.text.contains("'somebody else'"))
        #expect(connection.sentCommands().isEmpty)
    }

    @Test("A participant Messages holds no name for is named by its handle, and the receipt says whom it went to")
    func participantWithoutNameIsNamedByItsHandle() async throws {
        let connection = FakeMessagesConnection()
        recipients(connection, MessagesTerms.participant, ids: ["P1"])
        connection.answer(Scripted.read(MessagesTerms.name, of: Scripted.recipient("P1")), .text("  "))
        connection.answer("ichtsend \"hello\"", .missing)
        let receipt = try await eventScripting(connection).send(
            .text("hello"), to: .participant("P1"), expectedName: "+1212555P1")
        #expect(receipt.recipientName == "+1212555P1")
        #expect(connection.sentCommands().count == 1)
    }

    @Test("A chat Messages holds no name for is named by its participants, each by its name or else its handle")
    func chatWithoutNameIsNamedByItsParticipants() async throws {
        let connection = FakeMessagesConnection()
        recipients(connection, MessagesTerms.chat, ids: ["C1"])
        connection.answer(Scripted.read(MessagesTerms.name, of: Scripted.chat("C1")), .missing)
        let members = Scripted.chat("C1").every(MessagesTerms.participant)
        Scripted.answer(connection, MessagesTerms.handle, of: members, Scripted.text("+12125550101", "+12125550102"))
        Scripted.answer(connection, MessagesTerms.name, of: members, Scripted.text("Alex Example", nil))
        connection.answer("ichtsend \"hello\"", .missing)
        let receipt = try await eventScripting(connection).send(
            .text("hello"), to: .chat("C1"), expectedName: "alex example, +12125550102")
        #expect(receipt.recipientName == "Alex Example, +12125550102")
        #expect(connection.sentCommands().count == 1)
    }

    @Test("A send without confirm=true gives no event at all")
    func needsConfirmation() async throws {
        let connection = FakeMessagesConnection()
        let outcome = await callTool(
            eventScripting(connection), ToolCatalog.sendName, ["participant_id": "P1", "text": "hello", "expected_name": "Name P1"])
        #expect(outcome.isError && connection.events.isEmpty)
    }
}
