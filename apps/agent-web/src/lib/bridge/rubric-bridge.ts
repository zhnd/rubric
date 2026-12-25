import {
  type A2AFetchParams,
  type A2AFetchResult,
  type A2AStreamCancelParams,
  type A2AStreamCancelResult,
  type A2AStreamStartParams,
  type A2AStreamStartResult,
  type AppInitialState,
  type AppOpenExternalURLParams,
  type AppOpenExternalURLResult,
  type BridgeEventName,
  type BridgeEventPayloadMap,
  type BridgeEventUnion,
  type BridgeMethodName,
  type BridgeMethodParamsMap,
  type BridgeMethodResultMap,
  type ColorScheme,
  type DocumentMetadata,
  type OutlineItem,
  type PdfGetOutlineResult,
  type PdfGetPageTextParams,
  type PdfGetPageTextResult,
  type PdfJumpToParams,
  type PdfJumpToResult,
  RUBRIC_A2A_VIRTUAL_BASE_URL,
  RUBRIC_BRIDGE_HANDLER_NAME,
  RUBRIC_LOCAL_AGENT_ID,
  isNonEmptyString,
  isPlainObject,
  isPositiveInt,
  parseBridgeEvent,
  parseBridgeMethodResult,
} from "@rubric/bridge-schema";

export type BridgeEventListener<E extends BridgeEventName> = (
  payload: BridgeEventPayloadMap[E]
) => void;

export type BridgeAnyEventListener = (event: BridgeEventUnion) => void;

export interface RubricBridge {
  readonly isNative: boolean;
  invoke<M extends BridgeMethodName>(
    method: M,
    params: BridgeMethodParamsMap[M]
  ): Promise<BridgeMethodResultMap[M]>;
  subscribe<E extends BridgeEventName>(
    event: E,
    listener: BridgeEventListener<E>
  ): () => void;
  subscribeAll(listener: BridgeAnyEventListener): () => void;
  dispatchIncomingEvent(rawEvent: unknown): void;
}

interface WebKitMessageHandler {
  postMessage(message: unknown): Promise<unknown>;
}

interface WebKitWindowShape {
  webkit?: {
    messageHandlers?: Record<string, WebKitMessageHandler | undefined>;
  };
  __rubricReceiveEvent?: (event: unknown) => void;
}

function getNativeHandler(): WebKitMessageHandler | null {
  if (typeof window === "undefined") {
    return null;
  }
  const win = window as unknown as WebKitWindowShape;
  const handler = win.webkit?.messageHandlers?.[RUBRIC_BRIDGE_HANDLER_NAME];
  if (handler && typeof handler.postMessage === "function") {
    return handler;
  }
  return null;
}

class BridgeEventBus {
  private readonly listenersByEvent = new Map<
    BridgeEventName,
    Set<(payload: unknown) => void>
  >();
  private readonly anyListeners = new Set<BridgeAnyEventListener>();

