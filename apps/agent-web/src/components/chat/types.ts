import type { ContextAttachQuotePayload } from "@rubric/bridge-schema";

export type ChatMessageStatus =
  | "streaming"
  | "completed"
  | "canceled"
  | "error";

export interface ChatMessage {
  id: string;
  role: "user" | "assistant";
  content: string;
  createdAt: number;
  quote?: ContextAttachQuotePayload;
  status?: ChatMessageStatus;
  statusText?: string;
  errorMessage?: string;
  taskId?: string;
}

export type ConnectionState = "connecting" | "ready" | "error";
