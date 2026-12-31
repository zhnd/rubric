import assert from "node:assert/strict";
import { describe, it } from "node:test";
import type {
  ContextAttachQuotePayload,
  DocumentMetadata,
} from "@rubric/bridge-schema";
import { reconcileDocumentChange } from "./session-transitions.ts";

const DOC_A: DocumentMetadata = {
  docId: "doc-a",
  title: "Paper A",
  pageCount: 12,
  currentPage: 1,
  a2aContextId: "ctx-doc-a",
};

const DOC_B_FRESH: DocumentMetadata = {
  docId: "doc-b",
  title: "Paper B",
  pageCount: 8,
  currentPage: 1,
};

const QUOTE_A: ContextAttachQuotePayload = {
  text: "Scaled dot-product attention",
  page: 3,
  rects: [[10, 20, 100, 14]],
  mode: "ask",
};

describe("reconcileDocumentChange", () => {
  it("resets contextId and clears pendingQuote when switching to a new PDF without a2aContextId", () => {
    const result = reconcileDocumentChange(
      "doc-a",
      "ctx-doc-a",
      QUOTE_A,
      DOC_B_FRESH
    );

    assert.equal(result.didChangeDocument, true);
    assert.equal(result.nextDocId, "doc-b");
    assert.equal(result.nextContextId, undefined);
    assert.equal(result.nextPendingQuote, null);
  });

  it("clears contextId and pendingQuote when closing the document to null", () => {
    const result = reconcileDocumentChange("doc-a", "ctx-doc-a", QUOTE_A, null);

    assert.equal(result.didChangeDocument, true);
    assert.equal(result.nextDocId, null);
    assert.equal(result.nextContextId, undefined);
    assert.equal(result.nextPendingQuote, null);
  });

  it("adopts the new document a2aContextId when switching to a PDF with existing history", () => {
    const result = reconcileDocumentChange(
      "doc-b",
      "chat-local-b",
      QUOTE_A,
      DOC_A
    );

    assert.equal(result.didChangeDocument, true);
    assert.equal(result.nextDocId, "doc-a");
    assert.equal(result.nextContextId, "ctx-doc-a");
    assert.equal(result.nextPendingQuote, null);
  });

  it("preserves freshly cleared conversation contextId and pendingQuote on same-document page turns", () => {
    const pageTurnedDocA: DocumentMetadata = {
      ...DOC_A,
      currentPage: 5,
    };

    const result = reconcileDocumentChange(
      "doc-a",
      "chat-fresh-after-clear",
      QUOTE_A,
      pageTurnedDocA
    );

    assert.equal(result.didChangeDocument, false);
    assert.equal(result.nextDocId, "doc-a");
    assert.equal(result.nextContextId, "chat-fresh-after-clear");
    assert.deepEqual(result.nextPendingQuote, QUOTE_A);
  });

  it("adopts newly bound a2aContextId on same document when current contextId is undefined", () => {
    const result = reconcileDocumentChange("doc-a", undefined, QUOTE_A, DOC_A);

    assert.equal(result.didChangeDocument, false);
    assert.equal(result.nextContextId, "ctx-doc-a");
    assert.deepEqual(result.nextPendingQuote, QUOTE_A);
  });
});
