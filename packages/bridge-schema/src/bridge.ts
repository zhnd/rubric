export type PdfRectTuple = [number, number, number, number];

export type ColorScheme = "light" | "dark";

export type QuoteMode = "ask" | "deep_translate" | "explain";

export interface DocumentMetadata {
  docId: string;
  title: string;
  pageCount: number;
  currentPage: number;
  a2aContextId?: string;
}

export interface OutlineItem {
  title: string;
  page: number;
  children: OutlineItem[];
}

export type EmptyParams = Record<string, never>;

export interface PdfJumpToParams {
  page: number;
  rects?: PdfRectTuple[];
  flash?: boolean;
}

export interface PdfJumpToResult {
  ok: boolean;
}

export interface PdfGetPageTextParams {
  pages: number[];
}

export interface PdfGetPageTextResult {
  texts: Record<string, string>;
}

export interface PdfGetOutlineResult {
  items: OutlineItem[];
}

export interface A2AFetchParams {
  agentId: string;
  path: string;
  method: "GET" | "POST";
  headers?: Record<string, string>;
  body?: string;
}

export interface A2AFetchResult {
  status: number;
  headers: Record<string, string>;
  body: string;
}

export interface A2AStreamStartParams {
  streamId: string;
  agentId: string;
  body: string;
  headers?: Record<string, string>;
}

export interface A2AStreamStartResult {
  started: boolean;
}

export interface A2AStreamCancelParams {
  streamId: string;
  taskId?: string;
}

export interface A2AStreamCancelResult {
  cancelled: boolean;
}

export interface AppInitialState {
  colorScheme: ColorScheme;
  accentHex: string;
  activeAgentId: string;
  docMeta: DocumentMetadata | null;
}

export interface AppOpenExternalURLParams {
  url: string;
}

export interface AppOpenExternalURLResult {
  ok: boolean;
}

export const BRIDGE_METHOD_NAMES = [
  "pdf.jumpTo",
  "pdf.getMetadata",
  "pdf.getPageText",
  "pdf.getOutline",
  "a2a.fetch",
  "a2a.streamStart",
  "a2a.streamCancel",
  "app.getInitialState",
  "app.openExternalURL",
] as const;

export type BridgeMethodName = (typeof BRIDGE_METHOD_NAMES)[number];

export interface BridgeMethodParamsMap {
  "pdf.jumpTo": PdfJumpToParams;
  "pdf.getMetadata": EmptyParams;
  "pdf.getPageText": PdfGetPageTextParams;
  "pdf.getOutline": EmptyParams;
  "a2a.fetch": A2AFetchParams;
  "a2a.streamStart": A2AStreamStartParams;
  "a2a.streamCancel": A2AStreamCancelParams;
  "app.getInitialState": EmptyParams;
  "app.openExternalURL": AppOpenExternalURLParams;
}

export interface BridgeMethodResultMap {
  "pdf.jumpTo": PdfJumpToResult;
  "pdf.getMetadata": DocumentMetadata | null;
  "pdf.getPageText": PdfGetPageTextResult;
  "pdf.getOutline": PdfGetOutlineResult;
  "a2a.fetch": A2AFetchResult;
  "a2a.streamStart": A2AStreamStartResult;
  "a2a.streamCancel": A2AStreamCancelResult;
  "app.getInitialState": AppInitialState;
  "app.openExternalURL": AppOpenExternalURLResult;
}

export interface BridgeRequest<M extends BridgeMethodName = BridgeMethodName> {
  method: M;
  params: BridgeMethodParamsMap[M];
}

export type BridgeRequestUnion = {
  [M in BridgeMethodName]: BridgeRequest<M>;
}[BridgeMethodName];

export interface ThemeChangedPayload {
  colorScheme: ColorScheme;
  accentHex: string;
}

export interface ContextAttachQuotePayload {
  text: string;
  page: number;
  rects: PdfRectTuple[];
  mode: QuoteMode;
}

export type A2AStreamEventKind = "data" | "done" | "error";

