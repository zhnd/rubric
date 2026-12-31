import Foundation
import OSLog
import PDFKit
import SwiftData

extension PDFAnnotationController {
    func markDirty() {
        saveGeneration += 1
        hasUnsavedChanges = true
        lastSaveError = nil
        saveDebounceTask?.cancel()
        saveDebounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Self.saveDebounceMilliseconds))
            } catch {
                return
            }
            guard let self else { return }
            await self.saveNow(showToast: false)
        }
    }

    @discardableResult
    func saveNow(showToast: Bool = true) async -> Bool {
        saveDebounceTask?.cancel()
        saveDebounceTask = nil

        while let prior = inFlightSaveTask {
            await prior.value
        }

        guard let document, let fileURL else {
            return false
        }

        guard !document.isLocked else {
            lastSaveError = "当前 PDF 已加密锁定，无法原地写回批注。"
            return false
        }

        let capturedGeneration = saveGeneration
        isSaving = true
        lastSaveError = nil

        let cleanData: Data
        do {
            cleanData = try PDFAnnotationEngine.cleanDataRepresentation(of: document)
        } catch {
            isSaving = false
            lastSaveError = error.localizedDescription
            Self.logger.error("Failed building clean PDF data: \(error.localizedDescription, privacy: .public)")
            return false
        }

        let writeLock = atomicWriteLock
        let saveTask = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            do {
                let newHash = try await Task.detached(priority: .userInitiated) {
                    try writeLock.withLock {
                        try PDFAtomicWriter.writeDataAtomically(cleanData, to: fileURL)
                    }
                }.value
                self.updateDocumentRecordAfterWrite(fileURL: fileURL, newHash: newHash)
                if self.saveGeneration == capturedGeneration {
                    self.hasUnsavedChanges = false
                }
                if showToast {
                    self.showTemporaryStatus("已保存批注至 PDF")
                }
                self.isSaving = false
                return true
            } catch {
                self.lastSaveError = error.localizedDescription
                self.isSaving = false
                Self.logger.error("Atomic PDF save failed: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }
        let tracker = Task<Void, Never> {
            _ = await saveTask.value
        }
        inFlightSaveTask = tracker
        let succeeded = await saveTask.value
        if inFlightSaveTask == tracker {
            inFlightSaveTask = nil
        }
        return succeeded
    }

    func flushPendingSaveSync() {
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        guard hasUnsavedChanges,
              let document,
              let fileURL,
              !document.isLocked else {
            return
        }
        do {
            let cleanData = try PDFAnnotationEngine.cleanDataRepresentation(of: document)
            let newHash = try atomicWriteLock.withLock {
                try PDFAtomicWriter.writeDataAtomically(cleanData, to: fileURL)
            }
            updateDocumentRecordAfterWrite(fileURL: fileURL, newHash: newHash)
            hasUnsavedChanges = false
            lastSaveError = nil
            Self.logger.info("Flushed pending annotations synchronously for \(fileURL.lastPathComponent, privacy: .public)")
        } catch {
            lastSaveError = error.localizedDescription
            Self.logger.error("Synchronous flush save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func makeAnnotatedPDFExportData() throws -> Data {
        guard let document else {
            throw PDFAtomicWriteError.dataRepresentationFailed
        }
        return try PDFAnnotationEngine.cleanDataRepresentation(of: document)
    }

    func exportAnnotatedPDF(to destinationURL: URL) throws {
        let cleanData = try makeAnnotatedPDFExportData()
        _ = try PDFAtomicWriter.writeDataAtomically(cleanData, to: destinationURL)
        showTemporaryStatus("已导出带批注 PDF 副本")
    }

    func showTemporaryStatus(_ message: String) {
        statusClearTask?.cancel()
        statusMessage = message
        statusClearTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(2200))
            } catch {
                return
            }
            if self?.statusMessage == message {
                self?.statusMessage = nil
            }
        }
    }

    private func updateDocumentRecordAfterWrite(fileURL: URL, newHash: String) {
        guard let record = documentRecord, let modelContext else { return }
        record.fileHash = newHash
        do {
            record.bookmarkData = try fileURL.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            Self.logger.error("Failed refreshing bookmark after atomic save: \(error.localizedDescription, privacy: .public)")
        }
        do {
            try modelContext.save()
        } catch {
            Self.logger.error("Failed updating DocumentRecord hash after atomic save: \(error.localizedDescription, privacy: .public)")
        }
    }
}
