# Rubric 整体架构设计文档

> **状态**：Phase 2（2A + 2B 标准 PDF 标记与专注阅读体验）已落地并验证（v2.0）
> **目标平台**：macOS 15.0+（Sequoia 及以上，原生兼容 macOS 26 Liquid Glass；Swift 6.0 严格并发）
> **核心技术栈**：SwiftUI + AppKit (`PDFKit` / `Translation` / `DictionaryServices` / `WKWebView`) + Next.js CLI (`output: 'export'`) + `shadcn/ui` + A2A Protocol v1.0 (`@a2a-js/sdk@1.3.0`) + 本地 `agy` CLI

---

## 1. 产品定位与核心目标

**Rubric** 是一款面向 **PDF 电子书与学术论文深度阅读** 的 macOS 原生工具。Phase 1 聚焦三个核心基础能力并打通端到端闭环：

1. **macOS 原生 PDF 阅读**：基于 SwiftUI + PDFKit，提供极速矢量渲染、目录大纲/缩略图导航、多窗口/原生标签页阅读，以及针对双栏学术论文优化的选区断词清洗与坐标定位。
2. **基于 A2A 协议的 WebView Agent 对话**：在原生右侧 `.inspector` 中嵌入 `WKWebView`，前端用 Next.js CLI + `shadcn/ui` 构建高质量流式对话与学术 Markdown/LaTeX 渲染；通信层严格遵循 **A2A（Agent2Agent）协议**，底层由 macOS 原生适配器直接调用本机 **`agy` CLI** 执行（零额外服务端部署，同时保留连接任意远端 A2A Agent 的扩展性）。
3. **系统级 + Agent 分层翻译**：单词走系统词典 0ms 即时查词，常规段落走 macOS 原生 `Translation` 框架离线快译，复杂学术段落/长难句/公式一键发送给 Agent（`agy`）深度解析。

---

## 2. 关键技术调研与架构决策

### 2.1 WebView 选型：`WKWebView` (`NSViewRepresentable`) vs SwiftUI 原生 `WebView`
Apple 在 WWDC 2025（macOS 26）引入了原生 SwiftUI `WebView` / `@Observable WebPage` / `URLSchemeHandler`，但针对本项目的混合强交互需求，存在关键限制：
- 原生 `WebPage` 支持 Swift → JS（`callJavaScript`），但**尚未直接暴露 `WKScriptMessageHandler` 机制**用于事件驱动的 JS → Swift 异步回传。
- 本项目最低目标版本定为 **macOS 15.0+**（以覆盖 Apple 原生 `Translation` 框架的广泛装机量）。

**决策**：采用 `NSViewRepresentable` 封装 `WKWebView`，结合 `WKScriptMessageHandlerWithReply`（原生 Promise 异步 RPC）与 `WKURLSchemeHandler` 加载本地静态包；通过 Swift `WebBridgeProtocol` 抽象隔离，未来随时可平滑升级。

### 2.2 Apple HIG 与 macOS 桌面级设计规范
- **三段式自适应布局**：`NavigationSplitView`（左侧文库/目录大纲/缩略图）+ 中间 Edge-to-Edge `PDFView` 阅读画布 + 右侧 `.inspector(isPresented:)`（Agent 对话 WebView）。在 macOS 26 上自动继承系统 **Liquid Glass** 悬浮材质。
- **内容与控制层分离**：绝不对 PDF 纸张画布叠加毛玻璃或重背景装饰，所有系统材质仅用于工具栏、侧栏、检查器和悬浮操作条。
- **单窗口专注阅读、外部文件打开与窗口复用**：主场景使用单 `WindowGroup("Rubric", id: RubricSceneID.main)`（配置 `.handlesExternalEvents(matching: [])` 防止外部事件额外拉起空白窗口）+ `RootWorkspaceView` 在同一窗口内无缝切换「文库 ↔ 阅读器」，顶部导航栏提供「返回文库」（`⌘L`），切换前自动刷盘批注并清理 `agy` 进程；由 `RubricAppDelegate`（`application(_:open:)`）与 `ExternalDocumentRouter` 统一接管访达右键「打开方式」、双击 PDF 或拖入 Dock 图标事件——冷启动直接单窗口进入阅读器，已运行时优先聚焦已打开该文档的窗口或复用当前窗口切换文档，无存活窗口时按需唤起单窗口并打开目标 PDF；内置 `⌘F`、`⌘+`/`⌘-`、`⌃⌘S`、`⌥⌘I`、`⌘T`、`⌘L` 等系统级快捷键（用户仍可通过 `⌘N` 按需新建独立窗口）。
- **无打断微交互**：选中 PDF 文本后在选区附近弹出轻量悬浮胶囊（`[ 查词 ] [ 翻译 ] [ 问 Agent ] [ 高亮 ] [ 复制 ]`），避免模态弹窗打断阅读流。

