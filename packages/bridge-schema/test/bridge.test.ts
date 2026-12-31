import { describe, it } from "node:test";
import assert from "node:assert/strict";
import {
  BRIDGE_EVENT_NAMES,
  BRIDGE_METHOD_NAMES,
  isA2AFetchParams,
  isA2AFetchResult,
  isA2AStreamCancelParams,
  isA2AStreamCancelResult,
  isA2AStreamEventKind,
  isA2AStreamEventPayload,
  isA2AStreamStartParams,
  isA2AStreamStartResult,
  isAppInitialState,
  isAppOpenExternalURLParams,
  isAppOpenExternalURLResult,
  isBridgeEvent,
  isBridgeEventName,
  isBridgeMethodName,
  isBridgeMethodResult,
  isBridgeRequest,
  isColorScheme,
  isContextAttachQuotePayload,
  isDocumentMetadata,
  isFiniteNumber,
  isNonEmptyString,
  isOutlineItem,
  isPdfGetOutlineResult,
  isPdfGetPageTextParams,
  isPdfGetPageTextResult,
  isPdfJumpToParams,
  isPdfJumpToResult,
  isPdfRectTuple,
  isPdfRectTupleArray,
  isPlainObject,
  isPositiveInt,
  isQuoteMode,
  isStringRecord,
  isThemeChangedPayload,
  parseBridgeEvent,
  parseBridgeMethodResult,
  parseBridgeRequest,
  type BridgeMethodName,
} from "../dist/index.js";

const VALID_DOC_META = {
  docId: "doc-123",
  title: "Attention Is All You Need",
  pageCount: 15,
  currentPage: 1,
};

const VALID_DOC_META_WITH_CTX = {
  ...VALID_DOC_META,
  currentPage: 15,
  a2aContextId: "ctx-abc",
};

describe("bridge-schema constants & primitive guards", () => {
  it("exports all 9 RPC method names and 4 event names", () => {
    assert.deepEqual(BRIDGE_METHOD_NAMES, [
      "pdf.jumpTo",
      "pdf.getMetadata",
      "pdf.getPageText",
      "pdf.getOutline",
      "a2a.fetch",
      "a2a.streamStart",
      "a2a.streamCancel",
      "app.getInitialState",
      "app.openExternalURL",
    ]);
    assert.deepEqual(BRIDGE_EVENT_NAMES, [
      "theme.changed",
      "document.changed",
      "context.attachQuote",
      "a2a.streamEvent",
    ]);
    for (const m of BRIDGE_METHOD_NAMES) {
      assert.equal(isBridgeMethodName(m), true);
    }
    for (const e of BRIDGE_EVENT_NAMES) {
      assert.equal(isBridgeEventName(e), true);
    }
    assert.equal(isBridgeMethodName("pdf.unknown"), false);
    assert.equal(isBridgeMethodName(123), false);
    assert.equal(isBridgeEventName("theme.unknown"), false);
    assert.equal(isBridgeEventName(null), false);
  });

  it("validates primitive helpers accurately", () => {
    assert.equal(isPlainObject({}), true);
    assert.equal(isPlainObject(Object.create(null)), true);
    for (const nonObj of [null, undefined, [], "str", 42, new Date()]) {
      assert.equal(isPlainObject(nonObj), false);
    }

    assert.equal(isFiniteNumber(0), true);
    assert.equal(isFiniteNumber(-3.14), true);
    for (const badNum of [Number.NaN, Number.POSITIVE_INFINITY, Number.NEGATIVE_INFINITY, "1"]) {
      assert.equal(isFiniteNumber(badNum), false);
    }

    assert.equal(isPositiveInt(1), true);
    assert.equal(isPositiveInt(99), true);
    for (const badInt of [0, -1, 1.5, Number.NaN, "1", null]) {
      assert.equal(isPositiveInt(badInt), false);
    }

    assert.equal(isNonEmptyString("a"), true);
    for (const badStr of ["", 123, null, undefined]) {
      assert.equal(isNonEmptyString(badStr), false);
    }

    assert.equal(isStringRecord({ a: "1", b: "" }), true);
    assert.equal(isStringRecord({ a: 1 }), false);
    assert.equal(isStringRecord([]), false);

    assert.equal(isPdfRectTuple([0, 10.5, 200, 30]), true);
    for (const badRect of [[1, 2, 3], [1, 2, 3, 4, 5], [1, 2, Number.NaN, 4], "rect", null]) {
      assert.equal(isPdfRectTuple(badRect), false);
    }

    assert.equal(isPdfRectTupleArray([]), true);
    assert.equal(isPdfRectTupleArray([[0, 0, 10, 10]]), true);
    assert.equal(isPdfRectTupleArray("not-array"), false);
    assert.equal(isPdfRectTupleArray([[0, 0, 10]]), false);

    assert.equal(isColorScheme("light"), true);
    assert.equal(isColorScheme("dark"), true);
    assert.equal(isColorScheme("system"), false);

    assert.equal(isQuoteMode("ask"), true);
    assert.equal(isQuoteMode("deep_translate"), true);
    assert.equal(isQuoteMode("explain"), true);
    assert.equal(isQuoteMode("summarize"), false);
  });

  it("validates DocumentMetadata boundaries", () => {
    assert.equal(isDocumentMetadata(VALID_DOC_META), true);
    assert.equal(isDocumentMetadata(VALID_DOC_META_WITH_CTX), true);
    const invalidDocs: unknown[] = [
      null,
      { ...VALID_DOC_META, docId: "" },
      { ...VALID_DOC_META, title: 123 },
      { ...VALID_DOC_META, pageCount: 0 },
      { ...VALID_DOC_META, currentPage: 0 },
      { ...VALID_DOC_META, currentPage: 16 },
      { ...VALID_DOC_META, pageCount: 1.5 },
      { ...VALID_DOC_META, a2aContextId: 42 },
    ];
    for (const doc of invalidDocs) {
      assert.equal(isDocumentMetadata(doc), false);
    }
  });

  it("validates OutlineItem tree and enforces recursion depth limit", () => {
    const validOutline = {
      title: "1 Introduction",
      page: 1,
      children: [{ title: "1.1 Background", page: 2, children: [] }],
    };
    assert.equal(isOutlineItem(validOutline), true);
    assert.equal(isOutlineItem({ title: "Bad", page: 0, children: [] }), false);
    assert.equal(isOutlineItem({ title: "Bad", page: 1, children: "none" }), false);

    let deep: Record<string, unknown> = { title: "Leaf", page: 1, children: [] };
    for (let i = 0; i < 34; i += 1) {
      deep = { title: `Level ${i}`, page: 1, children: [deep] };
    }
    assert.equal(isOutlineItem(deep), false);
  });
});

