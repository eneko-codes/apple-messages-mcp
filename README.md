<p align="center">
  <img src="extension/icon.png" width="128" height="128" alt="apple-messages-mcp icon">
</p>

# apple-messages-mcp

A local MCP server, written in Swift, that gives Claude read access to the Messages
database on this Mac, and a confirmed path for sending a message through the Shortcuts
app. It ships as a Claude extension.

Reading and sending take different routes, with different failure modes and different
permissions. Reading opens `~/Library/Messages/chat.db` directly, read-only and read
through its write-ahead log — there is no framework for Messages, so the database is the
only complete source, and it costs the broadest permission on the Mac, Full Disk Access. Sending goes
through a shortcut named exactly **"Claude Send Message"** that you build yourself in
the Shortcuts app: there is nothing to configure, and it works even when the database
cannot be opened at all.

Not affiliated with or endorsed by Apple Inc.

## Tools

| Tool | What it does |
|---|---|
| `messages_status` | Checks whether this server can read the Messages database and whether the send shortcut exists. It reads no messages. |
| `messages_list_conversations` | Lists conversations; 'query' keeps those whose name, identifier or participants contain a text. A conversation's id is chat.ROWID in the local database: it means nothing on another Mac and can change if Messages is restored from a backup. |
| `messages_get_conversation` | Reads the messages of one conversation by its id. |
| `messages_search` | Finds messages across every conversation. The filters combine with AND: query, participant, conversation_id, from_date and to_date (both included), has_attachment, service and from_me. Text is matched after each body is decoded, because macOS stores it in a binary blob that SQL cannot look inside, so one call reads at most 20000 messages, newest first; every filter but 'query' narrows what is read. |
| `messages_list_attachments` | Lists what is attached to the given messages. It never copies or opens an attachment. |
| `messages_send` | Sends one iMessage or SMS by running the configured shortcut. It cannot be undone: there is no recall, and the recipient may read it at once. It writes nothing to the Messages database, which this server only reads. Nothing but this tool's own permission switch in Claude Desktop gates it: there is no list of allowed recipients. |

## Install

### Requirements

- macOS 15 or later
- Swift 6.0 or later (Xcode 26 ships it)
- A code signing identity. Ad-hoc works, but every rebuild then asks for permission
  again — see Signing.
- A shortcut named exactly `Claude Send Message`, built by hand, if you want to send —
  see Grant the permissions.

### Build and install

Releases on GitHub carry the source only, with no package, so you build the package yourself. With Xcode or its command line tools installed, run `./scripts/pack.sh` from the repository folder. It builds the release binary for Apple silicon, signs it and writes `dist/apple-messages-mcp.mcpb`. Then open `dist/apple-messages-mcp.mcpb` with Claude Desktop: double-click it, or choose Settings › Extensions › Advanced settings › Install Extension.

### Signing

The Swift build leaves a signature made by the linker. macOS treats a binary signed that way as signed by nobody and never shows it a permission dialog, so the packaging script always signs the binary again.

Unless told otherwise, it signs ad hoc: a signature with no certificate behind it. That is enough for macOS to run the server and to ask for the permissions it needs. But an ad-hoc signature carries no designated requirement, so macOS ties each permission to the hash of that one binary and asks again after every rebuild.

To keep permissions across rebuilds, sign with a certificate of your own: set `MCPB_SIGN_IDENTITY` to its name or its hash before running the script. Moving from ad hoc to a certificate, or from one certificate to another, costs one fresh round of permission dialogs.

### Set up

#### Grant the permissions

Reading and sending are granted separately, because they go through entirely different
mechanisms.

**Full Disk Access, for reading.** This has no Info.plist key and no dialog — a server
cannot ask for it. Call `messages_status`; if the database is unreadable it names the
exact fix: System Settings → Privacy & Security → Full Disk Access, and the exact
binary to add, which lives at

```
~/Library/Application Support/Claude/Claude Extensions/local.mcpb.eneko-codes.apple-messages-mcp/server/apple-messages-mcp
```

