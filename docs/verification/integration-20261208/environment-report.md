# 工具链 / SDK 与标题余额集成验收报告

日期：2026-12-08（UTC+8）。本报告区分**源码实现、静态验证**与**实际设备运行**；本环境没有 Xcode / Swift 编译器，没有进行 iOS 语义构建、XCTest 执行或真实设备安装/删除。

## 1. 修改边界与入口

主入口为无参 `DevelopmentEnvironmentView()`，由主线程在已有 NavigationStack / 设置 route 中接入。没有修改 DevelopmentOperations、DevelopmentRuntime、DevelopmentCenter 或 DevelopmentAPI，也没有依赖原 Apelin 的 App 单例、Then、SnapKit、Fila 或其 UIViewController 环境。

新增到 `src/ios/DevelopmentKit/`：

- `DevelopmentEnvironmentView.swift`：无参设置入口、已安装记录、真实默认标记、任务导航、共享值/错误/任务 sheet。
- `DevelopmentEnvironmentModel.swift`：独立错误状态的安装记录/catalog/source 刷新、真实请求、任务注册和统一持久历史。
- `DevelopmentEnvironmentLogic.swift`：原生支持性策略、已安装判定、兼容 SDK、重复源身份、结构化事件载荷与原子 seq 归并。
- `DevelopmentEnvironmentCatalog.swift`：Apple 完整 catalog、原生灰度/原因、CLT/Swift/auxiliary 组件选择。
- `DevelopmentEnvironmentSDKSources.swift`：全部原始源状态及 offer / 分支，包含停用源、错误和重复源。
- `DevelopmentEnvironmentDetails.swift`：工具链/SDK 详情、组件、逐项自检、兼容性证据、默认/移除/导出。
- `DevelopmentEnvironmentTasks.swift`：持续 EnvironmentAttach、本地监听重入保护、明确远端取消、真实状态/结果/警告与事件视图。
- `DevelopmentEnvironmentFiles.swift`：只读文件持有、安全 scope、URL 身份核对、统一 inputURL FD 门面、可选已持有 descriptor 优化钩子、隔离 Exports 分享边界。
- `DevelopmentEnvironmentFolderImport.swift`：iOS 文件协调器 `.forUploading` 将用户所选 SDK 文件夹转为临时 ZIP，再通过真实 FD / runtime 确认导入；不假造 inbox 路径。结束清理临时文件。
- `DevelopmentProviderBalance.swift`：订阅 `QuotaStore.shared` 的 9pt provider 余额子视图。

额外只修改获授权的 `Views/Chat/AIChatView/AIChatView+NavigationTitle.swift`：provider·model 同行加入余额；保持速度徽标、thinkingLevelBadge、descender padding 和其它标题结构。等值缓存键纳入实际 provider ID，避免切到同名 provider 时仍绑定旧余额。余额数据变化由子视图的 `@ObservedObject` 独立刷新，不靠标题快照刷新。

测试新增在 `src/ios/DevelopmentKit/Tests/`：

- `DevelopmentEnvironmentTests.swift`（13 个 XCTest 行为/真实 Codable schema 测试，待 Xcode 执行；不要编入 App target）。
- `DevelopmentEnvironmentSourceTests.py`（22 个 Linux 可执行源码/schema/语法回归测试）。
- `DevelopmentEnvironmentBalanceSourceTests.py`（4 个余额订阅/语义/标题排版与语法回归测试）。

## 2. 原 UI 复用依据与实际行为

研究主源 `DevKit/Apelin/Apelin/Interface/Settings/Environment/` 的 ToolchainController、ToolchainCatalogController、ToolchainDetailController、SDKCatalogController、SDKDetailController、EnvironmentTaskController、EnvironmentTaskProgress，以及 TransferOpener / 真实 ApelinProtocol。

- catalog **不隐藏不可安装版本**。以 `ToolchainCatalogProduct.unsupportedReason` 禁用 CLT，单独以 `supportsSwift == true && swiftUnavailableReason == nil` 决定 Swift 选择；分别显示原生原因。没有根据 iOS/CPU/构建 flag 自造兼容性结论。
- 复用原 UI 的当前 retarget / product origin / Swift 自检通过组合判定“已安装”；旧适配方案、原生替代版本、真实组件、自检输出、元数据均显示。
- 默认标记只比较 `toolchainStatus.defaultID`；设置默认后重新读取，不乐观改写默认。SDK 协议不存在全局默认或独立自检，明确解释而不是伪造操作。
- 兼容 SDK 使用原生 `SDKVersionLimit.allows`，另外展示原生推荐/已验证 SDK、Swift SDK、宿主与静态证据，明确“最高可读”不等于所有 Swift 接口均验证。
- `SDKListRequest(includeSources: true, readSources: true)` 读取真实网络 offer。保留原始 URL、branchPrefix、原分支、enabled、note、problem；重复仓库不合并成一个来源。停用源不能触发导入，失败不是空列表。
- SDK 支持原 offer、手动仓库+分支、HTTPS URL、归档文件、用户选中文件夹、原生 inbox。工具链支持 Apple catalog、`.apetc`、真实 `CLTools_Executables.pkg` 的 C 组件；Swift/auxiliary 在 catalog 按原生产品能力选择。
- `.apetc` / `.apesdk` 先发真实 TransferInspectRequest，显示 importable / problems / notes / existingID，再由用户确认 TransferImportRequest。选择来源/路径变化即失效检查。归档不会被伪装为 inbox 路径。

