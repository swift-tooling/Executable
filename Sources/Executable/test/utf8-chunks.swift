import Foundation

/// Decodes process output chunk by chunk, holding back a character split over two chunks.
@_spi(Testing) public actor UTF8Chunks {
    private var pending = Data()

    public init() {}

    public func append(_ chunk: Data) -> String {
        pending.append(chunk)
        let complete = pending.count - Self.unfinished(pending)
        let text = String(decoding: pending.prefix(complete), as: UTF8.self)
        pending = Data(pending.dropFirst(complete))
        return text
    }

    /// What is left when the output ends; an unfinished character becomes a replacement one.
    public func finish() -> String {
        defer { pending = Data() }
        return String(decoding: pending, as: UTF8.self)
    }

    /// Bytes at the end that start a character without completing it (0...3).
    private static func unfinished(_ data: Data) -> Int {
        for (offset, byte) in data.suffix(3).reversed().enumerated() {
            let length: Int
            switch byte {
            case 0x80...0xBF: continue
            case 0xC0...0xDF: length = 2
            case 0xE0...0xEF: length = 3
            case 0xF0...0xF7: length = 4
            default: return 0
            }
            return offset + 1 < length ? offset + 1 : 0
        }
        return 0
    }
}
