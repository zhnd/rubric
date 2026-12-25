import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { TaskState } from "@a2a-js/sdk";
import {
  type DocumentMetadata,
  RUBRIC_LOCAL_AGENT_ID,
  parsePageCitations,
} from "@rubric/bridge-schema";
import {
  buildA2ASendMessageRequest,
  cancelA2ATask,
  createRubricA2AClient,
  extractStreamResponseDelta,
} from "../a2a/client.ts";
import { createMockRubricBridge } from "./rubric-bridge.ts";

describe("MockRubricBridge standalone fallback", () => {
  it("provides initial state, metadata, outline, and page text", async () => {
    const bridge = createMockRubricBridge({
      initialColorScheme: "dark",
      initialAccentHex: "#FF3B30",
    });

    assert.equal(bridge.isNative, false);

    const initialState = await bridge.invoke("app.getInitialState", {});
    assert.equal(initialState.colorScheme, "dark");
    assert.equal(initialState.accentHex, "#FF3B30");
    assert.equal(initialState.activeAgentId, RUBRIC_LOCAL_AGENT_ID);
    assert.equal(initialState.docMeta?.title, "Attention Is All You Need");

    const meta = await bridge.invoke("pdf.getMetadata", {});
    assert.equal(meta?.pageCount, 15);
    assert.equal(meta?.currentPage, 1);

    const outline = await bridge.invoke("pdf.getOutline", {});
    assert.ok(outline.items.length >= 5);

    const pageTexts = await bridge.invoke("pdf.getPageText", {
      pages: [1, 4, 0, 999],
    });
    assert.ok(pageTexts.texts["1"]?.includes("Transformer"));
    assert.ok(pageTexts.texts["4"]?.includes("Scaled Dot-Product Attention"));
    assert.equal(pageTexts.texts["0"], undefined);
    assert.equal(pageTexts.texts["999"], undefined);
  });

  it("handles pdf.jumpTo boundaries and emits document.changed on valid jump", async () => {
    const bridge = createMockRubricBridge();
    const docUpdates: Array<DocumentMetadata | null> = [];
    const unsubscribe = bridge.subscribe("document.changed", (doc) => {
      docUpdates.push(doc);
    });

    const invalidZero = await bridge.invoke("pdf.jumpTo", { page: 0 });
    assert.equal(invalidZero.ok, false);
    const invalidOver = await bridge.invoke("pdf.jumpTo", { page: 99 });
    assert.equal(invalidOver.ok, false);
    assert.equal(docUpdates.length, 0);

    const validJump = await bridge.invoke("pdf.jumpTo", {
      page: 4,
      rects: [[72, 400, 200, 16]],
      flash: true,
    });
    assert.equal(validJump.ok, true);
    assert.equal(docUpdates.length, 1);
    assert.equal(docUpdates[0]?.currentPage, 4);

    const updatedMeta = await bridge.invoke("pdf.getMetadata", {});
    assert.equal(updatedMeta?.currentPage, 4);

    unsubscribe();
  });

  it("validates external URL schemes in app.openExternalURL", async () => {
    const bridge = createMockRubricBridge();
    assert.equal(
      (await bridge.invoke("app.openExternalURL", { url: "https://arxiv.org" })).ok,
      true
    );
    assert.equal(
      (await bridge.invoke("app.openExternalURL", { url: "http://example.com" })).ok,
      true
    );
    assert.equal(
      (await bridge.invoke("app.openExternalURL", { url: "javascript:alert(1)" })).ok,
      false
    );
    assert.equal(
      (await bridge.invoke("app.openExternalURL", { url: "file:///etc/passwd" })).ok,
      false
    );
    assert.equal(
      (await bridge.invoke("app.openExternalURL", { url: "not a url" })).ok,
      false
    );
  });

  it("dispatches valid incoming Swift -> JS events and ignores malformed ones", () => {
    const bridge = createMockRubricBridge();
    const quotes: Array<{ page: number; mode: string }> = [];
    const allEvents: string[] = [];

    bridge.subscribe("context.attachQuote", (q) => {
      quotes.push({ page: q.page, mode: q.mode });
    });
    bridge.subscribeAll((ev) => {
      allEvents.push(ev.event);
    });

    bridge.dispatchIncomingEvent({
      event: "context.attachQuote",
      payload: {
        text: "Scaled Dot-Product Attention",
        page: 4,
        rects: [[10, 20, 100, 12]],
        mode: "deep_translate",
      },
    });
    bridge.dispatchIncomingEvent({
      event: "theme.changed",
      payload: { colorScheme: "dark", accentHex: "#0A84FF" },
    });
    // Invalid event should be ignored safely without throwing
    bridge.dispatchIncomingEvent({
      event: "context.attachQuote",
      payload: { text: "bad", page: 0, rects: [], mode: "ask" },
    });

    assert.deepEqual(quotes, [{ page: 4, mode: "deep_translate" }]);
    assert.deepEqual(allEvents, ["context.attachQuote", "theme.changed"]);
  });

  it("streams [p.N] citations end-to-end and supports CancelTask via MockRubricBridge", async () => {
    const bridge = createMockRubricBridge({ chunkDelayMs: 5 });
    const { client } = await createRubricA2AClient({ bridge });

    const req = buildA2ASendMessageRequest({
      text: "Explain Scaled Dot-Product Attention",
      quote: {
        text: "We call our particular attention 'Scaled Dot-Product Attention'.",
        page: 4,
        rects: [[72, 500, 260, 16]],
        mode: "ask",
      },
    });

    let fullText = "";
    const states: Array<TaskState | undefined> = [];
    for await (const event of client.sendMessageStream(req)) {
      const delta = extractStreamResponseDelta(event);
      if (delta.state !== undefined) {
        states.push(delta.state);
      }
      if (delta.textChunk !== undefined) {
        fullText += delta.textChunk;
      }
    }

    assert.equal(states[0], TaskState.TASK_STATE_WORKING);
    assert.equal(states.at(-1), TaskState.TASK_STATE_COMPLETED);
    const citations = parsePageCitations(fullText);
    assert.ok(citations.some((c) => c.page === 1));
    assert.ok(citations.some((c) => c.page === 4));

    // Also test CancelTask on a fresh mock stream
    const slowBridge = createMockRubricBridge({ chunkDelayMs: 50 });
    const slowConn = await createRubricA2AClient({ bridge: slowBridge });
    let activeTaskId: string | undefined;
    for await (const event of slowConn.client.sendMessageStream(
      buildA2ASendMessageRequest({ text: "Wait" })
    )) {
      const delta = extractStreamResponseDelta(event);
      if (delta.taskId) {
        activeTaskId = delta.taskId;
        break;
      }
    }
    assert.ok(activeTaskId);
    const cancelled = await cancelA2ATask(slowConn.client, activeTaskId);
    assert.equal(cancelled.status?.state, TaskState.TASK_STATE_CANCELED);
  });
});
