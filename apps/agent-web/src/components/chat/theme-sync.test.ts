import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { applyThemeToDocument } from "./theme-sync.ts";

interface MockDocumentRoot {
  classes: Set<string>;
  props: Map<string, string>;
  style: {
    colorScheme: string;
    setProperty: (key: string, value: string) => void;
  };
  classList: {
    add: (name: string) => void;
    remove: (name: string) => void;
  };
}

function createMockRoot(): MockDocumentRoot {
  const classes = new Set<string>();
  const props = new Map<string, string>();
  return {
    classes,
    props,
    style: {
      colorScheme: "",
      setProperty(key: string, value: string) {
        props.set(key, value);
      },
    },
    classList: {
      add(name: string) {
        classes.add(name);
      },
      remove(name: string) {
        classes.delete(name);
      },
    },
  };
}

describe("applyThemeToDocument", () => {
  it("is a safe no-op when document is undefined (SSR / Node)", () => {
    assert.doesNotThrow(() => {
      applyThemeToDocument({ colorScheme: "dark", accentHex: "#007AFF" });
    });
  });

  it("toggles dark class, normalizes 3- and 6-digit hex colors, and picks contrasting foreground", () => {
    const root = createMockRoot();
    const globalObj = globalThis as unknown as { document?: unknown };
    const previousDocument = globalObj.document;
    globalObj.document = { documentElement: root };

    try {
      applyThemeToDocument({ colorScheme: "dark", accentHex: " #007AFF " });
      assert.equal(root.classes.has("dark"), true);
      assert.equal(root.style.colorScheme, "dark");
      assert.equal(root.props.get("--primary"), "#007aff");
      assert.equal(root.props.get("--primary-foreground"), "#ffffff");
      assert.equal(root.props.get("--ring"), "#007aff");

      // macOS medium-bright accents (Green/Orange) switch to high-contrast dark ink
      applyThemeToDocument({ colorScheme: "light", accentHex: "#34C759" });
      assert.equal(root.props.get("--primary"), "#34c759");
      assert.equal(root.props.get("--primary-foreground"), "#09090b");

      applyThemeToDocument({ colorScheme: "light", accentHex: "#FF9500" });
      assert.equal(root.props.get("--primary"), "#ff9500");
      assert.equal(root.props.get("--primary-foreground"), "#09090b");

      // Bright 3-digit shorthand accent should switch foreground to dark ink
      applyThemeToDocument({ colorScheme: "light", accentHex: "#ff0" });
      assert.equal(root.classes.has("dark"), false);
      assert.equal(root.style.colorScheme, "light");
      assert.equal(root.props.get("--primary"), "#ffff00");
      assert.equal(root.props.get("--primary-foreground"), "#09090b");
      assert.equal(root.props.get("--sidebar-primary"), "#ffff00");

      // Invalid accent hex leaves existing CSS variables intact
      applyThemeToDocument({ colorScheme: "dark", accentHex: "not-a-color" });
      assert.equal(root.classes.has("dark"), true);
      assert.equal(root.props.get("--primary"), "#ffff00");
    } finally {
      if (previousDocument === undefined) {
        delete globalObj.document;
      } else {
        globalObj.document = previousDocument;
      }
    }
  });
});
