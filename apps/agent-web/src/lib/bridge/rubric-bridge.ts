import { MockRubricBridge, createMockRubricBridge } from "./mock-bridge.ts";
import type { RubricBridge, WebKitWindowShape } from "./types.ts";
import { WebKitRubricBridge, getNativeHandler } from "./webkit-bridge.ts";

export { BridgeEventBus } from "./event-bus.ts";
export { MockRubricBridge, createMockRubricBridge };
export { WebKitRubricBridge } from "./webkit-bridge.ts";
export type {
  BridgeAnyEventListener,
  BridgeEventListener,
  MockRubricBridgeOptions,
  RubricBridge,
  WebKitMessageHandler,
} from "./types.ts";

export function registerWindowBridgeReceiver(bridge: RubricBridge): void {
  if (typeof window === "undefined") {
    return;
  }
  const win = window as unknown as WebKitWindowShape;
  win.__rubricReceiveEvent = (rawEvent: unknown): void => {
    bridge.dispatchIncomingEvent(rawEvent);
  };
}

let cachedBridge: RubricBridge | null = null;

export function createRubricBridge(): RubricBridge {
  const nativeHandler = getNativeHandler();
  const bridge = nativeHandler
    ? new WebKitRubricBridge(nativeHandler)
    : new MockRubricBridge();
  registerWindowBridgeReceiver(bridge);
  return bridge;
}

export function getRubricBridge(): RubricBridge {
  if (typeof window === "undefined") {
    return new MockRubricBridge();
  }
  if (!cachedBridge) {
    cachedBridge = createRubricBridge();
  }
  return cachedBridge;
}

export function resetRubricBridgeForTesting(): void {
  cachedBridge = null;
}
