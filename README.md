# apple-messages-mcp

A local MCP server, written in Swift, that gives Claude Messages on this Mac. It ships as a Claude extension and reaches Messages by two routes with different permissions.

**Messages' own scripting dictionary**, through Apple events built in this server's own process (no Scripting Bridge, no `osascript`): accounts, participants, chats and file transfers are listed with Messages' own property names, and `messages_send` sends one text or one file with the dictionary's `send` command. A send reaches only a participant or a chat that Messages already lists, never a new address. The dictionary has no message text. Messages must be running; the server never launches it.

**The history, a declared exception to "native interfaces only".** Message text exists only in Messages' private database, `~/Library/Messages/chat.db`, which has no public interface. The server opens it read-only and reads through its write-ahead log. Its schema is Apple's, undocumented and free to change, and macOS protects the folder it is in. `messages_export_attachments` depends on it as well: it finds each attachment's file there and copies it into `~/Downloads`.

Not affiliated with or endorsed by Apple Inc.

## Tools

| Tool | What it does |
|---|---|
| `messages_status` | Checks the two things this server needs: access to the Messages database, which macOS gives only by hand in System Settings, and Automation permission to control Messages. It reads no message text and sends no Apple event; the database is opened only to count its rows. |
| `messages_list_accounts` | Lists Messages' accounts, the iMessage, SMS and RCS services this Mac can send through, by Apple events as Messages' scripting dictionary defines them. Messages must be running; this server never launches it. A property Messages would not give is null, and the row's 'unread' object names it with the Apple event error number. |
| `messages_list_participants` | Lists the participants Messages knows, the people and addresses a message can be sent to, by Apple events as Messages' scripting dictionary defines them. account_id keeps those of one account and chat_id those of one chat; give at most one. Messages must be running; this server never launches it. A property Messages would not give is null, and the row's 'unread' object names it with the Apple event error number. |
| `messages_list_chats` | Lists Messages' chats by Apple events as its scripting dictionary defines them; account_id keeps those of one account. Messages must be running; this server never launches it. A property Messages would not give is null, and the row's 'unread' object names it with the Apple event error number. |
| `messages_list_file_transfers` | Lists the files Messages is sending or receiving, or holds, by Apple events as its scripting dictionary defines them. Messages must be running; this server never launches it. A property Messages would not give is null, and the row's 'unread' object names it with the Apple event error number. |
| `messages_send` | Sends one text or one file with Messages' own send command to a participant or a chat that Messages already lists. IT CANNOT BE UNDONE: there is no recall, and the recipient may read it at once. A new phone number or address cannot be addressed. A file is sent only from ~/Downloads or from Messages' own attachment folder, ~/Library/Messages/Attachments. One send event is given and never repeated, so a time-out or an error reply leaves it unknown whether the message went out. This server writes nothing to the Messages database; Messages records the message itself. |
| `messages_list_conversations` | Lists the conversations of Messages' history, read from its private database, ~/Library/Messages/chat.db, which has no public interface; its schema is Apple's and can change between macOS releases. A conversation's id is the row id of its chat there. name_or_address_contains keeps those whose name, identifier or a participant's address contains a text. |
| `messages_get_conversation` | Reads the messages of one conversation from Messages' private database, ~/Library/Messages/chat.db. |
| `messages_get_message` | Reads one message in full from Messages' private database, ~/Library/Messages/chat.db. The database holds no contact names, so the sender is me or the address. |
| `messages_search` | Finds messages across every conversation in Messages' private database, ~/Library/Messages/chat.db. The filters combine with AND. Text is matched after each body is decoded, because macOS stores it in a binary blob that SQL cannot look inside, so one call reads at most 20000 messages, newest first; every filter but text_contains narrows what is read. |
| `messages_list_attachments` | Lists what is attached to the given messages, from Messages' private database, ~/Library/Messages/chat.db. It never copies or opens an attachment. |
| `messages_export_attachments` | Copies attachments out of Messages into ~/Downloads, directly and with the name each has; when a file of that name is already there it adds a number before the extension ("photo 2.heic"). It never overwrites. Each copy is first written under a hidden name in ~/Downloads, compared in size with its source and then moved to its final name. Messages' own files are left as they are, and only files inside ~/Library/Messages/Attachments are copied. A call takes at most 25 ids. The attachments are found in Messages' private database, ~/Library/Messages/chat.db. |

Each tool is its own permission switch in Claude. Sending requires `confirm=true` and `expected_name`, the recipient's name as Messages shows it, and is refused with both names, and nothing sent, when it differs. Every result shows the name of a conversation, chat, participant, account or attachment beside its id.

## What it can reach

It controls Messages and no other application. The first call that sends Messages an Apple event makes macOS ask "apple-messages-mcp wants to control Messages"; the grant is kept under System Settings → Privacy & Security → Automation. `messages_status` reports the state without sending an event and without asking.

It reads the Messages database, `chat.db` with its `-wal` and `-shm` files, and the `Attachments` folder of Messages, read-only, and writes `~/Downloads` for exports. The entitlements name those files and that folder, not `~/Library/Messages`. It sends a file only from `~/Downloads` or from `~/Library/Messages/Attachments`, because Messages reads the file outside this server's sandbox. It cannot use the network. It runs inside the App Sandbox with the entitlements in `Resources/entitlements.plist`.

