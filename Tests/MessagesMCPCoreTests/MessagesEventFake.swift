import Foundation
import Synchronization

@testable import MessagesMCPCore

func describe(_ value: EventValue) -> String {
    switch value {
    case .text(let text): return "\"\(text)\""
    case .integer(let number): return "\(number)"
    case .real(let number): return "\(number)"
    case .boolean(let flag): return "\(flag)"
    case .enumerated(let code): return "\(code)"
    case .date(let moment): return "date \(Int(moment.timeIntervalSince1970))"
    case .specifier(let specifier): return describe(specifier)
    case .type(let code): return "type \(code)"
    case .file(let path): return "file \(path)"
    case .list(let items): return "{" + items.map(describe).joined(separator: ", ") + "}"
    case .missing: return "missing"
    default: return "?"
    }
}

func describe(_ specifier: Specifier) -> String {
    switch specifier {
    case .application:
        return "app"
    case .property(let code, let container):
        return "\(describe(container)).\(code)"
    case .element(let kind, let selector, let container):
        let chosen: String
        switch selector {
        case .index(let position): chosen = "[\(position)]"
        case .range(let first, let last): chosen = "[\(first):\(last)]"
        case .all: chosen = "[*]"
        case .name(let name): chosen = "[\"\(name)\"]"
        case .identifier(let value): chosen = "[id \(describe(value))]"
        }
        return "\(describe(container)).\(kind)\(chosen)"
    }
}

func isIdentifierOnApplication(_ specifier: Specifier, of kind: Code) -> Bool {
    if case .property(_, let container) = specifier { return isIdentifierOnApplication(container, of: kind) }
    if case .element(kind, .identifier, .application) = specifier { return true }
    return false
}

func isParticipantsOfAnAccount(_ specifier: Specifier) -> Bool {
    if case .property(_, let container) = specifier { return isParticipantsOfAnAccount(container) }
    if case .element(MessagesTerms.participant, .all, .element(MessagesTerms.account, _, _)) = specifier {
        return true
    }
    return false
}

func isChained(_ specifier: Specifier) -> Bool {
    switch specifier {
    case .application: return false
    case .property(_, let container):
        if case .property = container { return true }
        return isChained(container)
    case .element(_, _, let container):
        if case .property = container { return true }
        return isChained(container)
    }
}

func containsRange(_ specifier: Specifier) -> Bool {
    switch specifier {
    case .application: return false
    case .property(_, let container): return containsRange(container)
    case .element(_, let selector, let container):
        if case .range = selector { return true }
        return containsRange(container)
    }
}

final class FakeMessagesConnection: MessagesConnection, @unchecked Sendable {
    typealias Reply = Result<EventValue, EventFailure>

    private let state = Mutex<State>(State())

    struct State {
        var events: [ScriptEvent] = []
        var scripts: [String: [Reply]] = [:]
        var availability = ScriptingAvailability.ready
        var isHeld = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var inFlight = 0
    }

    var events: [ScriptEvent] { state.withLock { $0.events } }

    func availability() -> ScriptingAvailability { state.withLock { $0.availability } }

    func setAvailability(_ value: ScriptingAvailability) { state.withLock { $0.availability = value } }

    func hold() { state.withLock { $0.isHeld = true } }

