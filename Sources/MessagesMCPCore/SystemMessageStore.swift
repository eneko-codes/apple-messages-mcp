import Foundation
import Synchronization

/// The only type that touches this Mac. Below it is the owner's real archive and the
/// Shortcuts app; above it, everything runs against a double.
///
/// Two doors, deliberately different:
///
/// - **Reading** goes straight to `~/Library/Messages/chat.db`, opened read-only and read
///   through its write-ahead log. Messages exposes no framework and no useful scripting
///   dictionary, so the database is the only complete source — and it costs the broadest
///   permission on the Mac, Full Disk Access.
/// - **Sending** goes through a shortcut. It could not go through the database in any
///   case: inserting a row does not deliver anything, it only forges a record of a
///   message that was never sent. Shortcuts is the supported way to hand Messages a real
///   send, and it keeps this server's own handle on the file strictly read-only.
public struct SystemMessageStore: MessageStore {

    private let databasePath: String
    private let shortcutsExecutable: String
    private let shortcutListTimeout: TimeInterval
    private let shortcutRunTimeout: TimeInterval

    /// Where Messages keeps its database. Re-exported here because `ChatDatabase` is
    /// deliberately internal — the SQLite layer is not part of this module's surface, and
    /// a public default argument cannot name an internal type.
    public static var defaultDatabasePath: String { ChatDatabase.defaultPath }

    /// The path, the executable and the two deadlines are injectable only so the tests
    /// can run against a fixture database and a stand-in for `shortcuts`. Nothing in the
    /// running server passes anything but the defaults.
    public init(
        databasePath: String = SystemMessageStore.defaultDatabasePath,
        shortcutsExecutable: String = "/usr/bin/shortcuts",
        shortcutListTimeout: TimeInterval = TimeInterval(Configuration.shortcutListSeconds),
        shortcutRunTimeout: TimeInterval = TimeInterval(Configuration.shortcutRunSeconds)
    ) {
        self.databasePath = databasePath
        self.shortcutsExecutable = shortcutsExecutable
        self.shortcutListTimeout = shortcutListTimeout
        self.shortcutRunTimeout = shortcutRunTimeout
    }

    public func access() -> DatabaseAccess {
        ChatDatabase.probeAccess(path: databasePath)
    }

    /// Opened per call rather than held.
    ///
    /// A long-lived handle on a file another application is actively writing buys nothing
    /// here — there is no page cache worth keeping warm — and it would keep a read
    /// snapshot, and so a hold on the write-ahead log, open for the life of the process.
    /// Each call opens, reads inside one transaction and closes.
    private func open() throws -> ChatDatabase {
        let database = try ChatDatabase(path: databasePath)
        try database.verifySchema()
        return database
    }

    public func status(sendShortcut: String) async throws -> StoreStatus {
        // Run before the database is opened: the listing can take seconds, and a read
        // transaction held open meanwhile would pin the write-ahead log for nothing.
        let shortcut = shortcutCheck(sendShortcut)
        let access = access()
        guard access.isUsable else {
            return StoreStatus(access: access, databasePath: databasePath, sendShortcut: shortcut)
        }

        let database = try open()
        return try database.read {
            let newest = try database.newestRawDate()
            return StoreStatus(
                access: .granted,
                databasePath: databasePath,
                readsWriteAheadLog: database.readsWriteAheadLog,
                dateUnit: newest.map(AppleAbsoluteTime.unit(ofRawValue:)),
                conversationCount: try database.count(of: "chat"),
                messageCount: try database.count(of: "message"),
                attachmentCount: try database.count(of: "attachment"),
                newestMessageDate: newest.flatMap(AppleAbsoluteTime.date(fromRawValue:)),
                sendShortcut: shortcut,
                walBytes: try walBytes())
        }
    }

    public func conversations(query: String?, limit: Int, offset: Int) async throws
        -> ConversationPage
    {
        let database = try open()
        let all = try database.read { try database.conversations() }
        var matches = all
        if let needle = query, !needle.isEmpty {
            matches = all.filter { conversation in
                conversation.label.localizedCaseInsensitiveContains(needle)
                    || conversation.chatIdentifier.localizedCaseInsensitiveContains(needle)
                    || conversation.participants.contains {
                        $0.localizedCaseInsensitiveContains(needle)
                    }
            }
        }
        // Newest first, and a chat that has never held a message sorts last rather than
        // in 1970. Ties go by id, so a page boundary falls in the same place on the next
        // call.
        matches.sort {
            let (first, second) = ($0.lastMessageDate ?? .distantPast, $1.lastMessageDate ?? .distantPast)
            return first == second ? $0.id > $1.id : first > second
        }
        let page = matches.dropFirst(offset).prefix(limit)
        return ConversationPage(conversations: Array(page), total: matches.count)
    }

    public func conversation(id: Int64, limit: Int, offset: Int) async throws -> MessagePage {
        let database = try open()
        return try database.read {
            guard try database.conversationExists(id: id) else {
                throw ToolError.conversationNotFound(id: id)
            }
            let total = try database.messageCount(inConversation: id)
            let rows = try database.messages(inConversation: id, limit: limit, offset: offset)
            let label = try database.chatLabels(ids: [id])[id]
            return MessagePage(
                messages: rows.map { $0.labelled(label) },
                scanned: rows.count, hitScanCeiling: false, total: total)
        }
    }

