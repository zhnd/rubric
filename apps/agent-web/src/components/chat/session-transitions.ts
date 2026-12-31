import type {
  ContextAttachQuotePayload,
  DocumentMetadata,
} from "@rubric/bridge-schema";

export interface DocumentChangeReconciliation {
  didChangeDocument: boolean;
  nextDocId: string | null;
  nextContextId: string | undefined;
  nextPendingQuote: ContextAttachQuotePayload | null;
}

/**
 * Pure state transition for `document.changed` events.
 *
 * - Switching to a different PDF (or closing to `null`) resets `contextId` to
 *   the new document's `a2aContextId` (or `undefined`) and clears any stale
 *   `pendingQuote` from the previous document.
 * - Updates on the *same* document (e.g. page turns or citation jumps) preserve
 *   the active `pendingQuote` and never clobber an explicit `contextId` created
 *   by "清空对话" (only adopting `nextDoc.a2aContextId` when no contextId is set).
 */
export function reconcileDocumentChange(
  prevDocId: string | null,
  currentContextId: string | undefined,
  currentPendingQuote: ContextAttachQuotePayload | null,
  nextDoc: DocumentMetadata | null
): DocumentChangeReconciliation {
  const nextDocId = nextDoc?.docId ?? null;
  if (nextDocId !== prevDocId) {
    return {
      didChangeDocument: true,
      nextDocId,
      nextContextId: nextDoc?.a2aContextId,
      nextPendingQuote: null,
    };
  }

  return {
    didChangeDocument: false,
    nextDocId,
    nextContextId:
      currentContextId !== undefined
        ? currentContextId
        : nextDoc?.a2aContextId,
    nextPendingQuote: currentPendingQuote,
  };
}
