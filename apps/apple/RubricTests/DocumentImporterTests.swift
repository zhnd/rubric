import Foundation
import SwiftData
import Testing
@testable import Rubric

@MainActor
@Suite("DocumentImporter")
struct DocumentImporterTests {
    @Test("Imports PDF metadata, falls back to filename when title missing, and deduplicates by SHA-256")
    func importsAndDeduplicatesByHash() async throws {
        let dir = try TestFixtures.makeTempDirectory(prefix: "doc-importer")
        defer { try? FileManager.default.removeItem(at: dir) }

        let context = try TestFixtures.makeInMemoryModelContext()
        let firstURL = try TestFixtures.writeSyntheticPDF(
            to: dir,
            filename: "paper-v1.pdf",
            title: "Scaled Dot-Product Attention",
            author: "Vaswani et al.",
            pages: ["Page 1", "Page 2"]
        )

        let imported = try await DocumentImporter.importDocumentAsync(from: firstURL, modelContext: context)
        #expect(imported.title == "Scaled Dot-Product Attention")
        #expect(imported.author == "Vaswani et al.")
        #expect(imported.pageCount == 2)
        #expect(imported.fileHash.count == 64)

        // Copy identical bytes to a new path: must reuse the same DocumentRecord and refresh path/bookmark.
        let copyURL = dir.appendingPathComponent("paper-v1-copy.pdf")
        try FileManager.default.copyItem(at: firstURL, to: copyURL)
        imported.lastPageIndex = 1

        let deduplicated = try DocumentImporter.importDocument(from: copyURL, modelContext: context)
        #expect(deduplicated.id == imported.id)
        #expect(deduplicated.lastPageIndex == 1)
        #expect(deduplicated.fileURLString == copyURL.standardizedFileURL.absoluteString)

        let allRecords = try context.fetch(FetchDescriptor<DocumentRecord>())
        #expect(allRecords.count == 1)

        // PDF with no Title attribute falls back to filename stem.
        let untitledURL = try TestFixtures.writeSyntheticPDF(
            to: dir,
            filename: "fallback-name.pdf",
            title: nil,
            pages: ["Only page"]
        )
        let untitled = try DocumentImporter.importDocument(from: untitledURL, modelContext: context)
        #expect(untitled.title == "fallback-name")
    }

    @Test("Rejects non-file URLs, missing files, and corrupted non-PDF payloads")
    func rejectsInvalidInputs() throws {
        let dir = try TestFixtures.makeTempDirectory(prefix: "doc-importer-invalid")
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = try TestFixtures.makeInMemoryModelContext()

        let remoteURL = try #require(URL(string: "https://example.com/paper.pdf"))
        #expect(throws: DocumentImportError.self) {
            _ = try DocumentImporter.importDocument(from: remoteURL, modelContext: context)
        }

        let missingURL = dir.appendingPathComponent("missing.pdf")
        #expect(throws: DocumentImportError.self) {
            _ = try DocumentImporter.importDocument(from: missingURL, modelContext: context)
        }

        let corruptURL = dir.appendingPathComponent("corrupt.pdf")
        try Data("not a valid pdf".utf8).write(to: corruptURL)
        #expect(throws: DocumentImportError.self) {
            _ = try DocumentImporter.importDocument(from: corruptURL, modelContext: context)
        }
    }

    @Test("resolveURL recovers from corrupted bookmark via fallback URL and reports missing files")
    func resolvesBookmarkFallsBackAndReportsMissing() throws {
        let dir = try TestFixtures.makeTempDirectory(prefix: "doc-resolve")
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = try TestFixtures.makeInMemoryModelContext()

        let pdfURL = try TestFixtures.writeSyntheticPDF(to: dir, filename: "resolve.pdf")
        let record = try DocumentImporter.importDocument(from: pdfURL, modelContext: context)

        // Corrupt bookmark data -> must recover via fileURLString fallback and regenerate bookmark.
        record.bookmarkData = Data("broken-bookmark".utf8)
        let fallbackResult = DocumentImporter.resolveURL(for: record, modelContext: context)
        switch fallbackResult {
        case .success(let resolved):
            #expect(resolved.standardizedFileURL == pdfURL.standardizedFileURL)
            #expect(record.bookmarkData != Data("broken-bookmark".utf8))
        case .failure(let error):
            Issue.record("Expected fallback resolution to succeed, got \(error)")
        }

        // Remove file from disk -> must return .fileMissing.
        try FileManager.default.removeItem(at: pdfURL)
        let missingResult = DocumentImporter.resolveURL(for: record, modelContext: context)
        if case .failure(.fileMissing(let lastKnown)) = missingResult {
            #expect(lastKnown.contains("resolve.pdf"))
        } else {
            Issue.record("Expected .fileMissing after removing file")
        }
    }

    @Test("relocateDocument updates metadata and rejects hash collision with another DocumentRecord")
    func relocatesAndPreventsHashCollision() throws {
        let dir = try TestFixtures.makeTempDirectory(prefix: "doc-relocate")
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = try TestFixtures.makeInMemoryModelContext()

        let pdfA = try TestFixtures.writeSyntheticPDF(to: dir, filename: "a.pdf", pages: ["Document A"])
        let pdfB = try TestFixtures.writeSyntheticPDF(to: dir, filename: "b.pdf", pages: ["Document B", "Page 2"])
        let pdfC = try TestFixtures.writeSyntheticPDF(to: dir, filename: "c.pdf", pages: ["Document C", "P2", "P3"])

        let recordA = try DocumentImporter.importDocument(from: pdfA, modelContext: context)
        let recordB = try DocumentImporter.importDocument(from: pdfB, modelContext: context)

        // Relocating A to B's file must throw duplicateDocument instead of violating unique fileHash.
        do {
            _ = try DocumentImporter.relocateDocument(recordA, to: pdfB, modelContext: context)
            Issue.record("Expected duplicateDocument error when relocating to another record's PDF")
        } catch let error as DocumentImportError {
            if case .duplicateDocument(let existingTitle) = error {
                #expect(existingTitle == recordB.title)
            } else {
                Issue.record("Unexpected DocumentImportError: \(error)")
            }
        }

        // Relocating A to a distinct new PDF C succeeds and updates pageCount & fileHash.
        let relocatedURL = try DocumentImporter.relocateDocument(recordA, to: pdfC, modelContext: context)
        #expect(relocatedURL == pdfC.standardizedFileURL)
        #expect(recordA.pageCount == 3)
        #expect(recordA.fileHash == (try FileHashing.computeSHA256(for: pdfC)))
    }
}
