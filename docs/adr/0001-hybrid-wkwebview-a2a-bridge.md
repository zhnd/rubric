# ADR 0001: 混合式 WKWebView + 标准 A2A 协议桥接架构

- **状态**：已采纳（Accepted）
- **日期**：2026-12-25
- **关联模块**：`packages/bridge-schema/`、`apps/agent-web/src/lib/bridge/`、`apps/agent-web/src/lib/a2a/`、`apps/apple/Rubric/HybridBridge/`

## 背景（Context）

Rubric 需要在 macOS 15.0+ 原生 PDF 阅读体验中集成高质量的学术 Agent 对话能力（含流式 Markdown、表格、LaTeX/KaTeX 公式及可点击的 `[p.N]` 页码引用），同时保留未来无缝接入远端 A2A Agent 的能力。

可选方案对比：
1. **纯 SwiftUI 手写聊天富文本与公式渲染**：对复杂学术 Markdown + KaTeX 公式排版、表格横向滚动与流式增量更新维护成本极高。
2. **macOS 26 原生 SwiftUI `WebView` / `WebPage`**：尚未直接暴露事件驱动的 JS → Swift 异步消息回传（`WKScriptMessageHandlerWithReply`），且无法兼容 macOS 15.0 部署目标。
3. **WebView 前端直接拼接本地 CLI 参数或起本地 HTTP 代理**：会破坏前后端解耦，带来端口冲突、本地认证泄漏与跨域（CORS）问题。

## 决策（Decision）

1. **职责严格隔离**：原生侧专注 PDF 矢量渲染、选区清洗、坐标映射与系统翻译；WebView 侧使用 Next.js 静态导出（`output: 'export'`）+ 原生 `shadcn/ui` 渲染流式学术对话。
2. **桥接封装在协议之后**：使用 `NSViewRepresentable` 封装 `WKWebView`（`WKScriptMessageHandlerWithReply` + `LocalSchemeHandler`），并置于 `WebBridgeProtocol` 之后，跨端消息契约单一事实源维护于 `@rubric/bridge-schema`。
3. **前端只认标准 A2A v1.0**：前端通过 `@a2a-js/sdk` + 自定义 `createBridgeFetch` 经由 `RubricBridge` 通信，严禁在 `apps/agent-web` 中出现任何本地 CLI 路径、参数或命令逻辑。
4. **独立浏览器可调试**：`apps/agent-web/src/lib/bridge/` 拆分为 `types` / `event-bus` / `webkit-bridge` / `mock-bridge` 并通过 `rubric-bridge.ts` Facade 暴露，无原生宿主时自动回退 `MockRubricBridge`，支持 `localhost:3000` 脱离 Xcode 开发与验证。

## 影响与权衡（Consequences）

- **正向收益**：
  - 彻底规避自定义 URL Scheme 的 CORS 限制；
  - 未来扩展远端 A2A Agent 时前端代码零改动；
  - 跨端契约与前端协议层均可脱离 Xcode 通过 `node --test` 毫秒级验证。
- **需要维护的约束**：
  - Release 打包前必须通过 `./scripts/sync-web-bundle.sh` 同步静态导出产物至 `apps/apple/RubricResources/web-bundle/`；
  - `apps/agent-web/src/components/ui/` 保持由 `shadcn` CLI 只读托管，禁止手工改写。
