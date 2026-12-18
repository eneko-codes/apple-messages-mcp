import CoreServices
import Foundation
import Testing

@testable import MessagesMCPCore

@Suite("Apple events")
struct AppleEventTests {

    private static func utf16Bytes(_ text: String) -> Data {
        Data(text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
    }

    @Test("A four-character code reads back as the text it was made from")
    func codes() {
        #expect(Code("icsv").description == "icsv")
        #expect(Code("ID  ").raw == 0x4944_2020)
    }

    @Test("A specifier is encoded as an object specifier and decoded to the same specifier")
    func specifierRoundTrip() {
        let handle = Specifier.element(MessagesTerms.chat, .identifier(.text("iMessage;-;+12125550101")), .application)
            .element(MessagesTerms.participant, 3).property(MessagesTerms.handle.code)
        let descriptor = Descriptors.descriptor(for: handle)
        #expect(descriptor.descriptorType == DescType(typeObjectSpecifier))
        #expect(Descriptors.value(of: descriptor) == .specifier(handle))
    }

    @Test("A range of elements carries the examined-object container on both boundaries and survives the round trip")
    func range() throws {
        let ranged = Specifier.element(MessagesTerms.participant, .range(first: 5, last: 9), .application)
        let descriptor = Descriptors.descriptor(for: ranged)
        #expect(descriptor.forKeyword(AEKeyword(keyAEKeyForm))?.enumCodeValue == Code("rang").raw)
        let bounds = try #require(descriptor.forKeyword(AEKeyword(keyAEKeyData)))
        #expect(bounds.descriptorType == DescType(typeRangeDescriptor))
        for keyword in [AEKeyword(keyAERangeStart), AEKeyword(keyAERangeStop)] {
            let boundary = try #require(bounds.forKeyword(keyword))
            #expect(boundary.forKeyword(AEKeyword(keyAEContainer))?.descriptorType == DescType(typeObjectBeingExamined))
        }
        #expect(Descriptors.value(of: descriptor) == .specifier(ranged))
    }

    @Test("Every element of a class, a name and an identifier survive the round trip")
    func otherSelectors() {
        let all = Specifier.application.every(MessagesTerms.account).property(MessagesTerms.identifier.code)
        let members = Specifier.application.element(MessagesTerms.chat, 2).every(MessagesTerms.participant)
        let named = Specifier.element(MessagesTerms.account, .name("Invented"), .application)
        let identified = Specifier.element(MessagesTerms.participant, .identifier(.text("A:+1")), .application)
        for specifier in [all, members, named, identified] {
            #expect(Descriptors.value(of: Descriptors.descriptor(for: specifier)) == .specifier(specifier))
        }
    }

    @Test("An object specifier of a form this server does not read is not guessed at: it comes back as unreadable data")
    func unknownForm() {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: MessagesTerms.chat.raw), forKeyword: OSType(keyAEDesiredClass))
        record.setDescriptor(NSAppleEventDescriptor.null(), forKeyword: OSType(keyAEContainer))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: Code("test").raw), forKeyword: OSType(keyAEKeyForm))
        record.setDescriptor(NSAppleEventDescriptor(string: "x"), forKeyword: OSType(keyAEKeyData))
        let specifier = record.coerce(toDescriptorType: DescType(typeObjectSpecifier))
        guard case .data(let code, _)? = specifier.map(Descriptors.value(of:)) else {
            Issue.record("a specifier of an unknown form was read as something else")
            return
        }
        #expect(code == "obj ")
    }

    @Test("Values round-trip through descriptors, a boolean stays a boolean and an enumeration stays an enumeration", arguments: [
        EventValue.boolean(true), .boolean(false), .integer(42), .integer(-7), .integer(5_000_000_000), .real(1.5),
        .text("Äh ü «ñ»"), .type("pTxt"), .enumerated("sims"), .list([.integer(1), .text("x")]),
        .record([RecordField("pnam", .text("n"))]), .file("/Users/user/a.pdf"),
        .data("TIFF", Data([0x49, 0x49, 0x2A, 0x00])),
    ])
    func values(_ value: EventValue) {
        #expect(Descriptors.value(of: Descriptors.descriptor(for: value)) == value)
    }

    @Test("Unicode text, UTF-8 text and plain text are all read as text")
    func textTypes() throws {
        let unicode = try #require(
            NSAppleEventDescriptor(descriptorType: DescType(typeUnicodeText), data: Self.utf16Bytes("Invented")))
        let utf8 = try #require(NSAppleEventDescriptor(descriptorType: DescType(typeUTF8Text), data: Data("Invented".utf8)))
        let plain = try #require(NSAppleEventDescriptor(descriptorType: DescType(typeChar), data: Data("Invented".utf8)))
        for descriptor in [unicode, utf8, plain] {
            #expect(Descriptors.value(of: descriptor) == .text("Invented"))
        }
    }

    @Test("UTF-16 text with a byte order mark is read as text")
    func utf16() throws {
        let bytes = Data([0xFF, 0xFE]) + Self.utf16Bytes("Invented")
        let descriptor = try #require(
            NSAppleEventDescriptor(descriptorType: DescType(typeUTF16ExternalRepresentation), data: bytes))
        #expect(Descriptors.value(of: descriptor) == .text("Invented"))
    }

    @Test("A version resource is read as the short version it holds")
    func version() throws {
        let text = Data("1.2.3".utf8)
        let bytes = Data(count: 6) + Data([UInt8(text.count)]) + text
        let descriptor = try #require(NSAppleEventDescriptor(descriptorType: DescType(typeVersion), data: bytes))
        #expect(Descriptors.value(of: descriptor) == .text("1.2.3"))
    }

    @Test("A 64-bit integer keeps all its bits, as the size of a file needs, and one that does not fit is not a number")
    func wideIntegers() {
        var signed: Int64 = 480_000_000_000
        let descriptor = NSAppleEventDescriptor(descriptorType: DescType(typeSInt64), bytes: &signed, length: 8)
        #expect(descriptor.map(Descriptors.value(of:)) == .integer(480_000_000_000))
        var unsigned: UInt64 = 7
        let small = NSAppleEventDescriptor(descriptorType: DescType(typeUInt64), bytes: &unsigned, length: 8)
        #expect(small.map(Descriptors.value(of:)) == .integer(7))
        var huge = UInt64.max
        let overflow = NSAppleEventDescriptor(descriptorType: DescType(typeUInt64), bytes: &huge, length: 8)
        guard case .data(let code, _)? = overflow.map(Descriptors.value(of:)) else {
            Issue.record("an integer that does not fit was read as a number")
            return
        }
        #expect(code == Code(raw: UInt32(typeUInt64)))
    }

    @Test("The true and false types read as booleans, and a boolean is a boolean descriptor")
    func booleans() {
        #expect(Descriptors.descriptor(for: .boolean(true)).descriptorType == DescType(typeBoolean))
        for (type, expected) in [(typeTrue, true), (typeFalse, false)] {
            let descriptor = NSAppleEventDescriptor(descriptorType: DescType(type), data: nil)
            #expect(descriptor.map(Descriptors.value(of:)) == .boolean(expected))
        }
    }

    @Test("A type this server does not read is data with its code and its length, never a guess")
    func unknownType() throws {
        let descriptor = try #require(
            NSAppleEventDescriptor(descriptorType: DescType(Code("tdta").raw), data: Data([1, 2, 3])))
        #expect(Descriptors.value(of: descriptor) == .data("tdta", Data([1, 2, 3])))
        #expect(EventValue.data("tdta", Data([1, 2, 3])).typeName == "3 bytes of type 'tdta'")
    }

    @Test("A missing value is encoded as the missing-value type and decoded back")
    func missing() {
        #expect(Descriptors.value(of: Descriptors.descriptor(for: .missing)) == .missing)
    }

    @Test("A list that holds missing values keeps them in place")
    func missingInsideList() {
        let list = EventValue.list([.integer(1), .missing, .text("a"), .missing, .real(4.5)])
        #expect(Descriptors.value(of: Descriptors.descriptor(for: list)) == list)
    }

    @Test("A date carries the moment it was made from")
    func dateDescriptor() {
        let moment = Date(timeIntervalSince1970: 1_800_000_000)
        let descriptor = Descriptors.descriptor(for: .date(moment))
        #expect(descriptor.descriptorType == DescType(typeLongDateTime))
        #expect(Descriptors.value(of: descriptor) == .date(moment))
    }

    @Test("A send event holds its class, id, target, direct object and the recipient")
    func event() {
        let recipient = Specifier.application.element(MessagesTerms.chat, 4)
        let event = MessagesTerms.Commands.send.event(direct: .text("hello"), [("to", .specifier(recipient))])
        let descriptor = Descriptors.event(
            for: event, target: NSAppleEventDescriptor(bundleIdentifier: "com.apple.MobileSMS"))
        #expect(descriptor.eventClass == Code("icht").raw)
        #expect(descriptor.eventID == Code("send").raw)
        #expect(descriptor.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue == "hello")
        #expect(descriptor.paramDescriptor(forKeyword: Code("TO  ").raw)?.descriptorType == DescType(typeObjectSpecifier))
    }

    @Test("A file to send is a file URL descriptor")
    func fileDescriptor() {
        #expect(Descriptors.descriptor(for: .file("/Users/user/report.pdf")).descriptorType == DescType(typeFileURL))
    }
}
