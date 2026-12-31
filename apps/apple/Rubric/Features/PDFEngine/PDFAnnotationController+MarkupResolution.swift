import Foundation
import PDFKit

extension PDFAnnotationController {
    /// Preview-consistent zero-stacking markup creation (toggle / merge / replace / trim).
    @discardableResult
    func addMarkup(
        for selection: PDFSelection,
        kind: PDFMarkupKind,
        color: PDFMarkupColor,
        note: String = "",
        allowToggleRemoval: Bool = true
    ) -> [PDFAnnotationItem] {
        guard let document, kind.isTextMarkup else { return [] }
        let slices = PDFAnnotationEngine.splitSelectionByPage(selection, in: document)
        return addMarkup(
            forSlices: slices,
            kind: kind,
            color: color,
            note: note,
            allowToggleRemoval: allowToggleRemoval
        )
    }

    /// Applies zero-stacking text markup directly to explicit 1-based page rects
    /// (used by Ctrl+Hover translation cards when `pdfView.currentSelection` is not set).
    @discardableResult
    func addMarkup(
        onPage oneBasedPage: Int,
        pageRects: [[Double]],
        kind: PDFMarkupKind,
        color: PDFMarkupColor,
        note: String = "",
        allowToggleRemoval: Bool = true
    ) -> [PDFAnnotationItem] {
        guard let document,
              kind.isTextMarkup,
              let zeroIndex = CoordinateMapper.toZeroBasedPageIndex(oneBasedPage, pageCount: document.pageCount),
              let page = document.page(at: zeroIndex) else {
            return []
        }
        let rects = CoordinateMapper.fromTuples(pageRects)
        guard !rects.isEmpty else { return [] }
        let excerpt = rects
            .compactMap { page.selection(for: $0)?.string }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let slice = PageMarkupSlice(pageIndex: zeroIndex, page: page, lineRects: rects, cleanedText: excerpt)
        return addMarkup(
            forSlices: [slice],
            kind: kind,
            color: color,
            note: note,
            allowToggleRemoval: allowToggleRemoval
        )
    }

