"use client";

import { useCallback, useEffect, useReducer, useRef, useState } from "react";
import type { AgentCard } from "@a2a-js/sdk";
import type {
  ContextAttachQuotePayload,
  DocumentMetadata,
} from "@rubric/bridge-schema";
import {
  type RubricA2AConnection,
  buildA2ASendMessageRequest,
  cancelA2ATask,
  createRubricA2AClient,
  extractStreamResponseDelta,
} from "@/lib/a2a/client";
import type { RubricBridge } from "@/lib/bridge/rubric-bridge";
import { createUniqueId } from "@/lib/id";
import {
  INITIAL_CHAT_SESSION_STATE,
  chatSessionReducer,
  resolveEffectivePrompt,
} from "./chat-reducer";
import type { ChatMessage, ConnectionState } from "./types";

export interface UseAgentChatOptions {
  bridge: RubricBridge | null;
  isBridgeInitialized: boolean;
  bootstrapError: string | null;
  activeAgentId: string;
  docMeta: DocumentMetadata | null;
  contextId: string | undefined;
  onContextIdChange: (nextContextId: string | undefined) => void;
}

export interface AgentChatController {
  messages: ChatMessage[];
  isStreaming: boolean;
  connectionState: ConnectionState;
  connectionError: string | null;
  agentCard: AgentCard | null;
  sendPrompt: (
    rawInput: string,
    attachedQuote: ContextAttachQuotePayload | null,
    onAccepted?: () => void
  ) => Promise<boolean>;
  stopGeneration: () => void;
  refreshAgent: () => void;
  clearConversation: () => void;
}

