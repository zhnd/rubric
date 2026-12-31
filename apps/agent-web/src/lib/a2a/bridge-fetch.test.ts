import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { describe, it } from "node:test";
import { fileURLToPath } from "node:url";
import { TaskState } from "@a2a-js/sdk";
import {
  type A2AFetchParams,
  type A2AStreamCancelParams,
  type A2AStreamStartParams,
  type BridgeEventName,
  type BridgeEventPayloadMap,
  type BridgeEventUnion,
  type BridgeMethodName,
  type BridgeMethodParamsMap,
  type BridgeMethodResultMap,
  RUBRIC_A2A_VIRTUAL_BASE_URL,
  RUBRIC_LOCAL_AGENT_ID,
  isPdfContextPayload,
} from "@rubric/bridge-schema";
import {
  type BridgeAnyEventListener,
  type BridgeEventListener,
  type RubricBridge,
  createMockRubricBridge,
} from "../bridge/rubric-bridge.ts";
import { createBridgeFetch } from "./bridge-fetch.ts";
import {
  buildA2ASendMessageRequest,
  cancelA2ATask,
  createRubricA2AClient,
  extractStreamResponseDelta,
  isTerminalTaskState,
} from "./client.ts";

class ControlledFakeBridge implements RubricBridge {
  readonly isNative = true;
  readonly invokeCalls: Array<{ method: BridgeMethodName; params: unknown }> = [];
  readonly streamStartCalls: A2AStreamStartParams[] = [];
  readonly streamCancelCalls: A2AStreamCancelParams[] = [];

  private readonly eventListeners = new Map<
    BridgeEventName,
    Set<(payload: unknown) => void>
  >();
  private readonly anyListeners = new Set<BridgeAnyEventListener>();
  private readonly onFetch: (params: A2AFetchParams) => Promise<BridgeMethodResultMap["a2a.fetch"]>;
  private readonly onStreamStart: (
    params: A2AStreamStartParams,
    emit: <E extends BridgeEventName>(event: E, payload: BridgeEventPayloadMap[E]) => void
  ) => Promise<BridgeMethodResultMap["a2a.streamStart"]>;

  constructor(options: {
    onFetch?: (params: A2AFetchParams) => Promise<BridgeMethodResultMap["a2a.fetch"]>;
    onStreamStart?: (
      params: A2AStreamStartParams,
      emit: <E extends BridgeEventName>(event: E, payload: BridgeEventPayloadMap[E]) => void
    ) => Promise<BridgeMethodResultMap["a2a.streamStart"]>;
  }) {
    this.onFetch =
      options.onFetch ??
      (async () => ({
        status: 404,
        headers: { "content-type": "application/json" },
        body: "{}",
      }));
    this.onStreamStart =
      options.onStreamStart ?? (async () => ({ started: true }));
  }

  async invoke<M extends BridgeMethodName>(
    method: M,
    params: BridgeMethodParamsMap[M]
  ): Promise<BridgeMethodResultMap[M]> {
    this.invokeCalls.push({ method, params });

    if (method === "a2a.fetch") {
      return (await this.onFetch(
        params as A2AFetchParams
      )) as BridgeMethodResultMap[M];
    }

    if (method === "a2a.streamStart") {
      const startParams = params as A2AStreamStartParams;
      this.streamStartCalls.push(startParams);
      return (await this.onStreamStart(startParams, (event, payload) => {
        this.emit(event, payload);
      })) as BridgeMethodResultMap[M];
    }

    if (method === "a2a.streamCancel") {
      const cancelParams = params as A2AStreamCancelParams;
      this.streamCancelCalls.push(cancelParams);
      this.emit("a2a.streamEvent", {
        streamId: cancelParams.streamId,
        kind: "done",
      });
      return { cancelled: true } as BridgeMethodResultMap[M];
    }

    throw new Error(`Unexpected bridge method in ControlledFakeBridge: ${method}`);
  }

