import Foundation

public enum AppleTimeUnit: String, Sendable, Equatable {
    case seconds
    case nanoseconds
}

public enum AppleAbsoluteTime {

    public static let referenceOffset: TimeInterval = 978_307_200

    static let nanosecondFloor: Int64 = 100_000_000_000

    public static func unit(ofRawValue raw: Int64) -> AppleTimeUnit {
        abs(raw) >= nanosecondFloor ? .nanoseconds : .seconds
    }

    public static func date(fromRawValue raw: Int64) -> Date? {
        guard raw != 0 else { return nil }
        let seconds: TimeInterval =
            switch unit(ofRawValue: raw) {
            case .nanoseconds: TimeInterval(raw) / 1_000_000_000
            case .seconds: TimeInterval(raw)
            }
        return Date(timeIntervalSince1970: seconds + referenceOffset)
    }
}
