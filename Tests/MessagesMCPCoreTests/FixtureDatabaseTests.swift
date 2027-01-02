import Foundation
import SQLite3
import Testing

@testable import MessagesMCPCore

private final class Fixture {
    let directory: URL
    private let writer: OpaquePointer

    var path: String { directory.appendingPathComponent("chat.db").path }

    init(omitting omitted: Set<String> = []) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("apple-messages-mcp-fixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var pointer: OpaquePointer?
        guard sqlite3_open(directory.appendingPathComponent("chat.db").path, &pointer) == SQLITE_OK,
            let pointer
        else { throw FixtureError.sqlite("open") }
        writer = pointer

        let messageColumns = [
            "ROWID INTEGER PRIMARY KEY", "guid TEXT", "text TEXT", "attributedBody BLOB",
            "handle_id INTEGER", "service TEXT", "date INTEGER", "date_read INTEGER",
            "is_from_me INTEGER", "is_read INTEGER", "associated_message_type INTEGER",
        ].filter { column in !omitted.contains(String(column.split(separator: " ")[0])) }

        try execute("PRAGMA journal_mode = WAL")
        try execute("PRAGMA wal_autocheckpoint = 0")
        try execute("CREATE TABLE message (\(messageColumns.joined(separator: ", ")))")
        try execute(
            "CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, chat_identifier TEXT, "
                + "display_name TEXT, service_name TEXT, style INTEGER)")
        try execute("CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT)")
        try execute("CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER)")
        try execute("CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER)")
        try execute(
            "CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, guid TEXT, filename TEXT, "
                + "transfer_name TEXT)")
        try execute(
            "CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER)")
    }

    func execute(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(writer, sql, nil, nil, &error) == SQLITE_OK else {
            let detail = error.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(error)
            throw FixtureError.sqlite(detail)
        }
    }

    func closeWriterAndRemoveSidecars() {
        sqlite3_close(writer)
        closed = true
        try? FileManager.default.removeItem(atPath: path + "-wal")
        try? FileManager.default.removeItem(atPath: path + "-shm")
    }

    private var closed = false

    func checkpoint() throws { try execute("PRAGMA wal_checkpoint(TRUNCATE)") }

    func insertChat() throws {
        try execute("INSERT INTO handle VALUES (1, '+12125550101')")
        try execute(
            "INSERT INTO chat VALUES (1, 'iMessage;-;+12125550101', '+12125550101', NULL, 'iMessage', 45)"
        )
        try execute("INSERT INTO chat_handle_join VALUES (1, 1)")
    }

    func insertMessage(id: Int, text: String, at date: Date, fromMe: Bool = false) throws {
        let raw = AppleAbsoluteTime.rawValue(from: date, unit: .nanoseconds)
        try execute(
            """
            INSERT INTO message (ROWID, guid, text, handle_id, service, date, is_from_me, is_read,
                                 associated_message_type)
            VALUES (\(id), 'GUID-\(id)', '\(text)', 1, 'iMessage', \(raw), \(fromMe ? 1 : 0), 1, 0)
            """)
        try execute("INSERT INTO chat_message_join VALUES (1, \(id))")
    }

    deinit {
        if !closed { sqlite3_close(writer) }
        try? FileManager.default.removeItem(at: directory)
    }
}

private enum FixtureError: Error { case sqlite(String) }

@Suite("Messages database")
struct FixtureDatabaseTests {

    private static func date(_ day: Int, _ hour: Int) -> Date {
        Calendar(identifier: .gregorian).date(
            from: DateComponents(
                timeZone: TimeZone(identifier: "UTC"), year: 2026, month: 8, day: day, hour: hour))!
    }

    private func populated() throws -> Fixture {
        let fixture = try Fixture()
        try fixture.insertChat()
        try fixture.insertMessage(id: 1, text: "first", at: Self.date(10, 9))
        try fixture.insertMessage(id: 2, text: "second", at: Self.date(10, 10), fromMe: true)
        try fixture.checkpoint()
        try fixture.insertMessage(id: 3, text: "only in the log", at: Self.date(11, 9))
        try fixture.insertMessage(id: 4, text: "also only in the log", at: Self.date(11, 10))
        return fixture
    }