### 2.3 本地直接调用 `agy` 与 App Sandbox 约束
经实测验证，本机 `agy` CLI（`/opt/homebrew/bin/agy`）采用如下程序化调用约定：
- **流式 NDJSON 模式（Phase 1 已实现）**：使用 `Foundation.Process` 的 `arguments` 数组传参：
  - 首轮（尚未绑定 `agyConversationId`）：`["--output-format=stream-json", "-p=<prompt>"]`（**省略 `--conversation`**，让 `agy` 创建新会话并在 `init`/`step_update`/`result` 中返回 `conversation_id`）。
  - 后续轮次：`["--output-format=stream-json", "--conversation=<agyConversationId>", "-p=<prompt>"]`。
  - **关键参数陷阱**：`-p` / `--print` 接受可选字符串参数，必须使用 `-p=<prompt>`；若写成 `-p --no-server "prompt"` 会触发 exit code 2。默认不传 `--no-server`（可在设置中切换），以便复用本地常驻 `agy server` 降低首字延迟。
- **NDJSON 实测事件结构（`AgyNDJSONParser`）**：
  - `init`：`conversation_id`、`init` 元数据。
  - `step_update`：当 `step_update.step_type == "agent_response"` 时，在 `ACTIVE` 与 `DONE` 状态均可能携带非空 `text_delta`；`user_input`、`system_message` 及未知 `event`/`step_type` 均安全忽略。
  - `result`：`status == "SUCCESS"` 时若未收到增量分片则回退读取 `result.response` 并结束流；`status == "ERROR"` 时提取 `result.error`。若历史 `--conversation` 失效（`"conversation \"...\" not found"`），`A2ALocalAgyAdapter` 自动清除旧绑定并无参重试一次。
- **标准 ACP 演进接口（Phase 2）**：预留 `agy acp --stdio` 常驻进程接口以便后续平滑升级。

> [!IMPORTANT]
> **macOS App Sandbox 决策**：因为应用需要直接通过 `Foundation.Process` 启动本机 `agy` CLI 并复用 `~/.gemini/` 登录态与配置，macOS 工程默认配置 **Non-Sandboxed**（`Rubric/Rubric.entitlements` 中 `com.apple.security.app-sandbox = false`，且 `ENABLE_APP_SANDBOX = NO`），面向本地构建与签名分发。严格禁止通过 Shell 字符串拼接（`sh -c`）执行命令，全部采用 `Process.arguments` 参数数组防注入。

---

## 3. 系统总体架构

### 3.1 分层架构图

```mermaid
flowchart TB
    subgraph NativeApp["macOS Native App (SwiftUI + AppKit)"]
        direction TB
        Layout["SwiftUI Shell (NavigationSplitView + .inspector + FloatingBar)"]
        PDF["PDF Engine (RubricPDFView + AcademicTextCleaner + CoordinateMapper)"]
        Trans["Translation Engine (DCSCopyTextDefinition + TranslationSession)"]
        Store["SwiftData Persistence (DocumentRecord / Annotation / TranslationCache)"]
        Bridge["WebView Bridge (LocalSchemeHandler + WKScriptMessageHandlerWithReply)"]
        Adapter["A2A Local Adapter (A2ALocalAgyAdapter + AgyNDJSONParser)"]
    end

    subgraph WebPanel["Agent Chat WebView (Next.js Static Export + shadcn/ui)"]
        direction TB
        UI["shadcn/ui Primitives (ScrollArea / Card / Button / Textarea / Markdown+KaTeX)"]
        State["Client State (Quote Chips / Active Session / Theme Sync)"]
        A2ASDK["A2A v1.0 Client (@a2a-js/sdk ClientFactory + createBridgeFetch)"]
        BridgeJS["Typed JS Bridge SDK (RubricBridge)"]
    end

    subgraph LocalRuntime["Local Machine Runtime"]
        AgyCLI["agy CLI (--output-format=stream-json -p=...)"]
        AgyServer["agy server (Shared Local Daemon)"]
    end

    Layout --> PDF
    Layout --> Trans
    Layout --> Bridge
    PDF <--> Store
    Trans --> Store
    Bridge <--> BridgeJS
    BridgeJS <--> State
    State <--> UI
    State <--> A2ASDK
    A2ASDK <--> BridgeJS
    Bridge <--> Adapter
    Adapter <-->|"Process stdin/stdout NDJSON"| AgyCLI
    AgyCLI -.->|"Attach (Low Latency)"| AgyServer
```

### 3.2 核心链路时序：划词提问 / 复杂段落精译 → A2A → 本地 `agy` → 点击引用跳回 PDF

