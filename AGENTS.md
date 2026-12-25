# AGENTS.md

**Rubric** 是面向电子书与学术论文深度阅读的 **macOS 15.0+ 原生应用**：SwiftUI/AppKit 原生 PDF 阅读与系统翻译 + `WKWebView` 混合式 Agent 对话（**Next.js CLI + shadcn/ui + A2A 协议**）+ 本地 **`agy` CLI** 后端。

- 架构与设计单一事实源：[docs/architecture/overview.md](docs/architecture/overview.md)

## 工作区边界

- `apps/apple/` — macOS 原生 SwiftUI + AppKit 工程（PDF 渲染、选区清洗、坐标映射、系统词典与 `Translation`、SwiftData、`WKWebView` 桥接、本地 `agy` A2A 适配）。
- `apps/agent-web/` — Next.js 静态导出前端（`shadcn/ui` 对话界面、Markdown/KaTeX、`@a2a-js/sdk`）。
- `packages/bridge-schema/` — JS ↔ Swift Bridge 与 A2A PDF 上下文契约单一事实源。
- `docs/architecture/`、`docs/adr/` — 架构文档与架构决策记录。

## 硬约束（Guardrails）

### 工程纪律
- **先查官方文档与现代最佳实践**：引入任何新依赖、调用系统框架 API 或实现新功能前，必须先核实最新官方文档与当前工业界主流最佳实践，严禁凭过期记忆盲写。
- **零过时 API 与坏味道代码**：严禁使用废弃写法或凑合能跑的 Hack（如 Swift 6 严格并发 / `@Observable` / `async-await` 替代旧版 `ObservableObject` 与回调嵌套；Next.js App Router 与 Tailwind/shadcn 语义 Token 替代硬编码）。
- **最小改动边界**：不擅自引入未确认的新依赖，不顺手修改与当前任务无关的模块。

### 平台与架构边界
- **仅限 macOS 15.0+ 原生**：禁止引入 iOS / iPadOS 条件编译（`#if os(iOS)`、`UIViewRepresentable`、UIKit）。
- **原生与 WebView 职责隔离**：禁止在 WebView 渲染 PDF；禁止在 SwiftUI 侧手写聊天富文本 / Markdown / KaTeX 界面。
- **前端纯 A2A 解耦**：`apps/agent-web` 只能通过标准 A2A（`@a2a-js/sdk`）经桥接通信，**严禁在前端出现任何 `agy` CLI 参数、路径或命令逻辑**；`agy` 封装在 Swift `A2ALocalAgyAdapter` 内。
- **WebView 与 Bridge**：使用 `NSViewRepresentable` 封装 `WKWebView`（`WKScriptMessageHandlerWithReply` + `WKURLSchemeHandler`）并置于 `WebBridgeProtocol` 之后；跨端消息统一定义在 `packages/bridge-schema/`，UI 组件层禁止直接调用 `window.webkit.messageHandlers`。

### 前端（`apps/agent-web`）
- **包管理与静态导出（`output: 'export'`）**：JS/TS 一律使用 `pnpm`；禁止 Next.js API Routes、Server Actions、Middleware 或依赖 Node 的 SSR；交互组件显式声明 `'use client'`。
- **仅使用原生 `shadcn/ui` 且 `components/ui/` 只读**：UI 组件统一基于原生 `shadcn/ui`。**严禁手动创建、修改或删除 `apps/agent-web/src/components/ui/` 中的文件**——主题改 `src/app/globals.css` 变量，业务封装写在 `src/components/<domain>/`，增删升级仅通过 `shadcn` CLI，提交前用 `shadcn diff` 确认无手动漂移。
- **TypeScript 与独立调试**：`strict: true`，禁止 `any`（用 `unknown` + 运行时校验）；`src/lib/bridge/` 须提供浏览器 Mock 回退，确保 `localhost:3000` 可脱离 Xcode 调试。

### macOS 原生（`apps/apple`）与安全
- **本地 `agy` 子进程安全**：调用 `/opt/homebrew/bin/agy` 必须通过 `Foundation.Process` 的 `arguments` 数组传参，**严禁经由 `sh -c` 拼接用户输入**；停止生成或关闭窗口时必须可靠终止任务。因需调用本机 `agy`，默认关闭 App Sandbox，任何 entitlements 变更须同步记录到 `docs/architecture/`。
- **Apple HIG 与阅读体验**：采用 `NavigationSplitView` + Edge-to-Edge PDF 画布 + `.inspector(isPresented:)`；禁止对 PDF 纸张画布叠加 Liquid Glass / Material 模糊；实时同步 `colorScheme` 与强调色至透明背景 WebView；翻译或发往 Agent 前经由 `AcademicTextCleaner` 清洗断词与硬换行，PDF 坐标转换统一收口在 `CoordinateMapper`。
- **Swift 可靠性**：持久化使用 `SwiftData`；禁止强解包（`!`）与静默吞掉 `try?` 关键错误，统一返回结构化错误并记录 `os.Logger`。

## 协作与验证

- 变更跨端契约或核心模块前先读 [docs/architecture/overview.md](docs/architecture/overview.md)；接口、数据模型或重大决策变更必须同步更新 `docs/`。
- 保持本文件精简（< 150 行），长篇设计、接口细节与时序图一律放在 `docs/`。
- 提交/交付前必须运行对应端校验（`typecheck`、`lint`、`build`、`shadcn diff`、`xcodebuild`）并确认通过。

## 已验证的构建与校验命令

```bash
# 1. 跨端契约 (@rubric/bridge-schema)
pnpm --filter @rubric/bridge-schema typecheck
pnpm --filter @rubric/bridge-schema build
node --test packages/bridge-schema/test/*.test.ts

# 2. WebView 前端 (apps/agent-web)
pnpm --filter agent-web typecheck
pnpm --filter agent-web lint
pnpm --filter agent-web build
(cd apps/agent-web && pnpm dlx shadcn@latest diff)
node --test apps/agent-web/src/**/*.test.ts

# 3. macOS 原生端 (apps/apple)
xcodebuild -project apps/apple/Rubric.xcodeproj -scheme Rubric -configuration Debug -destination 'platform=macOS,arch=arm64' build
xcodebuild -project apps/apple/Rubric.xcodeproj -scheme Rubric -configuration Debug -destination 'platform=macOS,arch=arm64' test

# 4. 静态包同步与 Release 构建
./scripts/sync-web-bundle.sh
xcodebuild -project apps/apple/Rubric.xcodeproj -scheme Rubric -configuration Release -destination 'platform=macOS,arch=arm64' build
```
