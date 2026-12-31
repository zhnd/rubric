import AppKit
import Foundation
import Observation
import OSLog
import PDFKit
import SwiftData

struct ActiveAnnotationEdit: Identifiable, Equatable, Sendable {
    let id: UUID
    let pageIndex: Int
    let page: Int
    let kind: PDFMarkupKind
    let color: PDFMarkupColor
    let excerpt: String
    let note: String
    let pageRects: [[Double]]
    let anchorRect: CGRect
}

@Observable
@MainActor
final class PDFAnnotationController {
    static let logger = Logger(subsystem: "dev.rubric.app", category: "PDFAnnotationController")
    static let saveDebounceMilliseconds: Int = 600

    weak var document: PDFDocument?
    var fileURL: URL?
    var documentRecord: DocumentRecord?
    var modelContext: ModelContext?
    var undoManager: UndoManager = UndoManager()

    private(set) var items: [PDFAnnotationItem] = []
    var activeEdit: ActiveAnnotationEdit?
    var hasUnsavedChanges: Bool = false
    var isSaving: Bool = false
    var lastSaveError: String?
    var statusMessage: String?

    var onAnnotationsMutated: (() -> Void)?

    var idToAnnotation: [UUID: PDFAnnotation] = [:]
    var annotationToID: [ObjectIdentifier: UUID] = [:]
    var saveDebounceTask: Task<Void, Never>?
    var inFlightSaveTask: Task<Void, Never>?
    var saveGeneration: Int = 0
    var statusClearTask: Task<Void, Never>?
    let atomicWriteLock = NSLock()

    func configure(
        document: PDFDocument,
        fileURL: URL,
        documentRecord: DocumentRecord,
        modelContext: ModelContext,
        undoManager: UndoManager? = nil
    ) {
        self.document = document
        self.fileURL = fileURL.standardizedFileURL
        self.documentRecord = documentRecord
        self.modelContext = modelContext
        if let undoManager {
            self.undoManager = undoManager
        }
        idToAnnotation.removeAll()
        annotationToID.removeAll()
        activeEdit = nil
        hasUnsavedChanges = false
        lastSaveError = nil
        refreshItems()
    }

    func updateUndoManager(_ newUndoManager: UndoManager) {
        guard undoManager !== newUndoManager else { return }
        undoManager.removeAllActions(withTarget: self)
        undoManager = newUndoManager
    }

    func teardown() {
        flushPendingSaveSync()
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        statusClearTask?.cancel()
        statusClearTask = nil
        while undoManager.groupingLevel > 0 {
            undoManager.endUndoGrouping()
        }
        undoManager.removeAllActions(withTarget: self)
        activeEdit = nil
        onAnnotationsMutated = nil
    }

    func annotation(for id: UUID) -> PDFAnnotation? {
        idToAnnotation[id]
    }

    func id(for annotation: PDFAnnotation) -> UUID? {
        annotationToID[ObjectIdentifier(annotation)]
    }

    func item(for id: UUID) -> PDFAnnotationItem? {
        items.first { $0.id == id }
    }

    func refreshItems() {
        guard let document else {
            items = []
            idToAnnotation.removeAll()
            annotationToID.removeAll()
            return
        }

        var nextIDToAnnotation: [UUID: PDFAnnotation] = [:]
        var nextAnnotationToID: [ObjectIdentifier: UUID] = [:]
        var scanned: [PDFAnnotationItem] = []

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            for annotation in page.annotations {
                guard PDFAnnotationEngine.isSupportedUserAnnotation(annotation),
                      let kind = PDFMarkupKind(pdfAnnotationType: annotation.type) else {
                    continue
                }

                let objID = ObjectIdentifier(annotation)
                let stableID = annotationToID[objID] ?? UUID()
                nextIDToAnnotation[stableID] = annotation
                nextAnnotationToID[objID] = stableID

                let lineRects = PDFAnnotationEngine.extractLineRects(from: annotation)
                let excerpt = PDFAnnotationEngine.extractExcerpt(for: annotation, on: page)
                let color = PDFMarkupColor.nearest(to: annotation.color)
                let colorHex = annotation.color.rubricRGBHexString

                scanned.append(PDFAnnotationItem(
                    id: stableID,
                    pageIndex: pageIndex,
                    page: pageIndex + 1,
                    kind: kind,
                    color: color,
                    colorHex: colorHex,
                    bounds: annotation.bounds,
                    pageRects: CoordinateMapper.toTuples(lineRects),
                    excerpt: excerpt,
                    note: annotation.contents ?? "",
                    author: annotation.userName ?? "",
                    modificationDate: annotation.modificationDate
                ))
            }
        }