```mermaid
sequenceDiagram
    actor User as 用户
    participant PDF as Native PDFView
    participant Bridge as Swift Bridge
    participant Web as Next.js (shadcn/ui)
    participant Adapter as A2ALocalAgyAdapter
    participant Agy as Local agy CLI

    User->>PDF: 选中论文段落，点击「问 Agent」或「AI 精译」
    PDF->>PDF: AcademicTextCleaner 清洗断词 + 提取页码/坐标
    PDF->>Bridge: pushEvent("context.attachQuote", quotePayload)
    Bridge->>Web: 注入选区引用卡片至 PromptInput
    User->>Web: 发送问题（或自动触发精译提示词）
    Web->>Bridge: A2A v1.0 JSON-RPC SendStreamingMessage (via createBridgeFetch)
    Bridge->>Adapter: 接收标准 A2A Request (含 contextId & DataPart)
    Adapter->>Agy: 启动 agy --output-format=stream-json [--conversation=<convId>] -p=<prompt>
    loop NDJSON 实时流转换
        Agy-->>Adapter: stdout NDJSON (init / step_update agent_response text_delta / result)
        Adapter-->>Bridge: 封装为带请求 id 的 A2A v1.0 SSE (statusUpdate / artifactUpdate)
        Bridge-->>Web: pushEvent("a2a.streamEvent", sseFrame)
        Web->>Web: shadcn 组件流式渲染 Markdown + LaTeX
    end
    User->>Web: 点击回答中的页码角标 [p.4]
    Web->>Bridge: RubricBridge.invoke("pdf.jumpTo", { page: 4, rects })
    Bridge->>PDF: 平滑滚动至第 4 页并闪烁高亮区域
```

---

## 4. 核心模块详细设计

### 4.1 模块一：macOS 原生 PDF 阅读器（`PDFEngine`）

- **文档库与文件访问**：
  - 支持拖拽导入与 `NSOpenPanel` 打开本地 PDF。
  - 通过 SwiftData 记录文档元数据（标题、作者、页数、SHA256、上次阅读页码、缩放比例），存储文件 URL 与 Bookmark 数据，不冗余拷贝大体积 PDF 文件。
- **自定义 `RubricPDFView: PDFView`**：
  - 覆写 `menu(for:)` 注入原生右键菜单项：「查词」「系统翻译」「发给 Agent」「高亮」。
  - 监听 `.PDFViewSelectionChanged`（带防抖）生成 `PDFSelectionContext`（包含 `rawText`、`cleanedText`、`pageIndex`、`pageBounds`、`viewBounds`）。
  - 提供命令句柄 `PDFNavigator` 支持外部触发跳转（`go(to:)`）、瞬态高亮闪烁动画、按页提取纯文本、提取 `PDFOutline` 目录树。
- **学术论文专项优化（`AcademicTextCleaner`）**：
  - 基于 `selection.selectionsByLine()` 的几何矩形（X 坐标列判断 + Y 行距阈值）识别双栏论文中的自然段落。
  - 自动还原行尾连字符断词（如 `trans-\nformer` → `transformer`），合并段内硬换行，同时保留真正段落分隔和列表项。
- **坐标系映射（`CoordinateMapper`）**：
  - 统一将 PDF Page Space（左下角原点）与 `NSView` 坐标系之间的转换委托给 `PDFView.convert(_:from:)` / `PDFView.convert(_:to:)`，并提供 `[x, y, width, height]` 数组序列化及 1-based ↔ 0-based 页码索引校验与夹紧，确保悬浮操作条、查词 Popover 及引用回跳高亮像素级精准。

### 4.2 模块二：本地 `agy` 的 A2A 协议适配与 WebView 对话

#### 为什么前端依然坚持标准 A2A 协议？
1. **前后端彻底解耦**：WebView 侧使用官方 **`@a2a-js/sdk@1.3.0`**（A2A Protocol v1.0：`ClientFactory`、`DefaultAgentCardResolver`、`JsonRpcTransportFactory`）消费标准 Agent Card 与 JSON-RPC 2.0 / SSE 流，完全不感知底层是本地 `agy` CLI 还是远端 HTTP Agent。
2. **本地即开即用 + 远端无缝扩展**：默认路由指向内置 `local-agy` Agent（通过 Swift `A2ALocalAgyAdapter` 驱动本机 `agy`），未来随时可在设置中新增任意远端 A2A URL，前端代码零改动。
3. **无 CORS 与凭证安全**：WebView 内 `@a2a-js/sdk` 注入自定义 `createBridgeFetch` 适配器，所有请求经由 `RubricBridge` 交由 Swift 路由（本地走 `A2ALocalAgyAdapter`，远端走 `URLSession`），彻底规避自定义 URL Scheme 的跨域问题。

