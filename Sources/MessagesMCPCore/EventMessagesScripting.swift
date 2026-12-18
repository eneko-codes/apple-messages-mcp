import Foundation

public struct EventMessagesScripting: MessagesScripting {
    let session: MessagesSession
    let listingLimit: Duration

    public static let defaultListingLimit = Duration.seconds(Configuration.scriptingSeconds)

    public init(
        connection: any MessagesConnection = SystemMessagesConnection(),
        eventTimeout: Duration = MessagesSession.defaultEventTimeout,
        listingLimit: Duration = EventMessagesScripting.defaultListingLimit
    ) {
        session = MessagesSession(connection: connection, eventTimeout: eventTimeout)
        self.listingLimit = listingLimit
    }

    public func availability() -> ScriptingAvailability {
        session.connection.availability()
    }

    func perform<Result>(_ body: () async throws -> Result) async throws -> Result {
        do {
            return try await body()
        } catch let failure as EventFailure {
            let now = availability()
            if now.blocksCalls { throw ToolError.notAvailable(now) }
            throw session.failure(failure)
        }
    }

    final class Table {
        let definitions: [PropertyDefinition]
        var values: [String: [EventValue]] = [:]
        var failed: [String: Int] = [:]
        let container: Specifier
        let kind: Code
        let kindName: String
        let count: Int
        var elements: [Specifier]?

        init(
            _ definitions: [PropertyDefinition], container: Specifier, kind: Code, kindName: String,
            count: Int
        ) {
            self.definitions = definitions
            self.container = container
            self.kind = kind
            self.kindName = kindName
            self.count = count
        }
    }

    func identifiers(of elements: Specifier) async throws -> [EventValue] {
        try await session.column(MessagesTerms.identifier, of: elements)
    }

    func table(
        _ definitions: [PropertyDefinition], in container: Specifier, kind: Code, kindName: String,
        identifiers first: [EventValue]
    ) async throws -> Table {
        let table = Table(
            definitions, container: container, kind: kind, kindName: kindName, count: first.count)
        table.values[definitions[0].key] = first
        for definition in definitions.dropFirst() {
            do {
                table.values[definition.key] = try await session.column(
                    definition, of: container.every(kind), count: first.count)
            } catch ToolError.readFailed(_, let number, _) {
                table.failed[definition.key] = number
            }
        }
        return table
    }

    func cell(_ table: Table, _ definition: PropertyDefinition, _ row: Int) async throws
        -> (value: EventValue, failure: Int?)
    {
        guard table.failed[definition.key] != nil else {
            return (table.values[definition.key]?[row] ?? .missing, nil)
        }
        if table.elements == nil {
            table.elements = try await session.objects(
                table.container, table.kind, name: table.kindName, count: table.count)
        }
        do {
            return (try await session.read(definition, of: table.elements![row]), nil)
        } catch ToolError.readFailed(_, let number, _) {
            return (.missing, number)
        }
    }

    func typed<Value>(
        _ table: Table, _ definition: PropertyDefinition, _ row: Int, _ unread: inout [String: Int],
        _ convert: (PropertyDefinition, EventValue) throws -> Value
    ) async throws -> Value {
        let (value, failure) = try await cell(table, definition, row)
        if let failure { unread[definition.key] = failure }
        return try convert(definition, value)
    }

    struct Reference: Equatable {
        var id: String?
        var name: String?
    }