  subscribe<E extends BridgeEventName>(
    event: E,
    listener: BridgeEventListener<E>
  ): () => void {
    let set = this.eventListeners.get(event);
    if (!set) {
      set = new Set();
      this.eventListeners.set(event, set);
    }
    const wrapped = (payload: unknown): void => {
      listener(payload as BridgeEventPayloadMap[E]);
    };
    set.add(wrapped);
    return () => {
      set?.delete(wrapped);
    };
  }

  subscribeAll(listener: BridgeAnyEventListener): () => void {
    this.anyListeners.add(listener);
    return () => {
      this.anyListeners.delete(listener);
    };
  }

  dispatchIncomingEvent(rawEvent: unknown): void {
    const ev = rawEvent as BridgeEventUnion;
    this.emit(ev.event, ev.payload);
  }

  emit<E extends BridgeEventName>(
    event: E,
    payload: BridgeEventPayloadMap[E]
  ): void {
    const specific = this.eventListeners.get(event);
    if (specific) {
      for (const listener of [...specific]) {
        listener(payload);
      }
    }
    const full = { event, payload } as BridgeEventUnion;
    for (const listener of [...this.anyListeners]) {
      listener(full);
    }
  }
}

const VALID_AGENT_CARD = {
  name: "Test A2A Agent",
  description: "Test Agent Card",
  supportedInterfaces: [
    {
      url: RUBRIC_A2A_VIRTUAL_BASE_URL,
      protocolBinding: "JSONRPC",
      tenant: "",
      protocolVersion: "1.0",
    },
  ],
  version: "1.0.0",
  capabilities: {
    streaming: true,
    pushNotifications: false,
    extendedAgentCard: false,
    extensions: [],
  },
  securitySchemes: {},
  securityRequirements: [],
  defaultInputModes: ["text/plain", "application/json"],
  defaultOutputModes: ["text/markdown", "text/plain"],
  skills: [],
  signatures: [],
};

function parseRpcId(body: string): string | number | null {
  const parsed: unknown = JSON.parse(body);
  if (
    typeof parsed === "object" &&
    parsed !== null &&
    "id" in parsed &&
    (typeof (parsed as { id: unknown }).id === "string" ||
      typeof (parsed as { id: unknown }).id === "number" ||
      (parsed as { id: unknown }).id === null)
  ) {
    return (parsed as { id: string | number | null }).id;
  }
  return null;
}