export interface A2AStreamEventPayload {
  streamId: string;
  kind: A2AStreamEventKind;
  payload?: string;
  message?: string;
}

export const BRIDGE_EVENT_NAMES = [
  "theme.changed",
  "document.changed",
  "context.attachQuote",
  "a2a.streamEvent",
] as const;

export type BridgeEventName = (typeof BRIDGE_EVENT_NAMES)[number];

export interface BridgeEventPayloadMap {
  "theme.changed": ThemeChangedPayload;
  "document.changed": DocumentMetadata | null;
  "context.attachQuote": ContextAttachQuotePayload;
  "a2a.streamEvent": A2AStreamEventPayload;
}

export interface BridgeEvent<E extends BridgeEventName = BridgeEventName> {
  event: E;
  payload: BridgeEventPayloadMap[E];
}

export type BridgeEventUnion = {
  [E in BridgeEventName]: BridgeEvent<E>;
}[BridgeEventName];

// --- Primitive & Shared Runtime Type Guards ---

export function isPlainObject(
  value: unknown
): value is Record<string, unknown> {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    return false;
  }
  const proto: unknown = Object.getPrototypeOf(value);
  return proto === Object.prototype || proto === null;
}

export function isFiniteNumber(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value);
}

export function isPositiveInt(value: unknown): value is number {
  return (
    typeof value === "number" && Number.isInteger(value) && value >= 1
  );
}

export function isNonEmptyString(value: unknown): value is string {
  return typeof value === "string" && value.length > 0;
}

export function isStringRecord(
  value: unknown
): value is Record<string, string> {
  if (!isPlainObject(value)) {
    return false;
  }
  for (const val of Object.values(value)) {
    if (typeof val !== "string") {
      return false;
    }
  }
  return true;
}

export function isPdfRectTuple(value: unknown): value is PdfRectTuple {
  return (
    Array.isArray(value) &&
    value.length === 4 &&
    isFiniteNumber(value[0]) &&
    isFiniteNumber(value[1]) &&
    isFiniteNumber(value[2]) &&
    isFiniteNumber(value[3])
  );
}

export function isPdfRectTupleArray(
  value: unknown
): value is PdfRectTuple[] {
  return Array.isArray(value) && value.every(isPdfRectTuple);
}

export function isColorScheme(value: unknown): value is ColorScheme {
  return value === "light" || value === "dark";
}

export function isQuoteMode(value: unknown): value is QuoteMode {
  return value === "ask" || value === "deep_translate" || value === "explain";
}

export function isDocumentMetadata(
  value: unknown
): value is DocumentMetadata {
  if (!isPlainObject(value)) {
    return false;
  }
  if (
    !isNonEmptyString(value.docId) ||
    typeof value.title !== "string" ||
    !isPositiveInt(value.pageCount) ||
    !isPositiveInt(value.currentPage) ||
    value.currentPage > value.pageCount
  ) {
    return false;
  }
  if (
    value.a2aContextId !== undefined &&
    typeof value.a2aContextId !== "string"
  ) {
    return false;
  }
  return true;
}

const MAX_OUTLINE_DEPTH = 32;

export function isOutlineItem(
  value: unknown,
  depth = 0
): value is OutlineItem {
  if (depth > MAX_OUTLINE_DEPTH || !isPlainObject(value)) {
    return false;
  }
  if (
    typeof value.title !== "string" ||
    !isPositiveInt(value.page) ||
    !Array.isArray(value.children)
  ) {
    return false;
  }
  return value.children.every((child) => isOutlineItem(child, depth + 1));
}

export function isBridgeMethodName(
  value: unknown
): value is BridgeMethodName {
  return (
    typeof value === "string" &&
    (BRIDGE_METHOD_NAMES as readonly string[]).includes(value)
  );
}

export function isBridgeEventName(value: unknown): value is BridgeEventName {
  return (
    typeof value === "string" &&
    (BRIDGE_EVENT_NAMES as readonly string[]).includes(value)
  );
}

// --- Method Params & Result Validators ---