    public func search(_ filter: MessageFilter, limit: Int, offset: Int) async throws
        -> MessagePage
    {
        let database = try open()
        return try database.read {
            if let chatID = filter.chatID, try !database.conversationExists(id: chatID) {
                throw ToolError.conversationNotFound(id: chatID)
            }

            let handleIDs = try filter.participant.map { try database.handleIDs(matching: $0) }
            // One match more than the page holds, to learn whether a next page exists.
            let wanted = offset + limit + 1
            var matched = 0
            var page: [MessageRecord] = []
            var oldestScanned: Date?

            let scan = try database.scanMessages(
                chatID: filter.chatID, handleIDs: handleIDs, service: filter.service,
                hasAttachment: filter.hasAttachment, fromMe: filter.fromMe,
                from: filter.from, to: filter.to, ceiling: filter.scanCeiling
            ) { record in
                oldestScanned = record.date ?? oldestScanned
                if filter.accepts(record) {
                    matched += 1
                    if matched > offset, page.count < limit { page.append(record) }
                }
                return matched < wanted
            }

            let hasMore = matched == wanted
            let labels = try database.chatLabels(ids: page.compactMap(\.chatID))
            return MessagePage(
                messages: page.map { $0.labelled($0.chatID.flatMap { labels[$0] }) },
                scanned: scan.scanned, hitScanCeiling: scan.hitCeiling,
                total: hasMore ? nil : matched, hasMore: hasMore, oldestScanned: oldestScanned)
        }
    }

    public func attachments(messageIDs: [Int64]) async throws -> [AttachmentRecord] {
        let database = try open()
        return try database.read { try database.attachments(messageIDs: messageIDs) }
    }

    /// Size of the write-ahead log, read with `stat`. This server reads through it, so
    /// this is how much of the newest history has not yet reached the main file. `nil`
    /// when there is no log, which is the case whenever nothing has the database open.
    private func walBytes() throws -> Int64? {
        let path = databasePath + "-wal"
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return (attributes[.size] as? NSNumber)?.int64Value
    }

    // MARK: Sending

