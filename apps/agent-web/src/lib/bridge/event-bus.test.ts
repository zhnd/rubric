import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { BridgeEventBus } from "./event-bus.ts";

describe("BridgeEventBus", () => {
  it("delivers typed events to specific and global listeners and respects unsubscribe", () => {
    const bus = new BridgeEventBus();
    const themes: string[] = [];
    const globals: string[] = [];

    const unsubTheme = bus.subscribe("theme.changed", (payload) => {
      themes.push(`${payload.colorScheme}:${payload.accentHex}`);
    });
    const unsubAll = bus.subscribeAll((ev) => {
      globals.push(ev.event);
    });

    bus.emit("theme.changed", { colorScheme: "dark", accentHex: "#0A84FF" });
    assert.deepEqual(themes, ["dark:#0A84FF"]);
    assert.deepEqual(globals, ["theme.changed"]);

    unsubTheme();
    bus.emit("theme.changed", { colorScheme: "light", accentHex: "#007AFF" });
    assert.deepEqual(themes, ["dark:#0A84FF"]);
    assert.deepEqual(globals, ["theme.changed", "theme.changed"]);

    unsubAll();
    bus.emit("document.changed", null);
    assert.deepEqual(globals, ["theme.changed", "theme.changed"]);
  });

  it("isolates throwing listeners so sibling and global listeners still run", () => {
    const bus = new BridgeEventBus();
    const received: string[] = [];
    const originalError = console.error;
    console.error = () => {};

    try {
      bus.subscribe("theme.changed", () => {
        throw new Error("boom in listener 1");
      });
      bus.subscribe("theme.changed", (payload) => {
        received.push(`specific:${payload.colorScheme}`);
      });
      bus.subscribeAll((ev) => {
        received.push(`global:${ev.event}`);
      });

      bus.emit("theme.changed", { colorScheme: "dark", accentHex: "#FFFFFF" });
      assert.deepEqual(received, ["specific:dark", "global:theme.changed"]);
    } finally {
      console.error = originalError;
    }
  });

  it("ignores malformed raw payloads without notifying listeners", () => {
    const bus = new BridgeEventBus();
    let count = 0;
    const originalError = console.error;
    console.error = () => {};

    try {
      bus.subscribeAll(() => {
        count += 1;
      });
      bus.dispatch(null);
      bus.dispatch({ event: "unknown.event", payload: {} });
      bus.dispatch({ event: "theme.changed", payload: { colorScheme: "sepia" } });
      assert.equal(count, 0);
    } finally {
      console.error = originalError;
    }
  });
});
