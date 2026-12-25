import Foundation
import OSLog

enum PDFAtomicWriteError: LocalizedError, Sendable {
    case dataRepresentationFailed
    case writeFailed(String)
    case directoryNotWritable(String)

    var errorDescription: String? {
        switch self {
        case .dataRepresentationFailed:
            return "无法生成标准 PDF 数据，请检查文档状态。"
        case .writeFailed(let detail):
            return "保存 PDF 失败：\(detail)"
        case .directoryNotWritable(let path):
            return "目标目录无写入权限：\(path)"
        }
    }
}

enum PDFAtomicWriter {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "PDFAtomicWriter")

    /// Writes raw PDF bytes to a temp file in the destination directory, fsyncs, and atomically replaces the target via `replaceItemAt`.
    nonisolated static func writeDataAtomically(_ data: Data, to destinationURL: URL) throws -> String {
        let standardizedDest = destinationURL.standardizedFileURL
        let directoryURL = standardizedDest.deletingLastPathComponent()
        let fileManager = FileManager.default

        if !fileManager.isWritableFile(atPath: directoryURL.path) {
            throw PDFAtomicWriteError.directoryNotWritable(directoryURL.path)
        }

        let tempURL = directoryURL.appendingPathComponent(".rubric-tmp-\(UUID().uuidString).pdf")
        var didMoveTemp = false
        defer {
            if !didMoveTemp, fileManager.fileExists(atPath: tempURL.path) {
                do {
                    try fileManager.removeItem(at: tempURL)
                } catch {
                    logger.error("Failed removing temp PDF file \(tempURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        do {
            try data.write(to: tempURL, options: [.withoutOverwriting])
            let handle = try FileHandle(forWritingTo: tempURL)
            do {
                try handle.synchronize()
                try handle.close()
            } catch {
                do {
                    try handle.close()
                } catch {
                    logger.error("Failed closing temp PDF handle: \(error.localizedDescription, privacy: .public)")
                }
                throw error
            }

            if fileManager.fileExists(atPath: standardizedDest.path) {
                _ = try fileManager.replaceItemAt(
                    standardizedDest,
                    withItemAt: tempURL,
                    backupItemName: nil,
                    options: [.usingNewMetadataOnly]
                )
            } else {
                try fileManager.moveItem(at: tempURL, to: standardizedDest)
            }
            didMoveTemp = true
            return try DocumentImporter.computeSHA256(for: standardizedDest)
        } catch {
            logger.error("Atomic PDF write failed for \(standardizedDest.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw PDFAtomicWriteError.writeFailed(error.localizedDescription)
        }
    }
}
