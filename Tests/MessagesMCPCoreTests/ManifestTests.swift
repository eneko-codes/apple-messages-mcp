import Foundation
import Testing

@testable import MessagesMCPCore

@Suite("Extension manifest")
struct ManifestTests {

    private static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func manifest() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.repositoryRoot.appending(path: "extension/manifest.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func infoPlist() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.repositoryRoot.appending(path: "Resources/Info.plist"))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private func entitlements() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.repositoryRoot.appending(path: "Resources/entitlements.plist"))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private func text(_ path: String) throws -> String {
        try String(contentsOf: Self.repositoryRoot.appending(path: path), encoding: .utf8)
    }

    @Test("Every tool the server exposes has a switch, described by the first paragraph of its description, in the same order")
    func manifestMatchesTheCatalogue() throws {
        let declared = try #require(try manifest()["tools"] as? [[String: Any]])
        #expect(declared.compactMap { $0["name"] as? String } == ToolCatalog.all().map(\.name))
        for (entry, tool) in zip(declared, ToolCatalog.all()) {
            let first = try #require(tool.description?.components(separatedBy: "\n\n").first)
            #expect(entry["description"] as? String == first.replacingOccurrences(of: "\n", with: " "), "\(tool.name)")
        }
    }

    @Test("The README's tool table quotes the first paragraph of every tool's description")
    func readmeQuotesTheDescriptions() throws {
        let readme = try text("README.md")
        for tool in ToolCatalog.all() {
            let first = try #require(tool.description?.components(separatedBy: "\n\n").first)
            #expect(readme.contains("| `\(tool.name)` | \(first.replacingOccurrences(of: "\n", with: " ")) |\n"), "\(tool.name)")
        }
    }

    @Test("The manifest, the server constant and Info.plist carry the first version, 1.0.0")
    func versionsAgree() throws {
        #expect(MessagesMCPServer.version == "1.0.0")
        #expect(try manifest()["version"] as? String == MessagesMCPServer.version)
        #expect(try infoPlist()["CFBundleShortVersionString"] as? String == MessagesMCPServer.version)
    }

    @Test("No text names an earlier version")
    func noEarlierVersion() throws {
        let long = try #require(try manifest()["long_description"] as? String)
        let texts = [try text("README.md"), try text("CLAUDE.md"), long, MessagesMCPServer.instructions]
            + ToolCatalog.all().compactMap(\.description)
        for text in texts {
            let lowered = text.lowercased()
            #expect(!lowered.contains("previous version") && !lowered.contains("earlier version"))
            #expect(!lowered.contains("upgrading from"))
        }
    }

    @Test("The manifest states the bounds the server enforces")
    func manifestStatesTheBounds() throws {
        let description = try #require(try manifest()["long_description"] as? String)
        #expect(description.contains("at most \(Configuration.textWidth) characters"))
        #expect(description.contains("at most \(Configuration.scanLimit) messages"))
        #expect(description.contains("after \(MessageTools.defaultTimeout.components.seconds) seconds"))
    }

    @Test("The manifest's long description names only tools the server offers")
    func longDescriptionNamesRealTools() throws {
        let long = try #require(try manifest()["long_description"] as? String)
        let offered = Set(ToolCatalog.all().map(\.name))
        let named = long.split(whereSeparator: { !($0.isLetter || $0 == "_") }).map(String.init)
            .filter { $0.hasPrefix("messages_") }
        for name in named { #expect(offered.contains(name), "\(name)") }
    }

    @Test("The Info.plist declares the Apple events and Downloads usage descriptions and no other")
    func usageDescriptionIsDeclared() throws {
        let plist = try infoPlist()
        #expect((plist["NSAppleEventsUsageDescription"] as? String)?.isEmpty == false)
        #expect((plist["NSDownloadsFolderUsageDescription"] as? String)?.isEmpty == false)
        #expect(plist.keys.filter { $0.hasSuffix("UsageDescription") }.count == 2)
        #expect(plist["CFBundleIdentifier"] as? String == "codes.eneko.\(MessagesMCPServer.name)")
    }

    @Test("The entitlements name the files the code opens, Messages, Downloads and the log folder, and nothing wider")
    func entitlementsAreExact() throws {
        let granted = try entitlements()
        #expect(Set(granted.keys) == [
            "com.apple.security.app-sandbox", "com.apple.security.automation.apple-events",
            "com.apple.security.temporary-exception.apple-events",
            "com.apple.security.files.downloads.read-write",
            "com.apple.security.temporary-exception.files.home-relative-path.read-only",
            "com.apple.security.temporary-exception.files.home-relative-path.read-write",
        ])
        #expect(
            granted["com.apple.security.temporary-exception.apple-events"] as? [String]
                == [SystemMessagesConnection.bundleIdentifier])
        let home = UserHome.path
        let relative = { (path: String) in String(path.dropFirst(home.count)) }
        #expect(
            granted["com.apple.security.temporary-exception.files.home-relative-path.read-only"] as? [String]
                == [
                    relative(ChatDatabase.defaultPath), relative(ChatDatabase.defaultPath) + "-wal",
                    relative(ChatDatabase.defaultPath) + "-shm",
                    relative(AttachmentExporter.defaultAttachmentsRoot.path) + "/",
                ])
        #expect(
            granted["com.apple.security.temporary-exception.files.home-relative-path.read-write"] as? [String]
                == ["/Library/Logs/codes.eneko.mcp/"])
    }

    @Test("Packing prepares Messages' icon, and checks the sandbox, the tools and Scripting Bridge")
    func packingChecks() throws {
        let script = try text("scripts/pack.sh")
        #expect(script.contains("NAME=\"\(MessagesMCPServer.name)\""))
        #expect(script.contains("--identifier \"codes.eneko.$NAME\""))
        for step in [
            "APPLICATION=\"/System/Applications/Messages.app\"",
            "scripts/prepare-icon.sh\" Resources/icon.png extension/icon.png \"$APPLICATION\"",
            "scripts/check-no-scripting-bridge.sh", "scripts/check-sandbox.sh", "scripts/check-tools.sh",
        ] {
            #expect(script.contains(step), "\(step)")
        }
    }

    @Test("The package requires macOS 27.0, declares no third-party dependency and the manifest no setting")
    func package() throws {
        let package = try text("Package.swift")
        #expect(package.contains(".macOS(\"27.0\")"))
        #expect(!package.contains(".package("), "Package.swift declares a dependency")
        #expect(!package.contains(".product("))
        #expect(try manifest()["user_config"] == nil)
    }

    @Test("The README does not show the icon of Messages")
    func readmeShowsNoApplicationIcon() throws {
        #expect(!(try text("README.md")).contains("icon.png"))
    }
}