  subscribe<E extends BridgeEventName>(
    event: E,
    listener: BridgeEventListener<E>
  ): () => void {
    let set = this.listenersByEvent.get(event);
    if (!set) {
      set = new Set();
      this.listenersByEvent.set(event, set);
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

  emit<E extends BridgeEventName>(
    event: E,
    payload: BridgeEventPayloadMap[E]
  ): void {
    this.dispatch({ event, payload } as BridgeEventUnion);
  }

  dispatch(rawEvent: unknown): void {
    let parsed: BridgeEventUnion;
    try {
      parsed = parseBridgeEvent(rawEvent);
    } catch (error) {
      console.error("[RubricBridge] Ignored invalid incoming event:", error);
      return;
    }

    const specific = this.listenersByEvent.get(parsed.event);
    if (specific) {
      for (const listener of [...specific]) {
        try {
          listener(parsed.payload);
        } catch (error) {
          console.error(
            `[RubricBridge] Listener error for "${parsed.event}":`,
            error
          );
        }
      }
    }

    for (const listener of [...this.anyListeners]) {
      try {
        listener(parsed);
      } catch (error) {
        console.error("[RubricBridge] Global event listener error:", error);
      }
    }
  }
}

class WebKitRubricBridge implements RubricBridge {
  readonly isNative = true;
  private readonly handler: WebKitMessageHandler;
  private readonly bus = new BridgeEventBus();

  constructor(handler: WebKitMessageHandler) {
    this.handler = handler;
  }

  async invoke<M extends BridgeMethodName>(
    method: M,
    params: BridgeMethodParamsMap[M]
  ): Promise<BridgeMethodResultMap[M]> {
    const rawResult = await this.handler.postMessage({ method, params });
    return parseBridgeMethodResult(method, rawResult);
  }

  subscribe<E extends BridgeEventName>(
    event: E,
    listener: BridgeEventListener<E>
  ): () => void {
    return this.bus.subscribe(event, listener);
  }

  subscribeAll(listener: BridgeAnyEventListener): () => void {
    return this.bus.subscribeAll(listener);
  }

  dispatchIncomingEvent(rawEvent: unknown): void {
    this.bus.dispatch(rawEvent);
  }
}

export interface MockRubricBridgeOptions {
  chunkDelayMs?: number;
  initialColorScheme?: ColorScheme;
  initialAccentHex?: string;
}

const MOCK_OUTLINE: OutlineItem[] = [
  { title: "1 Introduction", page: 1, children: [] },
  { title: "2 Background", page: 2, children: [] },
  {
    title: "3 Model Architecture",
    page: 2,
    children: [
      { title: "3.1 Encoder and Decoder Stacks", page: 2, children: [] },
      { title: "3.2 Attention", page: 3, children: [] },
      { title: "3.2.1 Scaled Dot-Product Attention", page: 4, children: [] },
      { title: "3.2.2 Multi-Head Attention", page: 4, children: [] },
    ],
  },
  { title: "4 Why Self-Attention", page: 6, children: [] },
  { title: "5 Training", page: 7, children: [] },
  { title: "6 Results", page: 8, children: [] },
  { title: "7 Conclusion", page: 10, children: [] },
];

const MOCK_PAGE_TEXTS: Record<string, string> = {
  "1": "The dominant sequence transduction models are based on complex recurrent or convolutional neural networks that include an encoder and a decoder. We propose a new simple network architecture, the Transformer, based solely on attention mechanisms, dispensing with recurrence and convolutions entirely.",
  "4": "We call our particular attention 'Scaled Dot-Product Attention'. The input consists of queries and keys of dimension d_k, and values of dimension d_v. We compute the dot products of the query with all keys, divide each by sqrt(d_k), and apply a softmax function to obtain the weights on the values.",
};

interface ActiveMockStream {
  streamId: string;
  taskId: string;
  contextId: string;
  requestId: string | number | null;
  timers: Set<ReturnType<typeof setTimeout>>;
  cancelled: boolean;
}

function detectPreferredColorScheme(fallback: ColorScheme): ColorScheme {
  if (
    typeof window !== "undefined" &&
    typeof window.matchMedia === "function" &&
    window.matchMedia("(prefers-color-scheme: dark)").matches
  ) {
    return "dark";
  }
  return fallback;
}

function extractRpcMeta(rawBody: string): {
  id: string | number | null;
  method: string | null;
  params: Record<string, unknown> | null;
} {
  try {
    const parsed: unknown = JSON.parse(rawBody);
    if (!isPlainObject(parsed)) {
      return { id: null, method: null, params: null };
    }
    const rawId = parsed.id;
    const id =
      typeof rawId === "string" || typeof rawId === "number" || rawId === null
        ? rawId
        : null;
    const method = typeof parsed.method === "string" ? parsed.method : null;
    const params = isPlainObject(parsed.params) ? parsed.params : null;
    return { id, method, params };
  } catch {
    return { id: null, method: null, params: null };
  }
}

function extractPromptAndQuote(params: Record<string, unknown> | null): {
  contextId: string;
  promptText: string;
  quotePage: number | null;
  quoteMode: string | null;
} {
  const defaultResult = {
    contextId: "mock-ctx-attention-2017",
    promptText: "",
    quotePage: null as number | null,
    quoteMode: null as string | null,
  };
  if (!params || !isPlainObject(params.message)) {
    return defaultResult;
  }
  const msg = params.message;
  const contextId = isNonEmptyString(msg.contextId)
    ? msg.contextId
    : defaultResult.contextId;
  let promptText = "";
  let quotePage: number | null = null;
  let quoteMode: string | null = null;

  if (Array.isArray(msg.parts)) {
    for (const part of msg.parts) {
      if (!isPlainObject(part)) {
        continue;
      }
      if (typeof part.text === "string" && part.text.trim().length > 0) {
        promptText = part.text.trim();
      }
      if (
        isPlainObject(part.data) &&
        part.data.type === "pdf_context" &&
        isPositiveInt(part.data.page)
      ) {
        quotePage = part.data.page;
        quoteMode = typeof part.data.mode === "string" ? part.data.mode : null;
      }
    }
  }

  return { contextId, promptText, quotePage, quoteMode };
}

function buildMockResponseMarkdown(
  promptText: string,
  quotePage: number | null,
  quoteMode: string | null
): string[] {
  const targetPage = quotePage ?? 4;
  if (quoteMode === "deep_translate") {
    return [
      `### 学术精译与术语解析 [p.${targetPage}]\n\n`,
      "该段阐述了 **Scaled Dot-Product Attention（缩放点积注意力）** 的核心计算过程 [p.4]：\n\n",
      "$$\n\\mathrm{Attention}(Q, K, V) = \\mathrm{softmax}\\left(\\frac{QK^T}{\\sqrt{d_k}}\\right)V\n$$\n\n",
      "- **术语说明**：$d_k$ 为查询向量 $Q$ 与键向量 $K$ 的维度；除以 $\\sqrt{d_k}$ 可避免内积方差随维度增大而导致 `softmax` 进入梯度极小区域 [p.4]。\n",
      "- **架构地位**：相较于递归或卷积结构，Transformer 完全依赖自注意力建立全局依赖关系 [p.1]。",
    ];
  }

  const promptHint =
    promptText.length > 0
      ? `针对你的问题（“${promptText.slice(0, 48)}${promptText.length > 48 ? "…" : ""}”），`
      : "";

  return [
    `${promptHint}Transformer 完全摒弃了循环与卷积结构，仅依赖注意力机制建立输入与输出之间的全局依赖 [p.1]。\n\n`,
    `核心的 **Scaled Dot-Product Attention** [p.${targetPage}] 定义如下：\n\n`,
    "$$\n\\mathrm{Attention}(Q, K, V) = \\mathrm{softmax}\\left(\\frac{QK^T}{\\sqrt{d_k}}\\right)V\n$$\n\n",
    "其中缩放因子 $\\frac{1}{\\sqrt{d_k}}$ 用于抵消高维点积方差放大效应，保持梯度稳定；Multi-Head Attention 则在多个投影子空间中并行执行该运算 [p.4]。",
  ];
}

export class MockRubricBridge implements RubricBridge {
  readonly isNative = false;
  private readonly bus = new BridgeEventBus();
  private readonly chunkDelayMs: number;
  private colorScheme: ColorScheme;
  private accentHex: string;
  private docMeta: DocumentMetadata = {
    docId: "mock-attention-2017",
    title: "Attention Is All You Need",
    pageCount: 15,
    currentPage: 1,
    a2aContextId: "mock-ctx-attention-2017",
  };
  private readonly activeStreams = new Map<string, ActiveMockStream>();
  private readonly taskToStream = new Map<string, string>();
  private streamSeq = 0;

  constructor(options: MockRubricBridgeOptions = {}) {
    this.chunkDelayMs = options.chunkDelayMs ?? 35;
    this.colorScheme = detectPreferredColorScheme(
      options.initialColorScheme ?? "light"
    );
    this.accentHex = options.initialAccentHex ?? "#007AFF";
  }

  async invoke<M extends BridgeMethodName>(
    method: M,
    params: BridgeMethodParamsMap[M]
  ): Promise<BridgeMethodResultMap[M]> {
    switch (method) {
      case "app.getInitialState": {
        const result: AppInitialState = {
          colorScheme: this.colorScheme,
          accentHex: this.accentHex,
          activeAgentId: RUBRIC_LOCAL_AGENT_ID,
          docMeta: { ...this.docMeta },
        };
        return result as BridgeMethodResultMap[M];
      }
      case "pdf.getMetadata": {
        return { ...this.docMeta } as BridgeMethodResultMap[M];
      }
      case "pdf.getOutline": {
        const result: PdfGetOutlineResult = { items: MOCK_OUTLINE };
        return result as BridgeMethodResultMap[M];
      }
      case "pdf.getPageText": {
        const { pages } = params as PdfGetPageTextParams;
        const texts: Record<string, string> = {};
        for (const page of pages) {
          if (page >= 1 && page <= this.docMeta.pageCount) {
            texts[String(page)] =
              MOCK_PAGE_TEXTS[String(page)] ??
              `Mock text excerpt for page ${page} of ${this.docMeta.title}.`;
          }
        }
        const result: PdfGetPageTextResult = { texts };
        return result as BridgeMethodResultMap[M];
      }
      case "pdf.jumpTo": {
        const jumpParams = params as PdfJumpToParams;
        const valid =
          jumpParams.page >= 1 && jumpParams.page <= this.docMeta.pageCount;
        if (valid) {
          this.docMeta = {
            ...this.docMeta,
            currentPage: jumpParams.page,
          };
          console.info(
            `[RubricMockBridge] pdf.jumpTo -> p.${jumpParams.page}`,
            jumpParams.rects ?? []
          );
          this.bus.emit("document.changed", { ...this.docMeta });
        }
        const result: PdfJumpToResult = { ok: valid };
        return result as BridgeMethodResultMap[M];
      }
      case "app.openExternalURL": {
        const { url } = params as AppOpenExternalURLParams;
        let ok = false;
        try {
          const parsed = new URL(url);
          ok = parsed.protocol === "http:" || parsed.protocol === "https:";
          if (ok && typeof window !== "undefined") {
            window.open(url, "_blank", "noopener,noreferrer");
          }
        } catch {
          ok = false;
        }
        const result: AppOpenExternalURLResult = { ok };
        return result as BridgeMethodResultMap[M];
      }
      case "a2a.fetch": {
        const fetchParams = params as A2AFetchParams;
        return this.handleMockA2AFetch(
          fetchParams
        ) as BridgeMethodResultMap[M];
      }
      case "a2a.streamStart": {
        const startParams = params as A2AStreamStartParams;
        return this.handleMockStreamStart(
          startParams
        ) as BridgeMethodResultMap[M];
      }
      case "a2a.streamCancel": {
        const cancelParams = params as A2AStreamCancelParams;
        return this.handleMockStreamCancel(
          cancelParams
        ) as BridgeMethodResultMap[M];
      }
    }
  }

  subscribe<E extends BridgeEventName>(
    event: E,
    listener: BridgeEventListener<E>
  ): () => void {
    return this.bus.subscribe(event, listener);
  }

  subscribeAll(listener: BridgeAnyEventListener): () => void {
    return this.bus.subscribeAll(listener);
  }

  dispatchIncomingEvent(rawEvent: unknown): void {
    this.bus.dispatch(rawEvent);
  }

  private handleMockA2AFetch(params: A2AFetchParams): A2AFetchResult {
    if (
      params.method === "GET" &&
      params.path.startsWith("/.well-known/agent-card.json")
    ) {
      const card = {
        name: "Rubric Local Agent (Mock)",
        description:
          "Browser standalone mock A2A v1.0 academic reading assistant. Launch inside Rubric.app for live native PDF and local agent execution.",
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
        defaultOutputModes: ["text/plain", "text/markdown"],
        skills: [
          {
            id: "paper-qa",
            name: "Paper Q&A",
            description:
              "Answer questions grounded in the open PDF with [p.N] citations.",
            tags: ["pdf", "qa", "citations"],
          },
          {
            id: "academic-translate",
            name: "Academic Translation",
            description:
              "Deep academic translation with domain terminology and structure breakdown.",
            tags: ["translation", "academic"],
          },
          {
            id: "explain-formula",
            name: "Formula Explainer",
            description:
              "Explain equations, notation, and derivations in KaTeX.",
            tags: ["math", "katex"],
          },
        ],
        signatures: [],
      };
      return {
        status: 200,
        headers: { "content-type": "application/json" },
        body: JSON.stringify(card),
      };
    }

    if (params.method === "POST" && params.body !== undefined) {
      const rpc = extractRpcMeta(params.body);
      if (rpc.method === "CancelTask") {
        const taskId =
          rpc.params && typeof rpc.params.id === "string"
            ? rpc.params.id
            : "mock-task";
        const streamId = this.taskToStream.get(taskId);
        let contextId = this.docMeta.a2aContextId ?? "mock-ctx-attention-2017";
        if (streamId) {
          const active = this.activeStreams.get(streamId);
          if (active) {
            contextId = active.contextId;
          }
          this.cancelActiveStream(streamId);
        }
        return {
          status: 200,
          headers: { "content-type": "application/json" },
          body: JSON.stringify({
            jsonrpc: "2.0",
            id: rpc.id,
            result: {
              id: taskId,
              contextId,
              status: {
                state: "TASK_STATE_CANCELED",
                timestamp: new Date().toISOString(),
              },
              artifacts: [],
              history: [],
            },
          }),
        };
      }

      return {
        status: 200,
        headers: { "content-type": "application/json" },
        body: JSON.stringify({
          jsonrpc: "2.0",
          id: rpc.id,
          error: {
            code: -32601,
            message: `Mock A2A method not implemented: ${rpc.method ?? "unknown"}`,
          },
        }),
      };
    }

    return {
      status: 404,
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ error: "Not found" }),
    };
  }

