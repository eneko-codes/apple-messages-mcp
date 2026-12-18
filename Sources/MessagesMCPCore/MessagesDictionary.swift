import Foundation

public struct Enumeration: Sendable {
    public let sdefName: String
    public let cases: [(name: String, code: Code)]

    public var names: [String] { cases.map(\.name) }

    public func name(for code: Code) -> String? {
        cases.first { $0.code == code }?.name
    }
}

public enum Kind: Sendable {
    case text
    case integer
    case boolean
    case date
    case file
    case reference(String)
    case choice(Enumeration)
}

public struct PropertyDefinition: Sendable {
    public let key: String
    public let name: String
    public let code: Code
    public let kind: Kind
    public let writable: Bool

    init(_ key: String, _ name: String, _ code: Code, _ kind: Kind, writable: Bool = false) {
        self.key = key
        self.name = name
        self.code = code
        self.kind = kind
        self.writable = writable
    }
}

public struct CommandTerm: Sendable {
    public let name: String
    public let eventClass: Code
    public let eventID: Code
    public let parameters: [String: Code]

    init(_ name: String, _ eventClass: Code, _ eventID: Code, parameters: [String: Code] = [:]) {
        self.name = name
        self.eventClass = eventClass
        self.eventID = eventID
        self.parameters = parameters
    }

    public func parameter(_ parameterName: String) -> Code {
        guard let code = parameters[parameterName] else {
            preconditionFailure("the command '\(name)' has no parameter '\(parameterName)'")
        }
        return code
    }

    public func event(direct: EventValue? = nil, _ fields: [(String, EventValue)] = []) -> ScriptEvent {
        ScriptEvent(eventClass, eventID, direct: direct, fields.map { RecordField(parameter($0.0), $0.1) })
    }
}

public enum MessagesTerms {

    static let account = Code("icsv")
    static let participant = Code("pres")
    static let chat = Code("imct")
    static let fileTransfer = Code("tnfr")

    static let classes: [(name: String, code: Code)] = [
        ("account", account), ("participant", participant), ("chat", chat), ("file transfer", fileTransfer),
    ]

    static let coreSuite = Code("core")
    static let messagesSuite = Code("icht")

    enum Commands {
        static let get = CommandTerm("get", coreSuite, "getd")
        static let send = CommandTerm("send", messagesSuite, "send", parameters: ["to": "TO  "])

        static let all = [get, send]
    }

    static let serviceTypes = Enumeration(
        sdefName: "service type",
        cases: [("SMS", "ssms"), ("iMessage", "sims"), ("RCS", "srcs")])

    static let directions = Enumeration(
        sdefName: "direction", cases: [("incoming", "FTic"), ("outgoing", "FTog")])

    static let transferStatuses = Enumeration(
        sdefName: "transfer status",
        cases: [
            ("preparing", "FTsp"), ("waiting", "FTsw"), ("transferring", "FTsg"),
            ("finalizing", "FTsz"), ("finished", "FTsf"), ("failed", "FTse"),
        ])

    static let connectionStatuses = Enumeration(
        sdefName: "connection status",
        cases: [
            ("disconnecting", "dcng"), ("connected", "conn"), ("connecting", "cong"),
            ("disconnected", "dcon"),
        ])

    static let enumerations = [serviceTypes, directions, transferStatuses, connectionStatuses]

    static let identifier = PropertyDefinition("id", "id", "ID  ", .text)
    static let name = PropertyDefinition("name", "name", "pnam", .text)

    static let accountDescription = PropertyDefinition("description", "description", "msdn", .text)

    static let accountProperties: [PropertyDefinition] = [
        identifier,
        accountDescription,
        PropertyDefinition("enabled", "enabled", "enbl", .boolean, writable: true),
        PropertyDefinition("connectionStatus", "connection status", "ssta", .choice(connectionStatuses)),
        PropertyDefinition("serviceType", "service type", "styp", .choice(serviceTypes)),
    ]

    static let participantAccount = PropertyDefinition("account", "account", "icsv", .reference("account"))

    static let participantProperties: [PropertyDefinition] = [
        identifier, participantAccount, name,
        PropertyDefinition("handle", "handle", "hndl", .text),
        PropertyDefinition("firstName", "first name", "prfn", .text),
        PropertyDefinition("lastName", "last name", "prLn", .text),
        PropertyDefinition("fullName", "full name", "prFn", .text),
    ]

    static let handle = participantProperties[3]

    static let chatAccount = PropertyDefinition("account", "account", "icsv", .reference("account"))

    static let chatProperties: [PropertyDefinition] = [identifier, name, chatAccount]

    static let transferAccount = PropertyDefinition("account", "account", "icsv", .reference("account"))
    static let transferParticipant = PropertyDefinition(
        "participant", "participant", "pres", .reference("participant"))

    static let fileTransferProperties: [PropertyDefinition] = [
        identifier, name,
        PropertyDefinition("filePath", "file path", "ftpt", .file),
        PropertyDefinition("direction", "direction", "FTdr", .choice(directions)),
        transferAccount, transferParticipant,
        PropertyDefinition("fileSize", "file size", "ftpz", .integer),
        PropertyDefinition("fileProgress", "file progress", "ftpp", .integer),
        PropertyDefinition("transferStatus", "transfer status", "ftpf", .choice(transferStatuses)),
        PropertyDefinition("started", "started", "mscc", .date),
    ]

    static let propertyTerms: [(owner: String, definitions: [PropertyDefinition])] = [
        ("account", accountProperties),
        ("participant", participantProperties),
        ("chat", chatProperties),
        ("file transfer", fileTransferProperties),
    ]

    static let elementTerms: [(owner: String, element: String)] = [
        ("application", "participant"), ("application", "account"), ("application", "file transfer"),
        ("application", "chat"), ("account", "chat"), ("account", "participant"), ("chat", "participant"),
    ]
}
