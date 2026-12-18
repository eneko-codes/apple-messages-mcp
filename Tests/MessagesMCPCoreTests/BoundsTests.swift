import Foundation
import Testing

@testable import MessagesMCPCore

@Suite("Bounds")
struct BoundsTests {

    private typealias Outcome = (text: String, isError: Bool)

    private static func call(
        _ name: String, _ arguments: [String: Value] = [:], store: FakeMessageStore = FakeMessageStore(),
        scripting: FakeMessagesScripting = FakeMessagesScripting(),
        timeout: Duration = MessageTools.defaultTimeout
    ) async -> Outcome {
        let tools = MessageTools(
            store: store, scripting: scripting, calendar: Fixtures.calendar, timeout: timeout)
        let result = await tools.handle(.init(name: name, arguments: arguments))
        return (result.text, result.isError)
    }

    private static func padded(_ index: Int) -> String {
        String(format: "%04d", index)
    }

    private static func filled(_ text: String, to width: Int) -> String {
        text + String(repeating: "x", count: width - text.count)
    }

    private static let longAddress =
        filled("someone.invented@", to: Configuration.senderColumnWidth - 12) + ".example.com"

    private static func wideMessage(_ index: Int, text: String? = nil) -> MessageRecord {
        MessageRecord(
            id: Int64(1_000_000 + index),
            date: Fixtures.now.addingTimeInterval(TimeInterval(-60 * index)),
            dateEdited: Fixtures.now, isFromMe: false,
            handle: longAddress,
            text: text ?? filled("message \(padded(index)) ", to: Configuration.textWidth),
            hasAttachments: true, chatID: 1,
            chatLabel: filled("Invented thread ", to: Configuration.labelColumnWidth))
    }

    private struct Listing: Sendable, CustomTestStringConvertible {
        var tool: String
        var things: String
        var limits: ClosedRange<Int>
        var defaultLimit: Int
        var arguments: [String: Value] = [:]
        var countsEveryRow = true
        var store: @Sendable (Int) -> FakeMessageStore
        var row: @Sendable (Int) -> String

        var testDescription: String { tool }

        func call(_ count: Int, _ extra: [String: Value] = [:]) async -> Outcome {
            await BoundsTests.call(tool, arguments.merging(extra) { _, new in new }, store: store(count))
        }

        func rows(in text: String, of count: Int) -> [Int] {
            (0..<count).filter { text.contains(row($0)) }
        }

        func position(_ first: Int, _ last: Int, of total: Int) -> String {
            guard last < total else { return "Showing \(first)–\(last) of \(total) \(things). That is all." }
            return countsEveryRow
                ? "Showing \(first)–\(last) of \(total) \(things). Pass offset=\(last) for the next page."
                : "Showing \(first)–\(last) \(things); more exist. Pass offset=\(last) for the next page."
        }
    }

    private static let conversations = Listing(
        tool: ToolCatalog.conversationsName, things: "conversations",
        limits: Configuration.conversationLimitRange,
        defaultLimit: Configuration.defaultConversationLimit,
        store: { count in
            let store = FakeMessageStore()
            store.conversationsValue = (0..<count).map {
                Conversation(
                    id: Int64(1_000_000 + $0), chatIdentifier: "chat\($0)",
                    displayName: filled("Invented group \(padded($0)) ", to: Configuration.labelColumnWidth),
                    serviceName: "iMessage", isGroup: true,
                    participants: ["+12125550101", "+12125550102", "+12125550103", "someone@example.com"],
                    lastMessageDate: Fixtures.now,
                    messageCount: 123_456, unreadCount: 1_234)
            }
            return store
        },
        row: { "Invented group \(padded($0)) " })

    private static func threadStore(_ count: Int) -> FakeMessageStore {
        let store = FakeMessageStore()
        store.conversationsValue = [Fixtures.conversation(id: 1, name: "Invented thread", identifier: "+12125550101")]
        store.messagesValue = (0..<count).map { wideMessage($0) }
        return store
    }

    private static let thread = Listing(
        tool: ToolCatalog.conversationName, things: "messages", limits: Configuration.messageLimitRange,
        defaultLimit: Configuration.defaultMessageLimit, arguments: ["conversation_id": 1],
        store: threadStore, row: { "message \(padded($0)) " })

    private static let search = Listing(
        tool: ToolCatalog.searchName, things: "messages", limits: Configuration.messageLimitRange,
        defaultLimit: Configuration.defaultMessageLimit, arguments: ["text_contains": "message"],
        countsEveryRow: false, store: threadStore, row: { "message \(padded($0)) " })

    private static let attachments = Listing(
        tool: ToolCatalog.attachmentsName, things: "attachments",
        limits: Configuration.attachmentLimitRange,
        defaultLimit: Configuration.defaultAttachmentLimit, arguments: ["message_ids": [7]],
        store: { count in
            let store = FakeMessageStore()
            store.attachmentsValue = (0..<count).reversed().map {
                AttachmentRecord(
                    messageID: 7, id: Int64(1_000_000 + $0),
                    path: "/Users/user/Library/Messages/Attachments/a1/01/11111111-2222-3333-4444-555555555555/invented-\(padded($0)).heic",
                    transferName: "invented-\(padded($0)).heic", uti: "public.heic", mimeType: "image/heic",
                    totalBytes: 12_345_678, isOutgoing: false, createdDate: Fixtures.now, existsOnDisk: false)
            }
            return store
        },
        row: { "invented-\(padded($0)).heic" })

    private static let listings = [conversations, thread, search, attachments]