  private handleMockStreamStart(
    params: A2AStreamStartParams
  ): A2AStreamStartResult {
    const rpc = extractRpcMeta(params.body);
    const { contextId, promptText, quotePage, quoteMode } =
      extractPromptAndQuote(rpc.params);

    this.streamSeq += 1;
    const taskId = `mock-task-${this.streamSeq}`;
    const artifactId = `mock-artifact-${this.streamSeq}`;
    const streamState: ActiveMockStream = {
      streamId: params.streamId,
      taskId,
      contextId,
      requestId: rpc.id,
      timers: new Set(),
      cancelled: false,
    };

    this.activeStreams.set(params.streamId, streamState);
    this.taskToStream.set(taskId, params.streamId);

    const chunks = buildMockResponseMarkdown(promptText, quotePage, quoteMode);
    const delay = this.chunkDelayMs;

    const schedule = (ms: number, fn: () => void): void => {
      const timer = setTimeout(() => {
        streamState.timers.delete(timer);
        if (!streamState.cancelled) {
          fn();
        }
      }, ms);
      streamState.timers.add(timer);
    };

    schedule(delay, () => {
      this.bus.emit("a2a.streamEvent", {
        streamId: params.streamId,
        kind: "data",
        payload: JSON.stringify({
          jsonrpc: "2.0",
          id: streamState.requestId,
          result: {
            statusUpdate: {
              taskId,
              contextId,
              status: {
                state: "TASK_STATE_WORKING",
                timestamp: new Date().toISOString(),
              },
            },
          },
        }),
      });
    });

    chunks.forEach((chunk, index) => {
      const isFirst = index === 0;
      const isLast = index === chunks.length - 1;
      schedule(delay * (index + 2), () => {
        this.bus.emit("a2a.streamEvent", {
          streamId: params.streamId,
          kind: "data",
          payload: JSON.stringify({
            jsonrpc: "2.0",
            id: streamState.requestId,
            result: {
              artifactUpdate: {
                taskId,
                contextId,
                artifact: {
                  artifactId,
                  name: "response",
                  description: "Mock assistant response",
                  parts: [{ text: chunk, mediaType: "text/markdown" }],
                  extensions: [],
                },
                append: !isFirst,
                lastChunk: isLast,
              },
            },
          }),
        });
      });
    });

    schedule(delay * (chunks.length + 2), () => {
      this.bus.emit("a2a.streamEvent", {
        streamId: params.streamId,
        kind: "data",
        payload: JSON.stringify({
          jsonrpc: "2.0",
          id: streamState.requestId,
          result: {
            statusUpdate: {
              taskId,
              contextId,
              status: {
                state: "TASK_STATE_COMPLETED",
                timestamp: new Date().toISOString(),
              },
            },
          },
        }),
      });
      this.bus.emit("a2a.streamEvent", {
        streamId: params.streamId,
        kind: "done",
      });
      this.cleanupStream(params.streamId);
    });

    return { started: true };
  }

