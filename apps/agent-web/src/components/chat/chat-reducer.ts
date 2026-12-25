import { TaskState } from "@a2a-js/sdk";
import type {
  ContextAttachQuotePayload,
  QuoteMode,
} from "@rubric/bridge-schema";
import {
  type ExtractedStreamEvent,
  isTerminalTaskState,
} from "../../lib/a2a/client.ts";
import type { ChatMessage, ChatMessageStatus } from "./types.ts";

export const DEFAULT_QUOTE_PROMPTS: Record<QuoteMode, string> = {
  ask: "",
  deep_translate:
    "请对引用段落进行准确、流畅的学术中文精译，并补充关键术语说明。",
  explain:
    "请结合论文上下文详细解释引用段落的核心含义、方法或公式。",
};

const FALLBACK_QUOTE_PROMPT = "请结合论文上下文分析这段引用内容。";

export function resolveEffectivePrompt(
  rawInput: string,
  attachedQuote: ContextAttachQuotePayload | null
): string {
  const trimmed = rawInput.trim();
  if (trimmed.length > 0) {
    return trimmed;
  }
  if (!attachedQuote) {
    return "";
  }
  const suggested = DEFAULT_QUOTE_PROMPTS[attachedQuote.mode];
  return suggested.length > 0 ? suggested : FALLBACK_QUOTE_PROMPT;
}

export function mapTaskStateToMessageStatus(
  state: TaskState | undefined
): ChatMessageStatus {
  if (state === TaskState.TASK_STATE_CANCELED) {
    return "canceled";
  }
  if (
    state === TaskState.TASK_STATE_FAILED ||
    state === TaskState.TASK_STATE_REJECTED
  ) {
    return "error";
  }
  return "completed";
}

export interface ChatSessionState {
  messages: ChatMessage[];
  isStreaming: boolean;
  activeAssistantMessageId: string | null;
}

export const INITIAL_CHAT_SESSION_STATE: ChatSessionState = {
  messages: [],
  isStreaming: false,
  activeAssistantMessageId: null,
};

export type ChatSessionAction =
  | {
      type: "TURN_STARTED";
      userMessage: ChatMessage;
      assistantMessage: ChatMessage;
    }
  | {
      type: "STREAM_DELTA_APPLIED";
      assistantMessageId: string;
      delta: ExtractedStreamEvent;
    }
  | {
      type: "STREAM_FINISHED";
      assistantMessageId: string;
    }
  | {
      type: "STREAM_CANCELED";
      assistantMessageId: string | null;
    }
  | {
      type: "STREAM_FAILED";
      assistantMessageId: string;
      errorMessage: string;
    }
  | {
      type: "CONVERSATION_CLEARED";
    };

export function chatSessionReducer(
  state: ChatSessionState,
  action: ChatSessionAction
): ChatSessionState {
  switch (action.type) {
    case "TURN_STARTED":
      return {
        messages: [
          ...state.messages,
          action.userMessage,
          action.assistantMessage,
        ],
        isStreaming: true,
        activeAssistantMessageId: action.assistantMessage.id,
      };

    case "STREAM_DELTA_APPLIED": {
      const { assistantMessageId, delta } = action;
      const terminal = isTerminalTaskState(delta.state);
      const nextStatus = terminal
        ? mapTaskStateToMessageStatus(delta.state)
        : undefined;

      const messages = state.messages.map((msg) => {
        if (msg.id !== assistantMessageId) {
          return msg;
        }
        const nextContent =
          delta.textChunk !== undefined
            ? (delta.append ?? true)
              ? msg.content + delta.textChunk
              : delta.textChunk
            : msg.content;
        const nextStatusText = terminal
          ? undefined
          : delta.statusText !== undefined
            ? delta.statusText
            : msg.statusText;

        return {
          ...msg,
          taskId: delta.taskId ?? msg.taskId,
          content: nextContent,
          status: nextStatus ?? msg.status,
          statusText: nextStatusText,
        };
      });

      return {
        ...state,
        messages,
      };
    }

    case "STREAM_FINISHED": {
      const messages = state.messages.map((msg) =>
        msg.id === action.assistantMessageId && msg.status === "streaming"
          ? { ...msg, status: "completed" as const, statusText: undefined }
          : msg
      );
      return {
        messages,
        isStreaming: false,
        activeAssistantMessageId:
          state.activeAssistantMessageId === action.assistantMessageId
            ? null
            : state.activeAssistantMessageId,
      };
    }

    case "STREAM_CANCELED": {
      const targetId =
        action.assistantMessageId ?? state.activeAssistantMessageId;
      const messages = targetId
        ? state.messages.map((msg) =>
            msg.id === targetId && msg.status === "streaming"
              ? { ...msg, status: "canceled" as const, statusText: undefined }
              : msg
          )
        : state.messages;
      return {
        messages,
        isStreaming: false,
        activeAssistantMessageId: null,
      };
    }

    case "STREAM_FAILED": {
      const messages = state.messages.map((msg) =>
        msg.id === action.assistantMessageId
          ? {
              ...msg,
              status: "error" as const,
              statusText: undefined,
              errorMessage: action.errorMessage,
            }
          : msg
      );
      return {
        messages,
        isStreaming: false,
        activeAssistantMessageId:
          state.activeAssistantMessageId === action.assistantMessageId
            ? null
            : state.activeAssistantMessageId,
      };
    }

    case "CONVERSATION_CLEARED":
      if (state.isStreaming) {
        return state;
      }
      return INITIAL_CHAT_SESSION_STATE;
  }
}
