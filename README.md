<h1 align="center">Rubric</h1>

<p align="center">
  <strong>Read papers and ebooks deeply on macOS.</strong><br>
  A native SwiftUI &amp; PDFKit reader with Preview-interoperable annotations, offline Dictionary &amp; Translation, and a local-first A2A AI reading agent.
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="#installation">Installation</a> ·
  <a href="#features">Features</a> ·
  <a href="#ai-agent-setup-agy">AI Agent</a> ·
  <a href="#keyboard-shortcuts">Shortcuts</a> ·
  <a href="#development">Development</a> ·
  <a href="docs/architecture/overview.md">Architecture</a>
</p>

---

## Why Rubric?

Deep reading of academic papers and technical books on macOS shouldn't force a trade-off between native rendering speed, standard annotations, and modern AI assistance.

- **Native macOS reading** — Built with SwiftUI, AppKit, and `PDFKit` for crisp vector rendering, fast navigation, and zero web-based PDF overhead.
- **Standard, portable annotations** — Highlights, underlines, strikethroughs, and sticky notes are written back atomically into the PDF itself as standard ISO annotations, keeping them 100% interoperable with Apple Preview and PDF Expert.
- **Layered lookup & translation** — Instant offline Dictionary lookups for words, offline macOS 15+ `Translation` for everyday paragraphs, and one-click escalation to the AI agent for dense academic prose or equations.
- **Decoupled A2A AI assistant** — The right-hand inspector embeds a Next.js + `shadcn/ui` chat panel communicating strictly over the [A2A Protocol](https://github.com/a2aproject/A2A) v1.0, backed locally by the `agy` CLI with zero extra servers to deploy.

---

## Features

### Native PDF Reader & Workspace
- **Single-window Library ↔ Reader flow** — Browse documents and switch straight into the active paper (`⌘L` returns to Library and flushes pending edits).
- **Four-tab sidebar** — Switch between **Outline**, **Thumbnails**, **Annotations** (filter by color/type, search, jump, delete, or ask the Agent to summarize), and **Bookmarks** (`⌘D`).
- **Reading layouts & navigation** — Single Page (`⌘1`), Single Page Continuous (`⌘2`), Two-Up Continuous (`⌘3`) with optional separate cover page, Go to Page (`⌥⌘G`), Actual Size (`⌘0`), Zoom to Fit, and Reading History back/forward (`⌘[` / `⌘]`).
- **Paper reading modes** — Original, Sepia, and Dark paper color filters applied cleanly without blurring the PDF canvas.

### Standard PDF Annotations
- **Five classic colors** — Yellow, Green, Blue, Pink, and Purple highlights, plus underlines, strikethroughs, and standalone sticky notes.
- **Zero-overlap deduplication & merging** — Repeating the same color toggles off or merges contiguous spans cleanly; applying a new color replaces or splits existing spans without dark double-layer stacking.
- **Atomic in-place write-back** — Annotations are saved safely into the source PDF via atomic replacement (`⌘S` or debounced auto-save) with full `UndoManager` support (`⌘Z` / `⇧⌘Z`).
- **Export** — Export **Markdown reading notes** (grouped by page with color and note text) or an **annotated PDF copy**.

### Layered Lookup & Translation
- **Words & short phrases** — Instant offline macOS Dictionary lookup (`DictionaryServices`) with pronunciation playback.
- **Sentences & paragraphs** — Offline translation via macOS 15+ `Translation` framework (`⌘T`) with local SwiftData caching (`TranslationCache`).
- **Deep academic translation** — One-click escalation to the AI agent for complex sentences, terminology notes, and formula breakdowns.

### A2A AI Reading Agent
- **Academic text cleaning** — Automatically rejoins hyphenated line breaks and normalizes two-column paper selections (`AcademicTextCleaner`) before translation or quoting.
- **Quote context chips & Markdown/KaTeX** — Attach passages directly from the PDF into the inspector chat and read streaming responses with full math rendering.
- **Clickable `[p.N]` page citations** — Jump back to the referenced page with a transient flash highlight.
- **Per-document sessions & safe cancellation** — Each PDF tracks its own `a2aContextId` / `agy` conversation; stopping generation or closing the window cleanly terminates the subprocess.

---

## Installation

**Requirements:** **macOS 15.0+ (Sequoia or later)** on **Apple Silicon (`arm64`)**.

### Homebrew (Recommended)

```sh
brew install --cask zhnd/tap/rubric
```

To upgrade later:

```sh
brew upgrade --cask zhnd/tap/rubric
```

### Direct Download

Download `Rubric_<version>_arm64.dmg` from the [latest GitHub Release](https://github.com/zhnd/rubric/releases/latest), open it, and drag `Rubric.app` into `/Applications`.

> **Note:** Rubric is not notarized by Apple yet. After installing (via Homebrew or DMG), if macOS blocks launching the app, remove the quarantine attribute:
>
> ```sh
> xattr -dr com.apple.quarantine /Applications/Rubric.app
> ```

---

## AI Agent Setup (`agy`)

PDF reading, standard annotations, Dictionary lookup, and Apple `Translation` all work offline without `agy`.

To enable the built-in AI Agent inspector, install the local **`agy` CLI** (default path: `/opt/homebrew/bin/agy`) and make sure you are signed in. You can customize the following under **Settings (`⌘,`)**:

- **`agy` binary path** — Browse or set a custom executable path.
- **Model override** — Leave blank to use `agy`'s default model.
- **Reasoning effort** — Default, Low, Medium, or High.
- **Disable shared daemon (`--no-server`)** — Off by default so Rubric can reuse the local `agy server` for lower first-token latency.

---

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `⌘L` | Return to Library |
| `⌘F` | Find in document |
| `⌘G` / `⇧⌘G` | Find next / previous |
| `⌥⌘G` | Go to page |
| `⌘1` / `⌘2` / `⌘3` | Single Page / Single Page Continuous / Two-Up Continuous |
| `⌘0` / `⌘=` / `⌘-` | Actual size / Zoom in / Zoom out |
| `⌘[` / `⌘]` | Reading history back / forward |
| `⌃⌘S` | Toggle sidebar |
| `⌥⌘I` | Toggle Agent inspector |
| `⌘T` | Translate selection |
| `⌃⌘H` / `⌃⌘U` / `⌃⌘K` | Highlight / Underline / Strikethrough |
| `⌘D` | Toggle bookmark on current page |
| `⌘S` | Save annotations now |
| `⌘Z` / `⇧⌘Z` | Undo / Redo annotation change |
| `⌘,` | Open Settings |

---

## Development

**Prerequisites:** macOS 15.0+ with Xcode 16+ (Swift 6.0), Node.js 24+, and pnpm 12+.

```sh
# Install JavaScript dependencies
pnpm install

# 1. Cross-boundary bridge contract (@rubric/bridge-schema)
pnpm --filter @rubric/bridge-schema typecheck
pnpm --filter @rubric/bridge-schema build
node --test "packages/bridge-schema/test/*.test.ts"

# 2. Agent chat WebView frontend (apps/agent-web)
pnpm --filter agent-web typecheck
pnpm --filter agent-web lint
pnpm --filter agent-web build
(cd apps/agent-web && pnpm exec shadcn diff)
node --test "apps/agent-web/src/**/*.test.ts"

# 3. Native macOS app (apps/apple)
xcodebuild -project apps/apple/Rubric.xcodeproj -scheme Rubric -configuration Debug -destination 'platform=macOS,arch=arm64' build
xcodebuild -project apps/apple/Rubric.xcodeproj -scheme Rubric -configuration Debug -destination 'platform=macOS,arch=arm64' test

# 4. Sync static web bundle & package Release DMG
./scripts/sync-web-bundle.sh
./scripts/package-dmg.sh
```

> If `xcode-select` points to Command Line Tools on your machine, prefix `xcodebuild` commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

### Releasing

Normal pushes and regular pull requests to `main` run [`.github/workflows/ci.yml`](.github/workflows/ci.yml) without publishing a release:

1. Run **Prepare Release** in GitHub Actions ([`.github/workflows/prepare-release.yml`](.github/workflows/prepare-release.yml) — pick `patch`, `minor`, `major`, or a custom SemVer), or run `pnpm release <patch|minor|major|version>` locally to open a `release/v<version>` PR.
2. Review and merge the `Release v<version>` PR.

Merging a `release/v*` PR triggers [`.github/workflows/release.yml`](.github/workflows/release.yml): it runs CI on Ubuntu and macOS (`arm64`), creates tag `v<version>`, builds `Rubric_<version>_arm64.dmg` + `SHA256SUMS.txt`, generates release notes ([`.github/release.yml`](.github/release.yml) with commit fallback), publishes the GitHub Release, and updates `Casks/rubric.rb` in `zhnd/homebrew-tap`.

- **Secrets:** `HOMEBREW_TAP_DEPLOY_KEY` (or `HOMEBREW_TAP_TOKEN`) for syncing `zhnd/homebrew-tap` (override repo with variable `HOMEBREW_TAP_REPO`).
- **Repo settings:** Enable *"Allow GitHub Actions to create and approve pull requests"* under **Settings → Actions → General → Workflow permissions** so **Prepare Release** can open PRs automatically.

---

## Learn More

- Architecture overview: [docs/architecture/overview.md](docs/architecture/overview.md)
- Architecture decision records: [docs/adr/](docs/adr/)
- Contributor & agent guardrails: [AGENTS.md](AGENTS.md)
