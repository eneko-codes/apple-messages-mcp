import Foundation

public enum Configuration {

    public static let offsetRange = 0...10_000_000

    public static let conversationLimitRange = 1...200
    public static let defaultConversationLimit = 50

    public static let messageLimitRange = 1...100
    public static let defaultMessageLimit = 30

    public static let attachmentLimitRange = 1...50
    public static let defaultAttachmentLimit = 20

    public static let scriptingLimitRange = 1...100
    public static let defaultScriptingLimit = 25

    public static let participantsPerChat = 10

    public static let maximumMessageIDs = 2 * messageLimitRange.upperBound

    public static let maximumExportIDs = 25

    public static let identifierRange = 1...9_007_199_254_740_991

    public static let messageWindowRange = 1...30_000
    public static let defaultMessageWindow = 10_000

    public static let textWidth = 160
    public static let labelColumnWidth = 44
    public static let senderColumnWidth = 40

    public static let errorDetailWidth = 1_000

    public static let scanLimit = 20_000

    public static let scriptingSeconds = 30
    public static let exportSeconds = 40

    public static let maximumSendCharacters = 4_000
    public static let maximumScriptingIdentifierCharacters = 320
    public static let maximumPathCharacters = 1_024
    public static let maximumNameCharacters = 1_000
}