describe("createBridgeFetch & @a2a-js/sdk integration", () => {
  it("routes GET /.well-known/agent-card.json via bridge.invoke('a2a.fetch')", async () => {
    const bridge = new ControlledFakeBridge({
      onFetch: async (params) => {
        assert.equal(params.agentId, RUBRIC_LOCAL_AGENT_ID);
        assert.equal(params.method, "GET");
        assert.equal(params.path, "/.well-known/agent-card.json");
        return {
          status: 200,
          headers: { "content-type": "application/json" },
          body: JSON.stringify(VALID_AGENT_CARD),
        };
      },
    });

    const fetchImpl = createBridgeFetch({ bridge });
    const response = await fetchImpl(
      `${RUBRIC_A2A_VIRTUAL_BASE_URL}/.well-known/agent-card.json`
    );

    assert.equal(response.status, 200);
    const json: unknown = await response.json();
    assert.equal(
      (json as { name?: string }).name,
      "Test A2A Agent"
    );
    assert.equal(bridge.invokeCalls.length, 1);
    assert.equal(bridge.invokeCalls[0]?.method, "a2a.fetch");
  });

  it("synthesizes ReadableStream SSE for SendStreamingMessage via @a2a-js/sdk ClientFactory", async () => {
    const bridge = new ControlledFakeBridge({
      onFetch: async () => ({
        status: 200,
        headers: { "content-type": "application/json" },
        body: JSON.stringify(VALID_AGENT_CARD),
      }),
      onStreamStart: async (params, emit) => {
        const rpcId = parseRpcId(params.body);
        queueMicrotask(() => {
          emit("a2a.streamEvent", {
            streamId: params.streamId,
            kind: "data",
            payload: JSON.stringify({
              jsonrpc: "2.0",
              id: rpcId,
              result: {
                statusUpdate: {
                  taskId: "task-abc",
                  contextId: "ctx-1",
                  status: {
                    state: "TASK_STATE_WORKING",
                    timestamp: new Date().toISOString(),
                  },
                },
              },
            }),
          });
          emit("a2a.streamEvent", {
            streamId: params.streamId,
            kind: "data",
            payload: JSON.stringify({
              jsonrpc: "2.0",
              id: rpcId,
              result: {
                artifactUpdate: {
                  taskId: "task-abc",
                  contextId: "ctx-1",
                  artifact: {
                    artifactId: "art-1",
                    name: "response",
                    description: "Response",
                    parts: [{ text: "Chunk 1 [p.2]", mediaType: "text/markdown" }],
                    extensions: [],
                  },
                  append: true,
                  lastChunk: false,
                },
              },
            }),
          });
          emit("a2a.streamEvent", {
            streamId: params.streamId,
            kind: "data",
            payload: JSON.stringify({
              jsonrpc: "2.0",
              id: rpcId,
              result: {
                statusUpdate: {
                  taskId: "task-abc",
                  contextId: "ctx-1",
                  status: {
                    state: "TASK_STATE_COMPLETED",
                    timestamp: new Date().toISOString(),
                  },
                },
              },
            }),
          });
          emit("a2a.streamEvent", {
            streamId: params.streamId,
            kind: "done",
          });
        });
        return { started: true };
      },
    });

    const { client, agentCard } = await createRubricA2AClient({ bridge });
    assert.equal(agentCard.name, "Test A2A Agent");

    const request = buildA2ASendMessageRequest({
      text: "Summarize page 2",
      contextId: "ctx-1",
    });

    const deltas = [];
    for await (const event of client.sendMessageStream(request)) {
      deltas.push(extractStreamResponseDelta(event));
    }

    assert.equal(deltas.length, 3);
    assert.equal(deltas[0]?.state, TaskState.TASK_STATE_WORKING);
    assert.equal(deltas[0]?.taskId, "task-abc");
    assert.equal(deltas[1]?.textChunk, "Chunk 1 [p.2]");
    assert.equal(deltas[2]?.state, TaskState.TASK_STATE_COMPLETED);
    assert.equal(isTerminalTaskState(deltas[2]?.state), true);
  });

  it("propagates a2a.streamEvent kind: 'error' as JSON-RPC error frame echoing requestId without hanging", async () => {
    const bridge = new ControlledFakeBridge({
      onFetch: async () => ({
        status: 200,
        headers: { "content-type": "application/json" },
        body: JSON.stringify(VALID_AGENT_CARD),
      }),
      onStreamStart: async (params, emit) => {
        queueMicrotask(() => {
          emit("a2a.streamEvent", {
            streamId: params.streamId,
            kind: "error",
            message: "Subprocess crashed with exit code 1",
          });
        });
        return { started: true };
      },
    });

    const { client } = await createRubricA2AClient({ bridge });
    const request = buildA2ASendMessageRequest({ text: "Trigger error" });
    const seenEvents: unknown[] = [];

    await assert.rejects(async () => {
      for await (const event of client.sendMessageStream(request)) {
        seenEvents.push(event);
      }
    }, (error: unknown) => {
      assert.ok(error instanceof Error);
      assert.match(error.message, /Subprocess crashed with exit code 1/);
      return true;
    });

    assert.equal(seenEvents.length, 0);
  });

  it("invokes a2a.streamCancel when AbortSignal aborts before any taskId arrives", async () => {
    const bridge = new ControlledFakeBridge({
      onFetch: async () => ({
        status: 200,
        headers: { "content-type": "application/json" },
        body: JSON.stringify(VALID_AGENT_CARD),
      }),
      onStreamStart: async () => ({ started: true }),
    });

    const fetchImpl = createBridgeFetch({ bridge });
    const controller = new AbortController();

    const response = await fetchImpl(RUBRIC_A2A_VIRTUAL_BASE_URL, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        jsonrpc: "2.0",
        id: 101,
        method: "SendStreamingMessage",
        params: { message: { messageId: "m1", parts: [{ text: "hi" }] } },
      }),
      signal: controller.signal,
    });

    assert.equal(bridge.streamStartCalls.length, 1);
    const startedStreamId = bridge.streamStartCalls[0]?.streamId;
    assert.ok(startedStreamId);

    // Abort before any statusUpdate / taskId arrives
    controller.abort();

    const reader = response.body?.getReader();
    assert.ok(reader);
    const readResult = await reader.read();
    assert.equal(readResult.done, true);

    assert.equal(bridge.streamCancelCalls.length, 1);
    assert.equal(bridge.streamCancelCalls[0]?.streamId, startedStreamId);
    assert.equal(bridge.streamCancelCalls[0]?.taskId, undefined);
  });

  it("cancels an active task via cancelA2ATask returning TASK_STATE_CANCELED", async () => {
    const mockBridge = createMockRubricBridge({ chunkDelayMs: 40 });
    const { client } = await createRubricA2AClient({ bridge: mockBridge });

    const request = buildA2ASendMessageRequest({ text: "Long running question" });
    let capturedTaskId: string | undefined;

    for await (const event of client.sendMessageStream(request)) {
      const delta = extractStreamResponseDelta(event);
      if (delta.taskId) {
        capturedTaskId = delta.taskId;
        break;
      }
    }

    assert.ok(capturedTaskId, "Expected taskId from initial statusUpdate");
    const cancelledTask = await cancelA2ATask(client, capturedTaskId);
    assert.equal(cancelledTask.id, capturedTaskId);
    assert.equal(cancelledTask.status?.state, TaskState.TASK_STATE_CANCELED);
    assert.equal(isTerminalTaskState(cancelledTask.status?.state), true);
  });

  it("handles real Swift SSE wire format ('data: {...}\\n\\n') without double-prefixing", async () => {
    const requestId = "swift-wire-1";
    const bridge = new ControlledFakeBridge({
      onStreamStart: async (params, emit) => {
        queueMicrotask(() => {
          emit("a2a.streamEvent", {
            streamId: params.streamId,
            kind: "data",
            payload: `data: ${JSON.stringify({
              jsonrpc: "2.0",
              id: requestId,
              result: {
                artifactUpdate: {
                  taskId: "t-swift",
                  contextId: "ctx-swift",
                  append: true,
                  lastChunk: false,
                  artifact: {
                    artifactId: "art-swift",
                    parts: [
                      {
                        text: "Swift framed [p.2]",
                        mediaType: "text/markdown",
                      },
                    ],
                  },
                },
              },
            })}\n\n`,
          });
          emit("a2a.streamEvent", { streamId: params.streamId, kind: "done" });
        });
        return { started: true };
      },
    });

    const bridgeFetch = createBridgeFetch({ bridge });
    const response = await bridgeFetch("https://rubric-a2a.local/", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        jsonrpc: "2.0",
        id: requestId,
        method: "SendStreamingMessage",
        params: {
          message: {
            messageId: "m-1",
            role: "ROLE_USER",
            parts: [{ text: "Hi" }],
          },
        },
      }),
    });

    const text = await response.text();
    assert.ok(text.includes("Swift framed [p.2]"));
    assert.equal(text.includes("data: data:"), false);
  });

  it("aborts cleanly and cancels native stream if AbortSignal fires while a2a.streamStart is in flight", async () => {
    let resolveStart!: (res: BridgeMethodResultMap["a2a.streamStart"]) => void;
    let markStartInvoked!: () => void;
    const startInvoked = new Promise<void>((resolve) => {
      markStartInvoked = resolve;
    });
    const bridge = new ControlledFakeBridge({
      onStreamStart: () => {
        markStartInvoked();
        return new Promise<BridgeMethodResultMap["a2a.streamStart"]>(
          (resolve) => {
            resolveStart = resolve;
          }
        );
      },
    });

    const abortController = new AbortController();
    const bridgeFetch = createBridgeFetch({ bridge });
    const pendingFetch = bridgeFetch("https://rubric-a2a.local/", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      signal: abortController.signal,
      body: JSON.stringify({
        jsonrpc: "2.0",
        id: "abort-mid-start",
        method: "SendStreamingMessage",
        params: {
          message: {
            messageId: "m-2",
            role: "ROLE_USER",
            parts: [{ text: "Wait" }],
          },
        },
      }),
    });

    await startInvoked;
    abortController.abort();
    resolveStart({ started: true });

    await assert.rejects(
      () => pendingFetch,
      (error: unknown) => error instanceof Error && error.name === "AbortError"
    );
    assert.ok(
      bridge.streamCancelCalls.length >= 1,
      "Expected a2a.streamCancel to be invoked after abort-during-streamStart"
    );
  });

  it("handles null-body HTTP statuses (204/304), pre-aborted signals, and unsupported methods safely", async () => {
    const bridge = new ControlledFakeBridge({
      onFetch: async () => ({
        status: 204,
        headers: {},
        body: "",
      }),
    });

    const bridgeFetch = createBridgeFetch({ bridge });
    const noContent = await bridgeFetch("https://rubric-a2a.local/health", {
      method: "GET",
    });
    assert.equal(noContent.status, 204);
    assert.equal(await noContent.text(), "");

    const alreadyAborted = new AbortController();
    alreadyAborted.abort();
    await assert.rejects(
      () =>
        bridgeFetch("https://rubric-a2a.local/health", {
          method: "GET",
          signal: alreadyAborted.signal,
        }),
      (error: unknown) => error instanceof Error && error.name === "AbortError"
    );

    await assert.rejects(
      () =>
        bridgeFetch("https://rubric-a2a.local/health", { method: "DELETE" }),
      /Unsupported A2A bridge HTTP method/
    );
  });
});

