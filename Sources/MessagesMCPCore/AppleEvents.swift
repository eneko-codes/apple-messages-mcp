import Foundation

public struct Code: Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let raw: UInt32

    public init(raw: UInt32) {
        self.raw = raw
    }

    public init(stringLiteral value: String) {
        self.init(value)
    }

    public init(_ value: String) {
        let bytes = Array(value.utf8)
        precondition(bytes.count == 4, "a four-character code has four bytes")
        raw = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    public var description: String {
        let bytes = [24, 16, 8, 0].map { UInt8((raw >> UInt32($0)) & 0xFF) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

public enum Selector: Sendable, Equatable {
    case index(Int)
    case range(first: Int, last: Int)
    case all
    case name(String)
    case identifier(EventValue)
}

public indirect enum Specifier: Sendable, Equatable {
    case application
    case element(Code, Selector, Specifier)
    case property(Code, Specifier)

    public func element(_ kind: Code, _ index: Int) -> Specifier {
        .element(kind, .index(index), self)
    }

    public func every(_ kind: Code) -> Specifier {
        .element(kind, .all, self)
    }

    public func property(_ code: Code) -> Specifier {
        .property(code, self)
    }
}

public struct RecordField: Sendable, Equatable {
    public let key: Code
    public let value: EventValue

    public init(_ key: Code, _ value: EventValue) {
        self.key = key
        self.value = value
    }
}

public indirect enum EventValue: Sendable, Equatable {
    case missing
    case boolean(Bool)
    case integer(Int)
    case real(Double)
    case text(String)
    case date(Date)
    case file(String)
    case type(Code)
    case enumerated(Code)
    case list([EventValue])
    case record([RecordField])
    case specifier(Specifier)
    case data(Code, Data)

    public var integerValue: Int? {
        switch self {
        case .integer(let number): return number
        case .real(let number) where number == number.rounded(): return Int(number)
        default: return nil
        }
    }

    public var listValue: [EventValue]? {
        if case .list(let items) = self { return items }
        return nil
    }
}

public struct ScriptEvent: Sendable, Equatable {
    public let eventClass: Code
    public let eventID: Code
    public let directObject: EventValue?
    public let parameters: [RecordField]

    public init(
        _ eventClass: Code, _ eventID: Code, direct: EventValue? = nil, _ parameters: [RecordField] = []
    ) {
        self.eventClass = eventClass
        self.eventID = eventID
        self.directObject = direct
        self.parameters = parameters
    }

    public func parameter(_ key: Code) -> EventValue? {
        parameters.first { $0.key == key }?.value
    }
}

public struct EventFailure: Error, Sendable, Equatable {
    public let number: Int
    public let message: String?

    public init(number: Int, message: String?) {
        self.number = number
        self.message = message
    }

    public static let permissionRefused = -1743
    public static let consentRequired = -1744
    public static let timedOut = -1712
    public static let notRunning = -600
    public static let connectionInvalid = -609

    public static let noSuchObject = -1728

    public var messagesIsLost: Bool {
        [Self.permissionRefused, Self.consentRequired, Self.timedOut, Self.notRunning, Self.connectionInvalid]
            .contains(number)
    }

    public var neverReachedMessages: Bool {
        [Self.permissionRefused, Self.consentRequired].contains(number)
    }
}

public protocol MessagesConnection: Sendable {
    func availability() -> ScriptingAvailability
    func send(_ event: ScriptEvent, timeout: Duration) async throws -> EventValue
}