    @Test("A call with no optional argument returns one default page, announced before the data", arguments: listings)
    private func defaultPage(_ listing: Listing) async {
        let total = listing.defaultLimit + 5
        let result = await listing.call(total)
        #expect(!result.isError)
        #expect(result.text.hasPrefix(listing.position(1, listing.defaultLimit, of: total) + "\n\n"))
        #expect(listing.rows(in: result.text, of: total) == Array(0..<listing.defaultLimit))
        #expect(result.text.utf16.count <= ToolStandard.usualPage)
    }

    @Test("A result that holds every row from the start carries no notice", arguments: listings)
    private func wholeListingHasNoNotice(_ listing: Listing) async {
        let result = await listing.call(listing.defaultLimit)
        #expect(listing.rows(in: result.text, of: listing.defaultLimit).count == listing.defaultLimit)
        #expect(!result.text.contains("Showing"))
        #expect(!result.text.contains("is outside"))
        #expect(!result.text.contains("clipped"))
    }

    @Test("limit at its maximum is used as asked, and a full page of the widest rows fits a result", arguments: listings)
    private func limitAtItsMaximum(_ listing: Listing) async {
        let maximum = listing.limits.upperBound
        let total = maximum + 10
        let result = await listing.call(total, ["limit": .int(maximum)])
        #expect(!result.text.contains("is outside"))
        #expect(result.text.hasPrefix(listing.position(1, maximum, of: total) + "\n\n"))
        #expect(listing.rows(in: result.text, of: total) == Array(0..<maximum))
        #expect(result.text.utf16.count <= ToolStandard.longestResult)
    }

    @Test("limit one past either end is moved to the nearest value, and the result says which", arguments: listings)
    private func limitPastItsRange(_ listing: Listing) async {
        let maximum = listing.limits.upperBound
        let total = maximum + 10

        let over = await listing.call(total, ["limit": .int(maximum + 1)])
        #expect(
            over.text.hasPrefix(
                "limit=\(maximum + 1) is outside 1–\(maximum); \(maximum) was used.\n"
                    + listing.position(1, maximum, of: total) + "\n\n"))
        #expect(listing.rows(in: over.text, of: total) == Array(0..<maximum))

