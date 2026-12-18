import Foundation

public enum MessagesMCPServer {

    public static let name = "apple-messages-mcp"
    public static let version = "1.0.0"

    public static let instructions = """
        Messages on this Mac, by two routes. Accounts, participants, chats and file transfers, and sending, go through Messages' scripting dictionary by Apple events; Messages must be running, and this server never launches it. The history (conversations, messages, attachments and their export) is read from Messages' private database, ~/Library/Messages/chat.db, which has no public interface and which macOS lets a program open only by a grant in System Settings, Privacy & Security, Files & Folders.

        Conversations, chats, participants, accounts and attachments are shown by the name a person knows beside their id. Sending needs expected_name, the recipient's name as Messages shows it, and confirm=true; it cannot be undone, and a file is sent only from ~/Downloads or Messages' own attachment folder.

        Lists come in pages and say, in their first lines, what they left out and what to pass for the rest. A message's text is shown on one line of at most \(Configuration.textWidth) characters. A call that has not finished after \(MessageTools.defaultTimeout.components.seconds) seconds is abandoned; for a send, the message may still have gone out.
        """

    public static func run(
        store: any MessageStore = SystemMessageStore(),
        scripting: any MessagesScripting = EventMessagesScripting()
    ) async {
        Diagnostics.started(version: version)
        await serveStandardStreams(
            handler: handler(
                tools: MessageTools(store: store, scripting: scripting), log: CallLog(server: name).append))
    }

    public static func handler(tools: MessageTools, log: @escaping @Sendable (String) -> Void) -> MCPHandler {
        MCPHandler(
            name: name, version: version, instructions: instructions,
            catalog: ToolCatalog.all(), tools: tools, log: log)
    }
}