export function isPdfJumpToParams(value: unknown): value is PdfJumpToParams {
  if (!isPlainObject(value) || !isPositiveInt(value.page)) {
    return false;
  }
  if (value.rects !== undefined && !isPdfRectTupleArray(value.rects)) {
    return false;
  }
  if (value.flash !== undefined && typeof value.flash !== "boolean") {
    return false;
  }
  return true;
}

export function isPdfGetPageTextParams(
  value: unknown
): value is PdfGetPageTextParams {
  return (
    isPlainObject(value) &&
    Array.isArray(value.pages) &&
    value.pages.every(isPositiveInt)
  );
}

export function isA2AFetchParams(value: unknown): value is A2AFetchParams {
  if (!isPlainObject(value)) {
    return false;
  }
  if (
    !isNonEmptyString(value.agentId) ||
    !isNonEmptyString(value.path) ||
    (value.method !== "GET" && value.method !== "POST")
  ) {
    return false;
  }
  if (value.headers !== undefined && !isStringRecord(value.headers)) {
    return false;
  }
  if (value.body !== undefined && typeof value.body !== "string") {
    return false;
  }
  return true;
}

export function isA2AStreamStartParams(
  value: unknown
): value is A2AStreamStartParams {
  if (!isPlainObject(value)) {
    return false;
  }
  if (
    !isNonEmptyString(value.streamId) ||
    !isNonEmptyString(value.agentId) ||
    typeof value.body !== "string"
  ) {
    return false;
  }
  if (value.headers !== undefined && !isStringRecord(value.headers)) {
    return false;
  }
  return true;
}

export function isA2AStreamCancelParams(
  value: unknown
): value is A2AStreamCancelParams {
  if (!isPlainObject(value) || !isNonEmptyString(value.streamId)) {
    return false;
  }
  if (value.taskId !== undefined && typeof value.taskId !== "string") {
    return false;
  }
  return true;
}

export function isAppOpenExternalURLParams(
  value: unknown
): value is AppOpenExternalURLParams {
  return isPlainObject(value) && isNonEmptyString(value.url);
}

export function isBridgeRequest(value: unknown): value is BridgeRequestUnion {
  if (!isPlainObject(value) || !isBridgeMethodName(value.method)) {
    return false;
  }
  const params = value.params;
  switch (value.method) {
    case "pdf.jumpTo":
      return isPdfJumpToParams(params);
    case "pdf.getMetadata":
    case "pdf.getOutline":
    case "app.getInitialState":
      return isPlainObject(params);
    case "pdf.getPageText":
      return isPdfGetPageTextParams(params);
    case "a2a.fetch":
      return isA2AFetchParams(params);
    case "a2a.streamStart":
      return isA2AStreamStartParams(params);
    case "a2a.streamCancel":
      return isA2AStreamCancelParams(params);
    case "app.openExternalURL":
      return isAppOpenExternalURLParams(params);
  }
}

export function parseBridgeRequest(value: unknown): BridgeRequestUnion {
  if (!isBridgeRequest(value)) {
    throw new TypeError("Invalid Rubric bridge request payload");
  }
  return value;
}

export function isPdfJumpToResult(value: unknown): value is PdfJumpToResult {
  return isPlainObject(value) && typeof value.ok === "boolean";
}

export function isPdfGetPageTextResult(
  value: unknown
): value is PdfGetPageTextResult {
  return isPlainObject(value) && isStringRecord(value.texts);
}

export function isPdfGetOutlineResult(
  value: unknown
): value is PdfGetOutlineResult {
  return (
    isPlainObject(value) &&
    Array.isArray(value.items) &&
    value.items.every((item) => isOutlineItem(item, 0))
  );
}

export function isA2AFetchResult(value: unknown): value is A2AFetchResult {
  return (
    isPlainObject(value) &&
    typeof value.status === "number" &&
    Number.isInteger(value.status) &&
    value.status >= 100 &&
    value.status <= 599 &&
    isStringRecord(value.headers) &&
    typeof value.body === "string"
  );
}

export function isA2AStreamStartResult(
  value: unknown
): value is A2AStreamStartResult {
  return isPlainObject(value) && typeof value.started === "boolean";
}

