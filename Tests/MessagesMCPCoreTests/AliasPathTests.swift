import Foundation
import Testing

@testable import MessagesMCPCore

@Suite("A Finder alias given as a file to send")
struct AliasPathTests {
    private let home: URL

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)")
        for folder in ["Chosen", "Elsewhere"] {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
    }

    private var folders: ChosenFolders {
        ChosenFolders(paths: [home.appendingPathComponent("Chosen").resolvingSymlinksInPath().path], canWrite: true)
    }

    private func alias(_ name: String, of original: String) throws {
        try Data("invented".utf8).write(to: home.appendingPathComponent(original))
        let data = try home.appendingPathComponent(original).bookmarkData(options: .suitableForBookmarkFile)
        try URL.writeBookmarkData(data, to: home.appendingPathComponent(name))
    }

    private func sending(_ name: String, through scripting: FakeMessagesScripting) async -> ToolOutput {
        let tools = MessageTools(store: FakeMessageStore(), scripting: scripting, home: home, folders: folders)
        return await tools.handle(
            ToolCall(
                name: ToolCatalog.sendName,
                arguments: [
                    "file": .string(home.appendingPathComponent(name).path), "chat_id": "invented",
                    "expected_name": "Invented recipient", "confirm": true,
                ]))
    }

    @Test("Messages is handed the original, and the result says so")
    func followsToTheOriginal() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try alias("Chosen/Map alias", of: "Chosen/Map.png")
        let scripting = FakeMessagesScripting()
        let output = await sending("Chosen/Map alias", through: scripting)
        #expect(!output.isError && output.text.contains("is a Finder alias of"), "\(output.text)")
        guard case .file(let path) = scripting.sent.first?.content else {
            Issue.record("no file was sent")
            return
        }
        #expect(path.hasSuffix("/Chosen/Map.png"), "\(path)")
    }

    @Test("An original outside the folders a file is sent from is refused without its path")
    func refusesAnOriginalOutside() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try alias("Chosen/Map alias", of: "Elsewhere/Hidden.png")
        let scripting = FakeMessagesScripting()
        let output = await sending("Chosen/Map alias", through: scripting)
        #expect(scripting.sent.isEmpty)
        #expect(output.isError && output.text.contains("this server cannot read"), "\(output.text)")
        #expect(!output.text.contains("Elsewhere") && !output.text.contains("Hidden"))
    }

    @Test("An original with a second link is refused as the file itself would be")
    func refusesAHardLinkedOriginal() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try alias("Chosen/Map alias", of: "Chosen/Map.png")
        try FileManager.default.linkItem(
            at: home.appendingPathComponent("Chosen/Map.png"),
            to: home.appendingPathComponent("Chosen/Map second.png"))
        #expect(throws: ToolError.self) {
            try MessageTools.sendableFile(home.appendingPathComponent("Chosen/Map alias").path, home: home, folders: folders)
        }
    }
}
