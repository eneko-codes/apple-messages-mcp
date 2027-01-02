import Foundation

public enum TimeoutEffect: Sendable, Equatable {
    case reads
    case dictionaryReads
    case sends
    case exports
}

public enum ToolError: Error, Equatable {
    case notAuthorized(DatabaseAccess)
    case missingArgument(String)
    case unknownArgument(name: String, tool: String, taken: [String])
    case badArgument(name: String, reason: String)
    case badDate(argument: String, value: String)
    case endBeforeStart
    case conversationNotFound(id: Int64)
    case messageNotFound(id: Int64)
    case confirmationRequired(action: String)
    case nameMismatch(kind: String, expected: String, present: String)
    case fileNotSendable(given: String, reason: String)
    case fileOutsideFolders(reason: String)
    case messageTooLong(characters: Int, maximum: Int)
    case notAvailable(ScriptingAvailability)
    case containerNotFound(kind: String, id: String)
    case sendTargetNotFound(kind: String, id: String)
    case ambiguousIdentifier(kind: String, id: String, matches: Int)
    case recipientNotVerified(kind: String, attempts: [String])
    case readFailed(property: String, number: Int, detail: String?)
    case unexpectedReply(String)
    case eventFailed(number: Int, detail: String?)
    case sendNotConfirmed(number: Int, detail: String?)
    case nothingSent(reason: String)
    case noFolderChosen
    case chosenFolderMissing(path: String)
    case schemaUnsupported(table: String, missing: [String])
    case storeFailure(String)
    case unknownTool(String)
    case timedOut(seconds: Double, effect: TimeoutEffect)
    case aliasNotFollowed(FinderAlias.Problem)

    static func detail(_ text: String) -> String {
        let width = Configuration.errorDetailWidth
        guard text.count > width else { return text }
        return String(text.prefix(width)) + "… (the first \(width) of \(text.count) characters)"
    }

    static func duration(_ seconds: Double) -> String {
        let number = seconds == seconds.rounded()
            ? String(Int(seconds)) : String(format: "%g", seconds)
        return number + (seconds == 1 ? " second" : " seconds")
    }

