import AppKit
import CoreGraphics
import Foundation
import OSLog
import PDFKit
import SwiftData

struct PageMarkupSlice {
    let pageIndex: Int
    let page: PDFPage
    let lineRects: [CGRect]
    let cleanedText: String
}

struct PDFAnnotationSnapshot: Equatable, Sendable {
    let id: UUID
    let pageIndex: Int
    let kind: PDFMarkupKind
    let color: PDFMarkupColor
    let bounds: CGRect
    let quadPoints: [CGPoint]
    let contents: String
    let userName: String
    let modificationDate: Date?
}

enum PDFAnnotationEngine {
    static let flashHighlightOwner = "dev.rubric.flash"
    static let ctrlHoverHighlightOwner = "dev.rubric.ctrlHover"
    static let transientOwners: Set<String> = [flashHighlightOwner, ctrlHoverHighlightOwner]
    static let stickyNoteSize: CGFloat = 24.0

    private static let logger = Logger(subsystem: "dev.rubric.app", category: "PDFAnnotationEngine")

    /// Splits a potentially multi-line / cross-page `PDFSelection` into per-page slices preserving reading order.
    static func splitSelectionByPage(_ selection: PDFSelection, in document: PDFDocument) -> [PageMarkupSlice] {
        let orderedPages = selection.pages
        guard !orderedPages.isEmpty else { return [] }

        var rectsByPageIndex: [Int: [CGRect]] = [:]
        var textLinesByPageIndex: [Int: [AcademicTextLine]] = [:]
        var pageByIndex: [Int: PDFPage] = [:]

        for page in orderedPages {
            let idx = document.index(for: page)
            guard idx != NSNotFound else { continue }
            pageByIndex[idx] = page
        }

        for lineSelection in selection.selectionsByLine() {
            let lineText = lineSelection.string ?? ""
            for page in lineSelection.pages {
                let idx = document.index(for: page)
                guard idx != NSNotFound else { continue }
                pageByIndex[idx] = page
                let rect = lineSelection.bounds(for: page)
                guard rect.width > 0.1, rect.height > 0.1 else { continue }
                rectsByPageIndex[idx, default: []].append(rect)
                if !lineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    textLinesByPageIndex[idx, default: []].append(
                        AcademicTextLine(text: lineText, bounds: rect)
                    )
                }
            }
        }

        var slices: [PageMarkupSlice] = []
        var visited = Set<Int>()
        for page in orderedPages {
            let idx = document.index(for: page)
            guard idx != NSNotFound, visited.insert(idx).inserted else { continue }
            let collectedRects = rectsByPageIndex[idx] ?? []
            let lineRects: [CGRect]
            if collectedRects.isEmpty {
                let fallback = selection.bounds(for: page)
                lineRects = (fallback.width > 0.1 && fallback.height > 0.1) ? [fallback] : []
            } else {
                lineRects = collectedRects
            }
            guard !lineRects.isEmpty else { continue }

            let cleaned: String
            if let lines = textLinesByPageIndex[idx], !lines.isEmpty {
                cleaned = AcademicTextCleaner.clean(lines: lines)
            } else {
                let fallbackText = page.selection(for: lineRects.dropFirst().reduce(lineRects[0]) { $0.union($1) })?.string ?? ""
                cleaned = AcademicTextCleaner.clean(rawText: fallbackText)
            }
            slices.append(PageMarkupSlice(
                pageIndex: idx,
                page: pageByIndex[idx] ?? page,
                lineRects: lineRects,
                cleanedText: cleaned
            ))
        }

