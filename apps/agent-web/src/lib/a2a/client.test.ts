import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { Role, type StreamResponse, TaskState } from "@a2a-js/sdk";
import {
  buildA2ASendMessageRequest,
  extractStreamResponseDelta,
  isTerminalTaskState,
} from "./client.ts";

describe("A2A client protocol helpers", () => {
  it("builds text-only SendMessageRequest and falls back to docMeta.a2aContextId", () => {
    const req = buildA2ASendMessageRequest({
      text: "Summarize section 3",
      docMeta: {
        docId: "doc-1",
        title: "Transformer Paper",
        pageCount: 15,
        currentPage: 3,
        a2aContextId: "ctx-from-doc",
      },
    });

    assert.equal(req.message?.role, Role.ROLE_USER);
    assert.equal(req.message?.contextId, "ctx-from-doc");
    assert.equal(req.message?.parts.length, 1);
    assert.deepEqual(req.message?.parts[0]?.content, {
      $case: "text",
      value: "Summarize section 3",
    });
  });

  it("prefers explicit contextId over docMeta and attaches pdf_context DataPart with fallback metadata", () => {
    const req = buildA2ASendMessageRequest({
      text: "Translate this",
      contextId: "explicit-ctx",
      quote: {
        text: "Scaled Dot-Product Attention",
        page: 4,
        rects: [[10, 20, 100, 14]],
        mode: "deep_translate",
      },
      docMeta: null,
    });

    assert.equal(req.message?.contextId, "explicit-ctx");
    assert.equal(req.message?.parts.length, 2);
    const dataPart = req.message?.parts[1];
    assert.equal(dataPart?.mediaType, "application/json");
    assert.deepEqual(dataPart?.content, {
      $case: "data",
      value: {
        type: "pdf_context",
        docId: "active-document",
        title: "Untitled PDF",
        page: 4,
        rects: [[10, 20, 100, 14]],
        text: "Scaled Dot-Product Attention",
        mode: "deep_translate",
      },
    });
  });

  it("extracts deltas from all four StreamResponse payload variants", () => {
    const taskEvent: StreamResponse = {
      payload: {
        $case: "task",
        value: {
          id: "t-1",
          contextId: "c-1",
          status: {
            state: TaskState.TASK_STATE_COMPLETED,
            message: undefined,
            timestamp: undefined,
          },
          artifacts: [
            {
              artifactId: "art-1",
              name: "response",
              description: "",
              parts: [
                {
                  content: { $case: "text", value: "Final answer" },
                  filename: "",
                  mediaType: "text/markdown",
                  metadata: undefined,
                },
              ],
              extensions: [],
              metadata: undefined,
            },
          ],
          history: [],
          metadata: undefined,
        },
      },
    };
    assert.deepEqual(extractStreamResponseDelta(taskEvent), {
      taskId: "t-1",
      contextId: "c-1",
      state: TaskState.TASK_STATE_COMPLETED,
      textChunk: "Final answer",
      append: false,
    });

    const messageEvent: StreamResponse = {
      payload: {
        $case: "message",
        value: {
          messageId: "m-1",
          contextId: "c-2",
          taskId: "t-2",
          role: Role.ROLE_AGENT,
          parts: [
            {
              content: { $case: "text", value: "Part A" },
              filename: "",
              mediaType: "text/plain",
              metadata: undefined,
            },
            {
              content: { $case: "text", value: " Part B" },
              filename: "",
              mediaType: "text/plain",
              metadata: undefined,
            },
          ],
          extensions: [],
          referenceTaskIds: [],
          metadata: undefined,
        },
      },
    };
    assert.deepEqual(extractStreamResponseDelta(messageEvent), {
      taskId: "t-2",
      contextId: "c-2",
      textChunk: "Part A Part B",
      append: true,
    });

    const statusEvent: StreamResponse = {
      payload: {
        $case: "statusUpdate",
        value: {
          taskId: "t-3",
          contextId: "c-3",
          status: {
            state: TaskState.TASK_STATE_WORKING,
            timestamp: undefined,
            message: {
              messageId: "sm-1",
              contextId: "c-3",
              taskId: "t-3",
              role: Role.ROLE_AGENT,
              parts: [
                {
                  content: { $case: "text", value: "Reading page 4…" },
                  filename: "",
                  mediaType: "text/plain",
                  metadata: undefined,
                },
              ],
              extensions: [],
              referenceTaskIds: [],
              metadata: undefined,
            },
          },
          metadata: undefined,
        },
      },
    };
    assert.deepEqual(extractStreamResponseDelta(statusEvent), {
      taskId: "t-3",
      contextId: "c-3",
      state: TaskState.TASK_STATE_WORKING,
      statusText: "Reading page 4…",
    });

    const artifactEvent: StreamResponse = {
      payload: {
        $case: "artifactUpdate",
        value: {
          taskId: "t-4",
          contextId: "c-4",
          append: true,
          lastChunk: true,
          artifact: {
            artifactId: "art-4",
            name: "response",
            description: "",
            parts: [
              {
                content: { $case: "text", value: "delta chunk" },
                filename: "",
                mediaType: "text/markdown",
                metadata: undefined,
              },
            ],
            extensions: [],
            metadata: undefined,
          },
          metadata: undefined,
        },
      },
    };
    assert.deepEqual(extractStreamResponseDelta(artifactEvent), {
      taskId: "t-4",
      contextId: "c-4",
      textChunk: "delta chunk",
      append: true,
      lastChunk: true,
    });

    assert.deepEqual(extractStreamResponseDelta({ payload: undefined }), {});
  });

  it("classifies terminal and non-terminal A2A TaskState values accurately", () => {
    assert.equal(isTerminalTaskState(TaskState.TASK_STATE_COMPLETED), true);
    assert.equal(isTerminalTaskState(TaskState.TASK_STATE_FAILED), true);
    assert.equal(isTerminalTaskState(TaskState.TASK_STATE_CANCELED), true);
    assert.equal(isTerminalTaskState(TaskState.TASK_STATE_REJECTED), true);

    assert.equal(isTerminalTaskState(TaskState.TASK_STATE_SUBMITTED), false);
    assert.equal(isTerminalTaskState(TaskState.TASK_STATE_WORKING), false);
    assert.equal(isTerminalTaskState(undefined), false);
  });
});