    public var message: String {
        switch self {
        case .notAuthorized(let access):
            return Self.accessMessage(access)

        case .missingArgument(let name):
            return "Missing required argument '\(name)'."

        case .unknownArgument(let name, let tool, let taken):
            let list = taken.isEmpty ? "It takes no arguments." : "It takes: \(taken.joined(separator: ", "))."
            return "'\(ToolStandard.echo(name))' is not an argument of \(tool). \(list)"

        case .badArgument(let name, let reason):
            return "Argument '\(name)' is not valid: \(reason)"

        case .badDate(let argument, let value):
            return """
                Argument '\(argument)' is not a date this server accepts, or names a day \
                or a time that does not exist: '\(ToolStandard.echo(value))'

                Use one of:
                \(DateParsing.acceptedForms)

                from_date and to_date are both inclusive: to_date covers the whole day, \
                minute or second it names.
                """

        case .endBeforeStart:
            return """
                'to_date' ends before 'from_date' begins. Give a range that starts before \
                it ends, or leave one of them out: from_date alone runs to the newest \
                message, to_date alone from the oldest. Each takes one of:
                \(DateParsing.acceptedForms)
                """

        case .conversationNotFound(let id):
            return """
                No conversation exists with id \(id).

                Conversation ids are chat.ROWID in the local database — local to this Mac,
                and reassigned if Messages is restored from a backup. Call
                messages_list_conversations again rather than reusing an id from an earlier
                conversation.
                """

        case .messageNotFound(let id):
            return "No message exists with id \(id). Message ids are row ids in the local Messages database: take one from messages_get_conversation or messages_search again."

        case .confirmationRequired(let action):
            return """
                \(action) requires confirm=true.

                A sent message CANNOT BE RECALLED. Show the recipient and the exact text to
                the person, get their agreement, and only then call again with confirm=true.
                """

        case .nameMismatch(let kind, let expected, let present):
            return """
                The \(kind) is named '\(ToolStandard.echo(present))', not '\(ToolStandard.echo(expected))'. Nothing was sent.

                expected_name is compared ignoring letter case and surrounding spaces. It is the name as Messages shows it: the 'name' of the participant or chat, or when Messages holds none, the participant's handle, or for a chat the names of its participants (each one's name, else its handle) joined with ", ". If the id is the one meant, pass the name shown here; if not, look for the right recipient again.
                """

        case .fileNotSendable(let given, let reason):
            return """
                Argument 'file' is not a file this server sends: '\(ToolStandard.echo(given))' \(reason). Nothing was sent.

                Only a regular file in a folder the person chose, or an attachment of Messages itself inside ~/Library/Messages/Attachments, is sent.
                """

        case .fileOutsideFolders(let reason):
            return """
                \(reason) Nothing was sent.

                An attachment of Messages itself inside ~/Library/Messages/Attachments can be sent without choosing a folder.
                """

        case .messageTooLong(let characters, let maximum):
            return """
                The message is \(characters) characters; the maximum is \(maximum).

                This is a guard, not a protocol limit. Something this long arriving on
                someone's phone is more likely to be a runaway than a message. Shorten it,
                or send it in parts that were each meant to be sent.
                """

        case .notAvailable(let state):
            return Self.availabilityMessage(state)

        case .containerNotFound(let kind, let id):
            return """
                Messages holds no \(kind) with id '\(ToolStandard.echo(id))'.

                Ids come from messages_list_\(kind == "chat" ? "chats" : "accounts") and \
                change when Messages signs out or is restored: list again rather than reusing \
                one from an earlier conversation.
                """

        case .sendTargetNotFound(let kind, let id):
            return """
                Messages holds no \(kind) with id '\(ToolStandard.echo(id))'. Nothing was sent.

                Messages' send command takes a participant or a chat that Messages already \
                lists: copy the id exactly from messages_list_\(kind)s. It cannot address a \
                new phone number or address.
                """

        case .ambiguousIdentifier(let kind, let id, let matches):
            return """
                Messages holds \(matches) \(kind)s with id '\(ToolStandard.echo(id))', so \
                none was chosen.

                An id names one object; list again with messages_list_\(kind)s and use a \
                different one.
                """

        case .recipientNotVerified(let kind, let attempts):
            return """
                Messages lists a \(kind) with that id, but no way of reaching it could be read back \
                as the same id, so no \(kind) was chosen and no event that changes anything was given.

                Tried: \(attempts.isEmpty ? "nothing" : attempts.joined(separator: "; ")).
                """

        case .readFailed(let property, let number, let detail):
            return """
                Messages did not give '\(property)': it answered the read with Apple event error \
                \(number)\(detail.map { ": \(Self.detail($0))" } ?? "").

                The value is not empty, it could not be read, so nothing is shown for it. \
                Nothing was changed.
                """

        case .unexpectedReply(let detail):
            return """
                Messages answered with something this server does not understand: \
                \(Self.detail(detail))

                Nothing is shown for it rather than a guess. Nothing was changed.
                """

        case .eventFailed(let number, let detail):
            return """
                Messages did not carry out an Apple event (error \(number))\
                \(detail.map { ": \(Self.detail($0))" } ?? "").

                A tool that only reads changed nothing. Check that Messages is running and \
                answering, then call again.
                """

        case .sendNotConfirmed(let number, let detail):
            return """
                THE MESSAGE MAY OR MAY NOT HAVE BEEN SENT. The send command ended with Apple \
                event error \(number)\(detail.map { ": \(Self.detail($0))" } ?? ""), and nothing \
                tells whether Messages had already handed the message on.

                Look at the conversation in Messages (messages_get_conversation shows the \
                history once Messages has written it) before trying again, so nobody receives \
                the same thing twice. This server never repeats a send by itself.
                """

        case .nothingSent(let reason):
            return """
                Nothing was sent: the recipient could not be confirmed before the send command \
                was given.

                \(Self.detail(reason))
                """

        case .noFolderChosen:
            return ChosenFolders.noneChosen(prefix: "messages")

        case .chosenFolderMissing(let path):
            return """
                There is no folder at \(ToolStandard.echo(path)), the one the person chose last, so nothing was copied.

                Attachments are copied into the folder chosen last. Call messages_choose_folder so that the person can choose another, then repeat this call.
                """

        case .schemaUnsupported(let table, let missing):
            return """
                The Messages database is not the shape this server understands: table
                '\(table)' has no column \(missing.map { "'\($0)'" }.joined(separator: ", ")).

                This schema is private and undocumented, and Apple changes it between
                releases. That is a bug in this server, not something to configure — the
                columns it depends on are pinned in its test suite, and one of them has
                moved.
                """

        case .storeFailure(let detail):
            return "The Messages database returned an error: \(Self.detail(detail))"

        case .aliasNotFollowed(let problem):
            return FinderAlias.explanation(of: problem, chooser: "messages" + ChosenFolders.toolSuffix)

        case .unknownTool(let name):
            return "'\(ToolStandard.echo(name))' is not a tool of this server."

        case .timedOut(let seconds, let effect):
            let consequence: String
            switch effect {
            case .sends:
                consequence = """
                    THE MESSAGE MAY OR MAY NOT HAVE BEEN SENT. Messages was still working on \
                    it when this call gave up. Check the conversation in Messages before \
                    trying again, so nobody receives the same thing twice.
                    """
            case .exports:
                consequence = """
                    Some files may already have been copied. Look in the folder chosen last before \
                    trying again: a second call copies them again under the next free name.
                    """
            case .reads:
                consequence = """
                    This tool only reads, so nothing was changed. Ask for less: a lower \
                    limit, or a search narrowed by conversation_id, participant_address, from_date or \
                    to_date. messages_status says whether the database and Messages still \
                    answer at all.
                    """
            case .dictionaryReads:
                consequence = """
                    This tool only reads, so nothing was changed. Messages may be busy or \
                    holding a very large list: try again, give account_id or chat_id where the \
                    tool takes one, and ask for a lower limit. messages_status says whether \
                    Messages still answers at all.
                    """
            }
            return """
                The call did not finish within \(Self.duration(seconds)) and was abandoned.

                \(consequence)
                """
        }
    }

