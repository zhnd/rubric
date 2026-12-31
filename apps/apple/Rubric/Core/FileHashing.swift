import CryptoKit
import Foundation
import OSLog

/// Shared streaming SHA-256 file hashing utility used by both `Library` and `PDFEngine`.
enum FileHashing {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "FileHashing")

    nonisolated static func computeSHA256(for url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer {
            do {
                try handle.close()
            } catch {
                logger.debug("Non-fatal error closing FileHandle after SHA256: \(error.localizedDescription, privacy: .public)")
            }
        }
        var hasher = SHA256()
        let chunkSize = 64 * 1024
        while true {
            let data = try handle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
