import {
  type PdfRectTuple,
  type QuoteMode,
  isNonEmptyString,
  isPdfRectTupleArray,
  isPlainObject,
  isPositiveInt,
  isQuoteMode,
} from "./bridge.js";

export const RUBRIC_LOCAL_AGENT_ID = "local-agy" as const;

export const RUBRIC_A2A_VIRTUAL_BASE_URL = "https://rubric-a2a.local" as const;

export const RUBRIC_BRIDGE_HANDLER_NAME = "rubricBridge" as const;

export const RUBRIC_URL_SCHEME = "rubric-app" as const;

export interface PdfContextPayload {
  type: "pdf_context";
  docId: string;
  title: string;
  page: number;
  rects: PdfRectTuple[];
  text: string;
  mode: QuoteMode;
}

export interface PdfContextDataPart {
  data: PdfContextPayload;
  mediaType: "application/json";
}

export function isPdfContextPayload(
  value: unknown
): value is PdfContextPayload {
  if (!isPlainObject(value)) {
    return false;
  }
  return (
    value.type === "pdf_context" &&
    isNonEmptyString(value.docId) &&
    typeof value.title === "string" &&
    isPositiveInt(value.page) &&
    isPdfRectTupleArray(value.rects) &&
    typeof value.text === "string" &&
    isQuoteMode(value.mode)
  );
}

export function isPdfContextDataPart(
  value: unknown
): value is PdfContextDataPart {
  if (!isPlainObject(value)) {
    return false;
  }
  return (
    value.mediaType === "application/json" && isPdfContextPayload(value.data)
  );
}

export function createPdfContextDataPart(
  payload: Omit<PdfContextPayload, "type">
): PdfContextDataPart {
  const fullPayload: PdfContextPayload = {
    type: "pdf_context",
    ...payload,
  };
  if (!isPdfContextPayload(fullPayload)) {
    throw new TypeError("Invalid PdfContextPayload fields");
  }
  return {
    data: fullPayload,
    mediaType: "application/json",
  };
}

export interface JsonRpcRequestMeta {
  id: string | number | null | undefined;
  method: string | null;
  params: Record<string, unknown> | null;
}

/**
 * Safely parses JSON-RPC 2.0 request envelope metadata (`id`, `method`, `params`)
 * without throwing on malformed JSON.
 */
export function parseJsonRpcRequestMeta(
  rawBody: string | undefined
): JsonRpcRequestMeta {
  if (rawBody === undefined) {
    return { id: undefined, method: null, params: null };
  }
  try {
    const parsed: unknown = JSON.parse(rawBody);
    if (!isPlainObject(parsed)) {
      return { id: undefined, method: null, params: null };
    }
    const rawId = parsed.id;
    const id =
      typeof rawId === "string" || typeof rawId === "number" || rawId === null
        ? rawId
        : undefined;
    const method = typeof parsed.method === "string" ? parsed.method : null;
    const params = isPlainObject(parsed.params) ? parsed.params : null;
    return { id, method, params };
  } catch {
    return { id: undefined, method: null, params: null };
  }
}

export interface CitationMatch {
  raw: string;
  page: number;
  startIndex: number;
  endIndex: number;
}

const PAGE_CITATION_PATTERN = /\[p\.([1-9]\d*)\]/g;

/**
 * Extracts `[p.N]` page citations (with `N >= 1`) from Markdown or plain text.
 */
export function parsePageCitations(text: string): CitationMatch[] {
  const matches: CitationMatch[] = [];
  PAGE_CITATION_PATTERN.lastIndex = 0;

  let match: RegExpExecArray | null = PAGE_CITATION_PATTERN.exec(text);
  while (match !== null) {
    const raw = match[0];
    const pageToken = match[1];
    if (pageToken !== undefined) {
      const page = Number.parseInt(pageToken, 10);
      if (Number.isSafeInteger(page) && page >= 1) {
        matches.push({
          raw,
          page,
          startIndex: match.index,
          endIndex: match.index + raw.length,
        });
      }
    }
    match = PAGE_CITATION_PATTERN.exec(text);
  }

  return matches;
}
