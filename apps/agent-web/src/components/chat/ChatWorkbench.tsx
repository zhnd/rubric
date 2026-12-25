"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { type AgentCard, TaskState } from "@a2a-js/sdk";
import {
  type ContextAttachQuotePayload,
  type DocumentMetadata,
  type QuoteMode,
  RUBRIC_LOCAL_AGENT_ID,
} from "@rubric/bridge-schema";
import {
  type RubricA2AConnection,
  buildA2ASendMessageRequest,
  cancelA2ATask,
  createRubricA2AClient,
  extractStreamResponseDelta,
  isTerminalTaskState,
} from "@/lib/a2a/client";
import { type RubricBridge, getRubricBridge } from "@/lib/bridge/rubric-bridge";
import { AgentHeader } from "./AgentHeader";
import { MessageList } from "./MessageList";
import { PromptComposer } from "./PromptComposer";
import { applyThemeToDocument } from "./theme-sync";
import type { ChatMessage, ConnectionState } from "./types";

function createLocalMessageId(): string {
  if (
    typeof globalThis.crypto !== "undefined" &&
    typeof globalThis.crypto.randomUUID === "function"
  ) {
    return globalThis.crypto.randomUUID();
  }
  return `chat-${Date.now()}-${Math.random().toString(36).slice(2, 9)}`;
}

const DEFAULT_QUOTE_PROMPTS: Record<QuoteMode, string> = {
  ask: "",
  deep_translate:
    "请对引用段落进行准确、流畅的学术中文精译，并补充关键术语说明。",
  explain:
    "请结合论文上下文详细解释引用段落的核心含义、方法或公式。",
};

