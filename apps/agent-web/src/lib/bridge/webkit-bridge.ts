import {
  type BridgeEventName,
  type BridgeMethodName,
  type BridgeMethodParamsMap,
  type BridgeMethodResultMap,
  RUBRIC_BRIDGE_HANDLER_NAME,
  parseBridgeMethodResult,
  parseBridgeRequest,
} from "@rubric/bridge-schema";
import { BridgeEventBus } from "./event-bus.ts";
import type {
  BridgeAnyEventListener,
  BridgeEventListener,
  RubricBridge,
  WebKitMessageHandler,
  WebKitWindowShape,
} from "./types.ts";

export function getNativeHandler(): WebKitMessageHandler | null {
  if (typeof window === "undefined") {
    return null;
  }
  const win = window as unknown as WebKitWindowShape;
  const handler = win.webkit?.messageHandlers?.[RUBRIC_BRIDGE_HANDLER_NAME];
  if (handler && typeof handler.postMessage === "function") {
    return handler;
  }
  return null;
}

export class WebKitRubricBridge implements RubricBridge {
  readonly isNative = true;
  private readonly handler: WebKitMessageHandler;
  private readonly bus = new BridgeEventBus();

  constructor(handler: WebKitMessageHandler) {
    this.handler = handler;
  }

  async invoke<M extends BridgeMethodName>(
    method: M,
    params: BridgeMethodParamsMap[M]
  ): Promise<BridgeMethodResultMap[M]> {
    const validatedRequest = parseBridgeRequest({ method, params });
    const rawResult = await this.handler.postMessage(validatedRequest);
    return parseBridgeMethodResult(method, rawResult);
  }

  subscribe<E extends BridgeEventName>(
    event: E,
    listener: BridgeEventListener<E>
  ): () => void {
    return this.bus.subscribe(event, listener);
  }

  subscribeAll(listener: BridgeAnyEventListener): () => void {
    return this.bus.subscribeAll(listener);
  }

  dispatchIncomingEvent(rawEvent: unknown): void {
    this.bus.dispatch(rawEvent);
  }
}
