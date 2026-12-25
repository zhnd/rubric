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
    attachedQuote: ContextAttachQuotePayload | null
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
  const [connectionState, setConnectionState] =
    useState<ConnectionState>("connecting");
  const [connectionError, setConnectionError] = useState<string | null>(null);
  const [agentCard, setAgentCard] = useState<AgentCard | null>(null);
  const [reconnectNonce, setReconnectNonce] = useState(0);

  const connectionRef = useRef<RubricA2AConnection | null>(null);
  const abortControllerRef = useRef<AbortController | null>(null);
  const activeTaskIdRef = useRef<string | null>(null);
  const activeAssistantMessageIdRef = useRef<string | null>(null);

  useEffect(() => {
    if (!isBridgeInitialized || bootstrapError || !bridge) {
      return;
    }

    let disposed = false;
    void createRubricA2AClient({
      bridge,
      agentId: activeAgentId,
    })
      .then((connection) => {
        if (disposed) {
          return;
        }
        connectionRef.current = connection;
        setAgentCard(connection.agentCard);
        setConnectionError(null);
        setConnectionState("ready");
      })
      .catch((error: unknown) => {
        if (disposed) {
          return;
        }
        connectionRef.current = null;
        setConnectionState("error");
        setConnectionError(
          error instanceof Error ? error.message : "Failed to initialize A2A"
        );
      });

    return () => {
      disposed = true;
    };
  }, [
    activeAgentId,
    bootstrapError,
    bridge,
    isBridgeInitialized,
    reconnectNonce,
  ]);

  useEffect(() => {
    return () => {
      abortControllerRef.current?.abort();
    };
  }, []);

  const stopGeneration = useCallback(() => {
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

    dispatch({
      type: "STREAM_CANCELED",
      assistantMessageId: assistantMsgId,
    });
  }, []);

  const sendPrompt = useCallback(
    async (
      rawInput: string,
      attachedQuote: ContextAttachQuotePayload | null
    ): Promise<boolean> => {
      const connection = connectionRef.current;
      if (!connection || sessionState.isStreaming) {
        return false;
      }

      const effectivePrompt = resolveEffectivePrompt(rawInput, attachedQuote);
      if (effectivePrompt.length === 0) {
        return false;
      }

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

      dispatch({
        type: "TURN_STARTED",
        userMessage,
        assistantMessage: assistantPlaceholder,
      });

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
            onContextIdChange(delta.contextId);
          }

          dispatch({
            type: "STREAM_DELTA_APPLIED",
            assistantMessageId,
            delta,
          });
        }

        if (!controller.signal.aborted) {
          dispatch({
            type: "STREAM_FINISHED",
            assistantMessageId,
          });
        }
      } catch (error) {
        if (controller.signal.aborted) {
          dispatch({
            type: "STREAM_CANCELED",
            assistantMessageId,
          });
        } else {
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
        }
        activeTaskIdRef.current = null;
        activeAssistantMessageIdRef.current = null;
      }

      return true;
    },
    [contextId, docMeta, onContextIdChange, sessionState.isStreaming]
  );

  const refreshAgent = useCallback(() => {
    if (!bridge) {
      return;
    }
    setConnectionState("connecting");
    setConnectionError(null);
    setReconnectNonce((n) => n + 1);
  }, [bridge]);

  const clearConversation = useCallback(() => {
    if (sessionState.isStreaming) {
      return;
    }
    dispatch({ type: "CONVERSATION_CLEARED" });
    onContextIdChange(createUniqueId("chat"));
  }, [onContextIdChange, sessionState.isStreaming]);

  const effectiveConnectionState: ConnectionState = bootstrapError
    ? "error"
    : connectionState;
  const effectiveConnectionError = bootstrapError ?? connectionError;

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