describe("buildA2ASendMessageRequest & frontend guardrails", () => {
  it("attaches PdfContextDataPart when quote is present", () => {
    const req = buildA2ASendMessageRequest({
      text: "Explain this equation",
      quote: {
        text: "Attention(Q, K, V) = softmax(QK^T / sqrt(d_k))V",
        page: 4,
        rects: [[72, 420, 300, 22]],
        mode: "explain",
      },
      docMeta: {
        docId: "doc-99",
        title: "Attention Is All You Need",
        pageCount: 15,
        currentPage: 4,
        a2aContextId: "ctx-doc-99",
      },
    });

    assert.equal(req.message?.contextId, "ctx-doc-99");
    assert.equal(req.message?.parts.length, 2);

    const textPart = req.message?.parts[0];
    assert.equal(textPart?.content?.$case, "text");
    if (textPart?.content?.$case === "text") {
      assert.equal(textPart.content.value, "Explain this equation");
    }

    const dataPart = req.message?.parts[1];
    assert.equal(dataPart?.mediaType, "application/json");
    assert.equal(dataPart?.content?.$case, "data");
    if (dataPart?.content?.$case === "data") {
      assert.equal(isPdfContextPayload(dataPart.content.value), true);
      const payload = dataPart.content.value as Record<string, unknown>;
      assert.equal(payload.docId, "doc-99");
      assert.equal(payload.title, "Attention Is All You Need");
      assert.equal(payload.page, 4);
      assert.equal(payload.mode, "explain");
    }
  });

  it("enforces zero CLI-specific agent references in apps/agent-web/src", () => {
    const currentFile = fileURLToPath(import.meta.url);
    const srcRoot = path.resolve(path.dirname(currentFile), "../..");
    const forbiddenPattern = new RegExp(`a${"gy"}`, "i");

    const collectFiles = (dir: string): string[] => {
      const entries = fs.readdirSync(dir, { withFileTypes: true });
      const files: string[] = [];
      for (const entry of entries) {
        const fullPath = path.join(dir, entry.name);
        if (entry.isDirectory()) {
          files.push(...collectFiles(fullPath));
        } else if (entry.isFile()) {
          files.push(fullPath);
        }
      }
      return files;
    };

    const allFiles = collectFiles(srcRoot);
    assert.ok(allFiles.length > 0, "Expected files under apps/agent-web/src");

    for (const filePath of allFiles) {
      const content = fs.readFileSync(filePath, "utf8");
      assert.equal(
        forbiddenPattern.test(content),
        false,
        `Forbidden backend CLI reference found in ${filePath}`
      );
    }
  });
});
