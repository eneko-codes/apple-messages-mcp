import AppKit
import Foundation

struct SdefProperty {
    let name: String
    let code: String
    let types: [String]
    let readOnly: Bool
    let isList: Bool
}

struct SdefClass {
    let name: String
    let code: String
    let inherits: String?
    let plural: String
    var properties: [SdefProperty] = []
    var elements: [String] = []
}

struct SdefCommand {
    let name: String
    let code: String
    var parameters: [String: String] = [:]
    var parameterOrder: [String] = []
}

struct SdefEnumeration {
    let name: String
    let code: String
    var cases: [String: String] = [:]
}

struct SdefModel {
    var classes: [String: SdefClass] = [:]
    var commands: [String: SdefCommand] = [:]
    var enumerations: [String: SdefEnumeration] = [:]

    static let bundleIdentifier = "com.apple.MobileSMS"

    static func locate() -> URL? {
        let application =
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            ?? URL(fileURLWithPath: "/System/Applications/Messages.app")
        let url = application.appendingPathComponent("Contents/Resources/Messages.sdef")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func load(_ url: URL) throws -> SdefModel {
        let document = try XMLDocument(contentsOf: url, options: [.nodeLoadExternalEntitiesNever])
        guard let root = document.rootElement() else { throw CocoaError(.fileReadCorruptFile) }
        var model = SdefModel()
        for suite in root.elements(forName: "suite") {
            for element in suite.children?.compactMap({ $0 as? XMLElement }) ?? [] {
                switch element.name {
                case "class", "class-extension": model.add(classElement: element)
                case "command": model.add(commandElement: element)
                case "enumeration": model.add(enumerationElement: element)
                default: break
                }
            }
        }
        return model
    }

    private mutating func add(classElement element: XMLElement) {
        guard let name = element.attribute(forName: "name")?.stringValue ?? element.attribute(forName: "extends")?.stringValue
        else { return }
        var found = SdefClass(
            name: name, code: element.attribute(forName: "code")?.stringValue ?? "",
            inherits: element.attribute(forName: "inherits")?.stringValue,
            plural: element.attribute(forName: "plural")?.stringValue ?? name + "s")
        for child in element.children?.compactMap({ $0 as? XMLElement }) ?? [] {
            switch child.name {
            case "element":
                if let type = child.attribute(forName: "type")?.stringValue { found.elements.append(type) }
            case "property":
                var types = child.attribute(forName: "type")?.stringValue.map { [$0] } ?? []
                var isList = false
                for type in child.elements(forName: "type") {
                    if let value = type.attribute(forName: "type")?.stringValue { types.append(value) }
                    if type.attribute(forName: "list")?.stringValue == "yes" { isList = true }
                }
                found.properties.append(
                    SdefProperty(
                        name: child.attribute(forName: "name")?.stringValue ?? "",
                        code: child.attribute(forName: "code")?.stringValue ?? "", types: types,
                        readOnly: child.attribute(forName: "access")?.stringValue == "r",
                        isList: isList))
            default: break
            }
        }
        classes[name] = found
    }

    private mutating func add(commandElement element: XMLElement) {
        guard let name = element.attribute(forName: "name")?.stringValue else { return }
        var found = SdefCommand(name: name, code: element.attribute(forName: "code")?.stringValue ?? "")
        for parameter in element.elements(forName: "parameter") {
            guard let parameterName = parameter.attribute(forName: "name")?.stringValue else { continue }
            found.parameters[parameterName] = parameter.attribute(forName: "code")?.stringValue ?? ""
            found.parameterOrder.append(parameterName)
        }
        commands[name] = found
    }

    private mutating func add(enumerationElement element: XMLElement) {
        guard let name = element.attribute(forName: "name")?.stringValue else { return }
        var found = SdefEnumeration(name: name, code: element.attribute(forName: "code")?.stringValue ?? "")
        for enumerator in element.elements(forName: "enumerator") {
            guard let caseName = enumerator.attribute(forName: "name")?.stringValue else { continue }
            found.cases[caseName] = enumerator.attribute(forName: "code")?.stringValue ?? ""
        }
        enumerations[name] = found
    }

    func chain(of className: String) -> [SdefClass] {
        var result: [SdefClass] = []
        var current: String? = className
        while let name = current, let found = classes[name] {
            result.append(found)
            current = found.inherits
        }
        return result
    }
}