    private func store(_ fixture: Fixture) -> SystemMessageStore {
        SystemMessageStore(databasePath: fixture.path)
    }

    @Test("Messages still in the write-ahead log are read")
    func readsThroughTheWAL() async throws {
        let fixture = try populated()
        let walSize =
            (try FileManager.default.attributesOfItem(atPath: fixture.path + "-wal")[.size]
            as? NSNumber)?.intValue ?? 0
        #expect(walSize > 0, "the fixture should be holding rows in its WAL")

        let page = try await store(fixture).conversation(id: 1, limit: 10, offset: 0)
        #expect(page.total == 4)
        #expect(page.messages.map(\.id) == [4, 3, 2, 1])
        #expect(page.messages.first?.text == "also only in the log")
    }

    @Test("A database nobody has open any more is still read")
    func readsAfterTheWriterQuits() async throws {
        let fixture = try populated()
        fixture.closeWriterAndRemoveSidecars()
        #expect(!FileManager.default.fileExists(atPath: fixture.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: fixture.path + "-shm"))

        let page = try await store(fixture).conversation(id: 1, limit: 10, offset: 0)
        #expect(page.total == 4)
        let status = try await store(fixture).status()
        #expect(status.readsWriteAheadLog == false)
        #expect(!FileManager.default.fileExists(atPath: fixture.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: fixture.path + "-shm"))
    }

    @Test("A search sees the log too")
    func searchReadsThroughTheWAL() async throws {
        let fixture = try populated()
        var filter = MessageFilter()
        filter.query = "log"
        let page = try await store(fixture).search(filter, limit: 10, offset: 0)
        #expect(page.messages.map(\.id) == [4, 3])
    }

    @Test("status counts the newest rows and reports the size of the log")
    func status() async throws {
        let fixture = try populated()
        let status = try await store(fixture).status()
        #expect(status.access == .granted)
        #expect(status.readsWriteAheadLog == true)
        #expect(status.messageCount == 4)
        #expect(status.conversationCount == 1)
        #expect(status.newestMessageDate == Self.date(11, 10))
        #expect((status.walBytes ?? 0) > 0)
    }

    @Test("The handle this server opens refuses every write")
    func refusesWrites() throws {
        let fixture = try populated()
        let database = try ChatDatabase(path: fixture.path)
        for statement in ["UPDATE message SET text = 'x'", "DELETE FROM message", "CREATE TABLE intruder (x)"] {
            #expect(throws: ToolError.self, "\(statement)") { try database.execute(statement) }
        }
        let untouched = try database.read { try database.count(of: "message") }
        #expect(untouched == 4)
    }