        scanned.sort { lhs, rhs in
            if lhs.pageIndex != rhs.pageIndex {
                return lhs.pageIndex < rhs.pageIndex
            }
            if abs(lhs.bounds.maxY - rhs.bounds.maxY) > 2.0 {
                return lhs.bounds.maxY > rhs.bounds.maxY
            }
            return lhs.bounds.minX < rhs.bounds.minX
        }

        idToAnnotation = nextIDToAnnotation
        annotationToID = nextAnnotationToID
        items = scanned

        if let currentEdit = activeEdit {
            if let refreshed = scanned.first(where: { $0.id == currentEdit.id }) {
                activeEdit = ActiveAnnotationEdit(
                    id: refreshed.id,
                    pageIndex: refreshed.pageIndex,
                    page: refreshed.page,
                    kind: refreshed.kind,
                    color: refreshed.color,
                    excerpt: refreshed.excerpt,
                    note: refreshed.note,
                    pageRects: refreshed.pageRects,
                    anchorRect: currentEdit.anchorRect
                )
            } else {
                activeEdit = nil
            }
        }
    }

    // MARK: - Sticky Note & Single-Annotation Edits

    @discardableResult
    func addStickyNote(
        on page: PDFPage,
        at pagePoint: CGPoint,
        color: PDFMarkupColor,
        contents: String = ""
    ) -> PDFAnnotationItem? {
        guard let document else { return nil }
        let pageIndex = document.index(for: page)
        guard pageIndex != NSNotFound else { return nil }

        let bounds = PDFAnnotationEngine.clampedStickyNoteBounds(at: pagePoint, on: page)
        let snapshot = PDFAnnotationSnapshot(
            id: UUID(),
            pageIndex: pageIndex,
            kind: .note,
            color: color,
            bounds: bounds,
            quadPoints: [],
            contents: contents,
            userName: PDFAnnotationEngine.defaultAuthorName(),
            modificationDate: .now
        )
        applyBatchDelta(removed: [], added: [snapshot], actionName: "添加便签")
        return items.first(where: { $0.id == snapshot.id })
    }

    func presentEdit(for annotation: PDFAnnotation, anchorRect: CGRect) {
        if annotationToID[ObjectIdentifier(annotation)] == nil {
            refreshItems()
        }
        guard let id = annotationToID[ObjectIdentifier(annotation)],
              let item = items.first(where: { $0.id == id }) else {
            return
        }
        activeEdit = ActiveAnnotationEdit(
            id: item.id,
            pageIndex: item.pageIndex,
            page: item.page,
            kind: item.kind,
            color: item.color,
            excerpt: item.excerpt,
            note: item.note,
            pageRects: item.pageRects,
            anchorRect: anchorRect
        )
    }

    func updateActiveEditAnchor(_ anchorRect: CGRect) {
        guard let current = activeEdit else { return }
        activeEdit = ActiveAnnotationEdit(
            id: current.id,
            pageIndex: current.pageIndex,
            page: current.page,
            kind: current.kind,
            color: current.color,
            excerpt: current.excerpt,
            note: current.note,
            pageRects: current.pageRects,
            anchorRect: anchorRect
        )
    }

    func dismissEdit() {
        activeEdit = nil
    }

    func changeColor(of id: UUID, to newColor: PDFMarkupColor) {
        guard let oldSnapshot = currentSnapshot(for: id),
              oldSnapshot.color != newColor else {
            return
        }
        let newSnapshot = PDFAnnotationSnapshot(
            id: oldSnapshot.id,
            pageIndex: oldSnapshot.pageIndex,
            kind: oldSnapshot.kind,
            color: newColor,
            bounds: oldSnapshot.bounds,
            quadPoints: oldSnapshot.quadPoints,
            contents: oldSnapshot.contents,
            userName: oldSnapshot.userName,
            modificationDate: .now
        )
        applyBatchDelta(removed: [oldSnapshot], added: [newSnapshot], actionName: "修改标记颜色")
    }

    func changeKind(of id: UUID, to newKind: PDFMarkupKind) {
        guard let oldSnapshot = currentSnapshot(for: id),
              oldSnapshot.kind.isTextMarkup,
              newKind.isTextMarkup,
              oldSnapshot.kind != newKind else {
            return
        }
        let newSnapshot = PDFAnnotationSnapshot(
            id: oldSnapshot.id,
            pageIndex: oldSnapshot.pageIndex,
            kind: newKind,
            color: oldSnapshot.color,
            bounds: oldSnapshot.bounds,
            quadPoints: oldSnapshot.quadPoints,
            contents: oldSnapshot.contents,
            userName: oldSnapshot.userName,
            modificationDate: .now
        )
        applyBatchDelta(removed: [oldSnapshot], added: [newSnapshot], actionName: "切换标记类型")
    }

    func updateNote(of id: UUID, to newNote: String) {
        guard let oldSnapshot = currentSnapshot(for: id) else { return }
        let normalizedNew = newNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedOld = oldSnapshot.contents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedOld != normalizedNew else { return }
        let newSnapshot = PDFAnnotationSnapshot(
            id: oldSnapshot.id,
            pageIndex: oldSnapshot.pageIndex,
            kind: oldSnapshot.kind,
            color: oldSnapshot.color,
            bounds: oldSnapshot.bounds,
            quadPoints: oldSnapshot.quadPoints,
            contents: normalizedNew,
            userName: oldSnapshot.userName,
            modificationDate: .now
        )
        applyBatchDelta(removed: [oldSnapshot], added: [newSnapshot], actionName: "编辑附注")
    }

    func deleteAnnotation(id: UUID) {
        guard let snapshot = currentSnapshot(for: id) else { return }
        applyBatchDelta(removed: [snapshot], added: [], actionName: "删除批注")
    }

    // MARK: - Unified Undo / Redo Transition

    func applyBatchDelta(
        removed: [PDFAnnotationSnapshot],
        added: [PDFAnnotationSnapshot],
        actionName: String
    ) {
        guard let document else { return }

        var actuallyRemoved: [PDFAnnotationSnapshot] = []
        for snap in removed {
            if let existing = idToAnnotation[snap.id],
               let page = document.page(at: snap.pageIndex) {
                PDFAnnotationEngine.removeAnnotationWithPopup(existing, from: page)
                unregister(id: snap.id, annotation: existing)
                actuallyRemoved.append(snap)
            }
        }

        var actuallyAdded: [PDFAnnotationSnapshot] = []
        for snap in added {
            guard let page = document.page(at: snap.pageIndex) else { continue }
            let annotation = PDFAnnotationEngine.makeStandardAnnotation(from: snap)
            page.addAnnotation(annotation)
            register(annotation: annotation, for: snap.id)
            actuallyAdded.append(snap)
        }

        guard !actuallyRemoved.isEmpty || !actuallyAdded.isEmpty else { return }

        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.applyBatchDelta(removed: actuallyAdded, added: actuallyRemoved, actionName: actionName)
            }
        }
        if !undoManager.isUndoing && !undoManager.isRedoing {
            undoManager.setActionName(actionName)
        }

        if let editID = activeEdit?.id,
           actuallyRemoved.contains(where: { $0.id == editID }),
           !actuallyAdded.contains(where: { $0.id == editID }) {
            activeEdit = nil
        }

        refreshItems()
        markDirty()
        onAnnotationsMutated?()
    }

    func ensureID(for annotation: PDFAnnotation) -> UUID {
        let objID = ObjectIdentifier(annotation)
        if let existing = annotationToID[objID] {
            return existing
        }
        let fresh = UUID()
        register(annotation: annotation, for: fresh)
        return fresh
    }

    private func currentSnapshot(for id: UUID) -> PDFAnnotationSnapshot? {
        guard let document,
              let annotation = idToAnnotation[id],
              let item = items.first(where: { $0.id == id }),
              item.pageIndex >= 0,
              item.pageIndex < document.pageCount else {
            return nil
        }
        return PDFAnnotationEngine.snapshot(of: annotation, id: id, pageIndex: item.pageIndex)
    }

    private func register(annotation: PDFAnnotation, for id: UUID) {
        idToAnnotation[id] = annotation
        annotationToID[ObjectIdentifier(annotation)] = id
    }

    private func unregister(id: UUID, annotation: PDFAnnotation) {
        idToAnnotation.removeValue(forKey: id)
        annotationToID.removeValue(forKey: ObjectIdentifier(annotation))
    }
}
