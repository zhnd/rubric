import { describe, it } from "node:test";
import assert from "node:assert/strict";
import {
  RUBRIC_A2A_VIRTUAL_BASE_URL,
  RUBRIC_BRIDGE_HANDLER_NAME,
  RUBRIC_LOCAL_AGENT_ID,
  RUBRIC_URL_SCHEME,
  createPdfContextDataPart,
  isPdfContextDataPart,
  isPdfContextPayload,
  parseJsonRpcRequestMeta,
  parsePageCitations,
} from "../dist/index.js";

describe("A2A constants & PdfContextDataPart", () => {
  it("exports canonical A2A & bridge identifiers", () => {
    assert.equal(RUBRIC_LOCAL_AGENT_ID, "local-agy");
    assert.equal(RUBRIC_A2A_VIRTUAL_BASE_URL, "https://rubric-a2a.local");
    assert.equal(RUBRIC_BRIDGE_HANDLER_NAME, "rubricBridge");
    assert.equal(RUBRIC_URL_SCHEME, "rubric-app");
  });

  it("creates and validates PdfContextDataPart across all quote modes", () => {
    for (const mode of ["ask", "deep_translate", "explain"] as const) {
      const part = createPdfContextDataPart({
        docId: "doc-001",
        title: "Deep Residual Learning",
        page: 4,
        rects: [[72, 500, 240, 18]],
        text: "We present a residual learning framework.",
        mode,
      });

      assert.equal(part.mediaType, "application/json");
      assert.equal(part.data.type, "pdf_context");
      assert.equal(part.data.page, 4);
      assert.equal(part.data.mode, mode);
      assert.equal(isPdfContextPayload(part.data), true);
      assert.equal(isPdfContextDataPart(part), true);
    }
  });

  it("accepts empty rects array and page 1 boundary", () => {
    const part = createPdfContextDataPart({
      docId: "doc-002",
      title: "",
      page: 1,
      rects: [],
      text: "",
      mode: "ask",
    });
    assert.equal(isPdfContextDataPart(part), true);
  });

  it("rejects invalid PdfContextPayload & PdfContextDataPart inputs", () => {
    const baseData = {
      type: "pdf_context",
      docId: "doc-001",
      title: "Paper",
      page: 1,
      rects: [[0, 0, 10, 10]],
      text: "hello",
      mode: "ask",
    };

    const invalidPayloads: unknown[] = [
      null,
      { ...baseData, type: "other" },
      { ...baseData, docId: "" },
      { ...baseData, title: 123 },
      { ...baseData, page: 0 },
      { ...baseData, page: -1 },
      { ...baseData, page: 1.2 },
      { ...baseData, rects: "not-array" },
      { ...baseData, rects: [[1, 2, 3]] },
      { ...baseData, text: null },
      { ...baseData, mode: "translate" },
    ];

    for (const payload of invalidPayloads) {
      assert.equal(isPdfContextPayload(payload), false);
      assert.equal(
        isPdfContextDataPart({ data: payload, mediaType: "application/json" }),
        false
      );
    }

    assert.equal(
      isPdfContextDataPart({ data: baseData, mediaType: "text/plain" }),
      false
    );
    assert.equal(isPdfContextDataPart("not-an-object"), false);

    assert.throws(
      () =>
        createPdfContextDataPart({
          docId: "doc-001",
          title: "Paper",
          page: 0,
          rects: [],
          text: "bad page",
          mode: "ask",
        }),
      TypeError
    );

    assert.throws(
      () =>
        createPdfContextDataPart({
          docId: "",
          title: "Paper",
          page: 1,
          rects: [],
          text: "empty docId",
          mode: "ask",
        }),
      TypeError
    );
  });
});

describe("parsePageCitations()", () => {
  it("extracts single and multi-digit citations with exact offsets", () => {
    assert.deepEqual(parsePageCitations("[p.1]"), [
      { raw: "[p.1]", page: 1, startIndex: 0, endIndex: 5 },
    ]);

    const text = "See the ablation study in [p.12].";
    assert.deepEqual(parsePageCitations(text), [
      { raw: "[p.12]", page: 12, startIndex: 26, endIndex: 32 },
    ]);
  });

  it("extracts multiple citations on a single line and adjacent citations", () => {
    const line = "Compare [p.1] with [p.12] and details in [p.3][p.4].";
    assert.deepEqual(parsePageCitations(line), [
      { raw: "[p.1]", page: 1, startIndex: 8, endIndex: 13 },
      { raw: "[p.12]", page: 12, startIndex: 19, endIndex: 25 },
      { raw: "[p.3]", page: 3, startIndex: 41, endIndex: 46 },
      { raw: "[p.4]", page: 4, startIndex: 46, endIndex: 51 },
    ]);

    assert.deepEqual(parsePageCitations("[p.1][p.2]"), [
      { raw: "[p.1]", page: 1, startIndex: 0, endIndex: 5 },
      { raw: "[p.2]", page: 2, startIndex: 5, endIndex: 10 },
    ]);
  });

  it("ignores invalid page numbers and malformed citation tokens", () => {
    const invalidCases = [
      "",
      "No citations here.",
      "[p.0]",
      "[p.-1]",
      "[p.abc]",
      "[p.]",
      "[p. 1]",
      "[p.01]",
      "[p.1.5]",
      "[p.999999999999999999999]",
      "p.1",
    ];
    for (const input of invalidCases) {
      assert.deepEqual(parsePageCitations(input), [], `Expected empty for ${JSON.stringify(input)}`);
    }

    assert.deepEqual(parsePageCitations("Skip [p.0] [p.-1] [p.abc] keep [p.7]."), [
      { raw: "[p.7]", page: 7, startIndex: 31, endIndex: 36 },
    ]);
  });

  it("does not leak regex state across consecutive calls", () => {
    assert.equal(parsePageCitations("[p.2]").length, 1);
    assert.equal(parsePageCitations("[p.9]").length, 1);
  });
});

describe("parseJsonRpcRequestMeta()", () => {
  it("extracts id, method, and params from valid JSON-RPC bodies", () => {
    const meta = parseJsonRpcRequestMeta(
      JSON.stringify({
        jsonrpc: "2.0",
        id: "req-42",
        method: "SendStreamingMessage",
        params: { message: { role: "ROLE_USER" } },
      })
    );
    assert.equal(meta.id, "req-42");
    assert.equal(meta.method, "SendStreamingMessage");
    assert.deepEqual(meta.params, { message: { role: "ROLE_USER" } });
  });

  it("returns empty metadata without throwing for undefined, malformed, or non-object JSON", () => {
    for (const raw of [undefined, "", "{broken", "[]", '"str"', "123"]) {
      const meta = parseJsonRpcRequestMeta(raw);
      assert.equal(meta.id, undefined);
      assert.equal(meta.method, null);
      assert.equal(meta.params, null);
    }
  });
});
