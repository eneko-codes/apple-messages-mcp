import Foundation
import Testing

@testable import MessagesMCPCore

/// Pins the invariants below `MessageStore` that are pure functions, free of SQLite and
/// Shortcuts I/O, so they are proven directly. The reader and the subprocess runner are
/// exercised in `FixtureDatabaseTests` and `ShortcutDeadlineTests` against a database and
/// a stand-in those suites invent; the owner's real database and shortcut are never used.
@Suite("Core invariants")
struct CoreInvariantsTests {

    // MARK: Read-only database

    /// `mode=ro` is what makes SQLite refuse every write. `immutable=1` skips the
    /// write-ahead log and would hide the newest messages, so it is added only when asked.
    @Test("The chat.db URI is read-only, and immutable only when asked")
    func databaseURIIsReadOnly() {
        let path = "/Users/user/Library/Messages/chat.db"
        #expect(ChatDatabase.uri(forPath: path) == "file:\(path)?mode=ro")
        #expect(ChatDatabase.uri(forPath: path, immutable: true) == "file:\(path)?mode=ro&immutable=1")
    }

    /// `immutable=1` promises SQLite that nothing changes the file, which is true only
    /// while no connection has it open, and the `-wal` and `-shm` pair exists exactly then.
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

    /// An unescaped `?` or `#` in the path would start the query string or fragment
    /// early, letting a crafted path override the mode or open a different file
    /// entirely. Percent-encoding everything outside the unreserved set stops that.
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
        #expect(ChatDatabase.isPermissionDenied(code: 23, systemErrno: 0))  // SQLITE_AUTH
        #expect(ChatDatabase.isPermissionDenied(code: 14, systemErrno: EPERM))  // CANTOPEN + EPERM
        #expect(!ChatDatabase.isPermissionDenied(code: 14, systemErrno: ENOENT))
    }

    // MARK: Apple absolute time

    /// Getting this unit wrong shifts every timestamp by 31 years — a bug plausible
    /// enough to ship. The two readings are eight orders of magnitude apart, so both
    /// sides of the boundary are checked rather than just one.
    @Test("The date unit is decided correctly on both sides of the nanosecond floor")
    func appleAbsoluteTimeUnitBoundary() {
        #expect(AppleAbsoluteTime.unit(ofRawValue: 370_000_000) == .seconds)  // ~2012, in seconds
        #expect(AppleAbsoluteTime.unit(ofRawValue: 790_000_000_000_000_000) == .nanoseconds)  // ~2026
    }

    @Test("Apple absolute time round-trips through both units")
    func appleAbsoluteTimeRoundTrips() {
        let date = Date(timeIntervalSince1970: 1_754_000_000)  // an arbitrary 2025 instant
        for unit: AppleTimeUnit in [.seconds, .nanoseconds] {
            let raw = AppleAbsoluteTime.rawValue(from: date, unit: unit)
            let decoded = AppleAbsoluteTime.date(fromRawValue: raw)
            #expect(decoded.map { abs($0.timeIntervalSince(date)) < 1 } == true)
        }
    }

    /// The schema uses 0 for "never happened" — an unread message has `date_read = 0`.
    /// Decoding that as 2001-01-01 would be this store telling its first lie.
    @Test("A raw value of 0 means the event never happened, not 2001-01-01")
    func appleAbsoluteTimeZeroIsNil() {
        #expect(AppleAbsoluteTime.date(fromRawValue: 0) == nil)
    }

    // MARK: attributedBody

    /// The byte layout `NSArchiver` writes for a plain `NSString`, per the reader's own
    /// documented format: a one-character type descriptor, a single-byte length, then
    /// the UTF-8 body.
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
        // 300 is 0x012c, little-endian after the 0x81 marker.
        #expect(AttributedBody.text(from: Self.archive([0x81, 0x2c, 0x01], Array(text.utf8))) == text)
        let wide = String(repeating: "c", count: 70_000)
        // 70000 is 0x00011170.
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

    /// A schema or archive-format change should surface as no text, never as garbage in
    /// a transcript.
    @Test("A blob that is not a recognisable typedstream archive decodes to nil")
    func attributedBodyRefusesGarbage() {
        #expect(AttributedBody.text(from: Data([0x00, 0x01, 0x02, 0x03])) == nil)
    }
}