macOS never asks for access to another app's protected data. Open System Settings → Privacy & Security → Files & Folders, add the server's binary, and inside its entry add the folder `~/Library/Messages`; it takes effect at once. Before macOS 27.3 only Full Disk Access exists, and it needs Claude restarted. `messages_status` and the error of a tool that needs it name the exact binary, which lives at

```
~/Library/Application Support/Claude/Claude Extensions/local.mcpb.eneko-codes.apple-messages-mcp/server/apple-messages-mcp
```

## Log

Every call is logged, reads included, to `~/Library/Logs/codes.eneko.mcp/apple-messages-mcp-<date>.jsonl`, one JSON object a line, readable by your account only and kept for 90 days. A line holds the time, the tool, its effect, the kind of object, the name and id of each object touched (a name is cut to 60 characters), how many there were, the outcome, the kind of error and the duration. A phone number or an email address is never logged: where Messages gives no name, an object is named by its kind and date ("message received, 2026-08-12 09:30", "conversation with one person"), with its row id, and the ids of the dictionary, which can contain an address, are left out. The one exception is the line written before a send, which holds `expected_name` as given. A call that sends is written once before it acts and once after. It never holds the text of a message, a search text, a file path or any other argument.

## Install and build

Requirements: macOS 27.0 or later, Swift 6.0 or later (Xcode 27 ships it) and a code signing identity.

Run `./scripts/pack.sh` from the repository folder. It checks that Scripting Bridge is not used, builds the release binary for Apple silicon, takes the icon from the Messages installed on this Mac (the icon is never committed), signs the binary with the entitlements, checks the sandbox and the tools, and writes `dist/apple-messages-mcp.mcpb`. Set `MCPB_SIGN_IDENTITY` to the name or hash of your Developer ID Application certificate; unset, it signs ad hoc and macOS asks for permission again after every rebuild. Then open `dist/apple-messages-mcp.mcpb` with Claude Desktop.

```bash
swift build --build-tests
swift test
```

The tests run against in-memory fakes, a fake of Messages' Apple events and a database and attachment folders they invent in a temporary directory. They need no permission, no running Messages and no real message.

## Known limits

- **Not run against Messages.** No Apple event was sent to Messages by the 1.0 code: the four listings, the names read beside ids, the send, the lookup of a participant or chat by id, the Automation consent flow and the export with the real folders on the signed binary are written from the scripting dictionary and from read-only probes of an earlier build, and are unverified as a whole. Whether a send reaches a participant it lists is unverified.
- **Measured by those probes.** `service type of every account` fails as a whole (-10000) and, one account at a time, for some accounts; a column that fails as a whole is read element by element, and a property that still cannot be read shows in the row's `unread` object with the Apple event error number. `ID of every participant of account[id]` fails with -10000, so `messages_list_participants` with `account_id` reads the application's participants with their accounts and keeps those whose account has that id. A participant was reached by `account[id].participant[name handle]` and by index in the application, which can name another person if the list changes, so only the first is used; a chat was reached by `get` by index.
- **A send reaches only what Messages lists.** It cannot address a new number, start a group or report delivery, and the receipt says that delivery was not read back. The id must name exactly one participant or chat, and `expected_name` must be its present name, or nothing is sent. A send is one event, never repeated; after a time-out or an error reply the result says the message may have been sent.
- **The recipient's name is read before the send.** It is the `name` Messages shows; for a participant without one, its `handle`; for a chat without one, the names of its participants (else their handles) joined with `, `.
- **A file is sent only from `~/Downloads` or `~/Library/Messages/Attachments`**, after links are resolved, and only a regular file with one link.
- **A listing reads every element's properties, whatever the page size.** Without ranges of elements the server asks Messages for one property of every participant, chat or file transfer at a time and cuts the page from the answer, so the cost grows with how many Messages holds. How long that takes on a large Messages was not measured. A listing stops reading rows after 30 seconds and says so.
- **The dictionary has no message text.** History comes from the database, which is why those tools need the folder grant and why a change in Apple's private schema can break them.
- **A search can stop early.** Because text lives in a binary blob SQL cannot filter, `messages_search` reads messages newest first until it has a page or has read 20000 of them, and reports how many it read and back to which date. When it stops at the ceiling, the result gives the `to_date` that goes on from the oldest message read. `conversation_id`, `participant_address`, `from_date`, `to_date`, `has_attachment`, `service` and `from_me` choose which messages are read; `text_contains` does not.
- **`to_date` is inclusive at the precision it is written in.** `2026-08-12` covers that whole day, `2026-08-12T09:00` that whole minute. A date that does not exist is refused.
- **A listing clips a message's text** to one line of at most 160 characters and says so, naming `messages_get_message`, which reads one message in full through `character_offset` and `max_characters`. The database holds no contact names, so a sender is `me` or the address.
- **Each page is a new read.** A message that arrives between two calls moves every row of a thread one place down, so the next page can repeat a row. A message written a moment ago can be missing: a transaction Messages has not committed is not visible.
- **Offloaded attachments are reported, not copied.** Older attachments move to iCloud and leave their database row with no file on disk; the export names their ids. Export copies from `~/Library/Messages/Attachments` only, after resolving links. Whether macOS marks a copy as downloaded is unverified.
- **Access to the folder cannot be requested from here.** The server can only detect the failure and name the fix.
- **Run with invented files.** An ad hoc signed probe built from this source, with entitlements of the same shapes under a folder of its own, read a database through its write-ahead log, read and copied an attachment, and was refused a sibling file, a sibling folder and a write. The signed server itself was only asked for `initialize`, `tools/list` and calls refused for their arguments.

## Licence

MIT.