        return slices
    }

    static func defaultAuthorName() -> String {
        let fullName = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        return fullName.isEmpty ? "Rubric" : fullName
    }

    static func makeStandardAnnotation(from snapshot: PDFAnnotationSnapshot) -> PDFAnnotation {
        let annotation = PDFAnnotation(
            bounds: snapshot.bounds,
            forType: snapshot.kind.pdfSubtype,
            withProperties: nil
        )
        annotation.color = snapshot.color.nsColor(for: snapshot.kind)
        if snapshot.kind.isTextMarkup, !snapshot.quadPoints.isEmpty {
            annotation.quadrilateralPoints = snapshot.quadPoints.map { NSValue(point: $0) }
        }
        let trimmedNote = snapshot.contents.trimmingCharacters(in: .whitespacesAndNewlines)
        annotation.contents = trimmedNote.isEmpty ? nil : trimmedNote
        if !snapshot.userName.isEmpty {
            annotation.userName = snapshot.userName
        }
        annotation.modificationDate = snapshot.modificationDate ?? .now
        return annotation
    }

    static func snapshot(of annotation: PDFAnnotation, id: UUID, pageIndex: Int) -> PDFAnnotationSnapshot? {
        guard let kind = PDFMarkupKind(pdfAnnotationType: annotation.type) else { return nil }
        let points: [CGPoint]
        if kind.isTextMarkup {
            if let values = annotation.quadrilateralPoints, !values.isEmpty {
                points = values.map(\.pointValue)
            } else if let fallback = makeQuadrilateralData(for: [annotation.bounds]) {
                points = fallback.points
            } else {
                points = []
            }
        } else {
            points = []
        }

        return PDFAnnotationSnapshot(
            id: id,
            pageIndex: pageIndex,
            kind: kind,
            color: PDFMarkupColor.nearest(to: annotation.color),
            bounds: annotation.bounds,
            quadPoints: points,
            contents: annotation.contents ?? "",
            userName: annotation.userName ?? "",
            modificationDate: annotation.modificationDate
        )
    }

    static func isTransient(_ annotation: PDFAnnotation) -> Bool {
        guard let owner = annotation.userName else { return false }
        return transientOwners.contains(owner)
    }

    static func isSupportedUserAnnotation(_ annotation: PDFAnnotation) -> Bool {
        guard !isTransient(annotation) else { return false }
        return PDFMarkupKind(pdfAnnotationType: annotation.type) != nil
    }

    static func removeAnnotationWithPopup(_ annotation: PDFAnnotation, from page: PDFPage) {
        var matchedPopupBounds: [CGRect] = []
        if let popup = annotation.popup {
            matchedPopupBounds.append(popup.bounds)
            page.removeAnnotation(popup)
            annotation.popup = nil
        }

        // After reloading a PDF from disk, PDFKit often drops both `annotation.popup` and
        // `popup.value(forAnnotationKey: .parent)` on the Objective-C wrapper even though the
        // underlying `CGPDFPage` `/Annots` dictionaries retain the ISO 32000-1 `/Popup` and
        // `/Parent` links. Resolve linked popups from `CGPDFPage` so orphaned popups are removed
        // cleanly across macOS versions without touching popups owned by other annotations.
        matchedPopupBounds.append(contentsOf: linkedPopupBoundsInCGPDFPage(for: annotation, on: page))

        for candidate in page.annotations {
            guard normalizedAnnotationType(candidate.type) == "popup" else {
                continue
            }
            let matchesParentRef = (candidate.value(forAnnotationKey: .parent) as? PDFAnnotation) === annotation
            let matchesLinkedBounds = matchedPopupBounds.contains { rectsApproximatelyEqual($0, candidate.bounds) }
            if matchesParentRef || matchesLinkedBounds {
                page.removeAnnotation(candidate)
            }
        }
        page.removeAnnotation(annotation)
    }

    private static func normalizedAnnotationType(_ rawType: String?) -> String? {
        guard let rawType else { return nil }
        let normalized = rawType
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return normalized.isEmpty ? nil : normalized
    }

    private static func rectsApproximatelyEqual(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 0.75) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    private static func cgPDFAnnotationSubtype(_ dict: CGPDFDictionaryRef) -> String? {
        var name: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dict, "Subtype", &name), let name else { return nil }
        return normalizedAnnotationType(String(cString: name))
    }

    private static func cgPDFAnnotationRect(_ dict: CGPDFDictionaryRef) -> CGRect? {
        var rectArray: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dict, "Rect", &rectArray),
              let rectArray,
              CGPDFArrayGetCount(rectArray) >= 4 else {
            return nil
        }
        var x1: CGPDFReal = 0
        var y1: CGPDFReal = 0
        var x2: CGPDFReal = 0
        var y2: CGPDFReal = 0
        guard CGPDFArrayGetNumber(rectArray, 0, &x1),
              CGPDFArrayGetNumber(rectArray, 1, &y1),
              CGPDFArrayGetNumber(rectArray, 2, &x2),
              CGPDFArrayGetNumber(rectArray, 3, &y2) else {
            return nil
        }
        return CGRect(
            x: min(x1, x2),
            y: min(y1, y2),
            width: abs(x2 - x1),
            height: abs(y2 - y1)
        )
    }

    private static func cgPDFAnnotationContents(_ dict: CGPDFDictionaryRef) -> String? {
        var cgString: CGPDFStringRef?
        guard CGPDFDictionaryGetString(dict, "Contents", &cgString), let cgString else { return nil }
        return CGPDFStringCopyTextString(cgString) as String?
    }

    private static func linkedPopupBoundsInCGPDFPage(for annotation: PDFAnnotation, on page: PDFPage) -> [CGRect] {
        guard let targetType = normalizedAnnotationType(annotation.type),
              let pageDict = page.pageRef?.dictionary else {
            return []
        }

        var annotsArray: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(pageDict, "Annots", &annotsArray), let annotsArray else {
            return []
        }

        let count = CGPDFArrayGetCount(annotsArray)
        var allDicts: [CGPDFDictionaryRef] = []
        allDicts.reserveCapacity(count)
        for index in 0..<count {
            var dict: CGPDFDictionaryRef?
            if CGPDFArrayGetDictionary(annotsArray, index, &dict), let dict {
                allDicts.append(dict)
            }
        }

        var matchingParents = allDicts.filter { dict in
            guard cgPDFAnnotationSubtype(dict) == targetType,
                  let rect = cgPDFAnnotationRect(dict) else {
                return false
            }
            return rectsApproximatelyEqual(rect, annotation.bounds)
        }

        if matchingParents.count > 1,
           let targetContents = annotation.contents?.trimmingCharacters(in: .whitespacesAndNewlines),
           !targetContents.isEmpty {
            let exactContentsMatches = matchingParents.filter { dict in
                cgPDFAnnotationContents(dict)?.trimmingCharacters(in: .whitespacesAndNewlines) == targetContents
            }
            if !exactContentsMatches.isEmpty {
                matchingParents = exactContentsMatches
            }
        }

        var popupRects: [CGRect] = []

        // Direction 1: Parent annotation dictionary -> /Popup reference
        for parentDict in matchingParents {
            var popupDict: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(parentDict, "Popup", &popupDict),
               let popupDict,
               let rect = cgPDFAnnotationRect(popupDict) {
                popupRects.append(rect)
            }
        }

        // Direction 2: /Popup dictionary -> /Parent reference
        for dict in allDicts where cgPDFAnnotationSubtype(dict) == "popup" {
            var parentDict: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dict, "Parent", &parentDict),
                  let parentDict,
                  let popupRect = cgPDFAnnotationRect(dict) else {
                continue
            }
            let matchesByPointer = matchingParents.contains { $0 == parentDict }
            let matchesByGeometry = cgPDFAnnotationSubtype(parentDict) == targetType
                && cgPDFAnnotationRect(parentDict).map { rectsApproximatelyEqual($0, annotation.bounds) } == true
            if matchesByPointer || matchesByGeometry {
                popupRects.append(popupRect)
            }
        }

        return popupRects
    }

    static func hitTestAnnotation(at pagePoint: CGPoint, on page: PDFPage) -> PDFAnnotation? {
        for annotation in page.annotations.reversed() {
            guard isSupportedUserAnnotation(annotation),
                  let kind = PDFMarkupKind(pdfAnnotationType: annotation.type) else {
                continue
            }
            if kind == .note {
                if annotation.bounds.insetBy(dx: -4, dy: -4).contains(pagePoint) {
                    return annotation
                }
            } else {
                let lineRects = extractLineRects(from: annotation)
                if lineRects.contains(where: { $0.insetBy(dx: -3, dy: -4).contains(pagePoint) }) {
                    return annotation
                }
            }
        }
        if let nativeHit = page.annotation(at: pagePoint), isSupportedUserAnnotation(nativeHit) {
            return nativeHit
        }
        return nil
    }

    static func extractExcerpt(for annotation: PDFAnnotation, on page: PDFPage) -> String {
        guard let kind = PDFMarkupKind(pdfAnnotationType: annotation.type),
              kind.isTextMarkup else {
            return ""
        }
        let lineRects = extractLineRects(from: annotation)
        var lines: [AcademicTextLine] = []
        for rect in lineRects {
            if let text = page.selection(for: rect)?.string {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lines.append(AcademicTextLine(text: trimmed, bounds: rect))
                }
            }
        }
        if !lines.isEmpty {
            return AcademicTextCleaner.clean(lines: lines)
        }
        if let fallback = page.selection(for: annotation.bounds)?.string {
            return AcademicTextCleaner.clean(rawText: fallback)
        }
        return ""
    }

    /// Temporarily removes transient flash/hover overlays while serializing clean PDF bytes.
    static func cleanDataRepresentation(of document: PDFDocument) throws -> Data {
        var removed: [(page: PDFPage, annotation: PDFAnnotation)] = []
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            for annotation in page.annotations where isTransient(annotation) {
                removed.append((page: page, annotation: annotation))
                page.removeAnnotation(annotation)
            }
        }
        defer {
            for entry in removed {
                entry.page.addAnnotation(entry.annotation)
            }
        }

        guard let data = document.dataRepresentation() else {
            throw PDFAtomicWriteError.dataRepresentationFailed
        }
        return data
    }

    static func clampedStickyNoteBounds(at pagePoint: CGPoint, on page: PDFPage) -> CGRect {
        let cropBox = page.bounds(for: .cropBox)
        let size = stickyNoteSize
        let rawX = pagePoint.x - size * 0.5
        let rawY = pagePoint.y - size * 0.5
        let maxX = max(cropBox.maxX - size, cropBox.minX)
        let maxY = max(cropBox.maxY - size, cropBox.minY)
        return CGRect(
            x: min(max(rawX, cropBox.minX), maxX),
            y: min(max(rawY, cropBox.minY), maxY),
            width: size,
            height: size
        )
    }

    /// One-time lossless migration from Phase 1 SwiftData `AnnotationRecord` rows into standard ISO `PDFAnnotation`s.
    /// Old records are deleted from SwiftData ONLY after the atomic PDF write succeeds.
    @MainActor
    static func migrateLegacyAnnotationsIfNeeded(
        document: PDFDocument,
        documentRecord: DocumentRecord,
        fileURL: URL,
        modelContext: ModelContext
    ) throws -> Int {
        let docID = documentRecord.id
        let descriptor = FetchDescriptor<AnnotationRecord>(
            predicate: #Predicate { $0.documentId == docID },
            sortBy: [SortDescriptor(\AnnotationRecord.createdAt, order: .forward)]
        )
        let legacyRecords = try modelContext.fetch(descriptor)
        guard !legacyRecords.isEmpty else { return 0 }

        var addedCount = 0
        for legacy in legacyRecords {
            guard legacy.pageIndex >= 0,
                  legacy.pageIndex < document.pageCount,
                  let page = document.page(at: legacy.pageIndex) else {
                continue
            }
            let rects = CoordinateMapper.fromTuples(legacy.decodedRects)
            guard let quadData = makeQuadrilateralData(for: rects) else { continue }
            let color = PDFMarkupColor(hexString: legacy.colorHex) ?? .yellow
            let snapshot = PDFAnnotationSnapshot(
                id: UUID(),
                pageIndex: legacy.pageIndex,
                kind: .highlight,
                color: color,
                bounds: quadData.bounds,
                quadPoints: quadData.points,
                contents: legacy.note,
                userName: defaultAuthorName(),
                modificationDate: legacy.createdAt
            )
            let annotation = makeStandardAnnotation(from: snapshot)
            page.addAnnotation(annotation)
            addedCount += 1
        }

        if addedCount > 0 {
            let cleanData = try cleanDataRepresentation(of: document)
            let newHash = try PDFAtomicWriter.writeDataAtomically(cleanData, to: fileURL)
            documentRecord.fileHash = newHash
            documentRecord.bookmarkData = try fileURL.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }

        for legacy in legacyRecords {
            modelContext.delete(legacy)
        }
        try modelContext.save()
        logger.info("Migrated \(legacyRecords.count) legacy AnnotationRecord rows (\(addedCount) written to PDF) for doc \(docID.uuidString, privacy: .public)")
        return addedCount
    }
}
