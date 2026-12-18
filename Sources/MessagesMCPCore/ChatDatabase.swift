import Foundation
import SQLite3

final class ChatDatabase {

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static var defaultPath: String {
        (UserHome.path as NSString).appendingPathComponent("Library/Messages/chat.db")
    }

    private let handle: OpaquePointer
    let readsWriteAheadLog: Bool

    private var presentColumns: [String: Set<String>] = [:]

    static func uri(forPath path: String, immutable: Bool = false) -> String {
        let unreserved = CharacterSet(
            charactersIn:
                "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/:@!$&'()*+,;=")
        let encoded = path.addingPercentEncoding(withAllowedCharacters: unreserved) ?? path
        return "file:\(encoded)?mode=ro" + (immutable ? "&immutable=1" : "")
    }

    static func hasJournalSidecars(path: String) -> Bool {
        FileManager.default.fileExists(atPath: path + "-wal")
            && FileManager.default.fileExists(atPath: path + "-shm")
    }

    static func probeAccess(path: String) -> DatabaseAccess {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        if descriptor >= 0 {
            close(descriptor)
            return .granted
        }
        return classify(errno: errno, path: path)
    }

    static func classify(errno code: Int32, path: String) -> DatabaseAccess {
        switch code {
        case EPERM, EACCES: return .denied
        case ENOENT, ENOTDIR: return .missing(path: path)
        default: return .failed(String(cString: strerror(code)))
        }
    }

    static func isPermissionDenied(code: Int32, systemErrno: Int32) -> Bool {
        let primary = code & 0xFF
        return primary == SQLITE_AUTH || primary == SQLITE_PERM
            || systemErrno == EPERM || systemErrno == EACCES
    }

    init(path: String) throws {
        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        readsWriteAheadLog = Self.hasJournalSidecars(path: path)
        let code = sqlite3_open_v2(
            Self.uri(forPath: path, immutable: !readsWriteAheadLog), &pointer, flags, nil)
        guard code == SQLITE_OK, let pointer else {
            let detail = pointer.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(code)"
            let systemErrno = pointer.map { sqlite3_system_errno($0) } ?? 0
            if pointer != nil { sqlite3_close(pointer) }
            if Self.isPermissionDenied(code: code, systemErrno: systemErrno) {
                throw ToolError.notAuthorized(.denied)
            }
            throw ToolError.notAuthorized(
                code & 0xFF == SQLITE_CANTOPEN ? Self.probeAccess(path: path) : .failed(detail))
        }
        self.handle = pointer
        try execute("PRAGMA query_only = ON")
    }

    deinit { sqlite3_close(handle) }

