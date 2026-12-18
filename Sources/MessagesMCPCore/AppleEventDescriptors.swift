import CoreServices
import Foundation

enum Descriptors {

    static let objectDesiredClass = OSType(keyAEDesiredClass)
    static let objectContainer = OSType(keyAEContainer)
    static let objectForm = OSType(keyAEKeyForm)
    static let objectData = OSType(keyAEKeyData)
    static let formIndex = Code("indx")
    static let formName = Code("name")
    static let formIdentifier = Code("ID  ")
    static let formProperty = Code("prop")
    static let missingValue = Code("msng")
    static let allOrdinal = Code("all ")
    static let formRangeCode = Code(raw: UInt32(formRange))
    static let examinedObject = Code(raw: UInt32(typeObjectBeingExamined))
    static let rangeStart = AEKeyword(keyAERangeStart)
    static let rangeStop = AEKeyword(keyAERangeStop)

    static func descriptor(for value: EventValue) -> NSAppleEventDescriptor {
        switch value {
        case .missing:
            return NSAppleEventDescriptor(typeCode: missingValue.raw)
        case .boolean(let flag):
            return NSAppleEventDescriptor(boolean: flag)
        case .integer(let number):
            if let narrow = Int32(exactly: number) { return NSAppleEventDescriptor(int32: narrow) }
            var wide = Int64(number)
            return NSAppleEventDescriptor(descriptorType: DescType(typeSInt64), bytes: &wide, length: 8) ?? .null()
        case .real(let number):
            return NSAppleEventDescriptor(double: number)
        case .text(let text):
            return NSAppleEventDescriptor(string: text)
        case .date(let date):
            return NSAppleEventDescriptor(date: date)
        case .file(let path):
            return NSAppleEventDescriptor(fileURL: URL(fileURLWithPath: path))
        case .type(let code):
            return NSAppleEventDescriptor(typeCode: code.raw)
        case .enumerated(let code):
            return NSAppleEventDescriptor(enumCode: code.raw)
        case .list(let items):
            let list = NSAppleEventDescriptor.list()
            for (position, item) in items.enumerated() {
                list.insert(descriptor(for: item), at: position + 1)
            }
            return list
        case .record(let fields):
            let record = NSAppleEventDescriptor.record()
            for field in fields {
                record.setDescriptor(descriptor(for: field.value), forKeyword: field.key.raw)
            }
            return record
        case .specifier(let specifier):
            return descriptor(for: specifier)
        case .data(let code, let bytes):
            return NSAppleEventDescriptor(descriptorType: DescType(code.raw), data: bytes) ?? .null()
        }
    }

    static func descriptor(for specifier: Specifier) -> NSAppleEventDescriptor {
        switch specifier {
        case .application:
            return NSAppleEventDescriptor.null()
        case .property(let code, let container):
            return objectSpecifier(
                want: Code(raw: UInt32(typeProperty)), container: container, form: formProperty,
                data: NSAppleEventDescriptor(typeCode: code.raw))
        case .element(let kind, let selector, let container):
            switch selector {
            case .index(let position):
                return objectSpecifier(
                    want: kind, container: container, form: formIndex,
                    data: NSAppleEventDescriptor(int32: Int32(position)))
            case .all:
                var ordinal = allOrdinal.raw
                let data = NSAppleEventDescriptor(
                    descriptorType: DescType(typeAbsoluteOrdinal), bytes: &ordinal,
                    length: MemoryLayout<UInt32>.size)
                return objectSpecifier(
                    want: kind, container: container, form: formIndex, data: data ?? .null())
            case .name(let name):
                return objectSpecifier(
                    want: kind, container: container, form: formName,
                    data: NSAppleEventDescriptor(string: name))
            case .identifier(let identifier):
                return objectSpecifier(
                    want: kind, container: container, form: formIdentifier, data: descriptor(for: identifier))
            case .range(let first, let last):
                let bounds = NSAppleEventDescriptor.record()
                for (keyword, position) in [(rangeStart, first), (rangeStop, last)] {
                    let boundary = NSAppleEventDescriptor.record()
                    boundary.setDescriptor(NSAppleEventDescriptor(typeCode: kind.raw), forKeyword: objectDesiredClass)
                    boundary.setDescriptor(examinedDescriptor(), forKeyword: objectContainer)
                    boundary.setDescriptor(NSAppleEventDescriptor(enumCode: formIndex.raw), forKeyword: objectForm)
                    boundary.setDescriptor(NSAppleEventDescriptor(int32: Int32(position)), forKeyword: objectData)
                    bounds.setDescriptor(
                        boundary.coerce(toDescriptorType: DescType(typeObjectSpecifier)) ?? boundary, forKeyword: keyword)
                }
                return objectSpecifier(
                    want: kind, container: container, form: formRangeCode,
                    data: bounds.coerce(toDescriptorType: DescType(typeRangeDescriptor)) ?? bounds)
            }
        }
    }