export function useAgentChat(options: UseAgentChatOptions): AgentChatController {
  const {
    bridge,
    isBridgeInitialized,
    bootstrapError,
    activeAgentId,
    docMeta,
    contextId,
    onContextIdChange,
  } = options;

  const [sessionState, dispatch] = useReducer(
    chatSessionReducer,
    INITIAL_CHAT_SESSION_STATE
  );
  const [connectionSnapshot, setConnectionSnapshot] = useState<{
    key: string;
    state: "ready" | "error";
    error: string | null;
    agentCard: AgentCard | null;
  } | null>(null);
  const [reconnectNonce, setReconnectNonce] = useState(0);

  const connectionRef = useRef<RubricA2AConnection | null>(null);
  const abortControllerRef = useRef<AbortController | null>(null);
  const activeTaskIdRef = useRef<string | null>(null);
  const activeAssistantMessageIdRef = useRef<string | null>(null);
  const isStreamingRef = useRef<boolean>(false);
  const prevDocIdRef = useRef<string | null>(docMeta?.docId ?? null);

  const targetConnectionKey = `${activeAgentId}:${reconnectNonce}`;

  const abortActiveTurn = useCallback((dispatchCanceled: boolean) => {
    const taskId = activeTaskIdRef.current;
    const connection = connectionRef.current;
    const assistantMsgId = activeAssistantMessageIdRef.current;

    if (taskId && connection) {
      void cancelA2ATask(connection.client, taskId).catch((error) => {
        console.warn("[useAgentChat] CancelTask error:", error);
      });
    }

    abortControllerRef.current?.abort();
    abortControllerRef.current = null;
    activeTaskIdRef.current = null;
    activeAssistantMessageIdRef.current = null;
    isStreamingRef.current = false;

    if (dispatchCanceled) {
      dispatch({
        type: "STREAM_CANCELED",
        assistantMessageId: assistantMsgId,
      });
    }
  }, []);

  useEffect(() => {
    if (!isBridgeInitialized || bootstrapError || !bridge) {
      return;
    }

    abortActiveTurn(true);
    connectionRef.current = null;

    let disposed = false;
    const activeKey = `${activeAgentId}:${reconnectNonce}`;
    void createRubricA2AClient({
      bridge,
      agentId: activeAgentId,
    })
      .then((connection) => {
        if (disposed) {
          return;
        }
        connectionRef.current = connection;
        setConnectionSnapshot({
          key: activeKey,
          state: "ready",
          error: null,
          agentCard: connection.agentCard,
        });
      })
      .catch((error: unknown) => {
        if (disposed) {
          return;
        }
        connectionRef.current = null;
        setConnectionSnapshot({
          key: activeKey,
          state: "error",
          error:
            error instanceof Error ? error.message : "Failed to initialize A2A",
          agentCard: null,
        });
      });

    return () => {
      disposed = true;
    };
  }, [
    abortActiveTurn,
    activeAgentId,
    bootstrapError,
    bridge,
    isBridgeInitialized,
    reconnectNonce,
  ]);

  // Abort any in-flight stream and reset chat history when switching to a different PDF.
  const currentDocId = docMeta?.docId ?? null;
  useEffect(() => {
    if (prevDocIdRef.current === currentDocId) {
      return;
    }
    const hadPreviousDoc = prevDocIdRef.current !== null;
    prevDocIdRef.current = currentDocId;
    if (hadPreviousDoc) {
      abortActiveTurn(false);
      dispatch({ type: "CONVERSATION_CLEARED" });
    }
  }, [abortActiveTurn, currentDocId]);

  useEffect(() => {
    return () => {
      abortControllerRef.current?.abort();
    };
  }, []);

  const stopGeneration = useCallback(() => {
    abortActiveTurn(true);
  }, [abortActiveTurn]);

  const sendPrompt = useCallback(
    async (
      rawInput: string,
      attachedQuote: ContextAttachQuotePayload | null,
      onAccepted?: () => void
    ): Promise<boolean> => {
      const connection = connectionRef.current;
      if (!connection || isStreamingRef.current) {
        return false;
      }

      const effectivePrompt = resolveEffectivePrompt(rawInput, attachedQuote);
      if (effectivePrompt.length === 0) {
        return false;
      }

      const controller = new AbortController();
      isStreamingRef.current = true;
      abortControllerRef.current = controller;

      const userMessageId = createUniqueId("chat");
      const assistantMessageId = createUniqueId("chat");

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

      activeTaskIdRef.current = null;
      activeAssistantMessageIdRef.current = assistantMessageId;

      onAccepted?.();
      dispatch({
        type: "TURN_STARTED",
        userMessage,
        assistantMessage: assistantPlaceholder,
      });

      const turnDocId = docMeta?.docId ?? null;

      try {
        const request = buildA2ASendMessageRequest({
          text: effectivePrompt,
          contextId,
          quote: attachedQuote,
          docMeta,
        });

        for await (const event of connection.client.sendMessageStream(request, {
          signal: controller.signal,
        })) {
          if (controller.signal.aborted || prevDocIdRef.current !== turnDocId) {
            break;
          }

          const delta = extractStreamResponseDelta(event);
          if (delta.taskId && abortControllerRef.current === controller) {
            activeTaskIdRef.current = delta.taskId;
          }
          if (delta.contextId && prevDocIdRef.current === turnDocId) {
            onContextIdChange(delta.contextId);
          }

          dispatch({
            type: "STREAM_DELTA_APPLIED",
            assistantMessageId,
            delta,
          });
        }

        if (!controller.signal.aborted && prevDocIdRef.current === turnDocId) {
          dispatch({
            type: "STREAM_FINISHED",
            assistantMessageId,
          });
        }
      } catch (error) {
        if (controller.signal.aborted) {
          if (prevDocIdRef.current === turnDocId) {
            dispatch({
              type: "STREAM_CANCELED",
              assistantMessageId,
            });
          }
        } else if (prevDocIdRef.current === turnDocId) {
          const message =
            error instanceof Error ? error.message : "Unexpected A2A error";
          dispatch({
            type: "STREAM_FAILED",
            assistantMessageId,
            errorMessage: message,
          });
        }
      } finally {
        if (abortControllerRef.current === controller) {
          abortControllerRef.current = null;
          activeTaskIdRef.current = null;
          activeAssistantMessageIdRef.current = null;
          isStreamingRef.current = false;
        }
      }

      return true;
    },
    [contextId, docMeta, onContextIdChange]
  );

  const refreshAgent = useCallback(() => {
    if (!bridge) {
      return;
    }
    setReconnectNonce((n) => n + 1);
  }, [bridge]);

  const clearConversation = useCallback(() => {
    if (isStreamingRef.current) {
      return;
    }
    dispatch({ type: "CONVERSATION_CLEARED" });
    onContextIdChange(createUniqueId("chat"));
  }, [onContextIdChange]);

  const matchedSnapshot =
    connectionSnapshot?.key === targetConnectionKey ? connectionSnapshot : null;
  const effectiveConnectionState: ConnectionState = bootstrapError
    ? "error"
    : matchedSnapshot?.state ?? "connecting";
  const effectiveConnectionError =
    bootstrapError ?? matchedSnapshot?.error ?? null;
  const agentCard = matchedSnapshot?.agentCard ?? null;

  return {
    messages: sessionState.messages,
    isStreaming: sessionState.isStreaming,
    connectionState: effectiveConnectionState,
    connectionError: effectiveConnectionError,
    agentCard,
    sendPrompt,
    stopGeneration,
    refreshAgent,
    clearConversation,
  };
}