describe("JS -> Swift RPC request & result validators/parsers (all 9 methods)", () => {
  const validRequests: Array<{ name: string; req: { method: BridgeMethodName; params: unknown }; res: unknown }> = [
    {
      name: "pdf.jumpTo minimal",
      req: { method: "pdf.jumpTo", params: { page: 1 } },
      res: { ok: true },
    },
    {
      name: "pdf.jumpTo with optional rects & flash",
      req: {
        method: "pdf.jumpTo",
        params: { page: 4, rects: [[72, 400, 220, 14]], flash: false },
      },
      res: { ok: false },
    },
    {
      name: "pdf.getMetadata with metadata",
      req: { method: "pdf.getMetadata", params: {} },
      res: VALID_DOC_META_WITH_CTX,
    },
    {
      name: "pdf.getMetadata with null",
      req: { method: "pdf.getMetadata", params: {} },
      res: null,
    },
    {
      name: "pdf.getPageText",
      req: { method: "pdf.getPageText", params: { pages: [1, 3, 12] } },
      res: { texts: { "1": "Abstract", "3": "Methods" } },
    },
    {
      name: "pdf.getPageText empty pages",
      req: { method: "pdf.getPageText", params: { pages: [] } },
      res: { texts: {} },
    },
    {
      name: "pdf.getOutline",
      req: { method: "pdf.getOutline", params: {} },
      res: { items: [{ title: "Intro", page: 1, children: [] }] },
    },
    {
      name: "a2a.fetch GET minimal",
      req: {
        method: "a2a.fetch",
        params: {
          agentId: "local-agy",
          path: "/.well-known/agent-card.json",
          method: "GET",
        },
      },
      res: { status: 200, headers: { "content-type": "application/json" }, body: "{}" },
    },
    {
      name: "a2a.fetch POST with optional headers & body",
      req: {
        method: "a2a.fetch",
        params: {
          agentId: "local-agy",
          path: "/",
          method: "POST",
          headers: { "content-type": "application/json" },
          body: '{"jsonrpc":"2.0"}',
        },
      },
      res: { status: 200, headers: {}, body: "{}" },
    },
    {
      name: "a2a.streamStart with optional headers",
      req: {
        method: "a2a.streamStart",
        params: {
          streamId: "stream-1",
          agentId: "local-agy",
          body: '{"method":"SendStreamingMessage"}',
          headers: { accept: "text/event-stream" },
        },
      },
      res: { started: true },
    },
    {
      name: "a2a.streamCancel without taskId",
      req: {
        method: "a2a.streamCancel",
        params: { streamId: "stream-1" },
      },
      res: { cancelled: true },
    },
    {
      name: "a2a.streamCancel with optional taskId",
      req: {
        method: "a2a.streamCancel",
        params: { streamId: "stream-1", taskId: "task-99" },
      },
      res: { cancelled: false },
    },
    {
      name: "app.getInitialState",
      req: { method: "app.getInitialState", params: {} },
      res: {
        colorScheme: "dark",
        accentHex: "#007AFF",
        activeAgentId: "local-agy",
        docMeta: VALID_DOC_META,
      },
    },
    {
      name: "app.openExternalURL https",
      req: {
        method: "app.openExternalURL",
        params: { url: "https://arxiv.org/abs/1706.03762" },
      },
      res: { ok: true },
    },
  ];

  for (const tc of validRequests) {
    it(`accepts valid request & result for ${tc.name}`, () => {
      assert.equal(isBridgeRequest(tc.req), true);
      assert.deepEqual(parseBridgeRequest(tc.req), tc.req);
      assert.equal(isBridgeMethodResult(tc.req.method, tc.res), true);
      assert.deepEqual(parseBridgeMethodResult(tc.req.method, tc.res), tc.res);
    });
  }

  const invalidRequests: Array<{ name: string; input: unknown }> = [
    { name: "non-object request", input: "pdf.jumpTo" },
    { name: "unknown method", input: { method: "pdf.delete", params: {} } },
    { name: "pdf.jumpTo missing page", input: { method: "pdf.jumpTo", params: {} } },
    { name: "pdf.jumpTo page 0", input: { method: "pdf.jumpTo", params: { page: 0 } } },
    { name: "pdf.jumpTo negative page", input: { method: "pdf.jumpTo", params: { page: -2 } } },
    { name: "pdf.jumpTo non-integer page", input: { method: "pdf.jumpTo", params: { page: 1.5 } } },
    { name: "pdf.jumpTo non-array rects", input: { method: "pdf.jumpTo", params: { page: 1, rects: "bad" } } },
    { name: "pdf.jumpTo malformed rect tuple", input: { method: "pdf.jumpTo", params: { page: 1, rects: [[1, 2, 3]] } } },
    { name: "pdf.jumpTo non-boolean flash", input: { method: "pdf.jumpTo", params: { page: 1, flash: "yes" } } },
    { name: "pdf.getMetadata null params", input: { method: "pdf.getMetadata", params: null } },
    { name: "pdf.getPageText non-array pages", input: { method: "pdf.getPageText", params: { pages: "1" } } },
    { name: "pdf.getPageText page 0", input: { method: "pdf.getPageText", params: { pages: [1, 0] } } },
    { name: "pdf.getPageText negative page", input: { method: "pdf.getPageText", params: { pages: [-1] } } },
    { name: "pdf.getOutline array params", input: { method: "pdf.getOutline", params: [] } },
    { name: "a2a.fetch empty agentId", input: { method: "a2a.fetch", params: { agentId: "", path: "/", method: "GET" } } },
    { name: "a2a.fetch unsupported method PUT", input: { method: "a2a.fetch", params: { agentId: "local-agy", path: "/", method: "PUT" } } },
    { name: "a2a.fetch non-string header value", input: { method: "a2a.fetch", params: { agentId: "local-agy", path: "/", method: "GET", headers: { x: 1 } } } },
    { name: "a2a.fetch non-string body", input: { method: "a2a.fetch", params: { agentId: "local-agy", path: "/", method: "POST", body: {} } } },
    { name: "a2a.streamStart empty streamId", input: { method: "a2a.streamStart", params: { streamId: "", agentId: "local-agy", body: "{}" } } },
    { name: "a2a.streamStart missing body", input: { method: "a2a.streamStart", params: { streamId: "s1", agentId: "local-agy" } } },
    { name: "a2a.streamCancel empty streamId", input: { method: "a2a.streamCancel", params: { streamId: "" } } },
    { name: "a2a.streamCancel non-string taskId", input: { method: "a2a.streamCancel", params: { streamId: "s1", taskId: 123 } } },
    { name: "app.getInitialState missing params", input: { method: "app.getInitialState" } },
    { name: "app.openExternalURL empty url", input: { method: "app.openExternalURL", params: { url: "" } } },
    { name: "app.openExternalURL non-string url", input: { method: "app.openExternalURL", params: { url: 123 } } },
  ];

  for (const tc of invalidRequests) {
    it(`rejects invalid request: ${tc.name}`, () => {
      assert.equal(isBridgeRequest(tc.input), false);
      assert.throws(() => parseBridgeRequest(tc.input), TypeError);
    });
  }

  const invalidResults: Array<{ method: BridgeMethodName; res: unknown; label: string }> = [
    { method: "pdf.jumpTo", res: { ok: "true" }, label: "non-boolean ok" },
    { method: "pdf.getMetadata", res: { ...VALID_DOC_META, currentPage: 99 }, label: "currentPage > pageCount" },
    { method: "pdf.getPageText", res: { texts: { "1": 42 } }, label: "non-string text value" },
    { method: "pdf.getOutline", res: { items: [{ title: "Bad", page: 0, children: [] }] }, label: "page 0 outline item" },
    { method: "a2a.fetch", res: { status: -1, headers: {}, body: "" }, label: "negative status" },
    { method: "a2a.fetch", res: { status: 200, headers: { a: 1 }, body: "" }, label: "non-string headers" },
    { method: "a2a.streamStart", res: { started: 1 }, label: "non-boolean started" },
    { method: "a2a.streamCancel", res: {}, label: "missing cancelled" },
    { method: "app.getInitialState", res: { colorScheme: "blue", accentHex: "#000", activeAgentId: "local-agy", docMeta: null }, label: "invalid colorScheme" },
    { method: "app.getInitialState", res: { colorScheme: "light", accentHex: "#000", activeAgentId: "", docMeta: null }, label: "empty activeAgentId" },
    { method: "app.openExternalURL", res: null, label: "null result" },
  ];

  for (const tc of invalidResults) {
    it(`rejects invalid result for ${tc.method} (${tc.label})`, () => {
      assert.equal(isBridgeMethodResult(tc.method, tc.res), false);
      assert.throws(() => parseBridgeMethodResult(tc.method, tc.res), TypeError);
    });
  }

  it("exposes individual param & result guards consistently", () => {
    assert.equal(isPdfJumpToParams({ page: 2 }), true);
    assert.equal(isPdfJumpToResult({ ok: true }), true);
    assert.equal(isPdfGetPageTextParams({ pages: [1] }), true);
    assert.equal(isPdfGetPageTextResult({ texts: { "1": "text" } }), true);
    assert.equal(isPdfGetOutlineResult({ items: [] }), true);
    assert.equal(isA2AFetchParams({ agentId: "a", path: "/", method: "GET" }), true);
    assert.equal(isA2AFetchResult({ status: 200, headers: {}, body: "" }), true);
    assert.equal(isA2AStreamStartParams({ streamId: "s", agentId: "a", body: "" }), true);
    assert.equal(isA2AStreamStartResult({ started: true }), true);
    assert.equal(isA2AStreamCancelParams({ streamId: "s" }), true);
    assert.equal(isA2AStreamCancelResult({ cancelled: true }), true);
    assert.equal(
      isAppInitialState({
        colorScheme: "light",
        accentHex: "#007AFF",
        activeAgentId: "local-agy",
        docMeta: null,
      }),
      true
    );
    assert.equal(isAppOpenExternalURLParams({ url: "https://example.com" }), true);
    assert.equal(isAppOpenExternalURLResult({ ok: true }), true);
  });
});

