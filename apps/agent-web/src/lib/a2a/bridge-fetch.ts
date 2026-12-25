import {
  RUBRIC_LOCAL_AGENT_ID,
  isPlainObject,
} from "@rubric/bridge-schema";
import { type RubricBridge } from "../bridge/rubric-bridge.ts";

export interface CreateBridgeFetchOptions {
  bridge: RubricBridge;
  agentId?: string;
}

const STREAMING_RPC_METHODS = new Set<string>([
  "SendStreamingMessage",
  "SubscribeToTask",
]);

function generateStreamId(): string {
  if (
    typeof globalThis.crypto !== "undefined" &&
    typeof globalThis.crypto.randomUUID === "function"
  ) {
    return globalThis.crypto.randomUUID();
  }
  return `stream-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
}

function createAbortError(): Error {
  if (typeof DOMException !== "undefined") {
    return new DOMException("The operation was aborted.", "AbortError");
  }
  const error = new Error("The operation was aborted.");
  error.name = "AbortError";
  return error;
}

function normalizeHeaders(
  input: RequestInfo | URL,
  init?: RequestInit
): Record<string, string> {
  const merged = new Headers(
    input instanceof Request ? input.headers : undefined
  );
  if (init?.headers) {
    const override = new Headers(init.headers);
    override.forEach((value, key) => {
      merged.set(key, value);
    });
  }
  const record: Record<string, string> = {};
  merged.forEach((value, key) => {
    record[key] = value;
  });
  return record;
}

async function resolveBodyText(
  input: RequestInfo | URL,
  init?: RequestInit
): Promise<string | undefined> {
  if (typeof init?.body === "string") {
    return init.body;
  }
  if (init?.body instanceof Uint8Array || init?.body instanceof ArrayBuffer) {
    return new TextDecoder().decode(init.body);
  }
  if (input instanceof Request && init?.body === undefined) {
    const text = await input.clone().text();
    return text.length > 0 ? text : undefined;
  }
  return undefined;
}

function parseJsonRpcRequestMeta(body: string | undefined): {
  method: string | null;
  requestId: string | number | null | undefined;
} {
  if (body === undefined) {
    return { method: null, requestId: undefined };
  }
  try {
    const parsed: unknown = JSON.parse(body);
    if (!isPlainObject(parsed)) {
      return { method: null, requestId: undefined };
    }
    const method = typeof parsed.method === "string" ? parsed.method : null;
    const rawId = parsed.id;
    const requestId =
      typeof rawId === "string" || typeof rawId === "number" || rawId === null
        ? rawId
        : undefined;
    return { method, requestId };
  } catch {
    return { method: null, requestId: undefined };
  }
}

function formatSseFrame(payload: string): string {
  const trimmed = payload.trimEnd();
  if (
    trimmed.startsWith("data:") ||
    trimmed.startsWith("event:") ||
    trimmed.startsWith(":")
  ) {
    return `${trimmed}\n\n`;
  }
  return `data: ${trimmed}\n\n`;
}

export function createBridgeFetch(
  options: CreateBridgeFetchOptions
): typeof fetch {
  const { bridge, agentId = RUBRIC_LOCAL_AGENT_ID } = options;

  return async function bridgeFetch(
    input: RequestInfo | URL,
    init?: RequestInit
  ): Promise<Response> {
    const signal =
      init?.signal ?? (input instanceof Request ? input.signal : undefined);

    if (signal?.aborted) {
      throw createAbortError();
    }

    const rawUrl =
      typeof input === "string"
        ? input
        : input instanceof URL
          ? input.toString()
          : input.url;
    const parsedUrl = new URL(rawUrl, "https://rubric-a2a.local");
    const path = `${parsedUrl.pathname}${parsedUrl.search}`;

    const rawMethod = (
      init?.method ??
      (input instanceof Request ? input.method : "GET")
    ).toUpperCase();

    if (rawMethod !== "GET" && rawMethod !== "POST") {
      throw new Error(`Unsupported A2A bridge HTTP method: ${rawMethod}`);
    }

    const headers = normalizeHeaders(input, init);
    const body = await resolveBodyText(input, init);
    const rpcMeta =
      rawMethod === "POST"
        ? parseJsonRpcRequestMeta(body)
        : { method: null, requestId: undefined };

    if (
      rawMethod === "POST" &&
      body !== undefined &&
      rpcMeta.method !== null &&
      STREAMING_RPC_METHODS.has(rpcMeta.method)
    ) {
      const streamId = generateStreamId();
      const encoder = new TextEncoder();
      let closed = false;
      let started = false;
      let unsubscribe: (() => void) | null = null;
      let abortCleanup: (() => void) | null = null;
      let streamController: ReadableStreamDefaultController<Uint8Array> | null =
        null;

      const cleanup = (): void => {
        if (unsubscribe) {
          unsubscribe();
          unsubscribe = null;
        }
        if (abortCleanup) {
          abortCleanup();
          abortCleanup = null;
        }
      };

      const closeStreamCleanly = (): void => {
        if (closed) {
          return;
        }
        closed = true;
        cleanup();
        try {
          streamController?.close();
        } catch {
          // Stream may already be closed
        }
      };

      const stream = new ReadableStream<Uint8Array>({
        start(controller) {
          streamController = controller;
        },
        cancel() {
          const shouldCancelNative = !closed && started;
          closeStreamCleanly();
          if (shouldCancelNative) {
            void bridge
              .invoke("a2a.streamCancel", { streamId })
              .catch(() => {});
          }
        },
      });

      unsubscribe = bridge.subscribe("a2a.streamEvent", (event) => {
        if (event.streamId !== streamId || closed) {
          return;
        }

        if (event.kind === "data") {
          if (event.payload !== undefined && event.payload.length > 0) {
            const sseText = formatSseFrame(event.payload);
            streamController?.enqueue(encoder.encode(sseText));
          }
          return;
        }

        if (event.kind === "done") {
          closeStreamCleanly();
          return;
        }

        if (event.kind === "error") {
          const message = event.message ?? "A2A stream execution failed";
          if (rpcMeta.requestId !== undefined) {
            const errorFrame = `data: ${JSON.stringify({
              jsonrpc: "2.0",
              id: rpcMeta.requestId,
              error: {
                code: -32000,
                message,
              },
            })}\n\n`;
            streamController?.enqueue(encoder.encode(errorFrame));
            closeStreamCleanly();
          } else {
            closed = true;
            cleanup();
            streamController?.error(new Error(message));
          }
        }
      });

      const handleAbort = (): void => {
        if (closed) {
          return;
        }
        closeStreamCleanly();
        void bridge.invoke("a2a.streamCancel", { streamId }).catch(() => {});
      };

      if (signal) {
        signal.addEventListener("abort", handleAbort, { once: true });
        abortCleanup = () => {
          signal.removeEventListener("abort", handleAbort);
        };
      }

      try {
        const startResult = await bridge.invoke("a2a.streamStart", {
          streamId,
          agentId,
          body,
          headers,
        });
        started = startResult.started;
      } catch (error) {
        closeStreamCleanly();
        throw error;
      }

      if (!started) {
        closeStreamCleanly();
        throw new Error(`Failed to start A2A stream "${streamId}"`);
      }

      if (signal?.aborted) {
        handleAbort();
      }

      return new Response(stream, {
        status: 200,
        statusText: "OK",
        headers: {
          "Content-Type": "text/event-stream",
          "Cache-Control": "no-cache",
        },
      });
    }

    const fetchResult = await bridge.invoke("a2a.fetch", {
      agentId,
      path,
      method: rawMethod,
      headers,
      body,
    });

    if (signal?.aborted) {
      throw createAbortError();
    }

    return new Response(fetchResult.body, {
      status: fetchResult.status,
      headers: fetchResult.headers,
    });
  };
}