    func read<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            _ = sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw ToolError.storeFailure(String(cString: sqlite3_errmsg(handle)))
        }
    }

    static let requiredColumns: [String: [String]] = [
        "message": ["date", "is_from_me", "handle_id"],
        "chat": ["chat_identifier"],
        "handle": ["id"],
        "chat_message_join": ["chat_id", "message_id"],
        "chat_handle_join": ["chat_id", "handle_id"],
        "attachment": [],
        "message_attachment_join": ["message_id", "attachment_id"],
    ]

    func columns(of table: String) throws -> Set<String> {
        if let cached = presentColumns[table] { return cached }
        var names: Set<String> = []
        try query("PRAGMA table_info(\(table))") { statement in
            if let name = Self.text(statement, 1) { names.insert(name) }
        }
        presentColumns[table] = names
        return names
    }

    func verifySchema() throws {
        for (table, required) in Self.requiredColumns.sorted(by: { $0.key < $1.key }) {
            let present = try columns(of: table)
            guard !present.isEmpty else {
                throw ToolError.schemaUnsupported(table: table, missing: required)
            }
            let missing = required.filter { !present.contains($0) }
            guard missing.isEmpty else {
                throw ToolError.schemaUnsupported(table: table, missing: missing)
            }
        }
    }

    private func selected(_ table: String, _ alias: String, _ column: String) throws -> String {
        try columns(of: table).contains(column) ? "\(alias).\(column)" : "NULL"
    }

    private func has(_ table: String, _ column: String) throws -> Bool {
        try columns(of: table).contains(column)
    }

    private func queryStopping(
        _ sql: String, bind: (OpaquePointer) throws -> Void = { _ in },
        row: (OpaquePointer) throws -> Bool
    ) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
            let statement
        else {
            throw ToolError.storeFailure(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }

        try bind(statement)
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: if try !row(statement) { return }
            case SQLITE_DONE: return
            default: throw ToolError.storeFailure(String(cString: sqlite3_errmsg(handle)))
            }
        }
    }

    private func query(
        _ sql: String, bind: (OpaquePointer) throws -> Void = { _ in },
        row: (OpaquePointer) throws -> Void
    ) throws {
        try queryStopping(sql, bind: bind) { statement in
            try row(statement)
            return true
        }
    }

    private static func text(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
            let raw = sqlite3_column_text(statement, index)
        else { return nil }
        return String(cString: raw)
    }

    private static func integer(_ statement: OpaquePointer, _ index: Int32) -> Int64 {
        sqlite3_column_int64(statement, index)
    }

    private static func blob(_ statement: OpaquePointer, _ index: Int32) -> Data? {
        guard sqlite3_column_type(statement, index) == SQLITE_BLOB,
            let bytes = sqlite3_column_blob(statement, index)
        else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index)))
    }

    private static func bind(_ statement: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(statement, index, value, -1, transient)
    }

    func count(of table: String) throws -> Int {
        var total = 0
        try query("SELECT COUNT(*) FROM \(table)") { total = Int(Self.integer($0, 0)) }
        return total
    }

    func newestRawDate() throws -> Int64? {
        var maximum: Int64?
        try query("SELECT MAX(date) FROM message") { statement in
            maximum = sqlite3_column_type(statement, 0) == SQLITE_NULL ? nil : Self.integer(statement, 0)
        }
        return maximum
    }

    func conversations() throws -> [Conversation] {
        var participants: [Int64: [String]] = [:]
        try query(
            """
            SELECT j.chat_id, h.id
            FROM chat_handle_join j JOIN handle h ON h.ROWID = j.handle_id
            ORDER BY h.id
            """
        ) { statement in
            let chatID = Self.integer(statement, 0)
            if let handle = Self.text(statement, 1) {
                participants[chatID, default: []].append(handle)
            }
        }

        let unreadExpression =
            try has("message", "is_read")
            ? """
            (SELECT COUNT(*) FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id
             WHERE j.chat_id = c.ROWID AND m.is_from_me = 0 AND IFNULL(m.is_read, 0) = 0)
            """
            : "0"

        var results: [Conversation] = []
        try query(
            """
            SELECT c.ROWID, c.chat_identifier,
                   \(try selected("chat", "c", "display_name")),
                   \(try selected("chat", "c", "service_name")),
                   \(try selected("chat", "c", "style")),
                   (SELECT MAX(m.date) FROM chat_message_join j JOIN message m
                    ON m.ROWID = j.message_id WHERE j.chat_id = c.ROWID),
                   (SELECT COUNT(*) FROM chat_message_join j WHERE j.chat_id = c.ROWID),
                   \(unreadExpression)
            FROM chat c
            """
        ) { statement in
            let id = Self.integer(statement, 0)
            let style = Self.integer(statement, 4)
            let people = participants[id] ?? []
            results.append(
                Conversation(
                    id: id,
                    chatIdentifier: Self.text(statement, 1) ?? "",
                    displayName: Self.text(statement, 2),
                    serviceName: Self.text(statement, 3),
                    isGroup: style == 43 || people.count > 1,
                    participants: people,
                    lastMessageDate: AppleAbsoluteTime.date(
                        fromRawValue: Self.integer(statement, 5)),
                    messageCount: Int(Self.integer(statement, 6)),
                    unreadCount: Int(Self.integer(statement, 7))))
        }
        return results
    }

    func conversationExists(id: Int64) throws -> Bool {
        var found = false
        try query(
            "SELECT 1 FROM chat WHERE ROWID = ?",
            bind: { sqlite3_bind_int64($0, 1, id) },
            row: { _ in found = true })
        return found
    }

    func messageCount(inConversation id: Int64) throws -> Int {
        var total = 0
        try query(
            "SELECT COUNT(*) FROM chat_message_join WHERE chat_id = ?",
            bind: { sqlite3_bind_int64($0, 1, id) },
            row: { total = Int(Self.integer($0, 0)) })
        return total
    }

    private func messageSelect(joinChat: Bool) throws -> String {
        let chatIDExpression =
            joinChat
            ? "j.chat_id"
            : "(SELECT j2.chat_id FROM chat_message_join j2 WHERE j2.message_id = m.ROWID LIMIT 1)"

        return """
            SELECT m.ROWID, m.date, m.is_from_me,
                   \(try selected("message", "m", "text")),
                   \(try selected("message", "m", "attributedBody")),
                   \(try selected("message", "m", "subject")),
                   h.id,
                   \(try selected("message", "m", "date_edited")),
                   \(try selected("message", "m", "associated_message_type")),
                   EXISTS(SELECT 1 FROM message_attachment_join a WHERE a.message_id = m.ROWID),
                   \(chatIDExpression)
            """
    }

    private static func readMessage(_ statement: OpaquePointer) -> MessageRecord {
        var body = text(statement, 3)
        if body?.isEmpty ?? true {
            body = blob(statement, 4).flatMap { AttributedBody.text(from: $0) }
        }

        return MessageRecord(
            id: integer(statement, 0),
            date: AppleAbsoluteTime.date(fromRawValue: integer(statement, 1)),
            dateEdited: AppleAbsoluteTime.date(fromRawValue: integer(statement, 7)),
            isFromMe: integer(statement, 2) == 1,
            handle: text(statement, 6),
            subject: text(statement, 5),
            text: body,
            hasAttachments: integer(statement, 9) == 1,
            chatID: sqlite3_column_type(statement, 10) == SQLITE_NULL
                ? nil : integer(statement, 10),
            associatedMessageType: Int(integer(statement, 8)))
    }

    func messages(inConversation id: Int64, limit: Int, offset: Int) throws -> [MessageRecord] {
        var results: [MessageRecord] = []
        try query(
            """
            \(try messageSelect(joinChat: true))
            FROM chat_message_join j
            JOIN message m ON m.ROWID = j.message_id
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE j.chat_id = ?
            ORDER BY m.date DESC, m.ROWID DESC
            LIMIT ? OFFSET ?
            """,
            bind: { statement in
                sqlite3_bind_int64(statement, 1, id)
                sqlite3_bind_int(statement, 2, Int32(limit))
                sqlite3_bind_int(statement, 3, Int32(offset))
            },
            row: { results.append(Self.readMessage($0)) })
        return results
    }

    func message(id: Int64) throws -> MessageRecord? {
        var found: MessageRecord?
        try query(
            """
            \(try messageSelect(joinChat: false))
            FROM message m
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.ROWID = ?
            """,
            bind: { sqlite3_bind_int64($0, 1, id) },
            row: { found = Self.readMessage($0) })
        return found
    }

    func handleIDs(matching participant: String) throws -> [Int64] {
        let wanted = Self.normalizedAddress(participant)
        var matches: [Int64] = []
        let uncanonicalized = try selected("handle", "h", "uncanonicalized_id")
        try query("SELECT h.ROWID, h.id, \(uncanonicalized) FROM handle h") { statement in
            let candidates = [Self.text(statement, 1), Self.text(statement, 2)].compactMap { $0 }
            if candidates.contains(where: { Self.normalizedAddress($0) == wanted }) {
                matches.append(Self.integer(statement, 0))
            }
        }
        return matches
    }

    static func normalizedAddress(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let telephoneCharacters = CharacterSet(charactersIn: "+0123456789 -()./")
        if !trimmed.isEmpty,
            trimmed.unicodeScalars.allSatisfy({ telephoneCharacters.contains($0) })
        {
            let digits = trimmed.filter { $0.isNumber }
            let leadingPlus = trimmed.hasPrefix("+") ? "+" : ""
            return leadingPlus + digits
        }
        return trimmed.lowercased()
    }

    func scanMessages(
        chatID: Int64?, handleIDs: [Int64]?, service: String?, hasAttachment: Bool?,
        fromMe: Bool?, from: Date? = nil, to: Date? = nil, ceiling: Int,
        consume: (MessageRecord) -> Bool
    ) throws -> (scanned: Int, hitCeiling: Bool) {
        var conditions: [String] = []
        var boundService: String?

        if from != nil || to != nil {
            conditions.append("m.date != 0")
        }
        if let lowest = from.flatMap({ Self.wholeSeconds($0, rounded: .down) }) {
            conditions.append("\(Self.secondsExpression) >= \(lowest - 1)")
        }
        if let highest = to.flatMap({ Self.wholeSeconds($0, rounded: .up) }) {
            conditions.append("\(Self.secondsExpression) <= \(highest + 1)")
        }

        if chatID != nil { conditions.append("j.chat_id = ?1") }
        if let handleIDs {
            guard !handleIDs.isEmpty else { return (0, false) }
            conditions.append(
                "m.handle_id IN (\(handleIDs.map(String.init).joined(separator: ",")))")
        }
        if let service {
            if try has("message", "service") {
                conditions.append("m.service = ?2 COLLATE NOCASE")
                boundService = service
            } else {
                conditions.append("0")
            }
        }
        if let hasAttachment {
            let exists = "EXISTS(SELECT 1 FROM message_attachment_join a WHERE a.message_id = m.ROWID)"
            conditions.append(hasAttachment ? exists : "NOT \(exists)")
        }
        if let fromMe {
            conditions.append("m.is_from_me = \(fromMe ? 1 : 0)")
        }

        let joinChat = chatID != nil
        let source =
            joinChat
            ? """
            FROM chat_message_join j
            JOIN message m ON m.ROWID = j.message_id
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            """
            : """
            FROM message m
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            """
        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")

        var scanned = 0
        var stoppedEarly = false
        try queryStopping(
            """
            \(try messageSelect(joinChat: joinChat))
            \(source)
            \(whereClause)
            ORDER BY m.date DESC, m.ROWID DESC
            LIMIT \(ceiling)
            """,
            bind: { statement in
                if let chatID { sqlite3_bind_int64(statement, 1, chatID) }
                if let boundService { Self.bind(statement, 2, boundService) }
            },
            row: { statement in
                scanned += 1
                guard consume(Self.readMessage(statement)) else {
                    stoppedEarly = true
                    return false
                }
                return true
            })
        return (scanned, scanned >= ceiling && !stoppedEarly)
    }

    private static let secondsExpression = """
        (CASE WHEN ABS(m.date) >= \(AppleAbsoluteTime.nanosecondFloor) \
        THEN m.date / 1000000000 ELSE m.date END)
        """

    private static func wholeSeconds(_ date: Date, rounded rule: FloatingPointRoundingRule) -> Int64? {
        Int64(exactly: (date.timeIntervalSince1970 - AppleAbsoluteTime.referenceOffset).rounded(rule))
    }

    func chatLabels(ids: [Int64]) throws -> [Int64: String] {
        guard !ids.isEmpty else { return [:] }
        let identifiers = Set(ids).map(String.init).joined(separator: ",")
        var labels: [Int64: String] = [:]
        try query(
            """
            SELECT c.ROWID, \(try selected("chat", "c", "display_name")), c.chat_identifier
            FROM chat c WHERE c.ROWID IN (\(identifiers))
            """
        ) { statement in
            let name = Self.text(statement, 1)
            labels[Self.integer(statement, 0)] =
                (name?.isEmpty == false ? name : nil) ?? Self.text(statement, 2) ?? ""
        }
        return labels
    }

    func attachments(messageIDs: [Int64]) throws -> [AttachmentRecord] {
        guard !messageIDs.isEmpty else { return [] }
        let identifiers = messageIDs.map(String.init).joined(separator: ",")
        return try attachmentRows(
            from: "message_attachment_join j JOIN attachment a ON a.ROWID = j.attachment_id",
            messageColumn: "j.message_id", where: "j.message_id IN (\(identifiers))",
            order: "j.message_id, a.ROWID")
    }

    func attachments(attachmentIDs: [Int64]) throws -> [AttachmentRecord] {
        guard !attachmentIDs.isEmpty else { return [] }
        let identifiers = attachmentIDs.map(String.init).joined(separator: ",")
        return try attachmentRows(
            from: "attachment a LEFT JOIN message_attachment_join j ON j.attachment_id = a.ROWID",
            messageColumn: "COALESCE(MIN(j.message_id), 0)", where: "a.ROWID IN (\(identifiers))",
            order: "a.ROWID", groupBy: "a.ROWID")
    }

    private func attachmentRows(
        from source: String, messageColumn: String, where condition: String, order: String,
        groupBy: String? = nil
    ) throws -> [AttachmentRecord] {
        let manager = FileManager.default
        var results: [AttachmentRecord] = []
        try query(
            """
            SELECT \(messageColumn), a.ROWID,
                   \(try selected("attachment", "a", "filename")),
                   \(try selected("attachment", "a", "transfer_name")),
                   \(try selected("attachment", "a", "uti")),
                   \(try selected("attachment", "a", "mime_type")),
                   \(try selected("attachment", "a", "total_bytes")),
                   \(try selected("attachment", "a", "is_outgoing")),
                   \(try selected("attachment", "a", "created_date"))
            FROM \(source)
            WHERE \(condition)
            \(groupBy.map { "GROUP BY \($0)" } ?? "")
            ORDER BY \(order)
            """
        ) { statement in
            let stored = Self.text(statement, 2)
            let expanded = stored.map { UserHome.expandingTilde(in: $0) }
            results.append(
                AttachmentRecord(
                    messageID: Self.integer(statement, 0),
                    id: Self.integer(statement, 1),
                    path: expanded,
                    transferName: Self.text(statement, 3),
                    uti: Self.text(statement, 4),
                    mimeType: Self.text(statement, 5),
                    totalBytes: Self.integer(statement, 6),
                    isOutgoing: Self.integer(statement, 7) == 1,
                    createdDate: AppleAbsoluteTime.date(fromRawValue: Self.integer(statement, 8)),
                    existsOnDisk: expanded.map { manager.fileExists(atPath: $0) } ?? false))
        }
        return results
    }
}