    @discardableResult
    private func addMarkup(
        forSlices slices: [PageMarkupSlice],
        kind: PDFMarkupKind,
        color: PDFMarkupColor,
        note: String = "",
        allowToggleRemoval: Bool = true
    ) -> [PDFAnnotationItem] {
        guard kind.isTextMarkup, !slices.isEmpty else { return [] }

        if idToAnnotation.isEmpty {
            refreshItems()
        }

        struct PageOverlapAnalysis {
            let slice: PageMarkupSlice
            let normalizedSliceRects: [CGRect]
            let sameColorOverlaps: [(snapshot: PDFAnnotationSnapshot, rects: [CGRect])]
            let diffColorOverlaps: [(snapshot: PDFAnnotationSnapshot, rects: [CGRect])]
            let isFullyCoveredBySameColor: Bool
        }

        var analyses: [PageOverlapAnalysis] = []
        for slice in slices {
            let normalizedSlice = PDFAnnotationEngine.mergeLineRects(slice.lineRects)
            guard !normalizedSlice.isEmpty else { continue }

            var sameColor: [(PDFAnnotationSnapshot, [CGRect])] = []
            var diffColor: [(PDFAnnotationSnapshot, [CGRect])] = []

            for annotation in slice.page.annotations {
                guard PDFAnnotationEngine.isSupportedUserAnnotation(annotation),
                      let existingKind = PDFMarkupKind(pdfAnnotationType: annotation.type),
                      existingKind == kind else {
                    continue
                }
                let existingRects = PDFAnnotationEngine.extractLineRects(from: annotation)
                guard PDFAnnotationEngine.rectSetsOverlap(normalizedSlice, existingRects) else {
                    continue
                }
                let existingID = ensureID(for: annotation)
                guard let snap = PDFAnnotationEngine.snapshot(of: annotation, id: existingID, pageIndex: slice.pageIndex) else {
                    continue
                }
                if snap.color == color {
                    sameColor.append((snap, existingRects))
                } else {
                    diffColor.append((snap, existingRects))
                }
            }

            let allSameColorRects = sameColor.flatMap(\.1)
            let uncoveredBySameColor = PDFAnnotationEngine.subtractRects(
                normalizedSlice,
                removing: allSameColorRects
            )
            analyses.append(PageOverlapAnalysis(
                slice: slice,
                normalizedSliceRects: normalizedSlice,
                sameColorOverlaps: sameColor,
                diffColorOverlaps: diffColor,
                isFullyCoveredBySameColor: !sameColor.isEmpty && uncoveredBySameColor.isEmpty && diffColor.isEmpty
            ))
        }

        guard !analyses.isEmpty else { return [] }

        let author = PDFAnnotationEngine.defaultAuthorName()
        let now = Date.now

        // Case 1: Entire selection is already covered by same-kind & same-color markup.
        if analyses.allSatisfy(\.isFullyCoveredBySameColor) {
            if !allowToggleRemoval {
                let existingIDs = Set(analyses.flatMap { $0.sameColorOverlaps.map(\.snapshot.id) })
                return items.filter { existingIDs.contains($0.id) }
            }

            var toRemove: [PDFAnnotationSnapshot] = []
            var toAdd: [PDFAnnotationSnapshot] = []

            for analysis in analyses {
                for overlap in analysis.sameColorOverlaps {
                    toRemove.append(overlap.snapshot)
                    let remaining = PDFAnnotationEngine.subtractRects(
                        overlap.rects,
                        removing: analysis.normalizedSliceRects
                    )
                    if let quadData = PDFAnnotationEngine.makeQuadrilateralData(for: remaining) {
                        toAdd.append(PDFAnnotationSnapshot(
                            id: overlap.snapshot.id,
                            pageIndex: overlap.snapshot.pageIndex,
                            kind: overlap.snapshot.kind,
                            color: overlap.snapshot.color,
                            bounds: quadData.bounds,
                            quadPoints: quadData.points,
                            contents: overlap.snapshot.contents,
                            userName: overlap.snapshot.userName,
                            modificationDate: now
                        ))
                    }
                }
            }

            applyBatchDelta(removed: toRemove, added: toAdd, actionName: "移除\(kind.label)")
            return []
        }

        // Case 2: Merge same-color overlaps & trim/replace different-color overlaps.
        var toRemove: [PDFAnnotationSnapshot] = []
        var toAdd: [PDFAnnotationSnapshot] = []
        var primaryResultIDs: [UUID] = []

        for analysis in analyses {
            var notesForMerged: [String] = []
            var replacedDiffNoteCandidates: [String] = []

            for overlap in analysis.diffColorOverlaps {
                toRemove.append(overlap.snapshot)
                let remaining = PDFAnnotationEngine.subtractRects(
                    overlap.rects,
                    removing: analysis.normalizedSliceRects
                )
                if let quadData = PDFAnnotationEngine.makeQuadrilateralData(for: remaining) {
                    toAdd.append(PDFAnnotationSnapshot(
                        id: overlap.snapshot.id,
                        pageIndex: overlap.snapshot.pageIndex,
                        kind: overlap.snapshot.kind,
                        color: overlap.snapshot.color,
                        bounds: quadData.bounds,
                        quadPoints: quadData.points,
                        contents: overlap.snapshot.contents,
                        userName: overlap.snapshot.userName,
                        modificationDate: now
                    ))
                } else if !overlap.snapshot.contents.isEmpty {
                    replacedDiffNoteCandidates.append(overlap.snapshot.contents)
                }
            }

            var combinedRects = analysis.normalizedSliceRects
            for overlap in analysis.sameColorOverlaps {
                toRemove.append(overlap.snapshot)
                combinedRects.append(contentsOf: overlap.rects)
                if !overlap.snapshot.contents.isEmpty {
                    notesForMerged.append(overlap.snapshot.contents)
                }
            }

            notesForMerged.append(contentsOf: replacedDiffNoteCandidates)
            if !note.isEmpty {
                notesForMerged.append(note)
            }

            let mergedRects = PDFAnnotationEngine.mergeLineRects(combinedRects)
            guard let quadData = PDFAnnotationEngine.makeQuadrilateralData(for: mergedRects) else {
                continue
            }

            let reusedID = analysis.sameColorOverlaps.first?.snapshot.id
                ?? (analysis.diffColorOverlaps.count == 1 && !toAdd.contains(where: { $0.id == analysis.diffColorOverlaps[0].snapshot.id })
                    ? analysis.diffColorOverlaps[0].snapshot.id
                    : UUID())

            let mergedSnapshot = PDFAnnotationSnapshot(
                id: reusedID,
                pageIndex: analysis.slice.pageIndex,
                kind: kind,
                color: color,
                bounds: quadData.bounds,
                quadPoints: quadData.points,
                contents: PDFAnnotationEngine.combineNotes(notesForMerged),
                userName: analysis.sameColorOverlaps.first?.snapshot.userName ?? author,
                modificationDate: now
            )
            toAdd.append(mergedSnapshot)
            primaryResultIDs.append(mergedSnapshot.id)
        }

        guard !toAdd.isEmpty || !toRemove.isEmpty else { return [] }
        let actionName = toRemove.isEmpty ? "添加\(kind.label)" : "更新\(kind.label)"
        applyBatchDelta(removed: toRemove, added: toAdd, actionName: actionName)
        return primaryResultIDs.compactMap { id in items.first(where: { $0.id == id }) }
    }