export function isA2AStreamCancelResult(
  value: unknown
): value is A2AStreamCancelResult {
  return isPlainObject(value) && typeof value.cancelled === "boolean";
}

export function isAppInitialState(value: unknown): value is AppInitialState {
  return (
    isPlainObject(value) &&
    isColorScheme(value.colorScheme) &&
    typeof value.accentHex === "string" &&
    isNonEmptyString(value.activeAgentId) &&
    (value.docMeta === null || isDocumentMetadata(value.docMeta))
  );
}

export function isAppOpenExternalURLResult(
  value: unknown
): value is AppOpenExternalURLResult {
  return isPlainObject(value) && typeof value.ok === "boolean";
}

export function isBridgeMethodResult<M extends BridgeMethodName>(
  method: M,
  value: unknown
): value is BridgeMethodResultMap[M] {
  switch (method) {
    case "pdf.jumpTo":
      return isPdfJumpToResult(value);
    case "pdf.getMetadata":
      return value === null || isDocumentMetadata(value);
    case "pdf.getPageText":
      return isPdfGetPageTextResult(value);
    case "pdf.getOutline":
      return isPdfGetOutlineResult(value);
    case "a2a.fetch":
      return isA2AFetchResult(value);
    case "a2a.streamStart":
      return isA2AStreamStartResult(value);
    case "a2a.streamCancel":
      return isA2AStreamCancelResult(value);
    case "app.getInitialState":
      return isAppInitialState(value);
    case "app.openExternalURL":
      return isAppOpenExternalURLResult(value);
  }
}

export function parseBridgeMethodResult<M extends BridgeMethodName>(
  method: M,
  value: unknown
): BridgeMethodResultMap[M] {
  if (!isBridgeMethodResult(method, value)) {
    throw new TypeError(`Invalid bridge result for method "${method}"`);
  }
  return value;
}

// --- Event Payload Validators ---

export function isThemeChangedPayload(
  value: unknown
): value is ThemeChangedPayload {
  return (
    isPlainObject(value) &&
    isColorScheme(value.colorScheme) &&
    typeof value.accentHex === "string"
  );
}

export function isContextAttachQuotePayload(
  value: unknown
): value is ContextAttachQuotePayload {
  return (
    isPlainObject(value) &&
    typeof value.text === "string" &&
    isPositiveInt(value.page) &&
    isPdfRectTupleArray(value.rects) &&
    isQuoteMode(value.mode)
  );
}

export function isA2AStreamEventKind(
  value: unknown
): value is A2AStreamEventKind {
  return value === "data" || value === "done" || value === "error";
}

export function isA2AStreamEventPayload(
  value: unknown
): value is A2AStreamEventPayload {
  if (!isPlainObject(value)) {
    return false;
  }
  if (!isNonEmptyString(value.streamId) || !isA2AStreamEventKind(value.kind)) {
    return false;
  }
  if (value.payload !== undefined && typeof value.payload !== "string") {
    return false;
  }
  if (value.message !== undefined && typeof value.message !== "string") {
    return false;
  }
  if (value.kind === "data" && typeof value.payload !== "string") {
    return false;
  }
  if (value.kind === "error" && typeof value.message !== "string") {
    return false;
  }
  return true;
}

export function isBridgeEvent(value: unknown): value is BridgeEventUnion {
  if (!isPlainObject(value) || !isBridgeEventName(value.event)) {
    return false;
  }
  const payload = value.payload;
  switch (value.event) {
    case "theme.changed":
      return isThemeChangedPayload(payload);
    case "document.changed":
      return payload === null || isDocumentMetadata(payload);
    case "context.attachQuote":
      return isContextAttachQuotePayload(payload);
    case "a2a.streamEvent":
      return isA2AStreamEventPayload(payload);
  }
}

export function parseBridgeEvent(value: unknown): BridgeEventUnion {
  if (!isBridgeEvent(value)) {
    throw new TypeError("Invalid Rubric bridge event payload");
  }
  return value;
}