    /// Runs the configured shortcut with `{"recipient": …, "text": …}` on its input.
    ///
    /// THE ONLY OUTWARD-FACING CODE IN THIS REPOSITORY. Everything that decides *whether*
    /// to call it — `confirm=true` and the length guards — lives above the store seam in
    /// `MessageTools`, where the tests can prove it without a store that can send.
    public func send(recipient: String, text: String, shortcutName: String) async throws
        -> SendReceipt
    {
        switch shortcutCheck(shortcutName) {
        case .installed: break
        case .missing: throw ToolError.sendShortcutMissing(name: shortcutName)
        case .unknown(let detail): throw ToolError.shortcutCheckFailed(name: shortcutName, detail: detail)
        }

        // Passed as a file rather than on the command line: an argv entry is visible to
        // every process on the machine through `ps`, and a message body is the owner's
        // private text.
        let payload: [String: String] = ["recipient": recipient, "text": text]
        let inputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("apple-messages-mcp-\(UUID().uuidString).json")
        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            try data.write(to: inputURL, options: [.atomic, .completeFileProtection])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: inputURL.path)
        } catch {
            try? FileManager.default.removeItem(at: inputURL)
            throw ToolError.sendFailed(
                shortcut: shortcutName, detail: "could not stage the input: \(error.localizedDescription)")
        }
        // The message has already gone or failed by the time this runs; a leftover file in
        // the temporary directory is not worth turning that answer into an error.
        defer { try? FileManager.default.removeItem(at: inputURL) }

        let result: ProcessResult
        do {
            result = try run(arguments: ["run", shortcutName, "--input-path", inputURL.path], timeout: shortcutRunTimeout)
        } catch RunFailure.couldNotStart(let reason) {
            throw ToolError.sendFailed(shortcut: shortcutName, detail: reason)
        } catch RunFailure.timedOut(let seconds) {
            throw ToolError.sendFailed(
                shortcut: shortcutName,
                detail: "it was still running after \(ToolError.duration(seconds)) and was stopped. Shortcuts may be "
                    + "waiting on a dialog; check Messages before retrying.")
        }
        guard result.status == 0 else {
            let detail = result.standardError.isEmpty
                ? "exit status \(result.status)" : result.standardError
            throw ToolError.sendFailed(shortcut: shortcutName, detail: detail)
        }

        let output = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        // Output still open after the exit may hold more than was kept, so it counts as cut.
        let whole = result.outputComplete && result.outputEnded
        return SendReceipt(
            recipient: recipient, text: text, shortcutName: shortcutName,
            output: output.isEmpty && whole ? nil : output,
            outputComplete: whole)
    }

    /// Whether `shortcuts list` names the shortcut. A listing that cannot be read is
    /// `.unknown` with the reason, which is not the same as the shortcut being missing, and
    /// status and a send each have to be able to say which.
    private func shortcutCheck(_ name: String) -> ShortcutCheck {
        guard FileManager.default.isExecutableFile(atPath: shortcutsExecutable) else {
            return .unknown("\(shortcutsExecutable) is not there or cannot be run")
        }
        let result: ProcessResult
        do {
            result = try run(arguments: ["list"], timeout: shortcutListTimeout)
        } catch RunFailure.couldNotStart(let reason) {
            return .unknown("shortcuts list could not start: \(reason)")
        } catch RunFailure.timedOut(let seconds) {
            return .unknown("shortcuts list was still running after \(ToolError.duration(seconds)) and was stopped")
        } catch {
            return .unknown(error.localizedDescription)
        }
        guard result.status == 0 else {
            return .unknown(
                "shortcuts list ended with exit status \(result.status)"
                    + (result.standardError.isEmpty ? "" : ": \(result.standardError)"))
        }
        // A name past the part kept could be the one looked for, so a cut listing answers
        // nothing rather than "missing".
        guard result.outputEnded else {
            return .unknown(
                "shortcuts list kept its output open \(ToolError.duration(Configuration.subprocessDrainSeconds)) "
                    + "after it exited, so its listing may be incomplete")
        }
        guard result.outputComplete else {
            return .unknown(
                "shortcuts list printed more than \(Configuration.subprocessOutputBytes) bytes, "
                    + "more than this server reads")
        }
        let listed = result.standardOutput
            .split(separator: "\n")
            .contains { $0.trimmingCharacters(in: .whitespaces) == name }
        return listed ? .installed : .missing
    }

    private struct ProcessResult {
        let status: Int32
        let standardOutput: String
        /// False when standard output went past `Configuration.subprocessOutputBytes` and
        /// the rest was read and dropped.
        let outputComplete: Bool
        /// False when standard output was still open `Configuration.subprocessDrainSeconds`
        /// after the process exited, so what was kept may not be all it wrote.
        let outputEnded: Bool
        let standardError: String
    }

    private enum RunFailure: Error {
        case couldNotStart(String)
        case timedOut(seconds: TimeInterval)
    }

    /// Collects what a subprocess writes to one pipe, on a thread of its own, keeping at
    /// most `Configuration.subprocessOutputBytes` of it.
    ///
    /// Reading has to happen while the process runs: a pipe buffer that fills blocks a
    /// process that is still writing, so what is past the limit is still read, and
    /// dropped. It cannot happen on the thread that enforces the deadline, because a read
    /// only returns at end of file, and a shortcut waiting on a dialog never closes its end.
    private final class PipeDrain: Sendable {
        private struct Collected {
            var data = Data()
            var complete = true
        }

        private let collected = Mutex(Collected())
        private let finished = DispatchSemaphore(value: 0)

        init(_ handle: FileHandle) {
            // A thread of its own rather than a shared queue: a busy machine can leave a
            // queued block waiting past the drain deadline, which would read as a cut.
            Thread.detachNewThread { [self] in
                // An empty chunk is the end of the file. A read that fails ends the
                // reading too and counts as a cut, so what was kept is never taken for all.
                while true {
                    let chunk: Data
                    do {
                        guard let read = try handle.read(upToCount: 65_536), !read.isEmpty else { break }
                        chunk = read
                    } catch {
                        collected.withLock { $0.complete = false }
                        break
                    }
                    collected.withLock { collected in
                        let room = Configuration.subprocessOutputBytes - collected.data.count
                        if chunk.count > room { collected.complete = false }
                        if room > 0 { collected.data.append(chunk.prefix(room)) }
                    }
                }
                finished.signal()
            }
        }

        /// What was kept, and whether it is all that was written, waiting at most `seconds`
        /// for the end of the file. A process that has exited has closed its end, so the
        /// wait is only for a child of it that kept the pipe open; one still writing then
        /// leaves the result marked incomplete.
        func result(waiting seconds: TimeInterval) -> (data: Data, complete: Bool, ended: Bool) {
            let ended = finished.wait(timeout: .now() + seconds) == .success
            return collected.withLock { ($0.data, $0.complete, ended) }
        }
    }

    /// A shortcut can block forever on a dialog — a permission prompt, or an action
    /// waiting for input — and an MCP server that never answers looks to the client
    /// exactly like one that crashed. The deadline turns that into a message.
    private func run(arguments: [String], timeout: TimeInterval) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shortcutsExecutable)
        process.arguments = arguments

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            throw RunFailure.couldNotStart(error.localizedDescription)
        }

        let output = PipeDrain(outputPipe.fileHandleForReading)
        let errors = PipeDrain(errorPipe.fileHandleForReading)

        guard exited.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            throw RunFailure.timedOut(seconds: timeout)
        }

        let standardOutput = output.result(waiting: Configuration.subprocessDrainSeconds)
        return ProcessResult(
            status: process.terminationStatus,
            standardOutput: String(decoding: standardOutput.data, as: UTF8.self),
            outputComplete: standardOutput.complete,
            outputEnded: standardOutput.ended,
            standardError: String(decoding: errors.result(waiting: Configuration.subprocessDrainSeconds).data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
