import AppKit
import CoreGraphics
import Foundation
import PDFKit
import SwiftData
@testable import Rubric

enum TestFixtures {
    @MainActor
    static func makeInMemoryModelContext() throws -> ModelContext {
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

    static func makeTempDirectory(prefix: String = "rubric-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func makeSyntheticPDFData(
        title: String? = nil,
        author: String? = nil,
        pages: [String] = ["Attention Is All You Need"]
    ) throws -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        var auxiliaryInfo: [CFString: Any] = [:]
        if let title {
            auxiliaryInfo[kCGPDFContextTitle] = title
        }
        if let author {
            auxiliaryInfo[kCGPDFContextAuthor] = author
        }
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(
                consumer: consumer,
                mediaBox: &mediaBox,
                auxiliaryInfo.isEmpty ? nil : auxiliaryInfo as CFDictionary
              ) else {
            throw NSError(domain: "RubricTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed creating PDF context"])
        }

        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for text in pages {
            ctx.beginPDFPage(nil)
            let attr = NSAttributedString(
                string: text,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            )
            let line = CTLineCreateWithAttributedString(attr)
            ctx.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(line, ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    static func writeSyntheticPDF(
        to directory: URL,
        filename: String,
        title: String? = nil,
        author: String? = nil,
        pages: [String] = ["Rubric Test Content"]
    ) throws -> URL {
        let data = try makeSyntheticPDFData(title: title, author: author, pages: pages)
        let url = directory.appendingPathComponent(filename)
        try data.write(to: url)
        return url
    }
}
