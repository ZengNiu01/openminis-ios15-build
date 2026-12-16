# Runtime identity handoff（主线程独占文件，不由构建子任务修改）

新权威身份在 `Packaging/MinisDevKit/profiles.json`。

请主线程在保留原逻辑的前提下同步：

```swift
AppProtocol.serviceName == "com.zengniu.minis.devkit.service"
AppProtocol.clientEntitlement == "com.zengniu.minis.devkit.client"
AppProtocol.clientPaths == ["/Applications/ZengniuMinis.app/ZengniuMinis"]
DataFolder.bundleIdentifier == "com.zengniu.minis.devkit"
```

`DevelopmentRuntime.swift` 的 connect/health 两处服务 guard 必须同步；`DevelopmentCenterView.swift` 的服务状态文案可使用 `AppProtocol.serviceName`，不要继续旧端点。`DevelopmentProjectFiles.swift` 的 scope guard 已由构建子任务仅单行更新。

**还有主应用既存硬编码，不能只改 DevelopmentRuntime guard。** 构建子任务遵守“不得修改其他 UI”的文件所有权，不修改这些文件。完整位置和行号在 `runtime-identity-pending.json`，重新生成：

```sh
python3 tools/build-identity.py --runtime-audit --output docs/verification/integration-20261208/runtime-identity-pending.json
```

需按精确 namespace 映射，不要全树替换或更改第三方源码 provenance：

- `com.openminis.app` → `com.zengniu.minis.app`（含 iCloud、App Group、keychain service、BGTask、FileProvider domain、Darwin notification；旧存储迁移必须不读取/导入原应用）
- `group.com.openminis.app` → `group.com.zengniu.minis.app`
- `dev.openminis.devkit` → `com.zengniu.minis.devkit`（仅实际应用/引擎运行时身份；保留第三方内置模板 ID、协议 schema、审计样例和防护名单）
- `minis-mcp://oauth/callback` 系统 OAuth 回调 → `zengniu-minis-mcp://oauth/callback`
- `com.openminis.app://...` 系统 OAuth 回调 → `com.zengniu.minis.app://...`
- 系统注册的分享/外部 deeplink scheme 是 `zengniu-minis`。`Shared/DeepLinkRouter.swift` 需接收该 scheme；应用浏览器私有资源 `minis://` 和 guest 内命令可保留，因它们在独立 app 的 guest filesystem 内，并非设备全局命令。**不要把所有 minis:// 内部资源 URL 盲替换。**

特别检查 `MinisApp.swift` 中 FileProvider 清理：旧 `contains("com.openminis")` 可能删除原应用的 FileProvider domain，必须限制到新应用前缀，不能保留旧域的清理。

未同步前 `--runtime-audit` 会明确失败；基础 build/install 静态链测试不等于 runtime 身份迁移完成，也不是 Xcode 或设备验收。