#### `A2ALocalAgyAdapter` 设计要点
- **虚拟 Agent Card（A2A v1.0）**：响应 `GET /.well-known/agent-card.json`（兼容 `/.well-known/agent.json`），返回符合 v1.0 Schema 的 `supportedInterfaces`（`url: "https://rubric-a2a.local"`, `protocolBinding: "JSONRPC"`, `protocolVersion: "1.0"`）、`capabilities: { streaming: true, pushNotifications: false, extensions: [] }`、`defaultInputModes`、`defaultOutputModes` 及技能列表（`paper-qa`、`academic-translate`、`explain-formula`）。
- **JSON-RPC 方法与 SSE 契约（A2A v1.0）**：
  - 处理 `SendStreamingMessage`（通过 `a2a.streamStart` + `a2a.streamEvent` SSE 帧）以及 `CancelTask` / `SendMessage`（通过 `a2a.fetch`）。
  - 每条 SSE `data:` 帧均回显原 JSON-RPC 请求 `id`，并输出 v1.0 `StreamResponse` 结构（`statusUpdate` 含 `TASK_STATE_WORKING` / `TASK_STATE_COMPLETED` / `TASK_STATE_CANCELED`，`artifactUpdate` 含 `Part { text, mediaType: "text/markdown" }`）；流内异常发送带原 `id` 的 JSON-RPC `error` 帧以便 `@a2a-js/sdk` 正常拒绝 Promise。
- **会话映射（A2A `contextId` ↔ `agy --conversation`）与失效恢复**：
  - 每个 PDF 文档绑定默认 `contextId`（存入 `DocumentRecord.a2aContextId`）。首轮不传 `--conversation`，记录 `agy` 返回的 `conversation_id` 并写回 `DocumentRecord.a2aContextId`（同时推送 `document.changed`）；后续轮次传入 `--conversation=<id>`。若遇到过期会话报错（`conversation "..." not found`），自动清除旧映射并无参重试一次。
- **PDF 上下文注入**：
  - 解析 A2A v1.0 `Message.parts` 中的结构化 `DataPart`（`{ data: { type: "pdf_context", docId, title, page, rects, text, mode }, mediaType: "application/json" }`），组装为带明确引用标记的结构化 Prompt，约束 Agent 使用 `[p.N]` 格式标注 1-based 出处页码。
- **双路径任务取消**：同时按 `streamId` 与 `taskId` 追踪运行中的任务。收到 `CancelTask`（返回单 `L` 的 `TASK_STATE_CANCELED`）、`a2a.streamCancel`（含 `AbortSignal` 在 `taskId` 尚未返回前的早期取消）或窗口关闭 `teardown()` 时，Swift 立即向对应 `Process` 发送 `SIGINT`（超时 1.2s 后升级 `SIGTERM`）并清理句柄。

#### WebView 前端工程（Next.js CLI + shadcn/ui）
- 脚手架：`pnpm create next-app`（Next.js 16 App Router + TypeScript + Tailwind CSS v4）+ `pnpm dlx shadcn@latest init`
- 直接使用 **shadcn/ui** 原生组件（`badge`、`button`、`card`、`collapsible`、`dropdown-menu`、`scroll-area`、`separator`、`textarea`、`tooltip`）在 `src/components/chat/` 中组合聊天界面，搭配 `react-markdown` + `remark-math` + `rehype-katex` + `katex` 实现论文数学公式渲染。
- **只读托管约束**：`src/components/ui/` 仅通过 `shadcn` CLI 增删更新，禁止手动修改源码（样式定制走 `globals.css` Token，业务扩展走外层 Wrapper 组件），由根 `AGENTS.md` 统一约束，并以 `pnpm dlx shadcn@latest diff` 校验漂移。
- **双模式加载与 `LocalSchemeHandler`**：
  - **Debug**：`WKWebView` 加载 `http://localhost:3000`（`Info-Debug.plist` 启用 `NSAllowsLocalNetworking`），不可达时自动回退内置 `rubric-app://localhost/index.html`。
  - **Release**：`./scripts/sync-web-bundle.sh` 执行 `next build` 静态导出至 `out/` 并同步到 `apps/apple/RubricResources/web-bundle/`（作为 Xcode `folder` 引用保留 `_next/static/` 目录层级，嵌入 `.app/Contents/Resources/web-bundle/`），由 `LocalSchemeHandler`（`rubric-app://localhost/`）以 `standardizedFileURL` 路径边界校验提供服务，显式映射 `.html`/`.js`/`.css`/`.json`/`.svg`/`.woff2`/`.woff`/`.ttf` 等 KaTeX 字体与资源 MIME 类型，并追踪已停止的 `WKURLSchemeTask`。
- **原生视觉融合**：`webView.setValue(false, forKey: "drawsBackground")`，Web 根背景透明；字体优先 `-apple-system, "SF Pro Text"`；实时监听 Swift 推送的 `theme.changed` 同步明暗模式与系统强调色。

### 4.3 模块三：系统自带 + Agent 分层翻译（`TranslationEngine`）

