# ADR 0003: 跨技术栈模块化边界、纯状态机与协议缝隙设计

- **状态**：已采纳（Accepted）
- **日期**：2026-12-25
- **关联模块**：`apps/agent-web/src/components/chat/`、`apps/apple/Rubric/Features/Reader/`、`apps/apple/Rubric/Features/Translation/`、`apps/apple/Rubric/HybridBridge/`

## 背景（Context）

随着 Phase 1 与 Phase 2 功能落地，SwiftUI 与 Next.js 两侧逐渐出现典型的演进期耦合热点：
- **Next.js**：`ChatWorkbench.tsx`（467 行）同时承载 Bridge 订阅、A2A 连接、流式状态更新与 UI 渲染；`rubric-bridge.ts`（756 行）混杂协议接口、事件总线、WebKit 通道与 Mock 实现。
- **SwiftUI**：`ReaderWorkspaceView.swift`（651 行）直接编排文档加载、搜索状态机与快捷键路由；`RubricSettingsStore.shared` 硬编码 `UserDefaults.standard`；`WebBridgeController` 与 `TranslationCoordinator` 直接依赖具体类型（`PDFNavigator`、`A2ALocalAgyAdapter`、`ModelContext`、`NSWorkspace.shared`、`URLSession.shared`），导致核心业务难以脱离重型系统框架进行单元测试。

## 决策（Decision）

在 SwiftUI 与 Next.js 两侧统一执行三项软件工程原则：

1. **薄视图（Thin View）+ 状态机外置**：
   - **Next.js**：将流式对话状态流转抽离为无框架依赖的纯函数 `chat-reducer.ts`，将外部副作用拆入 `use-bridge-session.ts` 与 `use-agent-chat.ts`（遵循 React 19 `react-hooks/set-state-in-effect`，优先使用派生状态而非在 `useEffect` 内同步 `setState`）；`MarkdownMessage.tsx` 提升静态插件数组并用 `useMemo` + `React.memo` 稳定流式渲染。
   - **SwiftUI**：从 `ReaderWorkspaceView` 抽离 `@Observable ReaderSearchController`（搜索与环形导航状态机）和 `ReaderDocumentSessionLoader`（显式 `ReaderDocumentLoadOutcome` 结果枚举，覆盖缺失文件、损坏 PDF 与旧版批注迁移降级），将 Escape 优先级与会话激活收敛至 `ReaderWindowCoordinator`。
2. **依赖倒置（DIP）与最小协议缝隙（ISP Protocol Seams）**：
   - `RubricSettingsStore` 支持构造函数注入 `UserDefaults`（默认 `.standard`），并注入 `ReaderWindowCoordinator`；
   - `WebBridgeController` 依赖 `PDFBridgeServing`、`A2ABridgeRouting` 以及可注入的 `externalURLOpener` / `remoteHTTPExecutor`，`dispatchRPC` 开放为 `internal` 以支持无 `WKWebView` 单元测试；
   - `TranslationCoordinator` 引入 `TranslationCacheStoring` 与 `DictionaryLookupServing` 协议缝隙，使缓存命中、并发 `jobID` 竞态淘汰与 `TranslationError` 映射可纯内存毫秒级测试。
3. **测试金字塔优先覆盖纯逻辑与协议边界**：
   - 纯函数状态机、事件总线、A2A 协议映射与协调器逻辑使用原生测试框架（Node `node --test` + XCTest）+ 轻量 Fake/Stub 覆盖，避免依赖慢速 UI 测试兜底基础逻辑。

## 影响与权衡（Consequences）

- **正向收益**：
  - 双端核心模块单测总数达到 169+ 项，单用例耗时在 1ms 级，且零污染本机 `UserDefaults` / 文件系统；
  - 每次重构都保持对外 Facade 或默认参数向后兼容，无破坏性 API 变更。
- **维护约定**：
  - 新增复杂交互状态优先落地纯 Reducer（Web）或独立 `@Observable` Controller / Loader（macOS），再接入视图层；
  - 凡涉及系统全局依赖（`UserDefaults`、`NSWorkspace`、`URLSession`、`ModelContext`、`Process`）均通过默认参数或协议缝隙保留可注入入口。