**A shortcut, for sending.** Sending is off until you build one named **exactly**
`Claude Send Message` in the Shortcuts app. The name is fixed in code, not a setting —
there is nothing left to configure in the extension itself. This server hands the
shortcut its input as JSON, `{"recipient": "…", "text": "…"}`, so build it to:

1. Get the shortcut's input as a dictionary.
2. Read the `recipient` value and the `text` value from it.
3. Pass those to **Send Message**, addressed to `recipient` with `text` as the body.

Test it once by hand, sending to yourself, before trusting it to a live call. The first
time `messages_send` actually runs the shortcut, macOS raises an Automation consent
prompt for this binary controlling Shortcuts; the grant then lives under System
Settings → Privacy & Security → Automation. Sending still needs its own tool switch in
Claude Desktop set to something other than "prohibit" — see
Tool switches.

The binary is **its own privacy subject**: Claude Desktop launches MCP servers through
`Contents/Helpers/disclaimer`, which calls `responsibility_spawnattrs_setdisclaim`, so
the child cannot inherit Claude.app's own permissions. The embedded `Resources/Info.plist` carries
`NSAppleEventsUsageDescription`. This server sends no Apple event itself — sending runs
`/usr/bin/shortcuts` as a subprocess — so the key is declared against a prompt that may be
attributed to this binary rather than to `shortcuts`. To check it is embedded:

```bash
otool -P extension/server/apple-messages-mcp | grep NSAppleEventsUsageDescription
```

## Known limits

- **A search can stop early.** Because text lives in a binary blob SQL cannot filter,
  `messages_search` reads messages newest first until it has a page or has read 20,000 of
  them, whichever comes first, and always reports how many it read and back to which
  date. When it stops at the ceiling, the first line of the result says so and gives the
  `to_date` that goes on from the oldest message read. `conversation_id`, `participant`,
  `from_date`, `to_date`, `has_attachment`, `service` and `from_me` choose which messages
  are read, so they move the ceiling; `query` does not.
- **`to_date` is inclusive at the precision it is written in.** `2026-08-12` covers that
  whole day, `2026-08-12T09:00` that whole minute, `2026-08-12T09:00:07` that second. A
  date that does not exist (30 February, an hour a clock change skips) is refused.
- **No tool reads one message in full.** `messages_get_conversation` and `messages_search` show
  each text on one line of at most 160 characters. A longer message is clipped, the result
  says so, and the rest of it cannot be read through this server.
- **Each page is a new read.** A message that arrives between two calls moves every row of
  a thread one place down, so the next page can repeat the last row of the one before.
- **A message written a moment ago can be missing.** Reads go through the write-ahead
  log, but a transaction Messages has not committed yet is not visible. `messages_status`
  reports the size of the log.
- **Offloaded attachments are reported as absent, not as an error.** Older attachments
  move to iCloud and leave their database row behind with no file on disk;
  `messages_list_attachments` says so rather than failing.
- **No group creation and no read receipts.** A send goes to one recipient address, so it
  cannot start a group thread. A row does not say whether a message was delivered or
  read; a conversation's unread count is the only read state shown.
- **Full Disk Access cannot be requested from here.** There is no dialog and no
  Info.plist key for it; the only honest thing a server can do is detect the failure and
  name the fix.

## Development

```bash
swift build
swift test
```

The suite runs against an in-memory fake (`FakeMessageStore`), against a database it
invents in a temporary directory with the tables and columns the reader uses, including
rows left only in the write-ahead log, and against a shell script it writes to stand in
for `/usr/bin/shortcuts` — no Full Disk Access, no real database, no real shortcut, and no
message ever leaves the process. `BoundsTests` holds every bound, notice and length of the
tool standard to the constants.

`CLAUDE.md` holds the data rule for agents in this repository: tests never use the owner's
real conversations. Debugging against live data is the owner's decision, asked for one
run at a time; a read works on a copy of `chat.db` and its `-wal` and `-shm` files in a
temporary directory, never the live file, and a send needs that question every time, is
marked `TESTING: ...` and goes only to the owner's own number.

## Licence

MIT.
