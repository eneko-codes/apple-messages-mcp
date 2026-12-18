import Foundation
import Testing

@testable import MessagesMCPCore

@Suite("Core invariants")
struct CoreInvariantsTests {

    @Test("The chat.db URI is read-only, and immutable only when asked")
    func databaseURIIsReadOnly() {
        let path = "/Users/user/Library/Messages/chat.db"
        #expect(ChatDatabase.uri(forPath: path) == "file:\(path)?mode=ro")
        #expect(ChatDatabase.uri(forPath: path, immutable: true) == "file:\(path)?mode=ro&immutable=1")
    }

    @Test("immutable is used only when no process has the database open")
    func immutableOnlyWithoutSidecars() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("apple-messages-mcp-sidecars-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("chat.db").path

        #expect(!ChatDatabase.hasJournalSidecars(path: path))
        FileManager.default.createFile(atPath: path + "-wal", contents: Data())
        #expect(!ChatDatabase.hasJournalSidecars(path: path))
        FileManager.default.createFile(atPath: path + "-shm", contents: Data())
        #expect(ChatDatabase.hasJournalSidecars(path: path))
    }

    @Test("A path with reserved characters cannot smuggle a different mode into the URI")
    func databaseURIEncodesReservedCharacters() {
        let uri = ChatDatabase.uri(forPath: "/tmp/evil?mode=rw#chat.db")
        #expect(uri.hasSuffix("?mode=ro"))
        #expect(uri.components(separatedBy: "?").count == 2)
        #expect(!uri.contains("#"))
    }

    @Test("A permission refusal is told apart from a missing file")
    func errnoClassification() {
        #expect(ChatDatabase.classify(errno: EPERM, path: "/x") == .denied)
        #expect(ChatDatabase.classify(errno: EACCES, path: "/x") == .denied)
        #expect(ChatDatabase.classify(errno: ENOENT, path: "/x") == .missing(path: "/x"))
        #expect(ChatDatabase.classify(errno: ENOTDIR, path: "/x") == .missing(path: "/x"))
        #expect(ChatDatabase.classify(errno: EIO, path: "/x") == .failed(String(cString: strerror(EIO))))
        #expect(ChatDatabase.isPermissionDenied(code: 23, systemErrno: 0))
        #expect(ChatDatabase.isPermissionDenied(code: 14, systemErrno: EPERM))
        #expect(!ChatDatabase.isPermissionDenied(code: 14, systemErrno: ENOENT))
    }

    @Test("The date unit is decided correctly on both sides of the nanosecond floor")
    func appleAbsoluteTimeUnitBoundary() {
        #expect(AppleAbsoluteTime.unit(ofRawValue: 370_000_000) == .seconds)
        #expect(AppleAbsoluteTime.unit(ofRawValue: 790_000_000_000_000_000) == .nanoseconds)
    }

    @Test("Apple absolute time round-trips through both units")
    func appleAbsoluteTimeRoundTrips() {
        let date = Date(timeIntervalSince1970: 1_754_000_000)
        for unit: AppleTimeUnit in [.seconds, .nanoseconds] {
            let raw = AppleAbsoluteTime.rawValue(from: date, unit: unit)
            let decoded = AppleAbsoluteTime.date(fromRawValue: raw)
            #expect(decoded.map { abs($0.timeIntervalSince(date)) < 1 } == true)
        }
    }

    @Test("A raw value of 0 means the event never happened, not 2001-01-01")
    func appleAbsoluteTimeZeroIsNil() {
        #expect(AppleAbsoluteTime.date(fromRawValue: 0) == nil)
    }

    @Test("attributedBody text is recovered from a typedstream-archived NSString")
    func attributedBodyRecoversPlainText() {
        var bytes: [UInt8] = [0x84, 0x01, 0x2b]
        let text = "bring the bread"
        bytes.append(UInt8(text.utf8.count))
        bytes.append(contentsOf: Array(text.utf8))
        #expect(AttributedBody.text(from: Data(bytes)) == text)
    }

    private static func archive(_ length: [UInt8], _ body: [UInt8]) -> Data {
        Data([0x84, 0x01, 0x2b] + length + body)
    }

    @Test("A body longer than 127 bytes is read through its 16-bit and 32-bit lengths")
    func attributedBodyReadsWideLengths() {
        let text = String(repeating: "b", count: 300)
        #expect(AttributedBody.text(from: Self.archive([0x81, 0x2c, 0x01], Array(text.utf8))) == text)
        let wide = String(repeating: "c", count: 70_000)
        #expect(AttributedBody.text(from: Self.archive([0x82, 0x70, 0x11, 0x01, 0x00], Array(wide.utf8))) == wide)
    }

    @Test("A length past the largest body, or past the end of the blob, decodes to nil")
    func attributedBodyRefusesImplausibleLengths() {
        let maximum = AttributedBody.maximumTextBytes + 1
        let bytes = (0..<4).map { UInt8((maximum >> (8 * $0)) & 0xFF) }
        #expect(AttributedBody.text(from: Self.archive([0x82] + bytes, Array(repeating: 0x61, count: maximum))) == nil)
        #expect(AttributedBody.text(from: Self.archive([0x05], Array("abc".utf8))) == nil)
        #expect(AttributedBody.text(from: Self.archive([0x00], [])) == nil)
    }

    @Test("A blob that is not a recognisable typedstream archive decodes to nil")
    func attributedBodyRefusesGarbage() {
        #expect(AttributedBody.text(from: Data([0x00, 0x01, 0x02, 0x03])) == nil)
    }
}