    func release() {
        let waiting = state.withLock { state in
            state.isHeld = false
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    func untilHeld() async {
        while state.withLock({ $0.waiting.isEmpty }) { await Task.yield() }
    }

    func untilIdle() async {
        while state.withLock({ $0.inFlight > 0 }) { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
    }

    private func held() async {
        await withCheckedContinuation { continuation in
            let isHeld = state.withLock { state in
                if state.isHeld { state.waiting.append(continuation) }
                return state.isHeld
            }
            if !isHeld { continuation.resume() }
        }
    }

    func answer(_ key: String, _ value: EventValue) { state.withLock { $0.scripts[key] = [.success(value)] } }

    func answers(_ key: String, _ values: [EventValue]) {
        state.withLock { $0.scripts[key] = values.map { .success($0) } }
    }

    func fail(_ key: String, _ failure: EventFailure) { state.withLock { $0.scripts[key] = [.failure(failure)] } }

    func key(_ event: ScriptEvent) -> String {
        let verb = event.eventID == "getd" ? "get" : "\(event.eventClass)\(event.eventID)"
        guard let direct = event.directObject else { return verb }
        return "\(verb) \(describe(direct))"
    }

    func send(_ event: ScriptEvent, timeout: Duration) async throws -> EventValue {
        state.withLock { $0.inFlight += 1 }
        defer { state.withLock { $0.inFlight -= 1 } }
        await held()
        let outcome: Reply = state.withLock { state in
            state.events.append(event)
            let name = key(event)
            if let direct = event.directObject, case .specifier(let target) = direct {
                if containsRange(target) { return .failure(EventFailure(number: -1708, message: nil)) }
                if isChained(target) { return .failure(EventFailure(number: EventFailure.noSuchObject, message: nil)) }
                if case .property = target, isParticipantsOfAnAccount(target) {
                    return .failure(EventFailure(number: -10000, message: nil))
                }
                if case .property = target, isIdentifierOnApplication(target, of: MessagesTerms.participant) {
                    return .failure(EventFailure(number: EventFailure.noSuchObject, message: nil))
                }
            }
            guard var queue = state.scripts[name], !queue.isEmpty else {
                return .failure(EventFailure(number: EventFailure.noSuchObject, message: nil))
            }
            let next = queue.count > 1 ? queue.removeFirst() : queue[0]
            state.scripts[name] = queue
            return next
        }
        return try outcome.get()
    }

    func sent(_ name: String) -> [ScriptEvent] { events.filter { key($0) == name } }

    func sentCommands() -> [ScriptEvent] { events.filter { $0.eventID == MessagesTerms.Commands.send.eventID } }
}

enum Scripted {
    static func account(_ id: String) -> Specifier {
        .element(MessagesTerms.account, .identifier(.text(id)), .application)
    }

    static func participant(_ id: String) -> Specifier {
        .element(MessagesTerms.participant, .identifier(.text(id)), .application)
    }

    static func chat(_ id: String) -> Specifier {
        .element(MessagesTerms.chat, .identifier(.text(id)), .application)
    }

    static func every(_ kind: Code, in container: Specifier = .application) -> Specifier {
        container.every(kind)
    }

    static func read(_ definition: PropertyDefinition, of target: Specifier) -> String {
        "get " + describe(target.property(definition.code))
    }

    static func answer(
        _ connection: FakeMessagesConnection, _ definition: PropertyDefinition, of target: Specifier,
        _ values: [EventValue]
    ) {
        connection.answer(read(definition, of: target), .list(values))
    }

    static func objects(
        _ connection: FakeMessagesConnection, kind: Code, in container: Specifier = .application,
        _ specifiers: [Specifier]
    ) {
        connection.answer("get " + describe(container.every(kind)), .list(specifiers.map { .specifier($0) }))
    }

    static func text(_ values: String?...) -> [EventValue] {
        values.map { $0.map(EventValue.text) ?? .missing }
    }

    static func prepareAccounts(_ connection: FakeMessagesConnection, ids: [String]) {
        let every = Scripted.every(MessagesTerms.account)
        answer(connection, MessagesTerms.identifier, of: every, ids.map { .text($0) })
        let table = MessagesTerms.accountProperties
        answer(connection, table[1], of: every, ids.map { .text("Description \($0)") })
        answer(connection, table[2], of: every, ids.map { _ in .boolean(true) })
        answer(connection, table[3], of: every, ids.map { _ in .enumerated("conn") })
        answer(connection, table[4], of: every, ids.map { _ in .enumerated("sims") })
    }

    static func prepareParticipants(
        _ connection: FakeMessagesConnection, in container: Specifier = .application, ids: [String],
        accounts: [Specifier?]
    ) {
        let every = container.every(MessagesTerms.participant)
        let table = MessagesTerms.participantProperties
        answer(connection, MessagesTerms.identifier, of: every, ids.map { .text($0) })
        answer(connection, table[1], of: every, accounts.map { $0.map { .specifier($0) } ?? .missing })
        answer(connection, table[2], of: every, ids.map { .text("Name \($0)") })
        answer(connection, table[3], of: every, ids.map { .text("+1212555\($0.suffix(4))") })
        answer(connection, table[4], of: every, ids.map { _ in .missing })
        answer(connection, table[5], of: every, ids.map { _ in .missing })
        answer(connection, table[6], of: every, ids.map { _ in .missing })
    }

    static func prepareAccountIdentifier(_ connection: FakeMessagesConnection, _ id: String) {
        connection.answer(read(MessagesTerms.identifier, of: account(id)), .text(id))
        connection.answer(read(MessagesTerms.accountDescription, of: account(id)), .text("Description \(id)"))
    }

    static func prepareParticipantRecipient(
        _ connection: FakeMessagesConnection, ids: [String], account: Specifier = Scripted.account("A1"),
        readBack: [String: String] = [:]
    ) {
        let every = Scripted.every(MessagesTerms.participant)
        answer(connection, MessagesTerms.identifier, of: every, ids.map { .text($0) })
        answer(connection, MessagesTerms.handle, of: every, ids.map { .text("+1212555\($0)") })
        answer(connection, MessagesTerms.participantAccount, of: every, ids.map { _ in .specifier(account) })
        for id in ids {
            connection.answer(
                read(MessagesTerms.identifier, of: recipient(id, in: account)), .text(readBack[id] ?? id))
            connection.answer(read(MessagesTerms.name, of: recipient(id, in: account)), .text("Name \(id)"))
        }
    }

    static func recipient(_ id: String, in account: Specifier = Scripted.account("A1")) -> Specifier {
        .element(MessagesTerms.participant, .name("+1212555\(id)"), account)
    }

    static func prepareLookup(
        _ connection: FakeMessagesConnection, kind: Code, ids: [String]
    ) {
        let every = Scripted.every(kind)
        answer(connection, MessagesTerms.identifier, of: every, ids.map { .text($0) })
        for (position, id) in ids.enumerated() {
            let element = Specifier.application.element(kind, position + 1)
            let found = Specifier.element(kind, .identifier(.text(id)), .application)
            connection.answer("get " + describe(element), .specifier(found))
            connection.answer(read(MessagesTerms.identifier, of: found), .text(id))
            connection.answer(read(MessagesTerms.name, of: found), .text("Chat \(id)"))
        }
    }
}
