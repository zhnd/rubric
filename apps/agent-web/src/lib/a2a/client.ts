import {
  type AgentCard,
  type Part,
  Role,
  type SendMessageRequest,
  type StreamResponse,
  type Task,
  TaskState,
} from "@a2a-js/sdk";
import {
  type Client,
  ClientFactory,
  DefaultAgentCardResolver,
  JsonRpcTransportFactory,
} from "@a2a-js/sdk/client";
import {
  type ContextAttachQuotePayload,
  type DocumentMetadata,
  RUBRIC_A2A_VIRTUAL_BASE_URL,
  RUBRIC_LOCAL_AGENT_ID,
  createPdfContextDataPart,
} from "@rubric/bridge-schema";
import { type RubricBridge } from "../bridge/rubric-bridge.ts";
import { createBridgeFetch } from "./bridge-fetch.ts";

export interface CreateRubricA2AClientOptions {
  bridge: RubricBridge;
  agentId?: string;
  baseUrl?: string;
}

export interface RubricA2AConnection {
  client: Client;
  agentCard: AgentCard;
}

function generateMessageId(): string {
  if (
    typeof globalThis.crypto !== "undefined" &&
    typeof globalThis.crypto.randomUUID === "function"
  ) {
    return globalThis.crypto.randomUUID();
  }
  return `msg-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
}

export async function createRubricA2AClient(
  options: CreateRubricA2AClientOptions
): Promise<RubricA2AConnection> {
  const fetchImpl = createBridgeFetch({
    bridge: options.bridge,
    agentId: options.agentId ?? RUBRIC_LOCAL_AGENT_ID,
  });

  const factory = new ClientFactory({
    transports: [new JsonRpcTransportFactory({ fetchImpl })],
    cardResolver: new DefaultAgentCardResolver({ fetchImpl }),
  });

  const client = await factory.createFromUrl(
    options.baseUrl ?? RUBRIC_A2A_VIRTUAL_BASE_URL
  );
  const agentCard = await client.getAgentCard();

  return { client, agentCard };
}

export interface BuildSendMessageParams {
  text: string;
  contextId?: string;
  quote?: ContextAttachQuotePayload | null;
  docMeta?: DocumentMetadata | null;
}

export function buildA2ASendMessageRequest(
  params: BuildSendMessageParams
): SendMessageRequest {
  const parts: Part[] = [
    {
      content: { $case: "text", value: params.text },
      metadata: undefined,
      filename: "",
      mediaType: "text/plain",
    },
  ];

  if (params.quote) {
    const contextPart = createPdfContextDataPart({
      docId: params.docMeta?.docId ?? "active-document",
      title: params.docMeta?.title ?? "Untitled PDF",
      page: params.quote.page,
      rects: params.quote.rects,
      text: params.quote.text,
      mode: params.quote.mode,
    });
    parts.push({
      content: { $case: "data", value: contextPart.data },
      metadata: undefined,
      filename: "",
      mediaType: contextPart.mediaType,
    });
  }

  return {
    tenant: "",
    message: {
      messageId: generateMessageId(),
      contextId: params.contextId ?? params.docMeta?.a2aContextId ?? "",
      taskId: "",
      role: Role.ROLE_USER,
      parts,
      metadata: undefined,
      extensions: [],
      referenceTaskIds: [],
    },
    configuration: {
      acceptedOutputModes: ["text/markdown", "text/plain"],
      taskPushNotificationConfig: undefined,
      returnImmediately: false,
    },
    metadata: undefined,
  };
}

export interface ExtractedStreamEvent {
  taskId?: string;
  contextId?: string;
  state?: TaskState;
  textChunk?: string;
  append?: boolean;
  lastChunk?: boolean;
  statusText?: string;
}

function extractTextFromParts(parts: Part[]): string {
  let combined = "";
  for (const part of parts) {
    if (part.content?.$case === "text") {
      combined += part.content.value;
    }
  }
  return combined;
}

export function extractStreamResponseDelta(
  event: StreamResponse
): ExtractedStreamEvent {
  const payload = event.payload;
  if (!payload) {
    return {};
  }

  switch (payload.$case) {
    case "task": {
      const task = payload.value;
      let textChunk = "";
      for (const artifact of task.artifacts) {
        textChunk += extractTextFromParts(artifact.parts);
      }
      return {
        taskId: task.id || undefined,
        contextId: task.contextId || undefined,
        state: task.status?.state,
        textChunk: textChunk.length > 0 ? textChunk : undefined,
        append: false,
      };
    }
    case "message": {
      const msg = payload.value;
      const textChunk = extractTextFromParts(msg.parts);
      return {
        taskId: msg.taskId || undefined,
        contextId: msg.contextId || undefined,
        textChunk: textChunk.length > 0 ? textChunk : undefined,
        append: true,
      };
    }
    case "statusUpdate": {
      const update = payload.value;
      const statusMsg = update.status?.message
        ? extractTextFromParts(update.status.message.parts)
        : "";
      return {
        taskId: update.taskId || undefined,
        contextId: update.contextId || undefined,
        state: update.status?.state,
        statusText: statusMsg.length > 0 ? statusMsg : undefined,
      };
    }
    case "artifactUpdate": {
      const update = payload.value;
      const textChunk = update.artifact
        ? extractTextFromParts(update.artifact.parts)
        : "";
      return {
        taskId: update.taskId || undefined,
        contextId: update.contextId || undefined,
        textChunk: textChunk.length > 0 ? textChunk : undefined,
        append: update.append,
        lastChunk: update.lastChunk,
      };
    }
  }
}

export async function cancelA2ATask(
  client: Client,
  taskId: string
): Promise<Task> {
  return client.cancelTask({
    tenant: "",
    id: taskId,
    metadata: undefined,
  });
}

export function isTerminalTaskState(state: TaskState | undefined): boolean {
  return (
    state === TaskState.TASK_STATE_COMPLETED ||
    state === TaskState.TASK_STATE_FAILED ||
    state === TaskState.TASK_STATE_CANCELED ||
    state === TaskState.TASK_STATE_REJECTED
  );
}
