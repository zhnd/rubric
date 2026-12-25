<h1 align="center">Rubric</h1>

<p align="center">
  <strong>面向学术论文与电子书深度阅读的 macOS 原生阅读器。</strong><br>
  SwiftUI &amp; PDFKit 原生渲染、与「预览 / PDF Expert」互通的标准 PDF 批注、系统级离线查词与翻译，以及本地优先的 A2A AI 阅读助手。
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <a href="#安装">安装</a> ·
  <a href="#核心功能">核心功能</a> ·
  <a href="#ai-助手配置agy">AI 助手</a> ·
  <a href="#快捷键">快捷键</a> ·
  <a href="#开发与发布">开发与发布</a> ·
  <a href="docs/architecture/overview.md">架构文档</a>
</p>

---

## 为什么做 Rubric？

在 macOS 上深度阅读学术论文和技术书籍，不应该在「原生渲染速度」「标准批注互通」和「现代 AI 辅助」之间妥协。

- **macOS 原生阅读体验** — 基于 SwiftUI、AppKit 与 `PDFKit`，提供清晰的矢量渲染、极速翻页与原生手势，不使用 WebView 渲染 PDF。
- **标准可互通的 PDF 批注** — 高亮、下划线、删除线与便签以标准 ISO `PDFAnnotation` 原子写回原文件，与 Apple 预览（Preview）和 PDF Expert 100% 互通。
- **分层查词与翻译** — 单词走系统词典 0ms 离线查词，常规段落走 macOS 15+ 原生 `Translation` 框架离线翻译，长难句与公式一键交给 AI 助手深度解析。
- **解耦的 A2A AI 助手** — 右侧 `.inspector` 内嵌 Next.js + `shadcn/ui` 对话界面，严格通过 [A2A 协议](https://github.com/a2aproject/A2A) v1.0 通信，底层由本地 `agy` CLI 驱动，无需部署任何额外服务端。

---

## 核心功能

### 原生 PDF 阅读与工作区
- **单窗口「文库 ↔ 阅读器」无缝切换** — 点击打开即进入阅读器，`⌘L` 返回文库并在切换前自动刷盘批注与清理子进程。
- **左侧四视图边栏** — **目录**、**缩略图**、**批注**（按颜色/类型筛选、搜索、跳转、删除、一键让 Agent 总结全文批注）、**书签**（`⌘D` 收藏当前页）。
- **排版与历史导航** — 单页（`⌘1`）、单页连续（`⌘2`）、双页连续（`⌘3`，支持封面单独成页）、页码直跳（`⌥⌘G`）、实际大小（`⌘0`）、适应窗口，以及阅读历史后退/前进（`⌘[` / `⌘]`）。
- **护眼纸色模式** — 原色 / 柔和暖纸（Sepia）/ 暗色阅读（仅调整纸张色彩，不对 PDF 画布叠加毛玻璃模糊）。

### 标准 PDF 批注
- **5 色经典色盘** — 黄、绿、蓝、粉、紫高亮，外加下划线、删除线与独立便签。
- **零叠加去重与合并** — 同色重复应用自动切换移除或合并重叠区域，异色覆盖自动替换或按行裁剪，避免多层叠加变深。
- **原子原地写回与撤销** — 通过临时文件原子替换安全写回原 PDF（支持 `⌘S` 立即保存与防抖自动保存），完整接入 `UndoManager`（`⌘Z` / `⇧⌘Z`）。
- **实用导出** — 一键导出 **Markdown 读书笔记**（按页整理摘录、颜色与附注）以及 **带标准批注的 PDF 副本**。

### 系统级分层查词与翻译
- **单词/短语查词** — 调用 macOS 原生 `DictionaryServices` 离线查词，内置朗读发音按钮。
- **常规句子/段落翻译** — 调用 macOS 15+ 原生 `Translation` 框架（`⌘T`），配合 SwiftData `TranslationCache` 缓存优先命中。
- **学术精译** — 译文卡片支持一键「交给 Agent 精译」，拆解复杂句式、术语与公式。

### A2A AI 阅读助手
- **学术选区清洗** — `AcademicTextCleaner` 自动还原双栏论文行尾断词与硬换行，再发往翻译或 Agent。
- **引用卡片与 Markdown / KaTeX** — 划词一键附带到右侧输入框，流式渲染 Markdown 与论文 LaTeX 公式。
- **可点击的 `[p.N]` 页码角标** — 点击回答中的引用页码即可平滑滚动回 PDF 并闪烁高亮对应区域。
- **按文档绑定会话与可靠取消** — 每个 PDF 独立维护 `a2aContextId` / `agy` 会话；停止生成或关闭窗口时可靠终止子进程。

---

## 安装

**系统要求**：**macOS 15.0+（Sequoia 及以上）**，仅支持 **Apple Silicon（`arm64`）**。

### Homebrew（推荐）

```sh
brew install --cask --no-quarantine zhnd/tap/rubric
```

后续升级：

```sh
brew upgrade --cask --no-quarantine zhnd/tap/rubric
```

### 手动下载

前往 [GitHub Releases 最新版本](https://github.com/zhnd/rubric/releases/latest) 下载 `Rubric_<version>_arm64.dmg`，打开后将 `Rubric.app` 拖入 `/Applications`。

> **提示**：Rubric 目前尚未经过 Apple 公证（Notarization）。如果 macOS 阻止打开，请运行：
>
> ```sh
> xattr -dr com.apple.quarantine /Applications/Rubric.app
> ```

---

## AI 助手配置（`agy`）

PDF 阅读、标准批注、系统词典查词和 Apple 离线翻译均**不依赖 `agy`**，安装后即可直接使用。

如需启用右侧 AI 阅读助手，请安装并登录本地 **`agy` CLI**（默认路径 `/opt/homebrew/bin/agy`）。打开 **设置（`⌘,`）** 可配置：

- **`agy` 可执行文件路径** — 支持浏览选择自定义路径，并实时检测可执行状态。
- **模型覆盖** — 可选，留空使用 `agy` 默认模型。
- **推理强度（Effort）** — 默认 / Low / Medium / High。
- **禁用共享守护进程（`--no-server`）** — 默认关闭，以复用本机常驻 `agy server` 降低首字延迟。

---

## 快捷键

| 快捷键 | 功能 |
|---|---|
| `⌘L` | 返回文库 |
| `⌘F` | 在文档中查找 |
| `⌘G` / `⇧⌘G` | 查找下一个 / 上一个 |
| `⌥⌘G` | 跳到页码 |
| `⌘1` / `⌘2` / `⌘3` | 单页 / 单页连续 / 双页连续 |
| `⌘0` / `⌘=` / `⌘-` | 实际大小 / 放大 / 缩小 |
| `⌘[` / `⌘]` | 阅读历史后退 / 前进 |
| `⌃⌘S` | 切换左侧边栏 |
| `⌥⌘I` | 切换右侧 Agent 检查器 |
| `⌘T` | 翻译所选文本 |
| `⌃⌘H` / `⌃⌘U` / `⌃⌘K` | 高亮 / 下划线 / 删除线 |
| `⌘D` | 添加/取消当前页书签 |
| `⌘S` | 立即保存批注 |
| `⌘Z` / `⇧⌘Z` | 撤销 / 重做批注操作 |
| `⌘,` | 打开设置 |

---

## 开发与发布

**环境要求**：macOS 15.0+、Xcode 16+（Swift 6.0）、Node.js 24+、pnpm 12+。

```sh
# 安装前端依赖
pnpm install

# 1. 跨端契约 (@rubric/bridge-schema)
pnpm --filter @rubric/bridge-schema typecheck
pnpm --filter @rubric/bridge-schema build
node --test "packages/bridge-schema/test/*.test.ts"

# 2. Agent 对话 WebView 前端 (apps/agent-web)
pnpm --filter agent-web typecheck
pnpm --filter agent-web lint
pnpm --filter agent-web build
(cd apps/agent-web && pnpm exec shadcn diff)
node --test "apps/agent-web/src/**/*.test.ts"

# 3. macOS 原生端 (apps/apple)
xcodebuild -project apps/apple/Rubric.xcodeproj -scheme Rubric -configuration Debug -destination 'platform=macOS,arch=arm64' build
xcodebuild -project apps/apple/Rubric.xcodeproj -scheme Rubric -configuration Debug -destination 'platform=macOS,arch=arm64' test

# 4. 静态包同步与 Release DMG 打包
./scripts/sync-web-bundle.sh
./scripts/package-dmg.sh
```

> 若本机 `xcode-select` 指向 Command Line Tools，可在 `xcodebuild` 命令前加上 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`。

### 发布流程

向 `main` 正常推送或提交普通 PR 只会触发 [`.github/workflows/ci.yml`](.github/workflows/ci.yml)，不会触发发版：

1. 在 GitHub Actions 手动运行 **Prepare Release**（[`.github/workflows/prepare-release.yml`](.github/workflows/prepare-release.yml)，选择 `patch` / `minor` / `major` 或自定义 SemVer），或在本地执行 `pnpm release <patch|minor|major|version>` 并创建 `release/v<version>` PR。
2. 审阅并合并 `Release v<version>` PR。

合并 `release/v*` PR 后会自动触发 [`.github/workflows/release.yml`](.github/workflows/release.yml)：先在 Ubuntu 和 macOS (`arm64`) 上跑完完整 CI，再打 `v<version>` 标签、构建 `Rubric_<version>_arm64.dmg` 与 `SHA256SUMS.txt`、生成 Release Notes（[`.github/release.yml`](.github/release.yml) + 提交回退）、发布 GitHub Release，并自动更新 `zhnd/homebrew-tap` 的 `Casks/rubric.rb`。

- **Secrets**：`HOMEBREW_TAP_DEPLOY_KEY`（或 `HOMEBREW_TAP_TOKEN`），用于推送到 `zhnd/homebrew-tap`（可通过仓库变量 `HOMEBREW_TAP_REPO` 覆盖目标仓库）。
- **仓库设置**：在 **Settings → Actions → General → Workflow permissions** 中开启 *Allow GitHub Actions to create and approve pull requests*，以便 **Prepare Release** 自动创建 PR。

---

## 更多文档

- 架构设计总览：[docs/architecture/overview.md](docs/architecture/overview.md)
- 架构决策记录（ADR）：[docs/adr/](docs/adr/)
- 工程约束与开发规范：[AGENTS.md](AGENTS.md)