## 3. 任务正确性与权限

- 每个异步 handle 注册后打开任务页，按 `afterSeq` 持续 await `EnvironmentAttachRequest(waitMilliseconds: 20000)`，包括空长轮询批次。
- 原子检查任务 ID、连续 seq、lastSeq 与终态一致性；缺口不会跳游标，错误可从原游标重试。
- 只有 `batch.finished && batch.state.isTerminal` 才认为完整结束；真实 succeeded / failed / cancelled / interrupted 分别显示。终态但未交付完所有事件仍继续读取。
- 捕获 `result` 与 `state.result` 中的真实 toolchain / SDK / export；自检任务成功与“所有用例通过”分开显示。主视图显示阶段、字节/数量、fraction、原生 detail、message、warnings，不只是 JSON 或任务句柄。
- 完整事件页显示 seq、时间、kind 和逐字段实际 payload，保留 install.*、resumed、artifact 等未知/新增事件。最近 2000 条在本地可见，超出数量有明确提示，不伪称全量仍在内存。
- 任务页离开只取消 SwiftUI 本地监听；旧请求返回后通过取消状态/监听 token 丢弃，不能污染快速重开的页面。只有明确点击停止才发送 EnvironmentCancel；确认响应不当作取消终态。
- 所有变更仍经 DevelopmentAPI / 当前 runtime 的权限确认；无直接 service、worker、shell、宿主命令或原 App 旁路。失败不会自动重试安装/删除，先刷新再由用户决定。
- `DevelopmentTaskStore.shared.add(handle, title: title, projectID: nil)` 持久化；模型启动恢复已有 environment handle，最多 100 个，可从环境页或开发中心重开。

## 4. 统一 API / 操作依赖清单

普通请求统一使用主线程提供的 `@MainActor DevelopmentAPI.send<R: OperationRequest>(_:)`；文件请求已接入实际存在的 `send(_:inputURL: URL?)`，没有修改 API。主线程已告知补齐 `transferInspect` 的 FD 白名单及覆盖操作；需要它们随 route 一同集成。

| 真实请求 / operation | 响应及用途 |
| --- | --- |
| ToolchainStatusRequest / toolchainStatus | ToolchainStatusResponse：已安装、defaultID、activeTasks |
| ToolchainCatalogRequest / toolchainCatalog | ToolchainCatalogResponse：完整 Apple 产品与原生支持原因 |
| ToolchainSetupRequest / toolchainSetup | TaskHandle：catalog 选择组件或 CLTools package FD |
| ToolchainSelfTestRequest / toolchainSelfTest | TaskHandle：真实再次自检 |
| ToolchainRemoveRequest / toolchainRemove | TaskHandle：真实移除任务 |
| ToolchainSetDefaultRequest / toolchainSetDefault | Acknowledged：重新读取真实默认 |
| SDKListRequest / sdkList | SDKListResponse：记录、全部源、原始 offer、activeTasks |
| SDKImportRequest / sdkImport | TaskHandle：repository / URL / file FD / inbox |
| SDKRemoveRequest / sdkRemove | Acknowledged：真实删除后重新读取 |
| TransferInspectRequest / transferInspect | TransferInspection：file FD 或 inbox 检查，不当作负载验证成功 |
| TransferImportRequest / transferImport | TaskHandle：已检查的 toolchain / SDK 转移文件 |
| TransferExportRequest / transferExport | TaskHandle：导出，经真实 result 获取文件及 digest |
| EnvironmentAttachRequest / environmentAttach | TaskEventBatch：连续 seq、20 秒长轮询、读取至 finished |
| EnvironmentCancelRequest / environmentCancel | Acknowledged：只请求停止，继续等待真实终态 |

其它依赖：主线程已创建的 `DevelopmentTaskStore.shared.tasks` / `add(_:title:projectID:)`，现有 `RoothideRoot.mobileHome` 与 `DataFolder.exports`，系统 SwiftUI / UniformTypeIdentifiers / Foundation / Darwin。对方所有 mutating 请求继续保留 runtime 的授权，不以本 UI 的确认框代替。

