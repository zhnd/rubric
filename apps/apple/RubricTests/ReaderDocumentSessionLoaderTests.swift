import Foundation
import PDFKit
import SwiftData
import XCTest
@testable import Rubric

private struct MockMigrationError: LocalizedError {
    let errorDescription: String?
}

final class ReaderDocumentSessionLoaderTests: XCTestCase {
    @MainActor
    private func makeInMemoryModelContext() throws -> ModelContext {
        let schema = Schema([
            DocumentRecord.self,
            BookmarkRecord.self,
            AnnotationRecord.self,
            TranslationCache.self,
            AgentEndpoint.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        return ModelContext(container)
    }

    private func makeRecord(id: UUID = UUID()) -> DocumentRecord {
        DocumentRecord(
            id: id,
            title: "Attention Is All You Need",
            fileURLString: "file:///tmp/attention.pdf",
            bookmarkData: Data(),
            fileHash: "hash-\(id.uuidString)",
            pageCount: 15
        )
    }

    @MainActor
    func testReturnsFailedWhenRecordNotFound() throws {
        let context = try makeInMemoryModelContext()
        let loader = ReaderDocumentSessionLoader(
            fetchRecord: { _, _ in nil }
        )

        let outcome = loader.load(documentID: UUID(), modelContext: context)
        if case .failed(let record, let message) = outcome {
            XCTAssertNil(record)
            XCTAssertTrue(message.contains("找不到"))
        } else {
            XCTFail("Expected .failed when DocumentRecord is missing")
        }
    }

    @MainActor
    func testReturnsMissingFilePreservingRecordForRelocation() throws {
        let context = try makeInMemoryModelContext()
        let expectedRecord = makeRecord()
        let loader = ReaderDocumentSessionLoader(
            fetchRecord: { _, _ in expectedRecord },
            resolveURL: { _, _ in .failure(.fileMissing(lastKnownPath: "/Users/test/paper.pdf")) }
        )

        let outcome = loader.load(documentID: expectedRecord.id, modelContext: context)
        if case .missingFile(let record, let path) = outcome {
            XCTAssertEqual(record.id, expectedRecord.id)
            XCTAssertEqual(path, "/Users/test/paper.pdf")
        } else {
            XCTFail("Expected .missingFile outcome")
        }
    }

    @MainActor
    func testReturnsFailedWhenPDFDocumentCannotBeOpened() throws {
        let context = try makeInMemoryModelContext()
        let expectedRecord = makeRecord()
        let loader = ReaderDocumentSessionLoader(
            fetchRecord: { _, _ in expectedRecord },
            resolveURL: { _, _ in .success(URL(fileURLWithPath: "/tmp/corrupted.pdf")) },
            openPDF: { _ in nil }
        )

        let outcome = loader.load(documentID: expectedRecord.id, modelContext: context)
        if case .failed(let record, let message) = outcome {
            XCTAssertEqual(record?.id, expectedRecord.id)
            XCTAssertTrue(message.contains("corrupted.pdf"))
        } else {
            XCTFail("Expected .failed when PDF cannot be parsed")
        }
    }

    @MainActor
    func testLoadsSessionWithMigrationCountAndBookmarksAndSurvivesMigrationError() throws {
        let context = try makeInMemoryModelContext()
        let expectedRecord = makeRecord()
        let sampleURL = URL(fileURLWithPath: "/tmp/attention.pdf")
        let sampleBookmark = BookmarkRecord(documentId: expectedRecord.id, pageIndex: 3, title: "Scaled Attention")

        // Happy path with legacy migration
        let happyLoader = ReaderDocumentSessionLoader(
            fetchRecord: { _, _ in expectedRecord },
            resolveURL: { _, _ in .success(sampleURL) },
            openPDF: { _ in PDFDocument() },
            migrateLegacyAnnotations: { _, _, _, _ in 4 },
            loadBookmarks: { _, _ in [sampleBookmark] }
        )

        let happyOutcome = happyLoader.load(documentID: expectedRecord.id, modelContext: context)
        if case .loaded(let session) = happyOutcome {
            XCTAssertEqual(session.record.id, expectedRecord.id)
            XCTAssertEqual(session.fileURL, sampleURL)
            XCTAssertEqual(session.migratedLegacyCount, 4)
            XCTAssertNil(session.migrationErrorMessage)
            XCTAssertEqual(session.bookmarks.count, 1)
        } else {
            XCTFail("Expected .loaded outcome")
        }

        // Migration error must NOT block opening the PDF
        let degradedLoader = ReaderDocumentSessionLoader(
            fetchRecord: { _, _ in expectedRecord },
            resolveURL: { _, _ in .success(sampleURL) },
            openPDF: { _ in PDFDocument() },
            migrateLegacyAnnotations: { _, _, _, _ in
                throw MockMigrationError(errorDescription: "Read-only volume")
            },
            loadBookmarks: { _, _ in [] }
        )

        let degradedOutcome = degradedLoader.load(documentID: expectedRecord.id, modelContext: context)
        if case .loaded(let session) = degradedOutcome {
            XCTAssertEqual(session.migratedLegacyCount, 0)
            XCTAssertEqual(session.migrationErrorMessage, "旧版高亮迁移失败：Read-only volume")
        } else {
            XCTFail("Expected .loaded even when legacy migration throws")
        }
    }
}