    func presentName(of reference: Specifier, preferring names: [PropertyDefinition]) async throws -> String? {
        for definition in names {
            let text = try definition.optionalText(try await session.read(definition, of: reference))
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return nil
    }

    func reference(
        _ table: Table, _ definition: PropertyDefinition, _ row: Int, names: [PropertyDefinition],
        _ unread: inout [String: Int], known: inout [(Specifier, Reference)]
    ) async throws -> Reference {
        let (value, failure) = try await cell(table, definition, row)
        if let failure {
            unread[definition.key] = failure
            return Reference()
        }
        let specifier: Specifier?
        do {
            specifier = try definition.reference(value)
        } catch ToolError.readFailed(_, let number, _) {
            unread[definition.key] = number
            return Reference()
        }
        guard let specifier else { return Reference() }
        if let hit = known.first(where: { $0.0 == specifier }) { return hit.1 }
        var found = Reference()
        do {
            found.id = try MessagesTerms.identifier.optionalText(
                try await session.read(MessagesTerms.identifier, of: specifier))
        } catch ToolError.readFailed(_, let number, _) {
            unread[definition.key] = number
        }
        do {
            found.name = try await presentName(of: specifier, preferring: names)
        } catch ToolError.readFailed(_, let number, _) {
            unread[definition.key + "Name"] = number
        }
        known.append((specifier, found))
        return found
    }

    static func window(_ total: Int, offset: Int, limit: Int) -> Range<Int> {
        guard offset < total else { return total..<total }
        return offset..<min(total, offset + limit)
    }

    func lookup(
        _ kind: Code, named kindName: String, id: String, notFound: ToolError
    ) async throws -> Specifier {
        let every = Specifier.application.every(kind)
        var positions: [Int] = []
        for (position, value) in try await identifiers(of: every).enumerated() {
            if try MessagesTerms.identifier.optionalText(value) == id { positions.append(position + 1) }
        }
        guard let position = positions.first else { throw notFound }
        guard positions.count == 1 else {
            throw ToolError.ambiguousIdentifier(kind: kindName, id: id, matches: positions.count)
        }
        let element = try session.resolved(
            try await session.get(Specifier.application.element(kind, position)), kind: kindName)
        let confirmed = try MessagesTerms.identifier.optionalText(
            try await session.read(MessagesTerms.identifier, of: element))
        guard confirmed == id else {
            throw ToolError.recipientNotVerified(kind: kindName, attempts: ["the id read back was another one"])
        }
        return element
    }

    func participantRecipient(_ id: String) async throws -> (specifier: Specifier, handle: String) {
        let every = Specifier.application.every(MessagesTerms.participant)
        let ids = try await identifiers(of: every)
        var positions: [Int] = []
        for (position, value) in ids.enumerated() {
            if try MessagesTerms.identifier.optionalText(value) == id { positions.append(position) }
        }
        guard let position = positions.first else {
            throw ToolError.sendTargetNotFound(kind: "participant", id: id)
        }
        guard positions.count == 1 else {
            throw ToolError.ambiguousIdentifier(kind: "participant", id: id, matches: positions.count)
        }
        let handles = try await session.column(MessagesTerms.handle, of: every, count: ids.count)
        let accounts = try await session.column(MessagesTerms.participantAccount, of: every, count: ids.count)
        guard
            let handle = try MessagesTerms.handle.optionalText(handles[position]),
            let account = try MessagesTerms.participantAccount.reference(accounts[position])
        else {
            throw ToolError.recipientNotVerified(
                kind: "participant", attempts: ["the participant has no handle or no account to be reached by"])
        }
        let candidate = Specifier.element(MessagesTerms.participant, .name(handle), account)
        let confirmed: String?
        do {
            confirmed = try MessagesTerms.identifier.optionalText(
                try await session.read(MessagesTerms.identifier, of: candidate))
        } catch ToolError.readFailed(_, let number, _) {
            throw ToolError.recipientNotVerified(
                kind: "participant", attempts: ["by its handle in its account: error \(number)"])
        }
        guard confirmed == id else {
            throw ToolError.recipientNotVerified(
                kind: "participant", attempts: ["by its handle in its account: the id read back was another one"])
        }
        return (candidate, handle)
    }

    func account(_ id: String) async throws -> Specifier {
        try await lookup(
            MessagesTerms.account, named: "account", id: id,
            notFound: .containerNotFound(kind: "account", id: id))
    }

    func chat(_ id: String) async throws -> Specifier {
        try await lookup(
            MessagesTerms.chat, named: "chat", id: id, notFound: .containerNotFound(kind: "chat", id: id))
    }

    public func accounts(offset: Int, limit: Int) async throws -> ScriptingPage<AccountRecord> {
        try await perform {
            let every = Specifier.application.every(MessagesTerms.account)
            let ids = try await identifiers(of: every)
            let shown = Self.window(ids.count, offset: offset, limit: limit)
            guard !shown.isEmpty else { return ScriptingPage(rows: [], total: ids.count) }
            let table = MessagesTerms.accountProperties
            let found = try await self.table(
                table, in: .application, kind: MessagesTerms.account, kindName: "account", identifiers: ids)
            var rows: [AccountRecord] = []
            for row in shown {
                var unread: [String: Int] = [:]
                rows.append(
                    AccountRecord(
                        id: try table[0].optionalText(ids[row]),
                        description: try await typed(found, table[1], row, &unread) { try $0.optionalText($1) },
                        enabled: try await typed(found, table[2], row, &unread) { try $0.boolean($1) },
                        connectionStatus: try await typed(found, table[3], row, &unread) { try $0.choice($1) },
                        serviceType: try await typed(found, table[4], row, &unread) { try $0.choice($1) },
                        unread: unread))
            }
            return ScriptingPage(rows: rows, total: ids.count)
        }
    }

    public func participants(accountID: String?, chatID: String?, offset: Int, limit: Int)
        async throws -> ScriptingPage<ParticipantRecord>
    {
        try await perform {
            var container = Specifier.application
            if let chatID {
                container = try await chat(chatID)
            } else if let accountID {
                _ = try await account(accountID)
            }
            let ids = try await identifiers(of: container.every(MessagesTerms.participant))
            let table = MessagesTerms.participantProperties
            let found = try await self.table(
                table, in: container, kind: MessagesTerms.participant, kindName: "participant",
                identifiers: ids)
            var known: [(Specifier, Reference)] = []
            var kept = Array(ids.indices)
            if let accountID {
                kept = []
                for row in ids.indices {
                    var unread: [String: Int] = [:]
                    let owner = try await reference(
                        found, table[1], row, names: [MessagesTerms.accountDescription], &unread, known: &known)
                    if let number = unread[table[1].key] {
                        throw ToolError.readFailed(property: table[1].name, number: number, detail: nil)
                    }
                    if owner.id == accountID { kept.append(row) }
                }
            }
            let shown = Self.window(kept.count, offset: offset, limit: limit).map { kept[$0] }
            let deadline = ContinuousClock.now + listingLimit
            var rows: [ParticipantRecord] = []
            for row in shown {
                if ContinuousClock.now >= deadline {
                    return ScriptingPage(rows: rows, total: kept.count, reachedDeadline: true)
                }
                var unread: [String: Int] = [:]
                let owner = try await reference(
                    found, table[1], row, names: [MessagesTerms.accountDescription], &unread, known: &known)
                rows.append(
                    ParticipantRecord(
                        id: try table[0].optionalText(ids[row]), account: owner.id, accountName: owner.name,
                        name: try await typed(found, table[2], row, &unread) { try $0.optionalText($1) },
                        handle: try await typed(found, table[3], row, &unread) { try $0.optionalText($1) },
                        firstName: try await typed(found, table[4], row, &unread) { try $0.optionalText($1) },
                        lastName: try await typed(found, table[5], row, &unread) { try $0.optionalText($1) },
                        fullName: try await typed(found, table[6], row, &unread) { try $0.optionalText($1) },
                        unread: unread))
            }
            return ScriptingPage(rows: rows, total: kept.count)
        }
    }

    public func chats(accountID: String?, offset: Int, limit: Int) async throws -> ScriptingPage<ChatRecord> {
        try await perform {
            var container = Specifier.application
            if let accountID { container = try await account(accountID) }
            let ids = try await identifiers(of: container.every(MessagesTerms.chat))
            let shown = Self.window(ids.count, offset: offset, limit: limit)
            guard !shown.isEmpty else { return ScriptingPage(rows: [], total: ids.count) }
            let table = MessagesTerms.chatProperties
            let found = try await self.table(
                table, in: container, kind: MessagesTerms.chat, kindName: "chat", identifiers: ids)
            let objects = try await session.objects(container, MessagesTerms.chat, name: "chat", count: ids.count)
            let deadline = ContinuousClock.now + listingLimit
            var known: [(Specifier, Reference)] = []
            var rows: [ChatRecord] = []
            for row in shown {
                if ContinuousClock.now >= deadline {
                    return ScriptingPage(rows: rows, total: ids.count, reachedDeadline: true)
                }
                var unread: [String: Int] = [:]
                let account = try await reference(
                    found, table[2], row, names: [MessagesTerms.accountDescription], &unread, known: &known)
                let name = try await typed(found, table[1], row, &unread) { try $0.optionalText($1) }
                var references: [ChatParticipantReference] = []
                var memberCount = 0
                do {
                    let members = objects[row].every(MessagesTerms.participant)
                    let memberIDs = try await identifiers(of: members)
                    let memberHandles = try await session.column(
                        MessagesTerms.handle, of: members, count: memberIDs.count)
                    let memberNames = try await session.column(
                        MessagesTerms.name, of: members, count: memberIDs.count)
                    memberCount = memberIDs.count
                    for ((memberID, memberHandle), memberName) in zip(zip(memberIDs, memberHandles), memberNames)
                        .prefix(Configuration.participantsPerChat)
                    {
                        references.append(
                            ChatParticipantReference(
                                id: try MessagesTerms.identifier.optionalText(memberID),
                                name: try MessagesTerms.name.optionalText(memberName),
                                handle: try MessagesTerms.handle.optionalText(memberHandle)))
                    }
                } catch ToolError.readFailed(_, let number, _) {
                    unread["participants"] = number
                }
                rows.append(
                    ChatRecord(
                        id: try table[0].optionalText(ids[row]), name: name, account: account.id,
                        accountName: account.name, participantCount: memberCount, participants: references, unread: unread))
            }
            return ScriptingPage(rows: rows, total: ids.count)
        }
    }

    public func fileTransfers(offset: Int, limit: Int) async throws -> ScriptingPage<FileTransferRecord> {
        try await perform {
            let ids = try await identifiers(of: Specifier.application.every(MessagesTerms.fileTransfer))
            let shown = Self.window(ids.count, offset: offset, limit: limit)
            guard !shown.isEmpty else { return ScriptingPage(rows: [], total: ids.count) }
            let table = MessagesTerms.fileTransferProperties
            let found = try await self.table(
                table, in: .application, kind: MessagesTerms.fileTransfer, kindName: "file transfer",
                identifiers: ids)
            let deadline = ContinuousClock.now + listingLimit
            var known: [(Specifier, Reference)] = []
            var rows: [FileTransferRecord] = []
            for row in shown {
                if ContinuousClock.now >= deadline {
                    return ScriptingPage(rows: rows, total: ids.count, reachedDeadline: true)
                }
                var unread: [String: Int] = [:]
                let account = try await reference(
                    found, table[4], row, names: [MessagesTerms.accountDescription], &unread, known: &known)
                let participant = try await reference(
                    found, table[5], row, names: [MessagesTerms.name, MessagesTerms.handle], &unread,
                    known: &known)
                rows.append(
                    FileTransferRecord(
                        id: try table[0].optionalText(ids[row]),
                        name: try await typed(found, table[1], row, &unread) { try $0.optionalText($1) },
                        filePath: try await typed(found, table[2], row, &unread) { try $0.path($1) },
                        direction: try await typed(found, table[3], row, &unread) { try $0.choice($1) },
                        account: account.id, accountName: account.name, participant: participant.id,
                        participantName: participant.name,
                        fileSize: try await typed(found, table[6], row, &unread) { try $0.integer($1) },
                        fileProgress: try await typed(found, table[7], row, &unread) { try $0.integer($1) },
                        transferStatus: try await typed(found, table[8], row, &unread) { try $0.choice($1) },
                        started: try await typed(found, table[9], row, &unread) { try $0.date($1) },
                        unread: unread))
            }
            return ScriptingPage(rows: rows, total: ids.count)
        }
    }

    func recipient(_ target: SendTarget) async throws -> (specifier: Specifier, name: String) {
        switch target {
        case .participant(let id):
            let found = try await participantRecipient(id)
            let name = try await presentName(of: found.specifier, preferring: [MessagesTerms.name])
            return (found.specifier, name ?? found.handle)
        case .chat(let id):
            let found = try await lookup(
                MessagesTerms.chat, named: "chat", id: id, notFound: .sendTargetNotFound(kind: "chat", id: id))
            if let name = try await presentName(of: found, preferring: [MessagesTerms.name]) { return (found, name) }
            let members = found.every(MessagesTerms.participant)
            let handles = try await session.column(MessagesTerms.handle, of: members)
            let names = try await session.column(MessagesTerms.name, of: members, count: handles.count)
            let shown = try zip(names, handles).compactMap { name, handle -> String? in
                let named = try MessagesTerms.name.optionalText(name)
                if let named, !named.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return named }
                return try MessagesTerms.handle.optionalText(handle)
            }
            return (found, shown.joined(separator: ", "))
        }
    }