    func hasTextMarkupOverlapping(_ selection: PDFSelection) -> Bool {
        guard let document else { return false }
        let slices = PDFAnnotationEngine.splitSelectionByPage(selection, in: document)
        for slice in slices {
            let normalized = PDFAnnotationEngine.mergeLineRects(slice.lineRects)
            guard !normalized.isEmpty else { continue }
            for annotation in slice.page.annotations {
                guard PDFAnnotationEngine.isSupportedUserAnnotation(annotation),
                      let kind = PDFMarkupKind(pdfAnnotationType: annotation.type),
                      kind.isTextMarkup else {
                    continue
                }
                let rects = PDFAnnotationEngine.extractLineRects(from: annotation)
                if PDFAnnotationEngine.rectSetsOverlap(normalized, rects) {
                    return true
                }
            }
        }
        return false
    }

    @discardableResult
    func removeTextMarkup(in selection: PDFSelection) -> Bool {
        guard let document else { return false }
        let slices = PDFAnnotationEngine.splitSelectionByPage(selection, in: document)
        guard !slices.isEmpty else { return false }

        if idToAnnotation.isEmpty {
            refreshItems()
        }

        var toRemove: [PDFAnnotationSnapshot] = []
        var toAdd: [PDFAnnotationSnapshot] = []
        let now = Date.now

        for slice in slices {
            let normalized = PDFAnnotationEngine.mergeLineRects(slice.lineRects)
            guard !normalized.isEmpty else { continue }

            for annotation in slice.page.annotations {
                guard PDFAnnotationEngine.isSupportedUserAnnotation(annotation),
                      let kind = PDFMarkupKind(pdfAnnotationType: annotation.type),
                      kind.isTextMarkup else {
                    continue
                }
                let existingRects = PDFAnnotationEngine.extractLineRects(from: annotation)
                guard PDFAnnotationEngine.rectSetsOverlap(normalized, existingRects) else {
                    continue
                }
                let existingID = ensureID(for: annotation)
                guard let snap = PDFAnnotationEngine.snapshot(of: annotation, id: existingID, pageIndex: slice.pageIndex) else {
                    continue
                }
                toRemove.append(snap)
                let remaining = PDFAnnotationEngine.subtractRects(existingRects, removing: normalized)
                if let quadData = PDFAnnotationEngine.makeQuadrilateralData(for: remaining) {
                    toAdd.append(PDFAnnotationSnapshot(
                        id: snap.id,
                        pageIndex: snap.pageIndex,
                        kind: snap.kind,
                        color: snap.color,
                        bounds: quadData.bounds,
                        quadPoints: quadData.points,
                        contents: snap.contents,
                        userName: snap.userName,
                        modificationDate: now
                    ))
                }
            }
        }

        guard !toRemove.isEmpty else { return false }
        applyBatchDelta(removed: toRemove, added: toAdd, actionName: "移除标记")
        return true
    }
}
