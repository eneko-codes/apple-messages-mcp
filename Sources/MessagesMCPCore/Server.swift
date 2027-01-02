import Foundation

public enum MessagesMCPServer {

    public static let name = "apple-messages-mcp"
    public static let version = "3.1.0"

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
            name: name, version: version,
            catalog: ToolCatalog.all(), tools: FolderChoosing(tools, server: name), log: log)
    }
}
