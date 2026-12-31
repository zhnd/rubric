import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { TaskState } from "@a2a-js/sdk";
import {
  DEFAULT_QUOTE_PROMPTS,
  INITIAL_CHAT_SESSION_STATE,
  chatSessionReducer,
  mapTaskStateToMessageStatus,
  resolveEffectivePrompt,
} from "./chat-reducer.ts";
import type { ChatMessage } from "./types.ts";

function makeTurnMessages(): { user: ChatMessage; assistant: ChatMessage } {
  return {
    user: {
      id: "u-1",
      role: "user",
      content: "Explain attention",
      createdAt: 1000,
    },
    assistant: {
      id: "a-1",
      role: "assistant",
      content: "",
      createdAt: 1001,
      status: "streaming",
      statusText: "正在发送…",
    },
  };
}

describe("chatSessionReducer", () => {
  it("resolves effective prompt from input or attached quote defaults", () => {
    assert.equal(resolveEffectivePrompt("  hello  ", null), "hello");
    assert.equal(resolveEffectivePrompt("   ", null), "");
    assert.equal(
      resolveEffectivePrompt("", {
        text: "excerpt",
        page: 2,
        rects: [],
        mode: "deep_translate",
      }),
      DEFAULT_QUOTE_PROMPTS.deep_translate
    );
    assert.equal(
      resolveEffectivePrompt("   ", {
        text: "excerpt",
        page: 2,
        rects: [],
        mode: "ask",
      }),
      "请结合论文上下文分析这段引用内容。"
    );
  });

  it("maps terminal A2A task states to chat message statuses", () => {
    assert.equal(
      mapTaskStateToMessageStatus(TaskState.TASK_STATE_COMPLETED),
      "completed"
    );
    assert.equal(
      mapTaskStateToMessageStatus(TaskState.TASK_STATE_CANCELED),
      "canceled"
    );
    assert.equal(
      mapTaskStateToMessageStatus(TaskState.TASK_STATE_FAILED),
      "error"
    );
    assert.equal(
      mapTaskStateToMessageStatus(TaskState.TASK_STATE_REJECTED),
      "error"
    );
  });

  it("handles full streaming turn lifecycle: append, replace, statusText, and finish", () => {
    const { user, assistant } = makeTurnMessages();

    let state = chatSessionReducer(INITIAL_CHAT_SESSION_STATE, {
      type: "TURN_STARTED",
      userMessage: user,
      assistantMessage: assistant,
    });
    assert.equal(state.isStreaming, true);
    assert.equal(state.activeAssistantMessageId, "a-1");
    assert.equal(state.messages.length, 2);

    state = chatSessionReducer(state, {
      type: "STREAM_DELTA_APPLIED",
      assistantMessageId: "a-1",
      delta: {
        taskId: "task-1",
        statusText: "检索论文上下文…",
      },
    });
    assert.equal(state.messages[1]?.taskId, "task-1");
    assert.equal(state.messages[1]?.statusText, "检索论文上下文…");

    state = chatSessionReducer(state, {
      type: "STREAM_DELTA_APPLIED",
      assistantMessageId: "a-1",
      delta: { textChunk: "First ", append: false },
    });
    state = chatSessionReducer(state, {
      type: "STREAM_DELTA_APPLIED",
      assistantMessageId: "a-1",
      delta: { textChunk: "Second [p.4]", append: true },
    });
    assert.equal(state.messages[1]?.content, "First Second [p.4]");

    state = chatSessionReducer(state, {
      type: "STREAM_DELTA_APPLIED",
      assistantMessageId: "a-1",
      delta: { state: TaskState.TASK_STATE_COMPLETED },
    });
    assert.equal(state.messages[1]?.status, "completed");
    assert.equal(state.messages[1]?.statusText, undefined);

    state = chatSessionReducer(state, {
      type: "STREAM_FINISHED",
      assistantMessageId: "a-1",
    });
    assert.equal(state.isStreaming, false);
    assert.equal(state.activeAssistantMessageId, null);
  });

  it("marks streaming message as canceled and prevents clearing while streaming", () => {
    const { user, assistant } = makeTurnMessages();
    let state = chatSessionReducer(INITIAL_CHAT_SESSION_STATE, {
      type: "TURN_STARTED",
      userMessage: user,
      assistantMessage: assistant,
    });

    // Clearing during active stream must be a no-op
    const ignoredClear = chatSessionReducer(state, {
      type: "CONVERSATION_CLEARED",
    });
    assert.equal(ignoredClear, state);

    state = chatSessionReducer(state, {
      type: "STREAM_CANCELED",
      assistantMessageId: "a-1",
    });
    assert.equal(state.isStreaming, false);
    assert.equal(state.messages[1]?.status, "canceled");
    assert.equal(state.messages[1]?.statusText, undefined);

    // Clearing after stream ends resets conversation
    const cleared = chatSessionReducer(state, {
      type: "CONVERSATION_CLEARED",
    });
    assert.deepEqual(cleared, INITIAL_CHAT_SESSION_STATE);
  });

  it("marks message as error with errorMessage on STREAM_FAILED", () => {
    const { user, assistant } = makeTurnMessages();
    let state = chatSessionReducer(INITIAL_CHAT_SESSION_STATE, {
      type: "TURN_STARTED",
      userMessage: user,
      assistantMessage: assistant,
    });

    state = chatSessionReducer(state, {
      type: "STREAM_FAILED",
      assistantMessageId: "a-1",
      errorMessage: "Bridge disconnected",
    });
    assert.equal(state.isStreaming, false);
    assert.equal(state.messages[1]?.status, "error");
    assert.equal(state.messages[1]?.errorMessage, "Bridge disconnected");

    // A trailing STREAM_FINISHED must NOT overwrite an already-errored assistant message
    const afterFinish = chatSessionReducer(state, {
      type: "STREAM_FINISHED",
      assistantMessageId: "a-1",
    });
    assert.equal(afterFinish.messages[1]?.status, "error");
  });

  it("handles STREAM_CANCELED with null assistantMessageId and terminal FAILED task state delta", () => {
    const { user, assistant } = makeTurnMessages();
    let state = chatSessionReducer(INITIAL_CHAT_SESSION_STATE, {
      type: "TURN_STARTED",
      userMessage: user,
      assistantMessage: assistant,
    });

    state = chatSessionReducer(state, {
      type: "STREAM_DELTA_APPLIED",
      assistantMessageId: "a-1",
      delta: {
        state: TaskState.TASK_STATE_FAILED,
        statusText: "Upstream failed",
      },
    });
    assert.equal(state.messages[1]?.status, "error");

    const canceledState = chatSessionReducer(
      { ...state, isStreaming: true, activeAssistantMessageId: "a-1" },
      { type: "STREAM_CANCELED", assistantMessageId: null }
    );
    assert.equal(canceledState.isStreaming, false);
    assert.equal(canceledState.activeAssistantMessageId, null);
  });
});
