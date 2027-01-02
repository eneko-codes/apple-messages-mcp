# CLAUDE.md

## Data rule

No tool modifies or deletes an existing message. `messages_send` sends, and no agent working on this repository sends an Apple event to the real Messages or sends anything to a real person. `messages_export_attachments` only copies into the folder the person chose last and never overwrites.

Tests run against fakes: `FakeMessageStore` and `FakeMessagesScripting` for the tools, `FakeMessagesConnection` for the Apple events, and a database and attachment folders the suite invents in a temporary directory. Never the owner's real conversations.

Debugging against live data is the owner's call: ask once, as an explicit choice, naming the tools, the data and what would be left behind. A send has no copy equivalent: it reaches a real person, so it is marked `TESTING: ...` and goes only to the owner's own number. On a signed binary check only `initialize`, `tools/list` and calls refused for their arguments.

`SystemMessageStore` takes a `databasePath`: work on a copy of `chat.db` with its `-wal` and `-shm` files in a temporary directory you made, never the live file, and delete it in the same session.

## Two routes

The accounts, participants, chats and file transfers and the send go through Messages' scripting dictionary (`/System/Applications/Messages.app/Contents/Resources/Messages.sdef`) by Apple events built in Swift: `AppleEvents.swift` and `AppleEventDescriptors.swift` build and decode them, `MessagesDictionary.swift` holds every code, `MessagesSession.swift` sends and reads, `EventMessagesScripting.swift` is the store behind `MessagesScripting`, and `SystemMessagesConnection.swift` is the only code that sends an event. `SdefTests` compares each code with the installed dictionary.

The history tools and the export read `~/Library/Messages/chat.db`, private storage with no public interface and an approved exception to "native interfaces only": the dictionary has no message text and no other API returns it. Its schema is Apple's and free to change, so `PRAGMA table_info` checks the columns before they are trusted. Reads are the SQLite C API, opened read-only through a URI filename and read through the write-ahead log; `immutable=1` is used only when no `-wal` and `-shm` pair exists, because with one it would hide the newest messages. POSIX `open(2)` and `errno` is the only way to tell a privacy denial from a missing file.

## Names and the send

A conversation is named by its label (the group name, else its participants' addresses), a chat or participant by the `name` Messages shows, an account by its `description`. `Naming.same` compares an expected name with the present one, ignoring letter case and surrounding spaces only.

`messages_send` requires `expected_name` and `confirm`. `EventMessagesScripting.recipient` finds the recipient by reading every id, refuses none or several, reads the present name (a participant's `name`, else its `handle`; a chat's `name`, else its participants' names or handles joined with `, `), and gives the one send event only when the name matches. The event is never repeated: a time-out or any error reply to it says the message may have been sent, and only a refusal of the Automation permission says it was not. A task abandoned by the call's deadline gives no send event afterwards.

A participant is reached as `account[id].participant[name handle]`, the one shape measured to read its own id back; the handle and the account come from one reading of the application's participants, and the event goes only if the `ID` read back equals the id asked for. A chat is reached by `get` by index. `every participant of account[id]` fails with -10000, so a participant listing narrowed to an account keeps the rows whose account has that id.

A file to send is checked in `MessageTools.sendableFile` before any event: after following Finder aliases (`FinderAlias.swift`, an original outside these folders counts as unreadable) and resolving links it must be a regular file with one link inside a folder the person chose or `~/Library/Messages/Attachments`, because Messages reads it outside this server's sandbox.

The send has never been run against Messages, and the receipt says that delivery was not read back.

## Listings

A listing reads one Apple event per property for every element, never a range of elements (Music refuses them) and never a property of an object property: an object a row names is resolved first and its id and name read from it. A column that fails as a whole is read per element, and a property that still fails shows in the row's `unread` object with its error number.

`messages_search` reads one match more than the page holds and at most `Configuration.scanLimit` rows. The date range is pushed into SQL a second wider at each end and settled in Swift. When the ceiling stops a scan the result names the `to_date` that goes on from the oldest row read.

A row clips a message's text to `Configuration.textWidth` and its notice names `messages_get_message`, which reads one message through a `character_offset` window. A name, a participant list or an address is shown whole, so a page of such rows holds fewer of them. The database holds no contact names: a sender is `me` or the address, and a message is named in results and in the log by sender and date, never by its text.

## Export

`AttachmentExporter` resolves links in the attachment path and in the attachments folder, requires the source to lie inside it and be a regular file, and reports a file that is not there as not on this Mac. The copy goes first to a hidden, UUID-named file in the folder chosen last whose size is compared with the source's, then `FileManager.moveItem`, which refuses an existing file, moves it to its name with ` 2`, ` 3` before the extension when taken. On any failure only the hidden file is removed.

## Access

The folders for sending and exporting are the person's choice: `ChosenFolders` opens the panel, keeps the bookmarks and reopens them, and no code or entitlement names one. Ask it for its `paths` and `destination` on each call, because a folder can be chosen while the server runs.

The entitlements name `chat.db`, its `-wal` and `-shm` files and the `Attachments/` folder, not `~/Library/Messages/`. `ManifestTests` ties them to the paths the code opens. An ad hoc signed probe built from this source, with the same shapes under a folder of its own, read the database through its write-ahead log, read and copied an attachment, and was refused a sibling file, a sibling folder and a write.

## Changes

- Three files carry the version and must agree: `extension/manifest.json`, `MessagesMCPServer.version` and `CFBundleShortVersionString` in `Resources/Info.plist`. `ManifestTests` checks it.
- The README's tool table and the manifest's tool list quote each tool's description: `ManifestTests` checks the table and `scripts/check-tools.sh` the list.
- Sizes are constants in `Configuration`; schemas quote them by interpolation, and `BoundsTests` holds every bound and notice.
- The log holds no phone number and no email address: `LogName` names an object by what Messages shows when that is not an address, else by kind and date and the row id, and leaves out dictionary ids. `ToolContractTests` runs every tool against the fake and looks for its addresses in the lines; the begin line of a send, written by the shared `CallLog`, holds `expected_name` as given and is the one exception.