不引入任何第三方商业翻译 API Key，充分利用 macOS 原生能力 + 本地 `agy`：

| 场景 | 触发方式 | 执行引擎 | 展示形式 |
| :--- | :--- | :--- | :--- |
| **单词/短语查词** | 双击单词 / 选中 1~3 词点击「查词」 | macOS 原生 `DictionaryServices` (`DCSCopyTextDefinition`) | 选区旁紧凑原生 Popover（0ms 离线、含发音按钮 `AVSpeechSynthesizer`） |
| **常规句子/段落翻译** | 选中多词/段落点击「翻译」或 `⌘T` | macOS 15+ 原生 `Translation` 框架（`.translationTask(configuration)` 获取 `TranslationSession`）+ `TranslationCache` 优先命中 | 选区旁轻量译文卡片（免费离线、先查缓存不触发无效系统下载弹窗、不打断阅读） |
| **复杂学术段落 / 长难句 / 公式** | 译文卡片点击「交给 Agent 精译」或悬浮条直接点「问 Agent」 | 自动展开右侧 `.inspector`，经由 A2A 协议发给本地 **`agy`** | 流式学术精译 + 专业术语解释 + 句子结构拆解，可继续追问 |

> **macOS 15.0+ 部署约束说明**：`TranslationSession(installedSource:target:)` 与 `session.cancel()` 属于 macOS 26.0+ API，因此在 `MACOSX_DEPLOYMENT_TARGET = 15.0` 下必须通过 SwiftUI `.translationTask(configuration)` 传入 `TranslationSession.Configuration` 获取 `TranslationSession` 实例；`TranslationCoordinator` 在创建或 `invalidate()` 配置前先按规范化文本与语种哈希查询 SwiftData `TranslationCache`，命中缓存时直接展示译文，并对 macOS 15.0+ `TranslationError` 提供一键回退「交给 Agent 精译」。

### 4.4 模块四：标准 PDF 标记与专注阅读体验（Phase 2，对标 Preview / PDF Expert）

定位为**替代 macOS 预览（Preview.app）与 PDF Expert 的日常高频阅读与标记场景**，严格聚焦阅读，**不做**格式转换、页面裁剪、合页/拆页/删页/旋转、OCR、表单填写、电子签名及自由涂鸦矢量编辑。

#### 1. 存储策略：标准 PDF 批注原地写回（与 Preview / PDF Expert 100% 互通）
- **标准 ISO PDF 批注本体**：所有高亮（`.highlight`）、下划线（`.underline`）、删除线（`.strikeOut`）与独立便签（`.text`）均以标准 `PDFAnnotation` 直接存在于 `PDFDocument` 中；批注附注统一写入标准 `annotation.contents` 字段。
- **多行精确 `quadrilateralPoints`**：跨行文本标记通过 `selection.selectionsByLine()` 计算每行矩形，按 Z-pattern（TopLeft、TopRight、BottomLeft、BottomRight，坐标相对于 `annotation.bounds.origin`）生成**每页单个 `PDFAnnotation`**；跨页选区自动按页拆分。
- **原子原地写回与哈希同步**：批注变更后触发防抖异步原子写回（先写入同目录/临时文件，再通过 `FileManager.replaceItemAt` 原子替换原文件，防止半写入损毁），并支持 `⌘S` 立即保存及关闭窗口前刷盘；每次写回成功后自动重新计算并更新 `DocumentRecord.fileHash`，保持 SwiftData 文档去重一致。
- **既有批注无缝兼容**：打开任意 PDF 时，直接扫描并展示文档中已有的标准 `.highlight`/`.underline`/`.strikeOut`/`.text` 批注（包括此前在 Preview / PDF Expert 中所做标记），支持同等编辑、删改与发给 Agent；对 Phase 1 遗留的 SwiftData `AnnotationRecord` 在首次打开时做一次性无损迁移写入 PDF 后清理旧记录。

#### 2. 标记交互（Preview 肌肉记忆 + PDF Expert 顺手细节）
- **5 色经典色盘**：黄、绿、蓝、粉、紫（朱红），与 Preview / PDF Expert 色感一致。
- **工具栏「连续标记开关」（Preview 同款）**：有选区时点击直接应用/切换标记，无选区时点击开关连续标记模式（`Esc` 或再次点击退出）；下拉菜单采用 Preview 同款扁平列表（5 色彩色圆点高亮 / 下划线 / 删除线），有选区时选择即刻应用。
- **零叠加去重与合并（对标 Preview）**：同类型标记（高亮/下划线/删除线）绝不叠加变深——同色重复应用支持切换移除（连续拖选模式下保持单层不重复），同色扩展/重叠自动按行合并为单个无重叠批注，异色覆盖自动替换或按行裁剪保留未覆盖部分并继承附注，全程单步 `UndoManager` 可撤销；不同类型（如高亮 + 下划线）可正常共存。
- **划词悬浮条与右键菜单**：划词悬浮条提供 5 色快速高亮圆点 + 下划线 + 删除线 + 加批注 + 查词/翻译/问 Agent/复制；快捷键对齐 Preview（`⌃⌘H` 高亮、`⌃⌘U` 下划线、`⌃⌘K` 删除线）；左键单击高亮文本不弹出遮挡阅读的弹窗，右击已有标记直接在一级菜单换色、一键移除或打开附注编辑气泡，左键点击便签图标直接打开附注编辑气泡。
- **撤销与重做**：接入 `UndoManager`（`⌘Z` / `⇧⌘Z`）覆盖新增、改色、切类型、改附注、删除批注。

