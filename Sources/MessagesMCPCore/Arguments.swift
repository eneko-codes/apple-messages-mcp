import Foundation

public final class Arguments {
    private let values: [String: Value]
    private let calendar: Calendar

    public private(set) var notices: [String] = []

    public init(_ values: [String: Value]?, calendar: Calendar) {
        self.values = values ?? [:]
        self.calendar = calendar
    }

    private func given(_ name: String) -> Value? {
        guard let raw = values[name], !raw.isNull else { return nil }
        return raw
    }

    private func text(_ name: String) throws -> String? {
        guard let raw = given(name) else { return nil }
        guard let text = raw.stringValue else {
            throw ToolError.badArgument(name: name, reason: "text was expected")
        }
        return text
    }

    public func optionalBody(_ name: String) throws -> String? {
        guard let raw = try text(name) else { return nil }
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError.badArgument(name: name, reason: "it is empty")
        }
        return raw
    }

    public func optionalString(_ name: String, atMost maximum: Int) throws -> String? {
        guard let value = try optionalString(name) else { return nil }
        guard value.count <= maximum else {
            throw ToolError.badArgument(
                name: name, reason: "it is \(value.count) characters and at most \(maximum) were expected")
        }
        return value
    }

    public func optionalString(_ name: String) throws -> String? {
        guard let raw = try text(name) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func requiredString(_ name: String, atMost maximum: Int) throws -> String {
        guard let value = try optionalString(name, atMost: maximum) else {
            throw ToolError.missingArgument(name)
        }
        return value
    }

    public func optionalBool(_ name: String) throws -> Bool? {
        guard let raw = given(name) else { return nil }
        guard let flag = raw.boolValue else {
            throw ToolError.badArgument(name: name, reason: "true or false was expected")
        }
        return flag
    }

    public func bool(_ name: String) throws -> Bool {
        try optionalBool(name) ?? false
    }

    public func int(_ name: String, default fallback: Int, in range: ClosedRange<Int>) throws
        -> Int
    {
        guard let raw = given(name) else { return fallback }
        guard let number = raw.intValue else {
            throw ToolError.badArgument(name: name, reason: "a whole number was expected")
        }
        return ToolStandard.clamp(number, to: range, argument: name, notices: &notices)
    }

    public func page(defaultLimit: Int, limits: ClosedRange<Int>) throws -> (limit: Int, offset: Int) {
        (
            try int("limit", default: defaultLimit, in: limits),
            try int("offset", default: 0, in: Configuration.offsetRange)
        )
    }

    private func identifier(_ raw: Value, name: String) throws -> Int64 {
        let range = Configuration.identifierRange
        guard let number = raw.intValue, range.contains(number) else {
            throw ToolError.badArgument(
                name: name,
                reason: "an id, a whole number from \(range.lowerBound) to \(range.upperBound), was expected")
        }
        return Int64(number)
    }

    public func requiredID(_ name: String) throws -> Int64 {
        guard let raw = given(name) else { throw ToolError.missingArgument(name) }
        return try identifier(raw, name: name)
    }

    public func optionalID(_ name: String) throws -> Int64? {
        try given(name).map { try identifier($0, name: name) }
    }

    public func requiredIDs(_ name: String, atMost maximum: Int) throws -> [Int64] {
        guard let raw = given(name) else { throw ToolError.missingArgument(name) }
        guard let entries = raw.arrayValue else {
            throw ToolError.badArgument(name: name, reason: "an array of ids was expected")
        }
        guard !entries.isEmpty else { throw ToolError.missingArgument(name) }
        guard entries.count <= maximum else {
            throw ToolError.badArgument(
                name: name,
                reason: "it holds \(entries.count) ids and one call takes at most \(maximum); split them over several calls")
        }
        return try entries.map { try identifier($0, name: name) }
    }

    public func optionalDate(_ name: String) throws -> ParsedDate? {
        guard let raw = try optionalString(name) else { return nil }
        return try DateParsing.parse(raw, argument: name, calendar: calendar)
    }
}