### 文件 API 的边界与可选加强

普通 SDK 归档、CLTools pkg、transfer 文件均直接走 `DevelopmentAPI.send(_:inputURL:)` 的真实 FD；本模块不要求新增必需 API。文件夹默认实现已经完整，不需要主线程额外暂存 API。

保留两个可选 host 覆盖钩子，不安装也可使用默认流程：

```swift
DevelopmentEnvironmentFileBridge.sendWithInput:
    (@MainActor (AppOperation, JSONValue, OwnedDescriptor) async throws -> JSONValue)?
DevelopmentEnvironmentFileBridge.importSDKFolder:
    (@MainActor (URL) async throws -> TaskHandle)?
```

`sendWithInput` 如接入，必须仍走同一 runtime / approval；它可直接使用本模块持有 FD 的 duplicate，完全避免 URL 重开。当前默认 URL API 在每次调用前检查选中文件的 device/inode，随后交主线程门面自行打开 FD；这不是文件内容不可变承诺，也不声称完全消除了 API 重开时的 TOCTOU。若需与原 TransferOpener 一样在检查/导入间严格复用同一 descriptor，可由主线程加受控 `send(_:input:)` 或安装上述钩子；本模块未擅改 API，也未绕开权限。

## 5. 标题余额

`DevelopmentProviderBalance` 与 row2 使用同一 `SessionModelDisplay.resolvedInstanceAndModel` provider ID，实时 `@ObservedObject` 订阅 `QuotaStore.shared` 并复用 `quotaWatch` 的既有刷新节流。只从 prepaidBalance 池展示真实 remaining，使用 `QuotaHeadline` 的多币种选择规则、`QuotaFormat.amount` 原单位与 `QuotaToneRules` 色调；不把窗口百分比/消费上限伪装成余额，不汇率换算、不汇总币种。无 subject、无金额、数据过期等无可用余额时精确显示 **「余额不可用」**。9pt 与 row2 同尺寸；不移除速度/思考徽标，保持原 descender 留白。

## 6. 实际验证与未完成的设备验收

实际执行命令（仓库根目录）：

```sh
python3 src/ios/DevelopmentKit/Tests/DevelopmentEnvironmentSourceTests.py -v
python3 src/ios/DevelopmentKit/Tests/DevelopmentEnvironmentBalanceSourceTests.py -v
```

结果：**22 + 4 = 26 个静态测试全部通过**。日志分别为同目录 `environment-source-tests.log` 与 `environment-balance-tests.log`。tree-sitter Swift 检查覆盖 10 个新增 DevelopmentEnvironment Swift 实现文件、XCTest 文件、余额子视图和修改后的标题文件；这是语法解析，不是 SwiftUI / Foundation API 的类型检查。

13 个 XCTest 已编写，覆盖：原生 CLT/Swift 独立灰度；当前 retarget 与 Swift 自检已安装标记；原生 SDK 上限；重复源与原始分支；HTTPS 输入；seq 重放/进度不等于完成；错误批次原子拒绝；所有终态与 drain flag；state.result 自检失败用例；未知/空载荷字段；全部真实请求 Codable roundtrip；持续 attach；取消 ack 不等于终态；本地取消绝不 cancel 远端。**这些 XCTest 本次未执行，不宣称通过。**

尚需主工程 Xcode / 真机验收：加入 App source / test target 后做 iOS16 编译及无障碍/窄屏检查；验证后台服务不可用及原生灰度设备的实际错误；实际文档提供商文件夹协调 ZIP 行为；真实 catalog/source 网络失败；逐次 runtime 安装/删除/导入确认；安装/自检/导入 success、failed、cancelled、interrupted 的完整事件回放；重开持久任务；切换同名 provider、异币种/过期/无余额的实时标题更新。本次没有执行任何真实设备安装、删除、服务命令或凭证读取。

### 最后一次 API 对照发现（2026-12-07 18:00 UTC）

`DevelopmentOperations+Coverage.swift` 已包含 toolchainCatalog / toolchainRemove / toolchainSetDefault / sdkRemove / transferExport / transferInspect；但读取到的 `DevelopmentAPI.swift` 第 32 行 inputURL 允许列表仍为 `["sdkImport", "toolchainSetup", "transferImport"]`，**尚未包含 `transferInspect`**，`DevelopmentRuntime.swift` 的输入 descriptor 判定也尚未观察到此 case。主线程已表示会统一追加：请确保两个位置最终落盘，否则 `.apetc` / `.apesdk` 的文件检查会按当前权限策略真实报错，不能通过删除检查来规避。环境源码与 26 个静态测试不修改或放宽该权限边界；这项主线程接线必须完成后才能称转移文件路径已端到端可用。
