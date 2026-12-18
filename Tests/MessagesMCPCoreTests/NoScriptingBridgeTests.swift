import Foundation
import Testing

@Suite("No ScriptingBridge")
struct NoScriptingBridgeTests {

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static let script = root.appendingPathComponent("scripts/check-no-scripting-bridge.sh")

    private func run(root: URL? = nil) throws -> (status: Int32, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [Self.script.path]
        if let root { process.environment = ["CHECK_ROOT": root.path, "PATH": "/usr/bin:/bin"] }
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (process.terminationStatus, text)
    }

    @Test("The sources of this repository do not use ScriptingBridge")
    func sourcesAreClean() throws {
        let outcome = try run()
        #expect(outcome.status == 0, "\(outcome.error)")
    }

    @Test("A source that imports it fails the check, and the error says what to use instead")
    func detectsAnImport() throws {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sources = copy.appendingPathComponent("Sources/Invented")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: copy) }
        try "// invented\n".write(to: copy.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let stray = sources.appendingPathComponent("StrayImportForTest.swift")
        try "import ScriptingBridge\n".write(to: stray, atomically: true, encoding: .utf8)
        let outcome = try run(root: copy)
        #expect(outcome.status != 0)
        #expect(outcome.error.contains("StrayImportForTest.swift"))
        #expect(outcome.error.contains("MessagesConnection") && outcome.error.contains("MessagesSession"))
    }
}