    static func beforeSending(_ error: ToolError) -> ToolError {
        switch error {
        case .timedOut, .readFailed, .unexpectedReply, .eventFailed, .ambiguousIdentifier,
            .recipientNotVerified:
            return .nothingSent(reason: error.message)
        default:
            return error
        }
    }

    public func send(_ content: OutgoingContent, to target: SendTarget, expectedName: String) async throws
        -> SendReceipt
    {
        let found: (specifier: Specifier, name: String)
        do {
            found = try await perform { try await recipient(target) }
        } catch let error as ToolError {
            throw Self.beforeSending(error)
        }
        guard Naming.same(expectedName, found.name) else {
            throw ToolError.nameMismatch(kind: target.kind, expected: expectedName, present: found.name)
        }
        let body: EventValue
        switch content {
        case .text(let text): body = .text(text)
        case .file(let path): body = .file(path)
        }
        do {
            try await session.send(
                MessagesTerms.Commands.send.event(direct: body, [("to", .specifier(found.specifier))]))
        } catch let failure as EventFailure {
            switch failure.number {
            case EventFailure.permissionRefused: throw ToolError.notAvailable(.automationDenied)
            case EventFailure.consentRequired: throw ToolError.notAvailable(.consentNotGranted)
            case EventFailure.timedOut: throw ToolError.timedOut(seconds: session.eventSeconds, effect: .sends)
            default:
                throw ToolError.sendNotConfirmed(
                    number: failure.number, detail: failure.message.map { ToolStandard.echo($0) })
            }
        }
        return SendReceipt(target: target, recipientName: found.name, content: content)
    }
}