#### 3. 高频阅读辅助与导出
- **左侧栏 4 视图**：`目录` | `缩略图` | `批注`（按颜色/类型筛选、搜索、点选跳转高亮、删除、一键发给 Agent 总结全文批注）| `书签`（`BookmarkRecord` + `⌘D` 收藏当前页、支持重命名）。
- **排版与历史导航**：`⌘1` 单页 / `⌘2` 单页连续 / `⌘3` 双页连续（及封面双页选项）、`⌘0` 实际大小、`⌥⌘G` 页码直跳、`⌘[` / `⌘]` 阅读历史后退/前进（点击目录/引用/书签跳转后一键返回正文）。
- **护眼阅读纸色模式**：原色 / 柔和暖纸（Sepia）/ 暗色阅读（仅作用于 PDF 纸张色彩呈现，严禁对 PDF 画布叠加毛玻璃模糊）。
- **实用导出**：一键导出 **Markdown 读书笔记**（按页码整理摘录、标记颜色与附注）以及 **导出带标准批注的 PDF 副本**。

---

## 5. 跨端 Bridge 通信契约（`RubricBridge`）

所有类型定义统一维护在 `packages/bridge-schema/`，由 Swift `Codable` 与 TypeScript 严格镜像：

### 5.1 JS → Swift（`WKScriptMessageHandlerWithReply` 异步 RPC）
| 方法名 | 入参 | 返回值 | 用途 |
| :--- | :--- | :--- | :--- |
| `pdf.jumpTo` | `{ page: number, rects?: number[][], flash?: boolean }` | `{ ok: boolean }` | 点击引用角标跳转 PDF 并闪烁高亮 |
| `pdf.getMetadata` | `{}` | `DocumentMetadata \| null` | 获取当前打开文档基础信息（含 `a2aContextId?`） |
| `pdf.getPageText` | `{ pages: number[] }` | `{ texts: Record<string, string> }` | 按需读取指定 1-based 页纯文本（十进制页码字符串键） |
| `pdf.getOutline` | `{}` | `{ items: OutlineItem[] }` | 获取文档目录结构 |
| `a2a.fetch` | `{ agentId: string, path: string, method: "GET" \| "POST", headers?: Record<string, string>, body?: string }` | `{ status, headers, body }` | A2A 单次请求（Agent Card、`CancelTask`、`SendMessage`） |
| `a2a.streamStart` | `{ streamId: string, agentId: string, body: string, headers?: Record<string, string> }` | `{ started: boolean }` | 发起 A2A `SendStreamingMessage` 流式任务 |
| `a2a.streamCancel` | `{ streamId: string, taskId?: string }` | `{ cancelled: boolean }` | 中止流式任务与 `agy` 子进程（支持 `taskId` 未返回前早期取消） |
| `app.getInitialState` | `{}` | `{ colorScheme, accentHex, activeAgentId, docMeta }` | WebView 首屏初始化状态 |
| `app.openExternalURL` | `{ url: string }` | `{ ok: boolean }` | 交由 macOS 默认浏览器打开外链（仅限 `http`/`https`） |

### 5.2 Swift → JS（事件推送 `window.__rubricReceiveEvent`）
- `theme.changed`：`{ colorScheme: "light" | "dark", accentHex: string }`
- `document.changed`：`{ docId, title, pageCount, currentPage, a2aContextId? } | null`
- `context.attachQuote`：`{ text, page, rects, mode: "ask" | "deep_translate" | "explain" }`
- `a2a.streamEvent`：`{ streamId, kind: "data" | "done" | "error", payload?: string, message?: string }`

---

## 6. 数据模型设计（SwiftData + 标准 PDF 批注）

