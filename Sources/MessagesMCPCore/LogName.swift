import Foundation

enum LogName {
    private static let phone = try! NSRegularExpression(pattern: #"\+?\d[\d\s().-]{5,}\d"#)

    static func isAnAddress(_ text: String) -> Bool {
        if text.contains("@") { return true }
        return phone.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func safe(_ text: String?, _ fallback: String) -> String {
        guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty, !isAnAddress(text) else {
            return fallback
        }
        return text
    }

    static func conversation(_ conversation: Conversation) -> String {
        safe(
            conversation.displayName,
            conversation.participants.count <= 1
                ? "conversation with one person" : "group conversation of \(conversation.participants.count) people")
    }

    static func date(_ date: Date?, calendar: Calendar) -> String {
        guard let date else { return "no date" }
        let minute = DateFormatter()
        minute.calendar = calendar
        minute.timeZone = calendar.timeZone
        minute.locale = Locale(identifier: "en_US_POSIX")
        minute.dateFormat = "yyyy-MM-dd HH:mm"
        return minute.string(from: date)
    }

    static func message(_ record: MessageRecord, calendar: Calendar) -> String {
        "message \(record.isFromMe ? "sent" : "received"), \(date(record.date, calendar: calendar))"
    }
}
