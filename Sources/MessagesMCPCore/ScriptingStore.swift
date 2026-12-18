import Foundation

public protocol MessagesScripting: Sendable {
    func availability() -> ScriptingAvailability

    func accounts(offset: Int, limit: Int) async throws -> ScriptingPage<AccountRecord>

    func participants(accountID: String?, chatID: String?, offset: Int, limit: Int) async throws
        -> ScriptingPage<ParticipantRecord>

    func chats(accountID: String?, offset: Int, limit: Int) async throws -> ScriptingPage<ChatRecord>

    func fileTransfers(offset: Int, limit: Int) async throws -> ScriptingPage<FileTransferRecord>

    func send(_ content: OutgoingContent, to target: SendTarget, expectedName: String) async throws
        -> SendReceipt
}