- **标准 PDF 批注（文件内原生存储）**：高亮、下划线、删除线与便签直接以标准 ISO `PDFAnnotation` 存储在 PDF 文件内（`contents` 存附注、`quadrilateralPoints` 存多行几何边界），实现与 Apple Preview / PDF Expert 100% 互通。
- **`DocumentRecord`**：`id (UUID)`、`title`、`author`、`fileURLString`、`bookmarkData (Data)`、`fileHash (SHA256，原子写回批注后同步更新)`、`pageCount`、`lastPageIndex`、`lastScaleFactor`、`lastOpenedAt`、`a2aContextId (String?)`
- **`BookmarkRecord`**：`id (UUID)`、`documentId (UUID)`、`pageIndex`、`title`、`createdAt`
- **`AnnotationRecord`（Phase 1 遗留兼容表）**：保留模型用于无缝启动与一次性将旧版仅存于 SwiftData 的高亮迁移写回 PDF，新批注不再写双轨孤岛。
- **`TranslationCache`**：`hashKey (Unique)`、`sourceText`、`translatedText`、`sourceLang`、`targetLang`、`updatedAt`
- **`AgentEndpoint`**：`id (String)`、`name`、`kind ("local_agy" | "remote_a2a")`、`baseURL (String?)`、`agyModel (String?)`、`agyEffort (String?)`、`isDefault (Bool)`

---

## 7. Monorepo 工程目录结构

```text
rubric/
├── AGENTS.md                           # 项目级 Agent 规范、硬约束与已验证命令
├── .gitignore                          # 忽略构建产物、DerivedData 与同步生成的 web-bundle 内容
├── docs/
│   ├── architecture/
│   │   └── overview.md                 # 本文档：整体架构设计
│   └── adr/                            # 重大架构决策记录 (0001 混合桥接, 0002 本地 agy, 0003 协议缝隙与状态机)
├── apps/
│   ├── apple/                          # macOS 原生 SwiftUI + AppKit 工程 (macOS 15+)
│   │   ├── Rubric.xcodeproj/           # Xcode 16+ (objectVersion=77, PBXFileSystemSynchronizedRootGroup)
│   │   ├── Rubric/
│   │   │   ├── App/                    # RubricApp 入口、RubricAppDelegate/ExternalDocumentRouter、RootWorkspaceView、WindowLifecycleObserver、RubricDesignSurfaces
│   │   │   ├── Core/                   # FileHashing (SHA-256)、NSColor+RubricHex、ObserverTokenBag、RubricErrorBanner（跨模块公共底座）
│   │   │   ├── Persistence/            # RubricModels (SwiftData 5 张表：DocumentRecord/BookmarkRecord/AnnotationRecord/TranslationCache/AgentEndpoint)
│   │   │   ├── Features/
│   │   │   │   ├── Library/            # DocumentImporter, LibraryView, LibraryDocumentCard, LibraryPresentationModels, LibraryThumbnailCache, LibrarySidebarView
│   │   │   │   ├── Reader/             # ReaderWorkspaceSession, ReaderWorkspaceView, ReaderWindowCoordinator, ReaderDocumentSessionLoader, ReaderSearchController, ReaderToolbarContent, ReaderCommands, ReaderAuxiliaryViews, ReaderExportAndBookmarkServices, ReaderSidebarView, ReaderAnnotationsSidebarTab, PDFSearchOverlayView, AnnotationEditPopover, GoToPageSheet
│   │   │   │   ├── PDFEngine/          # RubricPDFView, RubricNSView(+ContextMenu), PDFNavigator(+TextAndOutline), PDFInteractionModels, PDFAnnotationModels/Engine/Controller(+MarkupResolution/+Persistence), PDFLineIntervalGeometry, PDFAtomicWriter, ReadingHistoryStack, AcademicTextCleaner, CoordinateMapper
│   │   │   │   ├── Translation/        # TranslationLanguageDetector (+TranslationCacheStoring), TranslationCoordinator, DictionaryDefinitionParser, DictionaryLookupService (+DictionaryLookupServing), TranslationPopoverView, SelectionFloatingBar
│   │   │   │   └── Settings/           # RubricSettingsStore, SettingsView (agy 路径/模型/Effort/--no-server、翻译语种)
│   │   │   ├── HybridBridge/           # WebBridgeController (+PDFBridgeServing/+A2ABridgeRouting), WebViewHost, LocalSchemeHandler, BridgeModels, AgyNDJSONParser, AgyProcessExecutor (+ActiveAgyProcessRegistry), A2ALocalAgyAdapter(+Execution/+ProtocolHelpers)
│   │   │   ├── Rubric.entitlements     # Non-Sandboxed (app-sandbox = false)
│   │   │   ├── Info-Debug.plist        # Debug ATS NSAllowsLocalNetworking
│   │   │   └── Info-Release.plist
│   │   ├── RubricResources/
│   │   │   └── web-bundle/             # sync-web-bundle.sh 同步目标 (作为 folder 引用打包进 App Resources)
│   │   └── RubricTests/                # XCTest + Swift Testing 单元测试（TestFixtures, AcademicTextCleaner, CoordinateMapper, A2A/NDJSON, AgyProcessExecutor, LocalSchemeHandler, DocumentImporter, ReaderExportAndBookmarkServices, 合成双栏 PDF, WebBridgeController RPC, TranslationCoordinator, ReaderSearchController, ReaderDocumentSessionLoader, RubricSettingsStore, ExternalDocumentRouter）
│   └── agent-web/                      # Next.js CLI + shadcn/ui 前端工程
│       ├── next.config.ts              # 生产态 output: 'export' + unoptimized images
│       ├── components.json             # shadcn/ui 配置
│       └── src/
│           ├── app/                    # App Router 入口
│           ├── components/
│           │   ├── ui/                 # shadcn/ui CLI 托管原语（只读，禁止手改）
│           │   └── chat/               # ChatWorkbench, chat-reducer, session-transitions, use-bridge-session, use-agent-chat, AgentHeader, QuoteContextChip, MarkdownMessage (remark-gfm + KaTeX) 等
│           └── lib/
│               ├── bridge/             # Facade (rubric-bridge) + types, event-bus, webkit-bridge, mock-bridge
│               └── a2a/                # @a2a-js/sdk@1.3.0 ClientFactory + createBridgeFetch Adapter
├── packages/
│   └── bridge-schema/                  # @rubric/bridge-schema 跨端契约与运行时校验单一事实源
└── scripts/
    └── sync-web-bundle.sh              # Next.js 静态构建并同步到 macOS App Resources
```

