# ADR 0002: Non-Sandboxed 本机 `agy` CLI 进程适配策略

- **状态**：已采纳（Accepted）
- **日期**：2026-12-25
- **关联模块**：`apps/apple/Rubric/Rubric.entitlements`、`apps/apple/Rubric/HybridBridge/AgyProcessExecutor.swift`、`apps/apple/Rubric/HybridBridge/A2ALocalAgyAdapter.swift`

## 背景（Context）

Rubric 面向本地开发者与科研阅读者，希望实现“零额外后端服务部署、开箱即用”的本地 Agent 体验，直接复用用户本机已安装的 `/opt/homebrew/bin/agy` CLI 与 `~/.gemini/` 登录态及配置。

在 macOS App Sandbox 下，应用无法任意执行 `/opt/homebrew/bin/agy` 并继承用户主目录中的 CLI 凭证和常驻 `agy server` 连接。

## 决策（Decision）

1. **关闭 App Sandbox**：macOS 工程默认配置 `com.apple.security.app-sandbox = false`（`ENABLE_APP_SANDBOX = NO`），定位为本地构建与签名分发（不走 Mac App Store 沙盒审核路径）。
2. **禁止 Shell 拼接，严格参数数组传参**：所有 `agy` 调用统一经由 `Foundation.Process` 的 `arguments` 数组传参（例如 `["--output-format=stream-json", "-p=<prompt>"]`），**严禁通过 `sh -c` 拼接任何用户输入或文档内容**。
3. **可靠进程生命周期与双路径取消**：`A2ALocalAgyAdapter` 同时按 `streamId` 与 `taskId` 追踪运行中的子进程；在用户点击停止、`CancelTask`、`AbortSignal` 早期取消或窗口关闭 `teardown()` 时，立即发送 `SIGINT`（超时后升级 `SIGTERM`）并回收句柄。
4. **会话绑定与失效自愈**：将 A2A `contextId` 映射至 `agy --conversation=<id>` 并持久化在 `DocumentRecord.a2aContextId`；遇到过期会话错误时自动清除旧绑定并无参重试一次。

## 影响与权衡（Consequences）

- **正向收益**：无需本地常驻后端服务或手动配置第三方 API Key，即可低延迟复用 `agy server`。
- **安全与分发权衡**：
  - 需持续通过单元测试验证命令参数构造、进程终止与外链 URL Scheme 白名单（仅放行 `http`/`https`）；
  - 任何 entitlements 变更必须同步更新本 ADR 与 `docs/architecture/overview.md`。
