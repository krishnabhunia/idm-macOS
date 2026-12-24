import Foundation

/// Splits a byte stream into messages and back: 4 bytes of length in the computer's own byte order, then that many bytes of JSON.
public struct NativeMessageCodec: Sendable {
    /// Browsers refuse longer messages from a helper.
    public static let limitToBrowser = 1024 * 1024
    /// Browsers send no longer messages to a helper.
    public static let limitFromBrowser = 64 * 1024 * 1024

    public struct TooLong: Error, Hashable {
        public let length: Int
    }

    private let limit: Int
    private var buffer = Data()

    public init(limit: Int) { self.limit = limit }

    public static func frame(_ json: Data, limit: Int) throws -> Data {
        guard json.count <= limit else { throw TooLong(length: json.count) }
        return withUnsafeBytes(of: UInt32(json.count)) { Data($0) } + json
    }

    /// Adds bytes as they arrive, in pieces of any size.
    public mutating func append(_ data: Data) { buffer.append(data) }

    /// The next complete message, or nil until more bytes arrive. After an error the stream cannot be read any further.
    public mutating func next() throws -> Data? {
        guard buffer.count >= 4 else { return nil }
        let length = Int(buffer.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard length <= limit else { throw TooLong(length: length) }
        guard buffer.count >= 4 + length else { return nil }
        let start = buffer.startIndex + 4
        let message = Data(buffer[start..<(start + length)])
        buffer = Data(buffer[(start + length)...])
        return message
    }
}