---

## 8. 分阶段落地计划

### Phase 1：MVP 基础闭环（已完成）
1. **工程脚手架**：完成 `packages/bridge-schema`（`@rubric/bridge-schema`）、`apps/agent-web`（`create-next-app` + `shadcn` + `@a2a-js/sdk@1.3.0`）以及无需 `xcodegen` 的原生 `apps/apple/Rubric.xcodeproj`（`objectVersion = 77` + `PBXFileSystemSynchronizedRootGroup`）。
2. **原生 PDF 阅读器**：文档导入与 SwiftData 文库、`NavigationSplitView` 目录大纲与缩略图、`RubricPDFView` 选区监听 + `AcademicTextCleaner` + `CoordinateMapper` + 悬浮操作条。
3. **系统翻译闭环**：接入 `DCSCopyTextDefinition` 查词卡片 + `.translationTask` `TranslationSession` 段落翻译卡片 + `TranslationCache` 优先命中 + 「交给 Agent 精译」回退入口。
4. **混合桥接与 WebView**：实现 `WebViewHost`（Debug `localhost:3000` 热更新 / Release `LocalSchemeHandler`）、`RubricBridge` 双向 RPC 与主题/强调色实时同步。
5. **A2A v1.0 + 本地 `agy` 联调**：实现 `AgyNDJSONParser` 与 `A2ALocalAgyAdapter`，跑通「划词提问 → 流式渲染 Markdown/KaTeX 公式 → 点击 `[p.N]` 跳回 PDF 高亮」及 `CancelTask` / 窗口关闭进程清理。

### Phase 2：标准 PDF 标记与日常阅读体验（已完成）
- **2A 核心标记闭环**：标准 `PDFAnnotation`（高亮/下划线/删除线/便签 + 多行 Z-pattern `quadrilateralPoints` + 跨页拆分）零叠加去重/合并/裁剪（同色切换移除或合并、异色替换或裁剪，单步撤销）、原子原地写回（`FileManager.replaceItemAt`）与 `DocumentRecord.fileHash` 同步（自动剥离瞬态闪亮/悬停高亮）、既有 PDF 批注读取与旧版 SwiftData `AnnotationRecord` 一次性无损迁移（写回成功后再清理旧记录）、Preview 同款工具栏标记按钮与扁平下拉、划词悬浮条与右键一级菜单（`⌃⌘H`/`⌃⌘U`/`⌃⌘K`/`⌘S`）、`UndoManager` 撤销重做（`⌘Z`/`⇧⌘Z`）、左侧栏 4 视图（`目录` | `缩略图` | `批注` | `书签` + `BookmarkRecord`）与 Agent 总结联动。
- **2B 高频阅读辅助**：`⌘1`/`⌘2`/`⌘3` 单双页与封面双页模式（`displaysAsBook`）、`⌘0` 实际大小、适应窗口、`⌥⌘G` 页码直跳弹窗、`⌘[`/`⌘]` 阅读历史后退/前进（含目录/书签/批注/搜索/Agent `[p.N]` 引用跳转）、护眼纸色模式（原色/暖纸/暗色 Core Image 色彩滤镜，无模糊材质）、Markdown 读书笔记导出与带批注 PDF 副本导出。

### Phase 3：学术深度增强（后续规划）
- 框选论文图表/公式截图，通过 A2A `FilePart` 发起多模态解析
- 切换至 `agy acp --stdio` 常驻进程以进一步降低多轮交互延迟
- 全文检索索引与 BibTeX 元数据解析
- 扩展添加任意远端 A2A Agent 节点
