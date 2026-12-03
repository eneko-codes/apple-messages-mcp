import Foundation
import Testing

@testable import MessagesMCPCore

/// The subprocess runner below the store seam, run against a stand-in for
/// `/usr/bin/shortcuts`: a shell script this suite writes into a temporary directory. The
/// real `shortcuts` tool is never run and nothing is sent.
///
/// Everything goes through the listing (`shortcuts list`), which uses the same runner as a
/// send and needs no input file.
@Suite("Shortcut deadline")
struct ShortcutDeadlineTests {

    private final class StandIn {
        let directory: URL
        var path: String { directory.appendingPathComponent("shortcuts").path }

        /// `list` and `run` are the shell lines the stand-in executes for each subcommand.
        init(list: String = "echo 'Claude Send Message'", run: String) throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("apple-messages-mcp-standin-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let script = """
                #!/bin/sh
                if [ "$1" = "list" ]; then
                \(list)
                exit 0
                fi
                \(run)

                """
            try script.write(toFile: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        }

        func store(listTimeout: TimeInterval = 10, runTimeout: TimeInterval = 10) -> SystemMessageStore {
            SystemMessageStore(
                databasePath: directory.appendingPathComponent("absent.db").path, shortcutsExecutable: path,
                shortcutListTimeout: listTimeout, shortcutRunTimeout: runTimeout)
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    private func check(_ store: SystemMessageStore) async throws -> ShortcutCheck {
        try await store.status(sendShortcut: Configuration.sendShortcutName).sendShortcut
    }

    private func send(_ store: SystemMessageStore, text: String = "TESTING: invented") async throws -> SendReceipt {
        try await store.send(
            recipient: "+12125550101", text: text, shortcutName: Configuration.sendShortcutName)
    }

    @Test("A listing that never finishes is stopped at its deadline, and reads as 'could not be checked'")
    func stuckListingIsStopped() async throws {
        // `exec`, so the process the store stops is the one that is waiting, and nothing is
        // left running behind it.
        let standIn = try StandIn(list: "exec sleep 60", run: "exit 0")
        let started = ContinuousClock.now
        #expect(try await check(standIn.store(listTimeout: 0.5)) == .unknown("shortcuts list was still running after 0.5 seconds and was stopped"))
        #expect(ContinuousClock.now - started < .seconds(20))
    }

    @Test("A listing whose output stays open after it exits reads as 'could not be checked', not as too long")
    func outputLeftOpenIsNotACut() async throws {
        // The background child inherits standard output and holds it open past the drain wait.
        let standIn = try StandIn(list: "sleep 5 & echo 'Claude Send Message'", run: "exit 0")
        #expect(try await check(standIn.store()) == .unknown(
            "shortcuts list kept its output open \(ToolError.duration(Configuration.subprocessDrainSeconds)) "
                + "after it exited, so its listing may be incomplete"))
    }

    @Test("Output larger than a pipe holds is read whole")
    func largeOutputIsRead() async throws {
        // Past the 64 KB a pipe buffers, with the name on the last line: a reader that waited
        // for the exit first would leave the stand-in blocked on its own output, and one
        // that stopped reading early would never see the name.
        let standIn = try StandIn(
            list: "head -c 200000 /dev/zero | tr '\\0' 'o'; echo; echo 'Claude Send Message'", run: "exit 0")
        #expect(try await check(standIn.store()) == .installed)
    }

    @Test("A listing longer than the server reads answers nothing rather than 'missing'")
    func overlongListingIsUnknown() async throws {
        let bytes = Configuration.subprocessOutputBytes
        let standIn = try StandIn(list: "head -c \(bytes + 1) /dev/zero | tr '\\0' 'o'", run: "exit 0")
        #expect(
            try await check(standIn.store())
                == .unknown("shortcuts list printed more than \(bytes) bytes, more than this server reads"))
    }

    @Test("A shortcut that is listed is found, one that is not is reported missing, and a failed listing is neither")
    func listingIsRead() async throws {
        // Each stand-in is held in a constant: it deletes its script when it goes away.
        let listed = try StandIn(run: "exit 0")
        #expect(try await check(listed.store()) == .installed)
        let other = try StandIn(list: "echo 'Another Shortcut'", run: "exit 0")
        #expect(try await check(other.store()) == .missing)
        let failing = try StandIn(list: "echo 'no library' >&2; exit 3", run: "exit 0")
        #expect(try await check(failing.store()) == .unknown("shortcuts list ended with exit status 3: no library"))
    }

    @Test("A send to a shortcut that is not listed is refused, and nothing is run")
    func missingShortcut() async throws {
        let standIn = try StandIn(list: "echo 'Another Shortcut'", run: "touch \"$(dirname \"$0\")/ran\"")
        await #expect(throws: ToolError.sendShortcutMissing(name: Configuration.sendShortcutName)) {
            _ = try await send(standIn.store())
        }
        #expect(!FileManager.default.fileExists(atPath: standIn.directory.appendingPathComponent("ran").path))
    }

    @Test("A send whose listing fails says the check failed and that nothing was sent, and runs nothing")
    func failedListingRefusesTheSend() async throws {
        let standIn = try StandIn(list: "exit 3", run: "touch \"$(dirname \"$0\")/ran\"")
        await #expect(
            throws: ToolError.shortcutCheckFailed(
                name: Configuration.sendShortcutName, detail: "shortcuts list ended with exit status 3")
        ) {
            _ = try await send(standIn.store())
        }
        #expect(ToolError.shortcutCheckFailed(name: "x", detail: "y").message.contains("Nothing was sent."))
        #expect(!FileManager.default.fileExists(atPath: standIn.directory.appendingPathComponent("ran").path))
    }

    @Test("A send hands the shortcut the recipient and the exact text as JSON, and the receipt repeats them")
    func sendHandsOverJSON() async throws {
        // The stand-in prints the input file it was given, which is what a receipt shows.
        let standIn = try StandIn(run: "cat \"$4\"")
        let receipt = try await send(standIn.store(), text: "  TESTING: two\nlines  ")
        #expect(receipt.recipient == "+12125550101")
        #expect(receipt.text == "  TESTING: two\nlines  ")
        #expect(receipt.outputComplete)
        let printed = try #require(receipt.output?.data(using: .utf8))
        let payload = try #require(try JSONSerialization.jsonObject(with: printed) as? [String: String])
        #expect(payload == ["recipient": "+12125550101", "text": "  TESTING: two\nlines  "])
    }

    @Test("A shortcut that fails is reported with its own words and the warning that it may have sent")
    func failedRunIsReported() async throws {
        let standIn = try StandIn(run: "echo 'action failed' >&2; exit 1")
        await #expect(
            throws: ToolError.sendFailed(shortcut: Configuration.sendShortcutName, detail: "action failed")
        ) {
            _ = try await send(standIn.store())
        }
        #expect(
            ToolError.sendFailed(shortcut: "x", detail: "y").message.contains(
                "The message may or may not have been sent"))
    }

    @Test("A shortcut that prints more than the server reads leaves a receipt marked as cut")
    func overlongOutputIsCut() async throws {
        let bytes = Configuration.subprocessOutputBytes
        let standIn = try StandIn(run: "head -c \(bytes + 10) /dev/zero | tr '\\0' 'o'")
        let receipt = try await send(standIn.store())
        #expect(!receipt.outputComplete)
        #expect(receipt.output?.count == bytes)
    }
}