    @Test("A missing load-bearing column is reported as a schema change, not an empty result")
    func missingRequiredColumn() async throws {
        let fixture = try Fixture(omitting: ["is_from_me"])
        await #expect(throws: ToolError.schemaUnsupported(table: "message", missing: ["is_from_me"])) {
            _ = try await store(fixture).conversations(query: nil, limit: 10, offset: 0)
        }
    }

    @Test("A missing optional column degrades to NULL instead of failing")
    func missingOptionalColumn() async throws {
        let fixture = try Fixture(omitting: ["is_read", "attributedBody", "associated_message_type"])
        try fixture.insertChat()
        try fixture.execute(
            "INSERT INTO message (ROWID, guid, text, handle_id, service, date, is_from_me) "
                + "VALUES (1, 'G', 'hello', 1, 'iMessage', "
                + "\(AppleAbsoluteTime.rawValue(from: Self.date(10, 9), unit: .nanoseconds)), 0)")
        try fixture.execute("INSERT INTO chat_message_join VALUES (1, 1)")

        let page = try await store(fixture).conversation(id: 1, limit: 10, offset: 0)
        #expect(page.messages.map(\.text) == ["hello"])
        #expect(page.messages.first?.associatedMessageType == 0)
        let conversations = try await store(fixture).conversations(query: nil, limit: 10, offset: 0)
        #expect(conversations.conversations.map(\.unreadCount) == [0])
    }

    @Test("A body kept only in attributedBody is read from it")
    func bodyFromAttributedBody() async throws {
        let fixture = try Fixture()
        try fixture.insertChat()
        let body = "TESTING: invented body"
        let archive = "84012b" + String(format: "%02x", body.utf8.count)
            + body.utf8.map { String(format: "%02x", $0) }.joined()
        try fixture.execute(
            "INSERT INTO message (ROWID, guid, text, attributedBody, handle_id, service, date, is_from_me) "
                + "VALUES (1, 'G', NULL, X'\(archive)', 1, 'iMessage', "
                + "\(AppleAbsoluteTime.rawValue(from: Self.date(10, 9), unit: .nanoseconds)), 0)")
        try fixture.execute("INSERT INTO chat_message_join VALUES (1, 1)")
        let page = try await store(fixture).conversation(id: 1, limit: 10, offset: 0)
        #expect(page.messages.map(\.text) == [body])
    }

    private func archive() throws -> Fixture {
        let fixture = try Fixture()
        try fixture.insertChat()
        for id in 1...10 {
            try fixture.insertMessage(
                id: id, text: id.isMultiple(of: 2) ? "bread \(id)" : "other \(id)", at: Self.date(10, id))
        }
        return fixture
    }

    @Test("A search stops one match past its page, and the next page starts where it ended")
    func searchPagesChain() async throws {
        let fixture = try archive()
        var filter = MessageFilter()
        filter.query = "bread"

        let first = try await store(fixture).search(filter, limit: 2, offset: 0)
        #expect(first.messages.map(\.id) == [10, 8])
        #expect(first.hasMore && first.total == nil && !first.hitScanCeiling)
        #expect(first.scanned == 5)

        let second = try await store(fixture).search(filter, limit: 2, offset: 2)
        #expect(second.messages.map(\.id) == [6, 4])
        #expect(second.hasMore)

        let last = try await store(fixture).search(filter, limit: 2, offset: 4)
        #expect(last.messages.map(\.id) == [2])
        #expect(!last.hasMore && last.total == 5 && !last.hitScanCeiling)

        let past = try await store(fixture).search(filter, limit: 2, offset: 9)
        #expect(past.messages.isEmpty && past.total == 5)
    }

    @Test("The ceiling counts the rows read, and the oldest one read is reported")
    func scanCeiling() async throws {
        let fixture = try archive()
        var filter = MessageFilter()
        filter.query = "bread"
        filter.scanCeiling = 3

        let page = try await store(fixture).search(filter, limit: 5, offset: 0)
        #expect(page.scanned == 3)
        #expect(page.hitScanCeiling && !page.hasMore)
        #expect(page.messages.map(\.id) == [10, 8])
        #expect(page.total == 2)
        #expect(page.oldestScanned == Self.date(10, 8))
    }

    @Test("A date range chooses the rows that are read, so an old period is reached under the ceiling")
    func dateRangeNarrowsTheScan() async throws {
        let fixture = try archive()
        var filter = MessageFilter()
        filter.query = "bread"
        filter.scanCeiling = 3
        filter.to = Self.date(10, 4).addingTimeInterval(1)

        let older = try await store(fixture).search(filter, limit: 5, offset: 0)
        #expect(older.messages.map(\.id) == [4, 2])
        #expect(older.scanned == 3 && older.hitScanCeiling)
        #expect(older.oldestScanned == Self.date(10, 2))

        filter.from = Self.date(10, 3)
        let window = try await store(fixture).search(filter, limit: 5, offset: 0)
        #expect(window.messages.map(\.id) == [4])
        #expect(window.scanned == 2 && !window.hitScanCeiling && window.total == 1)
    }

    @Test("A row stored in seconds is found by the same date range as one stored in nanoseconds")
    func dateRangeReadsBothUnits() async throws {
        let fixture = try Fixture()
        try fixture.insertChat()
        try fixture.insertMessage(id: 2, text: "nanoseconds", at: Self.date(5, 10))
        try fixture.execute(
            "INSERT INTO message (ROWID, guid, text, handle_id, service, date, is_from_me, is_read, "
                + "associated_message_type) VALUES (1, 'G1', 'seconds', 1, 'iMessage', "
                + "\(AppleAbsoluteTime.rawValue(from: Self.date(5, 9), unit: .seconds)), 0, 1, 0)")
        try fixture.execute("INSERT INTO chat_message_join VALUES (1, 1)")
        try fixture.execute(
            "INSERT INTO message (ROWID, guid, text, handle_id, service, date, is_from_me, is_read, "
                + "associated_message_type) VALUES (3, 'G3', 'undated', 1, 'iMessage', 0, 0, 1, 0)")
        try fixture.execute("INSERT INTO chat_message_join VALUES (1, 3)")

        var filter = MessageFilter()
        filter.from = Self.date(5, 0)
        filter.to = Self.date(6, 0)
        #expect(try await store(fixture).search(filter, limit: 5, offset: 0).messages.map(\.id) == [2, 1])

        filter.from = Self.date(5, 9).addingTimeInterval(1800)
        #expect(try await store(fixture).search(filter, limit: 5, offset: 0).messages.map(\.id) == [2])

        filter.from = nil
        filter.to = Self.date(5, 9).addingTimeInterval(1800)
        let untilThen = try await store(fixture).search(filter, limit: 5, offset: 0)
        #expect(untilThen.messages.map(\.id) == [1])
        #expect(untilThen.scanned == 1)

        #expect(try await store(fixture).search(MessageFilter(), limit: 5, offset: 0).messages.count == 3)
    }

    @Test("Conversations with the same latest message are ordered by id, so a page boundary stays put")
    func conversationsOrderHasNoTies() async throws {
        let fixture = try populated()
        for id in [2, 3, 4] {
            try fixture.execute("INSERT INTO chat VALUES (\(id), 'G\(id)', 'chat\(id)', NULL, 'iMessage', 43)")
        }
        let all = try await store(fixture).conversations(query: nil, limit: 10, offset: 0)
        #expect(all.conversations.map(\.id) == [1, 4, 3, 2])
        #expect(all.total == 4)
        let page = try await store(fixture).conversations(query: nil, limit: 2, offset: 1)
        #expect(page.conversations.map(\.id) == [4, 3])
    }

    @Test("messages_get_conversation pages through the real database, each page starting where the last ended")
    func threadPagesChain() async throws {
        let fixture = try archive()
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let tools = MessageTools(store: store(fixture), scripting: FakeMessagesScripting(), calendar: utc)
        var shown: [String] = []
        for (offset, expected) in [
            (0, "Showing 1–4 of 10 messages. Pass offset=4 for the next page."),
            (4, "Showing 5–8 of 10 messages. Pass offset=8 for the next page."),
            (8, "Showing 9–10 of 10 messages. That is all."),
        ] {
            let result = await tools.handle(
                .init(name: ToolCatalog.conversationName, arguments: ["conversation_id": 1, "limit": 4, "offset": Value.int(offset)]))
            #expect(!result.isError)
            #expect(result.text.hasPrefix(expected + "\n\n"))
            shown += result.text.components(separatedBy: "\n").filter { $0.contains("  id=") }
        }
        #expect(shown.count == 10)
        #expect(shown.first?.hasSuffix("bread 10  id=10") == true)
        #expect(shown.last?.hasSuffix("other 1  id=1") == true)

        let search = await tools.handle(
            .init(name: ToolCatalog.searchName, arguments: ["text_contains": "bread", "to_date": "2026-08-10T04:00", "limit": 1]))
        #expect(search.text.hasPrefix("Showing 1–1 messages; more exist. Pass offset=1 for the next page.\n\n"))
        #expect(search.text.contains("bread 4  id=4"))
    }

    private func filtered() throws -> Fixture {
        let fixture = try Fixture()
        try fixture.insertChat()
        try fixture.execute("INSERT INTO handle VALUES (2, 'someone@example.com')")
        try fixture.execute("INSERT INTO chat VALUES (2, 'G2', 'chat2', 'Invented group', 'iMessage', 43)")
        try fixture.execute("INSERT INTO chat_handle_join VALUES (2, 1)")
        try fixture.execute("INSERT INTO chat_handle_join VALUES (2, 2)")
        try fixture.insertMessage(id: 1, text: "one", at: Self.date(10, 9))
        try fixture.insertMessage(id: 2, text: "two", at: Self.date(10, 10), fromMe: true)
        try fixture.execute("UPDATE message SET service = 'SMS' WHERE ROWID = 2")
        let raw = AppleAbsoluteTime.rawValue(from: Self.date(10, 11), unit: .nanoseconds)
        try fixture.execute(
            "INSERT INTO message (ROWID, guid, text, handle_id, service, date, is_from_me) "
                + "VALUES (3, 'G3', 'three', 2, 'SMS', \(raw), 0)")
        try fixture.execute("INSERT INTO chat_message_join VALUES (2, 3)")
        let present = fixture.directory.appendingPathComponent("invented.heic").path
        FileManager.default.createFile(atPath: present, contents: Data())
        try fixture.execute(
            "INSERT INTO attachment (ROWID, guid, filename, transfer_name) VALUES "
                + "(5, 'A5', '\(present)', 'invented.heic'), "
                + "(6, 'A6', '\(fixture.directory.path)/offloaded.heic', 'offloaded.heic')")
        try fixture.execute("INSERT INTO message_attachment_join VALUES (1, 6), (1, 5)")
        return fixture
    }

    private func ids(_ fixture: Fixture, _ change: (inout MessageFilter) -> Void) async throws -> [Int64] {
        var filter = MessageFilter()
        change(&filter)
        return try await store(fixture).search(filter, limit: 10, offset: 0).messages.map(\.id)
    }

    @Test("Each search filter keeps only the messages it names, and they combine with AND")
    func searchFilters() async throws {
        let fixture = try filtered()
        #expect(try await ids(fixture) { _ in } == [3, 2, 1])
        #expect(try await ids(fixture) { $0.participant = "+1 212 555 0101" } == [2, 1])
        #expect(try await ids(fixture) { $0.participant = "Someone@Example.com" } == [3])
        #expect(try await ids(fixture) { $0.participant = "600000001" } == [])
        #expect(try await ids(fixture) { $0.chatID = 2 } == [3])
        #expect(try await ids(fixture) { $0.service = "sms" } == [3, 2])
        #expect(try await ids(fixture) { $0.service = "Telegraph" } == [])
        #expect(try await ids(fixture) { $0.fromMe = true } == [2])
        #expect(try await ids(fixture) { $0.fromMe = false } == [3, 1])
        #expect(try await ids(fixture) { $0.hasAttachment = true } == [1])
        #expect(try await ids(fixture) { $0.hasAttachment = false } == [3, 2])
        #expect(try await ids(fixture) { $0.service = "SMS"; $0.fromMe = false } == [3])
    }

    @Test("A search in a conversation that does not exist is refused")
    func searchInUnknownConversation() async throws {
        let fixture = try filtered()
        await #expect(throws: ToolError.conversationNotFound(id: 404)) {
            _ = try await ids(fixture) { $0.chatID = 404 }
        }
    }

    @Test("A conversation is found by its name, its identifier or a participant")
    func conversationQuery() async throws {
        let fixture = try filtered()
        func found(_ query: String) async throws -> [Int64] {
            try await store(fixture).conversations(query: query, limit: 10, offset: 0).conversations.map(\.id)
        }
        #expect(try await found("invented GROUP") == [2])
        #expect(try await found("chat2") == [2])
        #expect(try await found("someone@") == [2])
        #expect(try await found("+1212555") == [2, 1])
        #expect(try await found("nobody") == [])
        let group = try #require(try await store(fixture).conversations(query: "chat2", limit: 1, offset: 0).conversations.first)
        #expect(group.isGroup && group.messageCount == 1)
        #expect(group.participants == ["+12125550101", "someone@example.com"])
    }

    @Test("Attachments come in message and attachment order, and a file that is not there is reported as such")
    func attachmentFiles() async throws {
        let fixture = try filtered()
        let rows = try await store(fixture).attachments(messageIDs: [1, 2])
        #expect(rows.map(\.id) == [5, 6])
        #expect(rows.map(\.transferName) == ["invented.heic", "offloaded.heic"])
        #expect(rows.map(\.existsOnDisk) == [true, false])
        #expect(rows.first?.path == fixture.directory.appendingPathComponent("invented.heic").path)
    }

    @Test("A path with no database is reported missing, and nothing is created there")
    func missingFile() async throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("apple-messages-mcp-absent-\(UUID().uuidString).db").path
        let store = SystemMessageStore(databasePath: path)
        #expect(store.access() == .missing(path: path))
        await #expect(throws: ToolError.notAuthorized(.missing(path: path))) {
            _ = try await store.conversations(query: nil, limit: 1, offset: 0)
        }
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    private struct ExportArea {
        let root: URL
        let attachments: URL
        let chosen: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("apple-messages-mcp-export-\(UUID().uuidString)")
            attachments = root.appendingPathComponent("Attachments", isDirectory: true)
            chosen = root.appendingPathComponent("Chosen", isDirectory: true)
            for folder in [attachments, chosen] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }

        func file(_ relative: String, _ contents: String) throws -> URL {
            let url = attachments.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
            return url
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private func exportStore(_ fixture: Fixture, _ area: ExportArea) -> SystemMessageStore {
        SystemMessageStore(
            databasePath: fixture.path, attachmentsRoot: area.attachments, folders: ChosenFolders(paths: [area.chosen.path], canWrite: true))
    }

    private func insertAttachment(
        _ fixture: Fixture, id: Int, path: String?, name: String?
    ) throws {
        let file = path.map { "'\($0)'" } ?? "NULL"
        let transfer = name.map { "'\($0)'" } ?? "NULL"
        try fixture.execute(
            "INSERT INTO attachment (ROWID, guid, filename, transfer_name) VALUES (\(id), 'A\(id)', \(file), \(transfer))")
    }

    private let farFuture = Date(timeIntervalSinceNow: 3600)

    @Test("An attachment is copied into the folder chosen last under its own name, and a name that is taken gets a number")
    func exportCopiesAndNumbers() async throws {
        let area = try ExportArea()
        defer { area.remove() }
        let fixture = try filtered()
        let first = try area.file("aa/01/GUID-1/photo.heic", "first")
        let second = try area.file("bb/02/GUID-2/photo.heic", "second")
        try insertAttachment(fixture, id: 11, path: first.path, name: "photo.heic")
        try insertAttachment(fixture, id: 12, path: second.path, name: "photo.heic")

        let results = try await exportStore(fixture, area)
            .exportAttachments(attachmentIDs: [11, 12, 11], deadline: farFuture)
        let destinations = results.compactMap { result -> String? in
            if case .exported(let destination) = result.outcome { destination } else { nil }
        }
        #expect(
            destinations.map { URL(fileURLWithPath: $0).lastPathComponent }
                == ["photo.heic", "photo 2.heic", "photo 3.heic"])
        #expect(destinations.allSatisfy { URL(fileURLWithPath: $0).deletingLastPathComponent().path == area.chosen.resolvingSymlinksInPath().path || URL(fileURLWithPath: $0).deletingLastPathComponent().path == area.chosen.path })
        #expect(try String(contentsOf: area.chosen.appendingPathComponent("photo 2.heic"), encoding: .utf8) == "second")
        #expect(try String(contentsOf: first, encoding: .utf8) == "first")
    }

    private func stagingArea() throws -> (exporter: AttachmentExporter, source: URL, area: ExportArea) {
        let area = try ExportArea()
        let source = try area.file("aa/01/GUID-1/photo.heic", "invented bytes")
        return (AttachmentExporter(attachmentsRoot: area.attachments), source, area)
    }

    private func entries(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    @Test("A copy that fails leaves the file already under that name byte for byte, and no private file")
    func failedCopyKeepsTheExistingFile() throws {
        let (exporter, source, area) = try stagingArea()
        defer { area.remove() }
        let existing = area.chosen.appendingPathComponent("photo.heic")
        try Data("mine".utf8).write(to: existing)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: source.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: source.path) }
        #expect(throws: (any Error).self) {
            _ = try exporter.copy(source, into: area.chosen, named: "photo.heic", expectedBytes: 14)
        }
        #expect(try Data(contentsOf: existing) == Data("mine".utf8))
        #expect(try entries(area.chosen) == ["photo.heic"])
    }

    @Test("A copy that ends short is discarded and nothing is left in the chosen folder")
    func shortCopyIsDiscarded() throws {
        let (exporter, source, area) = try stagingArea()
        defer { area.remove() }
        #expect(throws: AttachmentExporter.ExportError.incomplete(copied: 14, expected: 99)) {
            _ = try exporter.copy(source, into: area.chosen, named: "photo.heic", expectedBytes: 99)
        }
        #expect(try entries(area.chosen).isEmpty)
    }

    @Test("A name taken between the copy and the move is never replaced, and the copy takes the next number")
    func nameTakenBetweenStagingAndMove() throws {
        let (exporter, source, area) = try stagingArea()
        defer { area.remove() }
        let intruder = area.chosen.appendingPathComponent("photo.heic")
        let destination = try exporter.copy(source, into: area.chosen, named: "photo.heic", expectedBytes: 14) {
            try? Data("intruder".utf8).write(to: intruder)
        }
        #expect(destination.lastPathComponent == "photo 2.heic")
        #expect(try Data(contentsOf: intruder) == Data("intruder".utf8))
        #expect(try Data(contentsOf: destination) == Data("invented bytes".utf8))
        #expect(try entries(area.chosen) == ["photo 2.heic", "photo.heic"])
    }

    @Test("After a successful copy no private file remains")
    func noPrivateFileAfterSuccess() throws {
        let (exporter, source, area) = try stagingArea()
        defer { area.remove() }
        _ = try exporter.copy(source, into: area.chosen, named: "photo.heic", expectedBytes: 14)
        #expect(try entries(area.chosen) == ["photo.heic"])
    }

    @Test("An existing file in the chosen folder is never overwritten")
    func exportNeverOverwrites() async throws {
        let area = try ExportArea()
        defer { area.remove() }
        let fixture = try filtered()
        let source = try area.file("aa/01/GUID-1/note.txt", "new")
        try insertAttachment(fixture, id: 11, path: source.path, name: "note.txt")
        let existing = area.chosen.appendingPathComponent("note.txt")
        try Data("mine".utf8).write(to: existing)

        _ = try await exportStore(fixture, area).exportAttachments(attachmentIDs: [11], deadline: farFuture)
        #expect(try String(contentsOf: existing, encoding: .utf8) == "mine")
        #expect(try String(contentsOf: area.chosen.appendingPathComponent("note 2.txt"), encoding: .utf8) == "new")
    }

    @Test("Files that are not on this Mac, unknown ids and files outside the attachments folder are reported and not copied")
    func exportReportsWhatItCannotCopy() async throws {
        let area = try ExportArea()
        defer { area.remove() }
        let fixture = try filtered()
        let outside = area.root.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: outside)
        let link = area.attachments.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let folder = try area.file("dir/inner.txt", "x").deletingLastPathComponent()

        try insertAttachment(fixture, id: 11, path: area.attachments.appendingPathComponent("gone.heic").path, name: "gone.heic")
        try insertAttachment(fixture, id: 12, path: nil, name: "nopath.heic")
        try insertAttachment(fixture, id: 13, path: outside.path, name: "secret.txt")
        try insertAttachment(fixture, id: 14, path: link.path, name: "link.txt")
        try insertAttachment(fixture, id: 15, path: area.attachments.path + "/../secret.txt", name: "dots.txt")
        try insertAttachment(fixture, id: 16, path: folder.path, name: "folder")

        let results = try await exportStore(fixture, area)
            .exportAttachments(attachmentIDs: [11, 12, 13, 14, 15, 16, 99], deadline: farFuture)
        func kind(_ outcome: AttachmentExportOutcome) -> String {
            switch outcome {
            case .exported: "exported"
            case .notOnThisMac: "notOnThisMac"
            case .refused: "refused"
            case .unknownID: "unknownID"
            case .failed: "failed"
            case .notReached: "notReached"
            }
        }
        #expect(results.map { kind($0.outcome) } == ["notOnThisMac", "notOnThisMac", "refused", "refused", "refused", "refused", "unknownID"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: area.chosen.path).isEmpty)
    }

    @Test("A deadline that has passed copies nothing and names every id as not reached")
    func exportStopsAtTheDeadline() async throws {
        let area = try ExportArea()
        defer { area.remove() }
        let fixture = try filtered()
        let source = try area.file("aa/one.txt", "x")
        try insertAttachment(fixture, id: 11, path: source.path, name: "one.txt")
        let results = try await exportStore(fixture, area)
            .exportAttachments(attachmentIDs: [11], deadline: Date(timeIntervalSinceNow: -1))
        #expect(results.map(\.outcome) == [.notReached])
        #expect(try FileManager.default.contentsOfDirectory(atPath: area.chosen.path).isEmpty)
    }

    @Test("A missing chosen folder is reported before anything is read")
    func exportNeedsTheChosenFolder() async throws {
        let area = try ExportArea()
        defer { area.remove() }
        try FileManager.default.removeItem(at: area.chosen)
        await #expect(throws: ToolError.chosenFolderMissing(path: area.chosen.path)) {
            _ = try await exportStore(try filtered(), area).exportAttachments(attachmentIDs: [1], deadline: farFuture)
        }
    }

    @Test("With no folder chosen nothing is read and the error names the tool that opens the panel")
    func exportNeedsAChoice() async throws {
        let area = try ExportArea()
        defer { area.remove() }
        let store = SystemMessageStore(
            databasePath: try filtered().path, attachmentsRoot: area.attachments,
            folders: ChosenFolders(paths: [], canWrite: true))
        await #expect(throws: ToolError.noFolderChosen) {
            _ = try await store.exportAttachments(attachmentIDs: [1], deadline: farFuture)
        }
        #expect(ToolError.noFolderChosen.message.contains("messages_choose_folder"))
    }

    @Test("A stored name cannot place a copy outside the chosen folder")
    func exportNamesAreSafe() {
        #expect(AttachmentExporter.fileName("../../etc/passwd", fallback: "x") == "passwd")
        #expect(AttachmentExporter.fileName("..", fallback: "fallback.bin") == "fallback.bin")
        #expect(AttachmentExporter.fileName(nil, fallback: "") == "attachment")
        #expect(AttachmentExporter.numbered("photo.heic", 2) == "photo 2.heic")
        #expect(AttachmentExporter.numbered("README", 3) == "README 3")
        #expect(AttachmentExporter.numbered(".hidden", 2) == ".hidden 2")
    }
}
