import Foundation

public protocol MessageStore: Sendable {
    func access() -> DatabaseAccess

    func status() async throws -> StoreStatus

    func conversations(query: String?, limit: Int, offset: Int) async throws -> ConversationPage

    func conversation(id: Int64, limit: Int, offset: Int) async throws -> MessagePage

    func message(id: Int64) async throws -> MessageDetail?

    func search(_ filter: MessageFilter, limit: Int, offset: Int) async throws -> MessagePage

    func attachments(messageIDs: [Int64]) async throws -> [AttachmentRecord]

    func exportAttachments(attachmentIDs: [Int64], deadline: Date) async throws
        -> [AttachmentExportResult]
}
