import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif

/// Undoes the ordinary AES-128 (CBC) encryption of HLS pieces.
enum PieceCipher {
    #if canImport(CommonCrypto)
    static let isAvailable = true

    static func decrypt(_ data: Data, key: [UInt8], iv: [UInt8]) throws -> Data {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else { throw MediaProblem.unsupported }
        let capacity = data.count + kCCBlockSizeAES128
        var output = [UInt8](repeating: 0, count: capacity)
        var written = 0
        let status = data.withUnsafeBytes { input in
            CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                    key, key.count, iv, input.baseAddress, input.count, &output, capacity, &written)
        }
        guard status == CCCryptorStatus(kCCSuccess) else {
            throw DownloadFailure.unexpectedReply("A piece of the stream could not be decrypted.")
        }
        return Data(output[..<written])
    }
    #else
    static let isAvailable = false

    static func decrypt(_ data: Data, key: [UInt8], iv: [UInt8]) throws -> Data { throw MediaProblem.unsupported }
    #endif
}
