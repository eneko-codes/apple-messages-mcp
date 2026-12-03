import Foundation

/// The fixed values this server works to. None of them is a setting: the extension has
/// nothing to configure, and only the per-tool allow/ask/prohibit switch in Claude Desktop
/// controls what may be called.
public enum Configuration {

    /// The shortcut `messages_send` runs. Fixed, not configurable: a shortcut cannot be
    /// installed programmatically — macOS has no import API — so whoever wants sending
    /// has to build one by exactly this name. Documented in the README.
    public static let sendShortcutName = "Claude Send Message"

    // MARK: Pages
    //
    // Each maximum is a number of rows of ordinary width that fits
    // `ToolStandard.longestResult` with room to spare, and each default makes a call with
    // no optional argument about `ToolStandard.usualPage` or less. `BoundsTests` renders a
    // full page of the widest ordinary rows of every listing to hold both to that.

    /// Rows a listing may skip. One range for every tool that pages, so the advertised
    /// schema and the value the code uses cannot drift: both read this.
    public static let offsetRange = 0...10_000_000

    public static let conversationLimitRange = 1...200
    public static let defaultConversationLimit = 50

    /// For `messages_get_conversation` and `messages_search`, whose rows carry a message's text.
    public static let messageLimitRange = 1...100
    public static let defaultMessageLimit = 30

    public static let attachmentLimitRange = 1...50
    public static let defaultAttachmentLimit = 20

    /// The most message ids `messages_list_attachments` takes in one call: two full pages of
    /// messages. A longer list is refused, never shortened, because the ids left out would
    /// be messages the caller believes were looked at.
    public static let maximumMessageIDs = 2 * messageLimitRange.upperBound

    /// A row id. The upper end is the largest whole number every JSON client carries
    /// exactly; a value outside the range is refused, never moved to a neighbouring row.
    public static let identifierRange = 1...9_007_199_254_740_991

    // MARK: Widths

    /// How much of a message's text a row shows. The only field a row clips, and a result
    /// says so when it did.
    public static let textWidth = 160

    /// The widest the name and the sender columns are padded to. A longer value is shown
    /// whole and pushes the rest of its row to the right: a name or an address is never
    /// cut, because no other tool would return the rest of it.
    public static let labelColumnWidth = 44
    public static let senderColumnWidth = 40

    /// How much of what the shortcut printed a send receipt shows. The rest cannot be
    /// asked for again: a second call would send a second message.
    public static let shortcutOutputWidth = 2_000

    /// How much of what one `shortcuts` subprocess prints is kept, per stream. The rest
    /// is read, so the subprocess is never blocked on a full pipe, and dropped; a listing
    /// cut that way answers nothing, and a receipt says its output was cut.
    public static let subprocessOutputBytes = 1 << 20

    /// How long a subprocess's pipes are waited on after it exits. Only a child it left
    /// behind can hold one open by then, so a short wait reads everything already written.
    /// A send waits this long twice for each of its two subprocesses, on top of their
    /// deadlines.
    public static let subprocessDrainSeconds: TimeInterval = 2

    /// How much of another program's error text (SQLite, the `shortcuts` tool) an error
    /// repeats.
    public static let errorDetailWidth = 1_000

    // MARK: Scan and time

    /// How many rows a single search may read before it stops and says so.
    ///
    /// A text query cannot be pushed into SQL: bodies now live in `attributedBody`, a
    /// binary archive SQL cannot look inside, so matching happens in Swift after decoding.
    /// The ceiling bounds that scan. Newest rows are read first, so hitting it means "the
    /// newest N matches", never "no matches".
    public static let scanLimit = 20_000

    /// How long `shortcuts list` and `shortcuts run` may take before they are stopped. A
    /// send does both, so their sum has to stay inside `MessageTools.defaultTimeout`.
    public static let shortcutListSeconds = 10
    public static let shortcutRunSeconds = 30

    // MARK: Sending

    /// Longest body `messages_send` will hand to Shortcuts. Not a protocol limit — a
    /// guard against a runaway generation being delivered to a real person's phone.
    public static let maximumSendCharacters = 4_000

    /// Longest recipient `messages_send` accepts, well past any phone number or email
    /// address. Anything longer is a mistake, and the receipt repeats the recipient.
    public static let maximumRecipientCharacters = 320
}
