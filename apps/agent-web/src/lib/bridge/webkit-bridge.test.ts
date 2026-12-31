import assert from "node:assert/strict";
import { afterEach, describe, it } from "node:test";
import { RUBRIC_BRIDGE_HANDLER_NAME } from "@rubric/bridge-schema";
import {
  MockRubricBridge,
  WebKitRubricBridge,
  createRubricBridge,
  getRubricBridge,
  registerWindowBridgeReceiver,
  resetRubricBridgeForTesting,
} from "./rubric-bridge.ts";
import { getNativeHandler } from "./webkit-bridge.ts";
import type { WebKitMessageHandler } from "./types.ts";

const globalObj = globalThis as unknown as {
  window?: Record<string, unknown>;
};

afterEach(() => {
  resetRubricBridgeForTesting();
  delete globalObj.window;
});

describe("getNativeHandler & createRubricBridge", () => {
  it("returns null and falls back to MockRubricBridge when window or webkit handler is absent", () => {
    assert.equal(getNativeHandler(), null);

    const bridge = createRubricBridge();
    assert.equal(bridge.isNative, false);
    assert.ok(bridge instanceof MockRubricBridge);

    // Calling getRubricBridge() without window must not cache a permanent mock
    const ssrBridge = getRubricBridge();
    assert.equal(ssrBridge.isNative, false);
  });

  it("detects native WKScriptMessageHandler and registers window.__rubricReceiveEvent", () => {
    const handler: WebKitMessageHandler = {
      postMessage: async () => ({ ok: true }),
    };
    globalObj.window = {
      webkit: {
        messageHandlers: {
          [RUBRIC_BRIDGE_HANDLER_NAME]: handler,
        },
      },
    };

    assert.equal(getNativeHandler(), handler);
    const bridge = getRubricBridge();
    assert.equal(bridge.isNative, true);
    assert.ok(bridge instanceof WebKitRubricBridge);
    assert.equal(typeof globalObj.window.__rubricReceiveEvent, "function");

    // Repeated calls return cached instance while window exists
    assert.equal(getRubricBridge(), bridge);

    // Verify global receiver routes events to bridge subscribers
    let receivedPage: number | null = null;
    bridge.subscribe("document.changed", (doc) => {
      receivedPage = doc?.currentPage ?? null;
    });
    const receiver = globalObj.window.__rubricReceiveEvent as (
      raw: unknown
    ) => void;
    receiver({
      event: "document.changed",
      payload: {
        docId: "doc-1",
        title: "Paper",
        pageCount: 10,
        currentPage: 4,
      },
    });
    assert.equal(receivedPage, 4);
  });

  it("registerWindowBridgeReceiver is a safe no-op without window", () => {
    const mock = new MockRubricBridge();
    assert.doesNotThrow(() => registerWindowBridgeReceiver(mock));
  });
});

describe("WebKitRubricBridge", () => {
  it("validates outgoing params before calling native handler and validates native reply", async () => {
    let postCalls = 0;
    const handler: WebKitMessageHandler = {
      postMessage: async (message) => {
        postCalls += 1;
        const req = message as { method: string };
        if (req.method === "pdf.jumpTo") {
          return { ok: true };
        }
        return { invalid: "shape" };
      },
    };

    const bridge = new WebKitRubricBridge(handler);

    // Invalid outgoing params must reject with TypeError BEFORE hitting native handler
    await assert.rejects(
      () => bridge.invoke("pdf.jumpTo", { page: 0 }),
      TypeError
    );
    assert.equal(postCalls, 0);

    // Valid outgoing params & valid reply resolve cleanly
    const jumpRes = await bridge.invoke("pdf.jumpTo", { page: 3, flash: true });
    assert.deepEqual(jumpRes, { ok: true });
    assert.equal(postCalls, 1);

    // Malformed native reply must throw TypeError
    await assert.rejects(() => bridge.invoke("pdf.getOutline", {}), TypeError);
    assert.equal(postCalls, 2);
  });
});
