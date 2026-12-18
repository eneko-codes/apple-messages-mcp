import Foundation

public struct MessagesSession: Sendable {
    public let connection: any MessagesConnection
    public let eventTimeout: Duration

    public static let defaultEventTimeout = Duration.seconds(25)

    public init(
        connection: any MessagesConnection, eventTimeout: Duration = MessagesSession.defaultEventTimeout
    ) {
        self.connection = connection
        self.eventTimeout = eventTimeout
    }

    var eventSeconds: Double {
        Double(eventTimeout.components.seconds) + Double(eventTimeout.components.attoseconds) / 1e18
    }

    @discardableResult
    func send(_ event: ScriptEvent) async throws -> EventValue {
        try Task.checkCancellation()
        return try await connection.send(event, timeout: eventTimeout)
    }

    func get(_ target: Specifier) async throws -> EventValue {
        try await send(MessagesTerms.Commands.get.event(direct: .specifier(target)))
    }

    func read(_ definition: PropertyDefinition, of target: Specifier) async throws -> EventValue {
        do {
            return try await get(target.property(definition.code))
        } catch let failure as EventFailure where !failure.messagesIsLost {
            throw ToolError.readFailed(
                property: definition.name, number: failure.number, detail: failure.message)
        }
    }

    func column(_ definition: PropertyDefinition, of elements: Specifier, count expected: Int? = nil)
        async throws -> [EventValue]
    {
        let items: [EventValue]
        switch try await read(definition, of: elements) {
        case .list(let found): items = found
        case .missing: items = expected == 1 ? [.missing] : []
        case let single: items = [single]
        }
        if let expected, items.count != expected {
            throw ToolError.unexpectedReply(
                "'\(definition.name)' came back for \(items.count) objects where \(expected) were asked.")
        }
        return items
    }

    func resolved(_ reply: EventValue, kind: String) throws -> Specifier {
        guard case .specifier(let found) = reply else {
            throw ToolError.unexpectedReply("a \(kind) came back as \(reply.typeName) where an object was expected.")
        }
        return found
    }

    func objects(_ container: Specifier, _ kind: Code, name: String, count expected: Int) async throws
        -> [Specifier]
    {
        let reply = try await get(container.every(kind))
        let found: [EventValue]
        switch reply {
        case .list(let items): found = items
        case .missing: found = []
        case let single: found = [single]
        }
        guard found.count == expected else {
            throw ToolError.unexpectedReply("Messages named \(found.count) \(name)s where \(expected) were asked.")
        }
        return try found.map { try resolved($0, kind: name) }
    }

    func failure(_ failure: EventFailure) -> ToolError {
        if failure.number == EventFailure.timedOut {
            return .timedOut(seconds: eventSeconds, effect: .dictionaryReads)
        }
        return .eventFailed(number: failure.number, detail: failure.message.map { ToolStandard.echo($0) })
    }
}

extension EventValue {
    var typeName: String {
        switch self {
        case .missing: return "a missing value"
        case .boolean: return "a boolean"
        case .integer: return "an integer"
        case .real: return "a real number"
        case .text: return "text"
        case .date: return "a date"
        case .file: return "a file"
        case .type: return "a type"
        case .enumerated: return "an enumerator"
        case .list: return "a list"
        case .record: return "a record"
        case .specifier: return "an object"
        case .data(let code, let bytes): return "\(bytes.count) bytes of type '\(code)'"
        }
    }
}

extension PropertyDefinition {
    func unexpected(_ value: EventValue) -> ToolError {
        .unexpectedReply("'\(name)' came back as \(value.typeName) where a different type was expected.")
    }

    func optionalText(_ value: EventValue) throws -> String? {
        switch value {
        case .text(let text): return text
        case .missing: return nil
        default: throw unexpected(value)
        }
    }

    func integer(_ value: EventValue) throws -> Int {
        switch value {
        case .missing: return 0
        default:
            guard let number = value.integerValue else { throw unexpected(value) }
            return number
        }
    }

    func boolean(_ value: EventValue) throws -> Bool {
        switch value {
        case .missing: return false
        case .boolean(let flag): return flag
        default: throw unexpected(value)
        }
    }

    func date(_ value: EventValue) throws -> Date? {
        switch value {
        case .missing: return nil
        case .date(let moment): return moment.timeIntervalSince1970 < 0 ? nil : moment
        default: throw unexpected(value)
        }
    }

    func path(_ value: EventValue) throws -> String? {
        switch value {
        case .missing: return nil
        case .file(let path), .text(let path): return path
        default: throw unexpected(value)
        }
    }

    func choice(_ value: EventValue) throws -> String {
        guard case .choice(let enumeration) = kind else { preconditionFailure("'\(name)' is not an enumeration") }
        switch value {
        case .missing: return ""
        case .enumerated(let code), .type(let code): return enumeration.name(for: code) ?? code.description
        default: throw unexpected(value)
        }
    }

    func reference(_ value: EventValue) throws -> Specifier? {
        switch value {
        case .missing: return nil
        case .specifier(let found): return found
        default: throw unexpected(value)
        }
    }
}