describe("Swift -> JS event validators/parsers (all 4 events)", () => {
  const validEvents: unknown[] = [
    { event: "theme.changed", payload: { colorScheme: "light", accentHex: "#007AFF" } },
    { event: "theme.changed", payload: { colorScheme: "dark", accentHex: "#FF3B30" } },
    { event: "document.changed", payload: null },
    { event: "document.changed", payload: VALID_DOC_META_WITH_CTX },
    {
      event: "context.attachQuote",
      payload: {
        text: "Scaled dot-product attention",
        page: 3,
        rects: [[100, 200, 300, 20]],
        mode: "ask",
      },
    },
    {
      event: "context.attachQuote",
      payload: { text: "Theorem 1", page: 1, rects: [], mode: "deep_translate" },
    },
    {
      event: "context.attachQuote",
      payload: { text: "Eq. (2)", page: 5, rects: [[1, 2, 3, 4]], mode: "explain" },
    },
    {
      event: "a2a.streamEvent",
      payload: { streamId: "s-1", kind: "data", payload: '{"jsonrpc":"2.0"}' },
    },
    { event: "a2a.streamEvent", payload: { streamId: "s-1", kind: "done" } },
    {
      event: "a2a.streamEvent",
      payload: { streamId: "s-1", kind: "error", message: "Process exited" },
    },
  ];

  for (const ev of validEvents) {
    it(`accepts valid event ${JSON.stringify((ev as { event: string }).event)}`, () => {
      assert.equal(isBridgeEvent(ev), true);
      assert.deepEqual(parseBridgeEvent(ev), ev);
    });
  }

  const invalidEvents: Array<{ name: string; input: unknown }> = [
    { name: "non-object", input: null },
    { name: "unknown event name", input: { event: "pdf.scrolled", payload: {} } },
    { name: "theme.changed bad colorScheme", input: { event: "theme.changed", payload: { colorScheme: "sepia", accentHex: "#000" } } },
    { name: "theme.changed missing accentHex", input: { event: "theme.changed", payload: { colorScheme: "dark" } } },
    { name: "document.changed undefined payload", input: { event: "document.changed" } },
    { name: "document.changed out-of-range currentPage", input: { event: "document.changed", payload: { ...VALID_DOC_META, currentPage: 20 } } },
    { name: "context.attachQuote page 0", input: { event: "context.attachQuote", payload: { text: "hi", page: 0, rects: [], mode: "ask" } } },
    { name: "context.attachQuote non-array rects", input: { event: "context.attachQuote", payload: { text: "hi", page: 1, rects: {}, mode: "ask" } } },
    { name: "context.attachQuote invalid mode", input: { event: "context.attachQuote", payload: { text: "hi", page: 1, rects: [], mode: "copy" } } },
    { name: "a2a.streamEvent empty streamId", input: { event: "a2a.streamEvent", payload: { streamId: "", kind: "done" } } },
    { name: "a2a.streamEvent unknown kind", input: { event: "a2a.streamEvent", payload: { streamId: "s-1", kind: "heartbeat" } } },
    { name: "a2a.streamEvent non-string payload", input: { event: "a2a.streamEvent", payload: { streamId: "s-1", kind: "data", payload: 123 } } },
    { name: "a2a.streamEvent missing payload for data kind", input: { event: "a2a.streamEvent", payload: { streamId: "s-1", kind: "data" } } },
    { name: "a2a.streamEvent non-string message", input: { event: "a2a.streamEvent", payload: { streamId: "s-1", kind: "error", message: {} } } },
    { name: "a2a.streamEvent missing message for error kind", input: { event: "a2a.streamEvent", payload: { streamId: "s-1", kind: "error" } } },
  ];

  for (const tc of invalidEvents) {
    it(`rejects invalid event: ${tc.name}`, () => {
      assert.equal(isBridgeEvent(tc.input), false);
      assert.throws(() => parseBridgeEvent(tc.input), TypeError);
    });
  }

  it("exposes individual event payload guards", () => {
    assert.equal(isThemeChangedPayload({ colorScheme: "dark", accentHex: "#fff" }), true);
    assert.equal(
      isContextAttachQuotePayload({ text: "x", page: 1, rects: [], mode: "explain" }),
      true
    );
    assert.equal(isA2AStreamEventKind("data"), true);
    assert.equal(isA2AStreamEventKind("other"), false);
    assert.equal(isA2AStreamEventPayload({ streamId: "s", kind: "done" }), true);
  });
});
