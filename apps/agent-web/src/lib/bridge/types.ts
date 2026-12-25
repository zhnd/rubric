import type {
  BridgeEventName,
  BridgeEventPayloadMap,
  BridgeEventUnion,
  BridgeMethodName,
  BridgeMethodParamsMap,
  BridgeMethodResultMap,
  ColorScheme,
} from "@rubric/bridge-schema";

export type BridgeEventListener<E extends BridgeEventName> = (
  payload: BridgeEventPayloadMap[E]
) => void;

export type BridgeAnyEventListener = (event: BridgeEventUnion) => void;

export interface RubricBridge {
  readonly isNative: boolean;
  invoke<M extends BridgeMethodName>(
    method: M,
    params: BridgeMethodParamsMap[M]
  ): Promise<BridgeMethodResultMap[M]>;
  subscribe<E extends BridgeEventName>(
    event: E,
    listener: BridgeEventListener<E>
  ): () => void;
  subscribeAll(listener: BridgeAnyEventListener): () => void;
  dispatchIncomingEvent(rawEvent: unknown): void;
}

export interface WebKitMessageHandler {
  postMessage(message: unknown): Promise<unknown>;
}

export interface WebKitWindowShape {
  webkit?: {
    messageHandlers?: Record<string, WebKitMessageHandler | undefined>;
  };
  __rubricReceiveEvent?: (event: unknown) => void;
}

export interface MockRubricBridgeOptions {
  chunkDelayMs?: number;
  initialColorScheme?: ColorScheme;
  initialAccentHex?: string;
}
