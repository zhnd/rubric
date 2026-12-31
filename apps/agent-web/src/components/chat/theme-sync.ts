import type { ThemeChangedPayload } from "@rubric/bridge-schema";

const HEX_COLOR_PATTERN = /^#?([0-9a-fA-F]{6}|[0-9a-fA-F]{3})$/;

function normalizeHex(rawHex: string): string | null {
  const match = HEX_COLOR_PATTERN.exec(rawHex.trim());
  if (!match || !match[1]) {
    return null;
  }
  const token = match[1];
  if (token.length === 3) {
    const r = token[0] ?? "0";
    const g = token[1] ?? "0";
    const b = token[2] ?? "0";
    return `#${r}${r}${g}${g}${b}${b}`.toLowerCase();
  }
  return `#${token.toLowerCase()}`;
}

function computeContrastingForeground(hex: string): string {
  const r = Number.parseInt(hex.slice(1, 3), 16) / 255;
  const g = Number.parseInt(hex.slice(3, 5), 16) / 255;
  const b = Number.parseInt(hex.slice(5, 7), 16) / 255;

  const toLinear = (c: number): number =>
    c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;

  const luminance =
    0.2126 * toLinear(r) + 0.7152 * toLinear(g) + 0.0722 * toLinear(b);
  // Keep macOS Blue (#007aff, L≈0.21) on white text while switching brighter accents
  // (Green #34c759, Orange #ff9500, Yellow #ffcc00) to high-contrast dark ink.
  return luminance > 0.32 ? "#09090b" : "#ffffff";
}

export function applyThemeToDocument(theme: ThemeChangedPayload): void {
  if (typeof document === "undefined") {
    return;
  }

  const root = document.documentElement;
  if (theme.colorScheme === "dark") {
    root.classList.add("dark");
  } else {
    root.classList.remove("dark");
  }
  root.style.colorScheme = theme.colorScheme;

  const normalizedHex = normalizeHex(theme.accentHex);
  if (normalizedHex) {
    const foreground = computeContrastingForeground(normalizedHex);
    root.style.setProperty("--primary", normalizedHex);
    root.style.setProperty("--primary-foreground", foreground);
    root.style.setProperty("--ring", normalizedHex);
    root.style.setProperty("--sidebar-primary", normalizedHex);
    root.style.setProperty("--sidebar-primary-foreground", foreground);
    root.style.setProperty("--sidebar-ring", normalizedHex);
  }
}
