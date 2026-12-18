import Foundation

public enum AttributedBody {

    private static let cStringMarker: [UInt8] = [0x84, 0x01, 0x2b]

    static let maximumTextBytes = 1 << 20

    public static func text(from blob: Data) -> String? {
        let bytes = [UInt8](blob)
        guard let markerEnd = indexAfterMarker(in: bytes) else { return nil }
        guard let (length, textStart) = readLength(bytes, at: markerEnd) else { return nil }
        guard length > 0, length <= maximumTextBytes, textStart + length <= bytes.count
        else { return nil }

        let slice = Data(bytes[textStart..<(textStart + length)])
        return String(data: slice, encoding: .utf8)
    }

    private static func indexAfterMarker(in bytes: [UInt8]) -> Int? {
        guard bytes.count > cStringMarker.count else { return nil }
        for index in 0...(bytes.count - cStringMarker.count - 1) {
            if bytes[index] == cStringMarker[0], bytes[index + 1] == cStringMarker[1],
                bytes[index + 2] == cStringMarker[2]
            {
                return index + cStringMarker.count
            }
        }
        return nil
    }

    private static func readLength(_ bytes: [UInt8], at index: Int) -> (Int, Int)? {
        guard index < bytes.count else { return nil }
        switch bytes[index] {
        case let single where single < 0x80:
            return (Int(single), index + 1)

        case 0x81:
            guard index + 2 < bytes.count else { return nil }
            let value = UInt16(bytes[index + 1]) | UInt16(bytes[index + 2]) << 8
            return (Int(value), index + 3)

        case 0x82:
            guard index + 4 < bytes.count else { return nil }
            var value: UInt32 = 0
            for offset in 0..<4 { value |= UInt32(bytes[index + 1 + offset]) << (8 * offset) }
            return (Int(value), index + 5)

        default:
            return nil
        }
    }
}