  private handleMockStreamCancel(
    params: A2AStreamCancelParams
  ): A2AStreamCancelResult {
    const cancelled = this.cancelActiveStream(params.streamId);
    return { cancelled };
  }

  private cancelActiveStream(streamId: string): boolean {
    const active = this.activeStreams.get(streamId);
    if (!active) {
      return false;
    }
    active.cancelled = true;
    for (const timer of active.timers) {
      clearTimeout(timer);
    }
    active.timers.clear();
    this.bus.emit("a2a.streamEvent", {
      streamId,
      kind: "done",
    });
    this.cleanupStream(streamId);
    return true;
  }

  private cleanupStream(streamId: string): void {
    const active = this.activeStreams.get(streamId);
    if (active) {
      this.taskToStream.delete(active.taskId);
      this.activeStreams.delete(streamId);
    }
  }
}

export function createMockRubricBridge(
  options?: MockRubricBridgeOptions
): MockRubricBridge {
  return new MockRubricBridge(options);
}

export function registerWindowBridgeReceiver(bridge: RubricBridge): void {
  if (typeof window === "undefined") {
    return;
  }
  const win = window as unknown as WebKitWindowShape;
  win.__rubricReceiveEvent = (rawEvent: unknown): void => {
    bridge.dispatchIncomingEvent(rawEvent);
  };
}

let cachedBridge: RubricBridge | null = null;

export function createRubricBridge(): RubricBridge {
  const nativeHandler = getNativeHandler();
  const bridge = nativeHandler
    ? new WebKitRubricBridge(nativeHandler)
    : new MockRubricBridge();
  registerWindowBridgeReceiver(bridge);
  return bridge;
}

export function getRubricBridge(): RubricBridge {
  if (!cachedBridge) {
    cachedBridge = createRubricBridge();
  }
  return cachedBridge;
}