        let under = await listing.call(total, ["limit": .int(0)])
        #expect(
            under.text.hasPrefix(
                "limit=0 is outside 1–\(maximum); 1 was used.\n" + listing.position(1, 1, of: total) + "\n\n"))
        #expect(listing.rows(in: under.text, of: total) == [0])
    }

    @Test("Each page starts where the last one ended, and the last says that is all", arguments: listings)
    private func pagesChain(_ listing: Listing) async {
        let first = await listing.call(7, ["limit": .int(3)])
        #expect(first.text.hasPrefix(listing.position(1, 3, of: 7) + "\n\n"))
        #expect(listing.rows(in: first.text, of: 7) == [0, 1, 2])

        let second = await listing.call(7, ["limit": .int(3), "offset": .int(3)])
        #expect(second.text.hasPrefix(listing.position(4, 6, of: 7) + "\n\n"))
        #expect(listing.rows(in: second.text, of: 7) == [3, 4, 5])

        let last = await listing.call(7, ["limit": .int(3), "offset": .int(6)])
        #expect(last.text.hasPrefix("Showing 7–7 of 7 \(listing.things). That is all.\n\n"))
        #expect(listing.rows(in: last.text, of: 7) == [6])
    }

    @Test("An offset past the end returns no row and says so; a negative one is moved to zero", arguments: listings)
    private func offsetEdges(_ listing: Listing) async {
        let past = await listing.call(7, ["offset": .int(7)])
        #expect(!past.isError)
        #expect(past.text.hasPrefix("Showing 0 of 7 \(listing.things): offset=7 is past the end. That is all.\n\n"))
        #expect(listing.rows(in: past.text, of: 7).isEmpty)
        #expect(past.text.contains("(nothing at this offset)"))

        let lastRow = await listing.call(7, ["offset": .int(6)])
        #expect(listing.rows(in: lastRow.text, of: 7) == [6])

        let negative = await listing.call(7, ["offset": .int(-1)])
        let range = Configuration.offsetRange
        #expect(negative.text.hasPrefix("offset=-1 is outside \(range.lowerBound)–\(range.upperBound); 0 was used.\n\n"))
        #expect(listing.rows(in: negative.text, of: 7) == Array(0..<7))
    }

    @Test("A listing with nothing in it says that nothing matched, not that the offset skipped it")
    func emptyListings() async {
        for listing in [Self.conversations, Self.search, Self.attachments] {
            let none = await listing.call(0)
            #expect(!none.isError, "\(listing.tool)")
            #expect(!none.text.contains("(nothing at this offset)"), "\(listing.tool)")
            #expect(!none.text.contains("Showing"), "\(listing.tool)")
        }
        #expect(await Self.conversations.call(0).text.contains("Messages holds no conversations."))
        #expect(await Self.search.call(0).text.contains("No messages matched."))
        #expect(await Self.attachments.call(0).text.contains("That message has no attachment."))
    }

    @Test("A listing states its order")
    func orderIsStated() async {
        #expect(await Self.conversations.call(1).text.contains("ordered by latest message (newest first), then highest id."))
        #expect(await Self.thread.call(1).text.contains("ordered newest first, then highest id."))
        #expect(await Self.search.call(1).text.contains("Ordered newest first, then highest id."))
        #expect(await Self.attachments.call(1).text.contains("ordered by message id, then attachment id."))
    }

    private static let wide = String(repeating: "w", count: 1_000)

    private static func heavyThread(_ count: Int) -> FakeMessageStore {
        let store = threadStore(0)
        store.messagesValue = (0..<count).map {
            wideMessage($0, text: "row-\(padded($0)) " + String(repeating: "👩‍👩‍👧", count: Configuration.textWidth - 9))
        }
        return store
    }

    private static let wideListings: [Listing] = {
        var conversations = Self.conversations
        conversations.store = { count in
            let store = FakeMessageStore()
            store.conversationsValue = (0..<count).map {
                Fixtures.conversation(id: Int64($0 + 1), name: "row-\(padded($0)) \(wide)", identifier: "chat\($0)")
            }
            return store
        }
        var thread = Self.thread
        thread.store = heavyThread
        var search = Self.search
        search.store = heavyThread
        search.arguments = ["text_contains": "row-"]
        var attachments = Self.attachments
        attachments.store = { count in
            let store = FakeMessageStore()
            store.attachmentsValue = (0..<count).map {
                AttachmentRecord(
                    messageID: 7, id: Int64($0 + 1), path: "/invented/\(wide)/file",
                    transferName: "row-\(padded($0)) .heic", uti: nil, mimeType: nil, totalBytes: 1,
                    isOutgoing: false, createdDate: nil, existsOnDisk: true)
            }
            return store
        }
        return [conversations, thread, search, attachments]
    }()

    @Test("A page of rows too wide to fit holds fewer of them and says where to resume", arguments: wideListings)
    private func widePageShrinks(_ listing: Listing) async throws {
        let maximum = listing.limits.upperBound
        let total = 2 * maximum
        var offset = 0
        var seen: [Int] = []
        while offset < total {
            let result = await listing.call(total, ["limit": .int(maximum), "offset": .int(offset)])
            #expect(result.text.utf16.count <= ToolStandard.longestResult)
            let shown = (0..<total).filter { result.text.contains("row-\(Self.padded($0)) ") }
            let last = try #require(shown.last)
            #expect(shown.first == offset)
            #expect(shown.count < maximum)
            let next = last + 1 < total ? "Pass offset=\(last + 1) for the next page." : "That is all."
            #expect(result.text.hasPrefix("Showing \(offset + 1)–\(last + 1) "))
            #expect(result.text.components(separatedBy: "\n")[0].hasSuffix(next))
            seen += shown
            offset = last + 1
        }
        #expect(seen == Array(0..<total))
    }

    @Test("A name, a participant list or an address longer than its column is shown whole")
    func namesAndAddressesAreNeverCut() async {
        let name = Self.filled("A very long invented group name ", to: 3 * Configuration.labelColumnWidth)
        let address = Self.filled("someone.with.a.long.address@", to: 3 * Configuration.senderColumnWidth) + ".example.com"
        let people = (1...12).map { "+121255501\(Self.padded($0).suffix(2))" }

        let store = FakeMessageStore()
        store.conversationsValue = [
            Fixtures.conversation(id: 1, name: name, identifier: "chat1", isGroup: true, participants: people),
            Fixtures.conversation(id: 2, name: nil, identifier: "chat2", isGroup: true, participants: people),
        ]
        var message = Fixtures.message(id: 10, chatID: 1, text: "hello", handle: address)
        message = message.labelled(name)
        store.messagesValue = [message]

        let list = await Self.call(ToolCatalog.conversationsName, store: store)
        #expect(list.text.contains(name + "  group"))
        #expect(list.text.contains("id=1  with " + people.joined(separator: ", ")))
        #expect(list.text.contains(people.joined(separator: ", ") + "  group"))
        #expect(!list.text.contains("clipped") && !list.text.contains("…"))

        let thread = await Self.call(ToolCatalog.conversationName, ["conversation_id": 1], store: store)
        #expect(thread.text.hasPrefix(name + " · id=1 · 1 message"))
        #expect(thread.text.contains(address + "  hello"))

        let search = await Self.call(ToolCatalog.searchName, ["text_contains": "hello"], store: store)
        #expect(search.text.contains(address + "  [" + name + " · conversation 1]  hello"))
        #expect(!search.text.contains("clipped") && !search.text.contains("…"))
    }

    @Test("A text one character too long is clipped, and the result says so before the rows", arguments: [thread, search])
    private func longTextIsClipped(_ listing: Listing) async {
        let width = Configuration.textWidth
        let notice = "Text is clipped to \(width) characters in each row. Read one in full with messages_get_message."
        #expect(Format.clippedNotice == notice)

        let long = Self.filled("message long ", to: width + 1)
        let clipped = Self.threadStore(0)
        clipped.messagesValue = [Self.wideMessage(0, text: long)]
        let result = await Self.call(listing.tool, listing.arguments, store: clipped)
        #expect(result.text.hasPrefix(notice + "\n\n"))
        #expect(result.text.contains(String(long.prefix(width - 1)) + "…"))
        #expect(!result.text.contains(String(long.prefix(width))))

        let fits = Self.threadStore(0)
        fits.messagesValue = [Self.wideMessage(0, text: String(long.prefix(width)))]
        let whole = await Self.call(listing.tool, listing.arguments, store: fits)
        #expect(!whole.text.contains("clipped"))
        #expect(whole.text.contains(String(long.prefix(width))))
    }

    @Test("A text of several lines becomes one line, and its length is counted on that line")
    func linesAreJoined() async {
        let store = Self.threadStore(0)
        store.messagesValue = [Self.wideMessage(0, text: "first line\n\n  second line  \nthird")]
        let result = await Self.call(ToolCatalog.conversationName, ["conversation_id": 1], store: store)
        #expect(result.text.contains("first line ⏎ second line ⏎ third"))
        #expect(!result.text.contains("clipped"))
    }

    @Test("The position of a page comes before the sentence about clipped text")
    func noticesKeepTheirOrder() async {
        let store = Self.threadStore(0)
        store.messagesValue = (0..<3).map {
            Self.wideMessage($0, text: Self.filled("message \(Self.padded($0)) ", to: Configuration.textWidth + 40))
        }
        let result = await Self.call(
            ToolCatalog.conversationName, ["conversation_id": 1, "limit": 2, "offset": -4], store: store)
        let range = Configuration.offsetRange
        #expect(
            result.text.hasPrefix(
                """
                offset=-4 is outside \(range.lowerBound)–\(range.upperBound); 0 was used.
                Showing 1–2 of 3 messages. Pass offset=2 for the next page.
                \(Format.clippedNotice)

                Invented thread
                """))
    }

    private static func scanStore(ceiling: Int) -> FakeMessageStore {
        let store = threadStore(0)
        store.messagesValue = (0..<10).map {
            wideMessage($0, text: [1, 3, 8].contains($0) ? "bread \(padded($0))" : "other \(padded($0))")
        }
        store.scanCeiling = ceiling
        return store
    }

    @Test("A scan that stops at its ceiling says so first, with the to_date that goes on from there")
    func scanCeilingIsAnnounced() async {
        let result = await Self.call(ToolCatalog.searchName, ["text_contains": "bread"], store: Self.scanStore(ceiling: 5))
        #expect(!result.isError)
        #expect(
            result.text.hasPrefix(
                """
                The scan stopped after 5 messages; more may exist. Narrow by to_date=2026-08-09T11:56:00 \
                with offset=0 to go on from the oldest message scanned, or by participant_address or conversation_id.

                Messages: 2 shown
                """))
        #expect(result.text.contains("Scanned 5 messages back to 2026-08-09T11:56:00."))
        #expect(result.text.contains("bread 0001") && result.text.contains("bread 0003"))
        #expect(!result.text.contains("bread 0008"))
    }

    @Test("The to_date a stopped scan names reaches the messages it never looked at")
    func scanGoesOnFromTheOldestMessageRead() async {
        let result = await Self.call(
            ToolCatalog.searchName, ["text_contains": "bread", "to_date": "2026-08-09T11:56:00"],
            store: Self.scanStore(ceiling: 5))
        #expect(result.text.contains("bread 0008"))
        #expect(!result.text.contains("bread 0003"))
        #expect(result.text.contains("Scanned 5 messages back to 2026-08-09T11:52:00."))
    }

    @Test("After the ceiling, a later page counts only what the scan reached, and says so")
    func pagesOfAStoppedScan() async {
        let second = await Self.call(
            ToolCatalog.searchName, ["text_contains": "bread", "limit": 1, "offset": 1], store: Self.scanStore(ceiling: 5))
        let lines = second.text.components(separatedBy: "\n")
        #expect(lines[0].hasPrefix("The scan stopped after 5 messages; more may exist. Narrow by to_date="))
        #expect(lines[1] == "Showing 2–2 of the 2 messages found before the scan stopped.")
        #expect(second.text.contains("bread 0003") && !second.text.contains("bread 0001"))

        let first = await Self.call(
            ToolCatalog.searchName, ["text_contains": "bread", "limit": 1], store: Self.scanStore(ceiling: 5))
        #expect(first.text.hasPrefix("Showing 1–1 messages; more exist. Pass offset=1 for the next page.\n\n"))
    }

    @Test("A scan that reaches the end of the archive carries no notice")
    func wholeScanHasNoNotice() async {
        let result = await Self.call(ToolCatalog.searchName, ["text_contains": "bread"], store: Self.scanStore(ceiling: 50))
        #expect(result.text.hasPrefix("Messages: 3 shown"))
        #expect(!result.text.contains("scan stopped"))
    }

    private func filter(_ arguments: [String: Value]) async -> (filter: MessageFilter?, outcome: Outcome) {
        let store = Self.threadStore(1)
        let outcome = await Self.call(ToolCatalog.searchName, arguments, store: store)
        return (store.lastFilter, outcome)
    }

    @Test("to_date is inclusive: it covers the whole day, minute or second it names")
    func toDateIsInclusive() async {
        let cases: [(String, Date)] = [
            ("2026-08-09", Fixtures.date(2026, 8, 10)),
            ("2026-08-09T09:00", Fixtures.date(2026, 8, 9, 9, 1)),
            ("2026-08-09T09:00:07", Fixtures.date(2026, 8, 9, 9, 0).addingTimeInterval(8)),
            ("2026-08-09T09:00:07-04:00", Fixtures.date(2026, 8, 9, 9, 0).addingTimeInterval(8)),
        ]
        for (written, end) in cases {
            let (filter, outcome) = await filter(["to_date": .string(written)])
            #expect(!outcome.isError, "\(written)")
            #expect(filter?.to == end, "\(written)")
            #expect(filter?.from == nil, "\(written)")
        }
    }

    @Test("from_date is inclusive and, alone, runs to the newest message")
    func fromDateAlone() async {
        let (filter, outcome) = await filter(["from_date": "2026-08-09T09:00"])
        #expect(!outcome.isError)
        #expect(filter?.from == Fixtures.date(2026, 8, 9, 9, 0))
        #expect(filter?.to == nil)
        #expect(outcome.text.contains("from 2026-08-09T09:00:00"))
    }

    @Test("A message on the last second of to_date is found, and one a second later is not")
    func toDateEdge() async {
        let store = Self.threadStore(0)
        let edge = Fixtures.date(2026, 8, 9, 9, 0)
        store.messagesValue = [
            Fixtures.message(id: 1, chatID: 1, text: "after the range", at: edge.addingTimeInterval(60)),
            Fixtures.message(id: 2, chatID: 1, text: "last moment of the range", at: edge.addingTimeInterval(59.5)),
            Fixtures.message(id: 3, chatID: 1, text: "first moment of the range", at: edge),
            Fixtures.message(id: 4, chatID: 1, text: "before the range", at: edge.addingTimeInterval(-0.5)),
        ]
        let result = await Self.call(
            ToolCatalog.searchName, ["from_date": "2026-08-09T09:00", "to_date": "2026-08-09T09:00"], store: store)
        #expect(result.text.contains("last moment of the range"))
        #expect(result.text.contains("first moment of the range"))
        #expect(!result.text.contains("after the range"))
        #expect(!result.text.contains("before the range"))
    }

    @Test("A date that does not exist is refused with the forms accepted")
    func impossibleDatesAreRefused() async {
        for written in ["2026-02-30", "2026-13-01", "2026-03-08T02:30", "2026-08-09T25:00", "09/08/2026", "yesterday"] {
            let (_, outcome) = await filter(["from_date": .string(written)])
            #expect(outcome.isError, "\(written)")
            #expect(outcome.text.contains("Argument 'from_date' is not a date this server accepts"), "\(written)")
            #expect(outcome.text.contains("2026-08-12T09:00:00+02:00   explicit offset"), "\(written)")
        }
        let (_, valid) = await filter(["from_date": "2028-02-29"])
        #expect(!valid.isError)
    }

    @Test("A range that ends before it starts is refused with the forms accepted; one moment wide is not")
    func rangesAreChecked() async {
        let (_, inverted) = await filter(["from_date": "2026-08-09T10:00", "to_date": "2026-08-09T09:00"])
        #expect(inverted.isError)
        #expect(inverted.text.contains("'to_date' ends before 'from_date' begins"))
        #expect(inverted.text.contains("2026-08-12T09:00            local time"))

        for range: [String: Value] in [
            ["from_date": "2026-08-09", "to_date": "2026-08-09"],
            ["from_date": "2026-08-09T09:00:30", "to_date": "2026-08-09T09:00"],
        ] {
            let (_, outcome) = await filter(range)
            #expect(!outcome.isError, "\(range)")
        }
    }

    @Test("A wrong type is refused with the form expected")
    func wrongTypesAreRefused() async {
        let cases: [(tool: String, arguments: [String: Value], expected: String)] = [
            (ToolCatalog.conversationsName, ["limit": "ten"], "Argument 'limit' is not valid: a whole number was expected"),
            (ToolCatalog.conversationsName, ["limit": 2.5], "Argument 'limit' is not valid: a whole number was expected"),
            (ToolCatalog.conversationsName, ["offset": true], "Argument 'offset' is not valid: a whole number was expected"),
            (ToolCatalog.conversationsName, ["name_or_address_contains": 5], "Argument 'name_or_address_contains' is not valid: text was expected"),
            (ToolCatalog.searchName, ["participant_address": ["+12125550101"]], "Argument 'participant_address' is not valid: text was expected"),
            (ToolCatalog.searchName, ["from_date": 20260809], "Argument 'from_date' is not valid: text was expected"),
            (ToolCatalog.searchName, ["has_attachment": "yes"], "Argument 'has_attachment' is not valid: true or false was expected"),
            (ToolCatalog.searchName, ["from_me": 1], "Argument 'from_me' is not valid: true or false was expected"),
            (ToolCatalog.searchName, ["conversation_id": "the first"], "Argument 'conversation_id' is not valid: an id, a whole number"),
            (ToolCatalog.conversationName, ["conversation_id": 1.5], "Argument 'conversation_id' is not valid: an id, a whole number"),
            (ToolCatalog.conversationName, ["conversation_id": "1"], "Argument 'conversation_id' is not valid: an id, a whole number"),
            (ToolCatalog.searchName, ["service": 5], "Argument 'service' is not valid: text was expected"),
            (ToolCatalog.attachmentsName, ["message_ids": [7, "seven"]], "Argument 'message_ids' is not valid: an id, a whole number"),
            (ToolCatalog.attachmentsName, ["message_ids": [7], "limit": [1]], "Argument 'limit' is not valid"),
            (ToolCatalog.sendName, ["participant_id": 34_600_000_001, "text": "hello", "expected_name": "Invented recipient", "confirm": true], "Argument 'participant_id' is not valid: text was expected"),
            (ToolCatalog.sendName, ["participant_id": "p1", "text": "hello", "expected_name": "Invented recipient", "confirm": "true"], "Argument 'confirm' is not valid: true or false was expected"),
            (ToolCatalog.exportName, ["attachment_ids": [7, "seven"]], "Argument 'attachment_ids' is not valid: an id, a whole number"),
        ]
        for (tool, arguments, expected) in cases {
            let store = Self.threadStore(1)
            let scripting = FakeMessagesScripting()
            let result = await Self.call(tool, arguments, store: store, scripting: scripting)
            #expect(result.isError, "\(tool) \(arguments)")
            #expect(result.text.contains(expected), "\(tool) \(arguments): \(result.text)")
            #expect(scripting.sent.isEmpty)
            #expect(store.exportedIDs.isEmpty)
        }
    }

    @Test("A whole number sent as 20.0 is taken as 20, and a null as not given")
    func lenientForms() async {
        let result = await Self.conversations.call(30, ["limit": 20.0, "offset": .null, "name_or_address_contains": .null])
        #expect(!result.isError)
        #expect(result.text.hasPrefix("Showing 1–20 of 30 conversations."))

        let thread = await Self.thread.call(1, ["conversation_id": 1.0])
        #expect(!thread.isError && thread.text.contains("message 0000 "))
    }

    @Test("An id outside its range is refused, never moved to another row")
    func identifiersAreRefused() async {
        let ids = Configuration.identifierRange
        let expected = "an id, a whole number from \(ids.lowerBound) to \(ids.upperBound), was expected"
        for id in [0, -1, ids.upperBound + 1] {
            let thread = await Self.thread.call(1, ["conversation_id": .int(id)])
            #expect(thread.isError && thread.text.contains("Argument 'conversation_id' is not valid: \(expected)"), "\(id)")
            let search = await Self.search.call(1, ["conversation_id": .int(id)])
            #expect(search.isError && search.text.contains(expected), "\(id)")
            let attachments = await Self.attachments.call(1, ["message_ids": [.int(id)]])
            #expect(attachments.isError && attachments.text.contains("Argument 'message_ids' is not valid: \(expected)"), "\(id)")
        }
        let edge = await Self.thread.call(1, ["conversation_id": .int(ids.upperBound)])
        #expect(edge.isError && edge.text.contains("No conversation exists with id \(ids.upperBound)"))
    }

    @Test("messages_list_attachments takes its maximum number of ids and refuses one more, without shortening the list")
    func messageIDsAreBounded() async {
        let maximum = Configuration.maximumMessageIDs
        let atMaximum = await Self.attachments.call(1, ["message_ids": .array((1...maximum).map { .int($0) })])
        #expect(!atMaximum.isError)
        #expect(atMaximum.text.contains("on \(maximum) messages given"))

        let over = await Self.attachments.call(1, ["message_ids": .array((1...(maximum + 1)).map { .int($0) })])
        #expect(over.isError)
        #expect(
            over.text.contains(
                "Argument 'message_ids' is not valid: it holds \(maximum + 1) ids and one call takes at most \(maximum)"))

        let none = await Self.attachments.call(1, ["message_ids": []])
        #expect(none.isError && none.text.contains("Missing required argument 'message_ids'"))
        let single = await Self.attachments.call(1, ["message_ids": 7])
        #expect(single.isError && single.text.contains("an array of ids was expected"))
    }

    private static let sendArguments: [String: Value] = [
        "participant_id": "p1", "text": "hello", "expected_name": "Invented recipient", "confirm": true,
    ]

    @Test("A receipt for the longest text of characters that take many UTF-16 units still fits a result")
    func receiptFitsAResult() async {
        let text = String(repeating: "👩‍👩‍👧", count: Configuration.maximumSendCharacters)
        #expect(text.utf16.count > ToolStandard.longestResult / 2)
        let scripting = FakeMessagesScripting()
        let result = await Self.call(
            ToolCatalog.sendName, ["participant_id": "p1", "text": .string(text), "expected_name": "Invented recipient", "confirm": true],
            scripting: scripting)
        #expect(!result.isError)
        #expect(result.text.utf16.count <= ToolStandard.longestResult)
        #expect(scripting.sent.first?.content == .text(text))
    }

    @Test("An identifier longer than any Messages hands out is refused before anything is sent")
    func longIdentifierIsRefused() async {
        let maximum = Configuration.maximumScriptingIdentifierCharacters
        let scripting = FakeMessagesScripting()
        let over = await Self.call(
            ToolCatalog.sendName,
            ["participant_id": .string(String(repeating: "r", count: maximum + 1)), "text": "hello", "expected_name": "Invented recipient", "confirm": true],
            scripting: scripting)
        #expect(over.isError)
        #expect(over.text.contains("Argument 'participant_id' is not valid: it is \(maximum + 1) characters"))
        #expect(!over.text.contains(String(repeating: "r", count: ToolStandard.echoWidth)))
        #expect(scripting.sent.isEmpty)

        let atMaximum = await Self.call(
            ToolCatalog.sendName,
            ["participant_id": .string(String(repeating: "r", count: maximum)), "text": "hello", "expected_name": "Invented recipient", "confirm": true],
            scripting: scripting)
        #expect(!atMaximum.isError)
        #expect(scripting.sent.count == 1)
    }

    @Test("The longest text is sent and one character more is refused")
    func sendLengthBounds() async {
        let maximum = Configuration.maximumSendCharacters
        let scripting = FakeMessagesScripting()
        let atMaximum = await Self.call(
            ToolCatalog.sendName,
            ["participant_id": "p1", "text": .string(String(repeating: "a", count: maximum)), "expected_name": "Invented recipient", "confirm": true],
            scripting: scripting)
        #expect(!atMaximum.isError && scripting.sent.count == 1)
        let over = await Self.call(
            ToolCatalog.sendName,
            ["participant_id": "p1", "text": .string(String(repeating: "a", count: maximum + 1)), "expected_name": "Invented recipient", "confirm": true],
            scripting: scripting)
        #expect(over.isError && scripting.sent.count == 1)
        #expect(over.text.contains("The message is \(maximum + 1) characters; the maximum is \(maximum)."))
    }

    @Test("An error repeats at most a short piece of what the caller sent")
    func errorsClipWhatTheyEcho() async {
        let long = String(repeating: "n", count: 5000)
        let clipped = String(repeating: "n", count: ToolStandard.echoWidth) + "…"

        let tool = await Self.call(long, store: FakeMessageStore())
        #expect(tool.isError)
        #expect(tool.text == "'\(clipped)' is not a tool of this server.")

        let date = await Self.call(ToolCatalog.searchName, ["to_date": .string(long)], store: FakeMessageStore())
        #expect(date.isError)
        #expect(date.text.contains("'\(clipped)'") && !date.text.contains(long))
    }

    @Test("A search repeats only the start of a long query in its header")
    func headersClipWhatTheyEcho() async {
        let long = String(repeating: "q", count: 5000)
        let result = await Self.call(ToolCatalog.searchName, ["text_contains": .string(long)], store: Self.threadStore(3))
        #expect(!result.isError)
        #expect(result.text.contains("text \"" + String(repeating: "q", count: ToolStandard.echoWidth) + "…\""))
        #expect(!result.text.contains(long))
        let conversations = await Self.conversations.call(0, ["name_or_address_contains": .string(long)])
        #expect(!conversations.text.contains(long))
    }

    @Test("Every error this server words is inside the longest error, whatever it is given to repeat")
    func errorsAreBounded() {
        let long = String(repeating: "e", count: 50_000)
        let errors: [ToolError] = [
            .notAuthorized(.denied), .notAuthorized(.missing(path: "/Users/user/Library/Messages/chat.db")),
            .notAuthorized(.failed(long)), .missingArgument("conversation_id"),
            .badArgument(name: "limit", reason: "a whole number was expected"),
            .unknownArgument(name: long, tool: ToolCatalog.searchName, taken: ["conversation_id", "from_date", "from_me", "has_attachment", "limit", "offset", "participant_address", "service", "text_contains", "to_date"]),
            .badDate(argument: "to_date", value: long), .endBeforeStart, .conversationNotFound(id: 7),
            .confirmationRequired(action: "Sending a message"),
            .messageTooLong(characters: 50_000, maximum: Configuration.maximumSendCharacters),
            .notAvailable(.notRunning), .notAvailable(.automationDenied),
            .notAvailable(.consentNotGranted), .notAvailable(.notInstalled),
            .containerNotFound(kind: "chat", id: long), .sendTargetNotFound(kind: "participant", id: long),
            .ambiguousIdentifier(kind: "chat", id: long, matches: 2), .recipientNotVerified(kind: "participant", attempts: ["the element by index in the application: error -1728"]),
            .readFailed(property: "name", number: -1728, detail: long), .unexpectedReply(long),
            .eventFailed(number: -609, detail: long), .sendNotConfirmed(number: -10000, detail: long),
            .nothingSent(reason: long), .downloadsMissing(path: "/Users/user/Downloads"),
            .schemaUnsupported(table: "message", missing: ["guid", "date", "is_from_me"]),
            .storeFailure(long), .unknownTool(long), .timedOut(seconds: 50, effect: .sends),
            .timedOut(seconds: 50, effect: .exports), .timedOut(seconds: 50, effect: .reads),
        ]
        for error in errors {
            #expect(error.message.utf16.count <= ToolStandard.longestError, "\(Diagnostics.kind(of: error))")
            #expect(!error.message.contains(long), "\(Diagnostics.kind(of: error))")
        }
        #expect(ToolError.duration(50) == "50 seconds")
        #expect(ToolError.duration(1) == "1 second")
        #expect(ToolError.duration(0.5) == "0.5 seconds")
        let width = Configuration.errorDetailWidth
        #expect(
            ToolError.storeFailure(long).message.hasSuffix(
                String(repeating: "e", count: width) + "… (the first \(width) of 50000 characters)"))
        #expect(ToolError.detail("database is locked") == "database is locked")
    }

    @Test("A call that does not finish is answered at its deadline, and a send says it may have gone through")
    func deadlineAnswers() async {
        let store = Self.threadStore(1)
        store.holds = true

        let search = await Self.call(ToolCatalog.searchName, [:], store: store, timeout: .milliseconds(100))
        #expect(search.isError)
        #expect(search.text.contains("The call did not finish within 0.1 seconds and was abandoned."))
        #expect(search.text.contains("nothing was changed"))
        #expect(search.text.contains("narrowed by conversation_id, participant_address, from_date or to_date"))

        let scripting = FakeMessagesScripting()
        scripting.holds = true
        let send = await Self.call(ToolCatalog.sendName, Self.sendArguments, scripting: scripting, timeout: .milliseconds(100))
        #expect(send.isError)
        #expect(send.text.contains("THE MESSAGE MAY OR MAY NOT HAVE BEEN SENT"))

        let export = await Self.call(ToolCatalog.exportName, ["attachment_ids": [1]], store: store, timeout: .milliseconds(100))
        #expect(export.isError)
        #expect(export.text.contains("Some files may already have been copied"))
        await store.held.release()
        await scripting.held.release()
    }

    @Test("The deadline of a call is within the standard's time limit, and the inner deadlines are inside it")
    func deadlineIsWithinTheTimeLimit() {
        #expect(MessageTools.defaultTimeout <= ToolStandard.timeLimit)
        #expect(Duration.seconds(Configuration.scriptingSeconds) < MessageTools.defaultTimeout)
        #expect(Duration.seconds(Configuration.exportSeconds) < MessageTools.defaultTimeout)
    }

    @Test("The instructions and every tool description are within the longest a client keeps")
    func textsAreWithinTheLimit() {
        #expect(ToolStandard.overlongTexts(instructions: MessagesMCPServer.instructions, catalog: ToolCatalog.all()).isEmpty)
        #expect(!MessagesMCPServer.instructions.isEmpty)
    }

    @Test("The instructions state the bounds the code enforces")
    func instructionsStateTheBounds() {
        let instructions = MessagesMCPServer.instructions
        #expect(instructions.contains("at most \(Configuration.textWidth) characters"))
        #expect(instructions.contains("after \(MessageTools.defaultTimeout.components.seconds) seconds"))
    }

    @Test("messages_status reports the limits the code enforces")
    func statusStatesTheLimits() async {
        let result = await Self.call(ToolCatalog.statusName, store: FakeMessageStore())
        #expect(!result.isError)
        func line(_ label: String) -> String? {
            result.text.components(separatedBy: "\n").first { $0.hasPrefix("  \(label) ") }
                .map { String($0.dropFirst(label.count + 2)).trimmingCharacters(in: .whitespaces) }
        }
        func page(_ fallback: Int, _ range: ClosedRange<Int>) -> String {
            "\(fallback) by default, \(range.upperBound) at most"
        }
        #expect(line("conversations per page") == page(Configuration.defaultConversationLimit, Configuration.conversationLimitRange))
        #expect(line("messages per page") == page(Configuration.defaultMessageLimit, Configuration.messageLimitRange))
        #expect(line("attachments per page") == page(Configuration.defaultAttachmentLimit, Configuration.attachmentLimitRange))
        #expect(line("text shown per message") == "\(Configuration.textWidth) characters")
        #expect(line("scan ceiling") == "\(Configuration.scanLimit) messages per search")
        #expect(line("max send length") == "\(Configuration.maximumSendCharacters) characters")
        #expect(line("accounts, participants, chats and file transfers per page") == page(Configuration.defaultScriptingLimit, Configuration.scriptingLimitRange))
        #expect(line("attachments per export") == "\(Configuration.maximumExportIDs) at most, copied into ~/Downloads")
        #expect(line("call deadline") == "\(MessageTools.defaultTimeout.components.seconds) seconds")
        #expect(result.text.utf16.count <= ToolStandard.usualPage)
    }

    private func properties(of tool: Tool) -> [String: [String: Value]] {
        guard case .object(let schema) = tool.inputSchema,
            case .object(let properties)? = schema["properties"]
        else { return [:] }
        return properties.compactMapValues(\.objectValue)
    }

    @Test("Every listing's schema states the range and default of limit and offset that the code enforces", arguments: listings)
    private func schemaStatesThePage(_ listing: Listing) throws {
        let tool = try #require(ToolCatalog.all().first { $0.name == listing.tool })
        let limit = try #require(properties(of: tool)["limit"])
        #expect(limit["minimum"]?.intValue == listing.limits.lowerBound)
        #expect(limit["maximum"]?.intValue == listing.limits.upperBound)
        #expect(limit["default"]?.intValue == listing.defaultLimit)
        let offset = try #require(properties(of: tool)["offset"])
        #expect(offset["minimum"]?.intValue == Configuration.offsetRange.lowerBound)
        #expect(offset["maximum"]?.intValue == Configuration.offsetRange.upperBound)
        #expect(offset["default"]?.intValue == 0)
        #expect(tool.description?.contains("Returns \(listing.defaultLimit) \(listing.things) to a page") == true)
    }

    @Test("The descriptions state the widths, the ceiling and the maxima the code enforces")
    func descriptionsStateTheBounds() throws {
        func description(_ name: String) throws -> String {
            try #require(ToolCatalog.all().first { $0.name == name }?.description)
        }
        #expect(try description(ToolCatalog.searchName).contains("reads at most \(Configuration.scanLimit) messages"))
        #expect(try description(ToolCatalog.exportName).contains("at most \(Configuration.maximumExportIDs) ids"))
        #expect(try description(ToolCatalog.chatsName).contains("first \(Configuration.participantsPerChat)"))

        let ids = try #require(properties(of: ToolCatalog.attachments)["message_ids"])
        #expect(ids["maxItems"]?.intValue == Configuration.maximumMessageIDs)
        #expect(ids["minItems"]?.intValue == 1)
        let exports = try #require(properties(of: ToolCatalog.export)["attachment_ids"])
        #expect(exports["maxItems"]?.intValue == Configuration.maximumExportIDs)
    }

    @Test("Every number in a schema has a range, and every default lies inside it")
    func everyNumberHasARange() {
        for tool in ToolCatalog.all() {
            for (name, property) in properties(of: tool) where property["type"]?.stringValue == "integer" {
                guard let minimum = property["minimum"]?.intValue, let maximum = property["maximum"]?.intValue
                else {
                    Issue.record("\(tool.name).\(name) states no range")
                    continue
                }
                if let value = property["default"]?.intValue {
                    #expect((minimum...maximum).contains(value), "\(tool.name).\(name)")
                }
            }
        }
    }

    @Test("Only the standard names page a result and bound it by date")
    func standardArgumentNames() {
        let standard: Set = ["limit", "offset", "from_date", "to_date"]
        let lookalikes: Set = [
            "max", "count", "max_results", "page", "page_size", "skip", "start", "from", "to", "since",
            "until", "before", "after", "start_date", "end_date", "max_chars", "max_length",
            "char_offset", "cursor",
        ]
        var used: Set<String> = []
        for tool in ToolCatalog.all() {
            let names = Set(properties(of: tool).keys)
            #expect(names.isDisjoint(with: lookalikes), "\(tool.name)")
            used.formUnion(names.intersection(standard))
        }
        #expect(used == standard)
    }
}
