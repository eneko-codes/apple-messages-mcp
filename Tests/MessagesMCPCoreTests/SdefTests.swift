import Foundation
import Testing

@testable import MessagesMCPCore

@Suite(
    "The dictionary of the installed Messages", .enabled(if: SdefModel.locate() != nil, "Messages is not installed here"))
struct SdefTests {

    private static let model: SdefModel? = {
        guard let url = SdefModel.locate() else { return nil }
        return try? SdefModel.load(url)
    }()

    private func dictionary() throws -> SdefModel {
        try #require(Self.model, "the scripting dictionary of Messages could not be read")
    }

    private func property(_ name: String, of owner: String, in sdef: SdefModel) -> SdefProperty? {
        for candidate in sdef.chain(of: owner) {
            if let found = candidate.properties.first(where: { $0.name == name }) { return found }
        }
        return nil
    }

    private func kindMatches(_ definition: PropertyDefinition, _ found: SdefProperty) -> Bool {
        switch definition.kind {
        case .text: return found.types == ["text"]
        case .integer: return found.types == ["integer"]
        case .boolean: return found.types == ["boolean"]
        case .date: return found.types == ["date"]
        case .file: return found.types == ["file"]
        case .reference(let className): return found.types == [className]
        case .choice(let enumeration): return found.types == [enumeration.sdefName]
        }
    }

    @Test("Every class this server names has the four-character code the dictionary gives it")
    func classCodes() throws {
        let sdef = try dictionary()
        for (name, code) in MessagesTerms.classes {
            #expect(sdef.classes[name]?.code == code.description, "class \(name)")
        }
    }

    @Test("Every property is on its class with its code, its type and its access exactly as the dictionary has them")
    func properties() throws {
        let sdef = try dictionary()
        var checked = 0
        for (owner, definitions) in MessagesTerms.propertyTerms {
            for definition in definitions {
                guard let found = property(definition.name, of: owner, in: sdef) else {
                    Issue.record("\(owner) has no property \(definition.name) in the dictionary")
                    continue
                }
                checked += 1
                #expect(found.code == definition.code.description, "\(owner).\(definition.name): code")
                #expect(!found.readOnly == definition.writable, "\(owner).\(definition.name): writable")
                #expect(kindMatches(definition, found), "\(owner).\(definition.name): type \(found.types)")
            }
        }
        #expect(checked == MessagesTerms.propertyTerms.reduce(0) { $0 + $1.definitions.count })
    }

    @Test("Every element this server reaches through a container is an element of that container")
    func elements() throws {
        let sdef = try dictionary()
        for (owner, element) in MessagesTerms.elementTerms {
            let held = sdef.chain(of: owner).flatMap(\.elements)
            #expect(held.contains(element), "\(owner) has no element \(element)")
        }
    }

    @Test("Every command is in the dictionary with its event class, event id and each parameter's code")
    func commands() throws {
        let sdef = try dictionary()
        for command in MessagesTerms.Commands.all {
            let code = command.eventClass.description + command.eventID.description
            if command.name == "get" {
                #expect(sdef.commands[command.name] == nil && code == "coregetd")
                continue
            }
            let found = try #require(sdef.commands[command.name], "no command \(command.name)")
            #expect(found.code == code, "command \(command.name): \(code)")
            for (name, parameterCode) in command.parameters {
                #expect(found.parameters[name] == parameterCode.description, "command \(command.name) parameter \(name)")
            }
        }
    }

    @Test("Every enumeration is in the dictionary, and each case has the code and name it has there")
    func enumerations() throws {
        let sdef = try dictionary()
        for enumeration in MessagesTerms.enumerations {
            let found = try #require(sdef.enumerations[enumeration.sdefName], "\(enumeration.sdefName)")
            #expect(found.cases.count == enumeration.cases.count, "\(enumeration.sdefName): case count")
            for (name, code) in enumeration.cases {
                #expect(found.cases[name] == code.description, "\(enumeration.sdefName).\(name)")
            }
        }
    }
}