export function ChatWorkbench() {
  const bridgeRef = useRef<RubricBridge | null>(null);
  const connectionRef = useRef<RubricA2AConnection | null>(null);
  const abortControllerRef = useRef<AbortController | null>(null);
  const activeTaskIdRef = useRef<string | null>(null);
  const activeAssistantMessageIdRef = useRef<string | null>(null);
  const textareaRef = useRef<HTMLTextAreaElement | null>(null);

  const [isNativeBridge, setIsNativeBridge] = useState(true);
  const [connectionState, setConnectionState] =
    useState<ConnectionState>("connecting");
  const [connectionError, setConnectionError] = useState<string | null>(null);
  const [agentCard, setAgentCard] = useState<AgentCard | null>(null);
  const [docMeta, setDocMeta] = useState<DocumentMetadata | null>(null);
  const [activeAgentId, setActiveAgentId] = useState<string>(
    RUBRIC_LOCAL_AGENT_ID
  );
  const [contextId, setContextId] = useState<string | undefined>(undefined);

  const [messages, setMessages] = useState<ChatMessage[]>([]);
  const [inputValue, setInputValue] = useState("");
  const [pendingQuote, setPendingQuote] =
    useState<ContextAttachQuotePayload | null>(null);
  const [isStreaming, setIsStreaming] = useState(false);

  const connectAgent = useCallback(
    async (bridge: RubricBridge, agentId: string) => {
      setConnectionState("connecting");
      setConnectionError(null);
      try {
        const connection = await createRubricA2AClient({ bridge, agentId });
        connectionRef.current = connection;
        setAgentCard(connection.agentCard);
        setConnectionState("ready");
      } catch (error) {
        connectionRef.current = null;
        setConnectionState("error");
        setConnectionError(
          error instanceof Error ? error.message : "Failed to initialize A2A"
        );
      }
    },
    []
  );

  useEffect(() => {
    const bridge = getRubricBridge();
    bridgeRef.current = bridge;

    let disposed = false;

    const unsubscribeTheme = bridge.subscribe("theme.changed", (theme) => {
      applyThemeToDocument(theme);
    });

    const unsubscribeDocument = bridge.subscribe(
      "document.changed",
      (nextDoc) => {
        setDocMeta(nextDoc);
        if (nextDoc?.a2aContextId) {
          setContextId(nextDoc.a2aContextId);
        }
      }
    );

    const unsubscribeQuote = bridge.subscribe(
      "context.attachQuote",
      (quote) => {
        setPendingQuote(quote);
        const suggestedDraft = DEFAULT_QUOTE_PROMPTS[quote.mode];
        if (suggestedDraft.length > 0) {
          setInputValue((prev) =>
            prev.trim().length === 0 ? suggestedDraft : prev
          );
        }
        textareaRef.current?.focus();
      }
    );

    void (async () => {
      try {
        const initial = await bridge.invoke("app.getInitialState", {});
        if (disposed) {
          return;
        }
        setIsNativeBridge(bridge.isNative);
        applyThemeToDocument({
          colorScheme: initial.colorScheme,
          accentHex: initial.accentHex,
        });
        setActiveAgentId(initial.activeAgentId);
        setDocMeta(initial.docMeta);
        if (initial.docMeta?.a2aContextId) {
          setContextId(initial.docMeta.a2aContextId);
        }
        const connection = await createRubricA2AClient({
          bridge,
          agentId: initial.activeAgentId,
        });
        if (disposed) {
          return;
        }
        connectionRef.current = connection;
        setAgentCard(connection.agentCard);
        setConnectionState("ready");
      } catch (error) {
        if (!disposed) {
          connectionRef.current = null;
          setConnectionState("error");
          setConnectionError(
            error instanceof Error ? error.message : "Bridge initialization failed"
          );
        }
      }
    })();

    return () => {
      disposed = true;
      unsubscribeTheme();
      unsubscribeDocument();
      unsubscribeQuote();
      abortControllerRef.current?.abort();
    };
  }, [connectAgent]);

  const handleJumpToPage = useCallback((page: number) => {
    const bridge = bridgeRef.current;
    if (!bridge) {
      return;
    }
    void bridge.invoke("pdf.jumpTo", { page, flash: true }).catch((error) => {
      console.error("[ChatWorkbench] pdf.jumpTo failed:", error);
    });
  }, []);

  const handleJumpToQuote = useCallback((quote: ContextAttachQuotePayload) => {
    const bridge = bridgeRef.current;
    if (!bridge) {
      return;
    }
    void bridge
      .invoke("pdf.jumpTo", {
        page: quote.page,
        rects: quote.rects,
        flash: true,
      })
      .catch((error) => {
        console.error("[ChatWorkbench] pdf.jumpTo quote failed:", error);
      });
  }, []);

  const handleOpenExternalURL = useCallback((url: string) => {
    const bridge = bridgeRef.current;
    if (!bridge) {
      return;
    }
    void bridge.invoke("app.openExternalURL", { url }).catch((error) => {
      console.error("[ChatWorkbench] openExternalURL failed:", error);
    });
  }, []);

  const handleStopGeneration = useCallback(() => {
    const taskId = activeTaskIdRef.current;
    const connection = connectionRef.current;
    const assistantMsgId = activeAssistantMessageIdRef.current;

    if (taskId && connection) {
      void cancelA2ATask(connection.client, taskId).catch((error) => {
        console.warn("[ChatWorkbench] CancelTask error:", error);
      });
    }

    abortControllerRef.current?.abort();
    abortControllerRef.current = null;
    activeTaskIdRef.current = null;
    setIsStreaming(false);

    if (assistantMsgId) {
      setMessages((prev) =>
        prev.map((msg) =>
          msg.id === assistantMsgId && msg.status === "streaming"
            ? { ...msg, status: "canceled", statusText: undefined }
            : msg
        )
      );
    }
  }, []);

  const handleSendPrompt = useCallback(
    async (explicitPrompt?: string) => {
      const connection = connectionRef.current;
      if (!connection || isStreaming) {
        return;
      }

      const rawText = (explicitPrompt ?? inputValue).trim();
      const attachedQuote = pendingQuote;
      const effectivePrompt =
        rawText.length > 0
          ? rawText
          : attachedQuote
            ? DEFAULT_QUOTE_PROMPTS[attachedQuote.mode] ||
              "请结合论文上下文分析这段引用内容。"
            : "";

      if (effectivePrompt.length === 0) {
        return;
      }

      const userMessageId = createLocalMessageId();
      const assistantMessageId = createLocalMessageId();

      const userMessage: ChatMessage = {
        id: userMessageId,
        role: "user",
        content: effectivePrompt,
        createdAt: Date.now(),
        quote: attachedQuote ?? undefined,
      };

      const assistantPlaceholder: ChatMessage = {
        id: assistantMessageId,
        role: "assistant",
        content: "",
        createdAt: Date.now(),
        status: "streaming",
        statusText: "正在发送…",
      };

      if (explicitPrompt === undefined) {
        setInputValue("");
      }
      setPendingQuote(null);
      setMessages((prev) => [...prev, userMessage, assistantPlaceholder]);
      setIsStreaming(true);
      activeTaskIdRef.current = null;
      activeAssistantMessageIdRef.current = assistantMessageId;

      const controller = new AbortController();
      abortControllerRef.current = controller;

      try {
        const request = buildA2ASendMessageRequest({
          text: effectivePrompt,
          contextId,
          quote: attachedQuote,
          docMeta,
        });

        let sawTerminalState = false;

        for await (const event of connection.client.sendMessageStream(request, {
          signal: controller.signal,
        })) {
          if (controller.signal.aborted) {
            break;
          }

          const delta = extractStreamResponseDelta(event);

          if (delta.taskId) {
            activeTaskIdRef.current = delta.taskId;
          }
          if (delta.contextId) {
            setContextId(delta.contextId);
          }

          if (delta.textChunk !== undefined) {
            const chunk = delta.textChunk;
            const shouldAppend = delta.append ?? true;
            setMessages((prev) =>
              prev.map((msg) =>
                msg.id === assistantMessageId
                  ? {
                      ...msg,
                      taskId: delta.taskId ?? msg.taskId,
                      content: shouldAppend ? msg.content + chunk : chunk,
                    }
                  : msg
              )
            );
          }

          if (delta.statusText !== undefined) {
            const nextStatusText = delta.statusText;
            setMessages((prev) =>
              prev.map((msg) =>
                msg.id === assistantMessageId
                  ? { ...msg, statusText: nextStatusText }
                  : msg
              )
            );
          }

          if (isTerminalTaskState(delta.state)) {
            sawTerminalState = true;
            const finalStatus =
              delta.state === TaskState.TASK_STATE_CANCELED
                ? "canceled"
                : delta.state === TaskState.TASK_STATE_FAILED ||
                    delta.state === TaskState.TASK_STATE_REJECTED
                  ? "error"
                  : "completed";
            setMessages((prev) =>
              prev.map((msg) =>
                msg.id === assistantMessageId
                  ? {
                      ...msg,
                      taskId: delta.taskId ?? msg.taskId,
                      status: finalStatus,
                      statusText: undefined,
                    }
                  : msg
              )
            );
          }
        }

        if (!sawTerminalState && !controller.signal.aborted) {
          setMessages((prev) =>
            prev.map((msg) =>
              msg.id === assistantMessageId && msg.status === "streaming"
                ? { ...msg, status: "completed", statusText: undefined }
                : msg
            )
          );
        }
      } catch (error) {
        if (controller.signal.aborted) {
          setMessages((prev) =>
            prev.map((msg) =>
              msg.id === assistantMessageId && msg.status === "streaming"
                ? { ...msg, status: "canceled", statusText: undefined }
                : msg
            )
          );
        } else {
          const message =
            error instanceof Error ? error.message : "Unexpected A2A error";
          setMessages((prev) =>
            prev.map((msg) =>
              msg.id === assistantMessageId
                ? {
                    ...msg,
                    status: "error",
                    statusText: undefined,
                    errorMessage: message,
                  }
                : msg
            )
          );
        }
      } finally {
        if (abortControllerRef.current === controller) {
          abortControllerRef.current = null;
        }
        activeTaskIdRef.current = null;
        activeAssistantMessageIdRef.current = null;
        setIsStreaming(false);
      }
    },
    [contextId, docMeta, inputValue, isStreaming, pendingQuote]
  );

  const handleRefreshAgent = useCallback(() => {
    const bridge = bridgeRef.current;
    if (!bridge) {
      return;
    }
    void connectAgent(bridge, activeAgentId);
  }, [activeAgentId, connectAgent]);

  const handleClearConversation = useCallback(() => {
    if (isStreaming) {
      return;
    }
    setMessages([]);
    setContextId(createLocalMessageId());
  }, [isStreaming]);

  return (
    <main className="flex h-screen w-full flex-col overflow-hidden bg-transparent text-foreground">
      <AgentHeader
        agentCard={agentCard}
        connectionState={connectionState}
        connectionError={connectionError}
        docMeta={docMeta}
        isNativeBridge={isNativeBridge}
        isStreaming={isStreaming}
        hasMessages={messages.length > 0}
        onJumpToPage={handleJumpToPage}
        onClearConversation={handleClearConversation}
        onRefreshAgent={handleRefreshAgent}
      />

      <MessageList
        messages={messages}
        docMeta={docMeta}
        onJumpToPage={handleJumpToPage}
        onJumpToQuote={handleJumpToQuote}
        onOpenExternalURL={handleOpenExternalURL}
        onPickSuggestion={(prompt) => {
          void handleSendPrompt(prompt);
        }}
      />

      <PromptComposer
        value={inputValue}
        onChange={setInputValue}
        onSend={() => {
          void handleSendPrompt();
        }}
        onStop={handleStopGeneration}
        isStreaming={isStreaming}
        disabled={connectionState !== "ready"}
        docMeta={docMeta}
        pendingQuote={pendingQuote}
        onDismissQuote={() => setPendingQuote(null)}
        onJumpToQuote={handleJumpToQuote}
        textareaRef={textareaRef}
      />
    </main>
  );
}