    static func examinedDescriptor() -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(descriptorType: DescType(typeObjectBeingExamined), data: nil) ?? .null()
    }

    private static func objectSpecifier(
        want: Code, container: Specifier, form: Code, data: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: want.raw), forKeyword: objectDesiredClass)
        record.setDescriptor(descriptor(for: container), forKeyword: objectContainer)
        record.setDescriptor(NSAppleEventDescriptor(enumCode: form.raw), forKeyword: objectForm)
        record.setDescriptor(data, forKeyword: objectData)
        return record.coerce(toDescriptorType: DescType(typeObjectSpecifier)) ?? record
    }

    static func event(for event: ScriptEvent, target: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let descriptor = NSAppleEventDescriptor(
            eventClass: event.eventClass.raw, eventID: event.eventID.raw, targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let direct = event.directObject {
            descriptor.setParam(Self.descriptor(for: direct), forKeyword: AEKeyword(keyDirectObject))
        }
        for parameter in event.parameters {
            descriptor.setParam(Self.descriptor(for: parameter.value), forKeyword: parameter.key.raw)
        }
        return descriptor
    }

    static func value(of descriptor: NSAppleEventDescriptor) -> EventValue {
        switch descriptor.descriptorType {
        case DescType(typeNull):
            return .missing
        case DescType(typeBoolean), DescType(typeTrue), DescType(typeFalse):
            return .boolean(descriptor.booleanValue)
        case DescType(typeSInt16), DescType(typeSInt32):
            return .integer(Int(descriptor.int32Value))
        case DescType(typeUInt16), DescType(typeUInt32), DescType(typeSInt64), DescType(typeUInt64):
            return wide(descriptor).map(EventValue.integer) ?? unreadable(descriptor)
        case DescType(typeIEEE64BitFloatingPoint), DescType(typeIEEE32BitFloatingPoint):
            return .real(descriptor.doubleValue)
        case DescType(typeUnicodeText), DescType(typeUTF8Text), DescType(typeChar),
            DescType(typeUTF16ExternalRepresentation):
            return descriptor.stringValue.map(EventValue.text) ?? unreadable(descriptor)
        case DescType(typeVersion):
            return shortVersion(of: descriptor.data).map(EventValue.text) ?? unreadable(descriptor)
        case DescType(typeLongDateTime):
            return descriptor.dateValue.map(EventValue.date) ?? unreadable(descriptor)
        case DescType(typeFileURL), DescType(typeAlias), DescType(typeFSRef):
            let url = descriptor.coerce(toDescriptorType: DescType(typeFileURL))?.fileURLValue
            return url.map { .file($0.path) } ?? unreadable(descriptor)
        case DescType(typeType):
            let code = Code(raw: descriptor.typeCodeValue)
            return code == missingValue ? .missing : .type(code)
        case DescType(typeEnumerated):
            return .enumerated(Code(raw: descriptor.enumCodeValue))
        case DescType(typeAEList):
            return .list((0..<descriptor.numberOfItems).compactMap { position in
                descriptor.atIndex(position + 1).map(value(of:))
            })
        case DescType(typeObjectSpecifier):
            return specifier(of: descriptor).map(EventValue.specifier) ?? unreadable(descriptor)
        case DescType(typeAERecord):
            return .record(
                (0..<descriptor.numberOfItems).compactMap { position in
                    let key = descriptor.keywordForDescriptor(at: position + 1)
                    return descriptor.atIndex(position + 1).map { RecordField(Code(raw: key), value(of: $0)) }
                })
        default:
            return unreadable(descriptor)
        }
    }

    private static func unreadable(_ descriptor: NSAppleEventDescriptor) -> EventValue {
        .data(Code(raw: descriptor.descriptorType), descriptor.data)
    }

    private static func shortVersion(of resource: Data) -> String? {
        let bytes = [UInt8](resource)
        let lengthOffset = 6
        guard bytes.count > lengthOffset else { return nil }
        let end = lengthOffset + 1 + Int(bytes[lengthOffset])
        guard end > lengthOffset + 1, bytes.count >= end else { return nil }
        return String(bytes: bytes[(lengthOffset + 1)..<end], encoding: .macOSRoman)
    }

    private static func wide(_ descriptor: NSAppleEventDescriptor) -> Int? {
        let bytes = [UInt8](descriptor.data)
        let signed = descriptor.descriptorType == DescType(typeSInt64)
        let unsigned = descriptor.descriptorType == DescType(typeUInt64)
        guard bytes.count == (signed || unsigned ? 8 : (descriptor.descriptorType == DescType(typeUInt16) ? 2 : 4))
        else { return nil }
        let magnitude = bytes.enumerated().reduce(UInt64(0)) { $0 | (UInt64($1.element) << UInt64(8 * $1.offset)) }
        if signed { return Int(exactly: Int64(bitPattern: magnitude)) }
        return Int(exactly: magnitude)
    }

    static func specifier(of descriptor: NSAppleEventDescriptor) -> Specifier? {
        guard
            let wanted = descriptor.forKeyword(objectDesiredClass),
            let form = descriptor.forKeyword(objectForm),
            let data = descriptor.forKeyword(objectData)
        else { return nil }
        let container: Specifier
        if let from = descriptor.forKeyword(objectContainer) {
            switch from.descriptorType {
            case DescType(typeObjectSpecifier):
                guard let parent = specifier(of: from) else { return nil }
                container = parent
            case DescType(typeNull):
                container = .application
            default:
                return nil
            }
        } else {
            container = .application
        }
        let kind = Code(raw: wanted.typeCodeValue)
        switch Code(raw: form.enumCodeValue) {
        case formProperty:
            return .property(Code(raw: data.typeCodeValue), container)
        case formIndex:
            if data.descriptorType == DescType(typeAbsoluteOrdinal) { return .element(kind, .all, container) }
            return .element(kind, .index(Int(data.int32Value)), container)
        case formRangeCode:
            guard
                let start = data.forKeyword(rangeStart)?.forKeyword(objectData),
                let stop = data.forKeyword(rangeStop)?.forKeyword(objectData)
            else { return nil }
            return .element(kind, .range(first: Int(start.int32Value), last: Int(stop.int32Value)), container)
        case formName:
            return .element(kind, .name(data.stringValue ?? ""), container)
        case formIdentifier:
            return .element(kind, .identifier(value(of: data)), container)
        default:
            return nil
        }
    }
}
