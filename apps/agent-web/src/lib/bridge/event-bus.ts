import {
  type BridgeEventName,
  type BridgeEventPayloadMap,
  type BridgeEventUnion,
  parseBridgeEvent,
} from "@rubric/bridge-schema";
import type {
  BridgeAnyEventListener,
  BridgeEventListener,
} from "./types.ts";

export class BridgeEventBus {
  private readonly listenersByEvent = new Map<
    BridgeEventName,
    Set<(payload: unknown) => void>
  >();
  private readonly anyListeners = new Set<BridgeAnyEventListener>();

  subscribe<E extends BridgeEventName>(
    event: E,
    listener: BridgeEventListener<E>
  ): () => void {
    let set = this.listenersByEvent.get(event);
    if (!set) {
      set = new Set();
      this.listenersByEvent.set(event, set);
    }
    const wrapped = (payload: unknown): void => {
      listener(payload as BridgeEventPayloadMap[E]);
    };
    set.add(wrapped);
    return () => {
      set?.delete(wrapped);
      if (set && set.size === 0) {
        this.listenersByEvent.delete(event);
      }
    };
  }

  subscribeAll(listener: BridgeAnyEventListener): () => void {
    this.anyListeners.add(listener);
    return () => {
      this.anyListeners.delete(listener);
    };
  }

  emit<E extends BridgeEventName>(
    event: E,
    payload: BridgeEventPayloadMap[E]
  ): void {
    this.dispatch({ event, payload } as BridgeEventUnion);
  }

  dispatch(rawEvent: unknown): void {
    let parsed: BridgeEventUnion;
    try {
      parsed = parseBridgeEvent(rawEvent);
    } catch (error) {
      console.error("[RubricBridge] Ignored invalid incoming event:", error);
      return;
    }

    const specific = this.listenersByEvent.get(parsed.event);
    if (specific) {
      for (const listener of [...specific]) {
        try {
          listener(parsed.payload);
        } catch (error) {
          console.error(
            `[RubricBridge] Listener error for "${parsed.event}":`,
            error
          );
        }
      }
    }

    for (const listener of [...this.anyListeners]) {
      try {
        listener(parsed);
      } catch (error) {
        console.error("[RubricBridge] Global event listener error:", error);
      }
    }
  }
}