    static func availabilityMessage(_ state: ScriptingAvailability) -> String {
        switch state {
        case .ready:
            return "Messages is running and automation is permitted."
        case .notInstalled:
            return "Messages.app was not found on this Mac, so there is nothing to talk to."
        case .notRunning:
            return """
                Messages is not running.

                This server never launches it. If the tool workspace_open_application is available, call it with bundleIdentifier com.apple.MobileSMS and repeat this call; otherwise ask the person to open Messages.
                """
        case .consentNotGranted:
            return """
                Automation permission for Messages has not been asked for yet.

                macOS raises the dialog the first time this server sends Messages an Apple \
                event: approve "apple-messages-mcp wants to control Messages".
                """
        case .automationDenied:
            return """
                Automation permission for Messages is denied.

                Grant it in:
                  System Settings → Privacy & Security → Automation → apple-messages-mcp → Messages
                """
        }
    }

    static let grantSteps = """
          macOS 27.3 or later: System Settings → Privacy & Security → Files & Folders → + →
          add "apple-messages-mcp". Then, inside its entry, + → add only this folder:
          ~/Library/Messages
          It takes effect at once.
          Earlier versions: Full Disk Access → + → add "apple-messages-mcp" and restart Claude
          Desktop; they can only grant the whole disk.
        """

    static func accessMessage(_ access: DatabaseAccess) -> String {
        switch access {
        case .granted:
            return "granted; the Messages database is readable."

        case .denied:
            return """
                No access to the Messages database: macOS refused to open it.

                macOS protects ~/Library/Messages. Unlike Calendars or Contacts there is no
                consent dialog for it and no Info.plist key that can ask — access is granted
                by hand, once, and it cannot be requested by any process:

                \(Self.grantSteps)

                The binary to add is the one Claude Desktop runs, under
                  ~/Library/Application Support/Claude/Claude Extensions/
                Call messages_status to print the exact path this process was launched from.
                """

        case .missing(let path):
            return """
                No Messages database at \(path).

                Either Messages has never been used on this Mac, or the file has been moved.
                Nothing here can create it — open Messages, sign in, and let it write its
                own store.

                Note that a missing file and a forbidden one look alike from outside: if
                access has not been granted, the parent directory cannot even be listed.
                """

        case .failed(let detail):
            return """
                Could not open the Messages database: \(Self.detail(detail))

                Messages holds it open with a write-ahead log, which this server reads but
                never writes — it opens the file read-only, and a read-only reader in WAL
                mode does not block the app. An error here means something else: a corrupt
                file, a database written by a newer SQLite than this binary links against, or
                a -shm index file this process is not allowed to map.
                """
        }
    }
}
