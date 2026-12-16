# 1.15.12 聊天状态条真实数据层交付

已读取仓库根 AGENTS.md。实现已经写入共享工作区，未修改 UI、素材、版本、打包脚本或 Xcode 工程配置。

## 主线程接口

```swift
let snapshot = ChatRunStatusMetrics.snapshot(
    vm: vm,
    connection: vm.sessionId.map { SessionConnectionHealth.shared.status($0) }
)
```

入口为 `@MainActor static func snapshot(vm: AIChatViewModel, connection: SessionConnectionHealth.State? = nil, now: Date = Date()) -> ChatRunStatusSnapshot`。

| 字段 | 类型 | 语义 |
| --- | --- | --- |
| completedTools | Int | 当前运行实际终态工具数，包括 success、failed、cancelled |
| totalTools | Int | 当前运行实际发现的工具数，包括 streaming、running 和终态 |
| contextFraction | Double? | 圆环 1：已有 contextUsage.usedTokens / windowTokens，限制绘制值在 0...1 |
| toolFraction | Double? | 圆环 2：本轮 completedTools / totalTools；无工具时 nil |
| stateTitle | String | 工作中、等待确认、连接恢复中、失败、空闲 |
| stateKind | ChatRunStatusSnapshot.State | working、waitingForConfirmation、reconnecting、failed、idle |
| addedLines | Int? | 当前无可验证 diff，nil |
| removedLines | Int? | 当前无可验证 diff，nil |
| tokensPerSecond | Double? | 本轮接收输出计数 / 本轮各 SSE 实际处理区间总秒数 |
| speedEstimated | Bool | 继承 receivedOutputEstimated；为 true 时 UI 应标示估算 |
| outputTokens | Int? | 本轮正数接收输出计数，无输出时 nil |

兼容保留 `vm.chatRunStatusSnapshot(now:connection:)`；快照也提供长名称 `state / toolCompletionFraction / codeChanges / outputTokensPerSecond / outputSpeedIsEstimated`。

UI 只负责消费快照，无任何点击动作接线。可在状态条可见时使用低频 TimelineView，例如 1Hz，更新进行中的耗时和嵌套状态；VM 自身不会转发所有 AssistantBlock、UserAskCenter、SessionConnectionHealth 的对象变化。

## 可复用的现有真实数据 API

- `vm.toolPreviewBlocks` 与 `AssistantBlock.toolStatus`：真实工具显示列表、streaming/running/success/failed/cancelled 状态。
- `vm.contextUsage`：已有上下文占用测量；占用字段继承现有测量策略，不宣称全是供应商计费 token。
- `vm.receivedOutputTokens / receivedOutputEstimated / receivedOutputRunID`：现有输出累计、供应商校正、估算标志、跨轮身份和流去重。
- `SessionConnectionHealth.shared.status(sessionID).recovery`：真实恢复生命周期；传入 connection 优先，共享对象只作 fallback。
- `SessionAttentionCenter.shared.events`：按精确 sessionID 查询 approval、permission、question 待处理事件，不使用会被隐藏的 visible 列表。
- `UserAskCenter.shared.hasPendingAsk(inSession:)`：包括仍待回答的持久化问题。
- `ChatMessage.error / vm.errorMessage / isProcessing / userDidCancel`：真实错误与处理生命周期。

工程没有找到 lastOutputSpeed。`sessionStreamDuration / sessionStreamOutputTokens` 是整会话累计，未用于本轮指标。`ChatMessage.timestamp / completedAt` 是消息构造/整轮完成时间，不能代表每个 SSE 的实际区间，因此增加最小起止计时接线。

## 已修改源文件

1. `src/ios/DevelopmentKit/ChatRunStatusMetrics.swift`：新增独立快照、计量器与 VM 读取扩展。
2. `src/ios/Agent/Chat/AIChatViewModel.swift`：新增一个计量器存储；在已有 beginReceivedOutputRun、recordReceivedOutput、isProcessing 结束边界复用真实计数并完成 reset/freeze。recordReceivedOutput 增加 receivedOutputRunActive 防护，禁止停止后的迟到回调改变冻结计数。
3. `src/ios/Agent/Chat/AIChatViewModel+SSEStream.swift`：在真实 processStreamEvents 开始和成功、取消、失败三条结束路径记录时间。

除上述三份源文件，本次只在工程外新增测试与报告文件。DevelopmentKit 已在 PBXFileSystemSynchronizedRootGroup 和 app target fileSystemSynchronizedGroups 中，根目录新增 Swift 会自动纳入，Tests 是现有例外；无需修改 pbxproj。

## 生命周期与真实性审阅

- 新运行以现有 receivedOutputRunID 为边界，重置工具基线、流时钟、输出、估算与冻结计数。队列注入和运行内部自动恢复沿用既有本轮边界，停止后 Resume 会开始新运行。
- 工具基线捕获运行前已有工具 UUID，因此不把历史工具、自动压缩阈值、工具上限计入本轮分母。运行期间从真实 blocks 读取新工具；已观测的工具保留引用，避免被压缩隐藏后凭空减少，UUID 去重。
- 工具完成只认可真实 success、failed、cancelled；streaming/running 永远不补写完成。停止按当时实际状态冻结数值，迟到终态不能把停止快照改成完成。
- 完成比表示“工具已终结比例”，不是整项任务完成度或成功率；执行过程中发现新工具，分母会实际增长。
- 每个真实 SSE 处理区间有开始/结束时间；工具执行、确认等待以及两个 SSE 之间的恢复等待不计入速度分母。区间内部发生的等待保留为实际流耗时。
- 输出计数复用现有 ASCII/非 ASCII 字符估算，以及流结束供应商 outputTokens 校正和 high-water 规则；混合估算/供应商计数或供应商校正导致高水位偏差时仍保留 estimated=true，不将估算伪装为精确计费 token。
- 停止/结束关闭所有未结束时钟；停止后任意 now 返回相同速度，且 active 与 runID 拒绝旧轮/迟到记录。
- 无输出、无有效耗时、无工具分母、无有效上下文容量时返回 nil。不会因为计时器运行而增加 token。
- 冷启动历史没有可信流时钟，速度和输出计数为 nil；工具读取最新已提交用户消息之后且属于 toolPreviewBlocks 的实际工具，忽略排队消息及内部 bridge。不从气泡构造时间反推速度。
- 状态优先级：真实待确认 > 正在处理且 connection.recovery > 正在处理 > 当前尾部 assistant/VM 错误且非用户停止 > 空闲。新用户尾消息不会把上轮 assistant 错误直接当本轮错误；旧连接恢复标记不会令空闲会话显示连接恢复中。
- 当前 ToolSnapshot 只有可能截断的文本/媒体/耗时，file_edit 结果未提供可验证完整 unified diff 或 before/after。请求参数只是编辑意图，工具或模型文本的 +/- 不能作为修改证据，因此增删行明确 nil；没有伪造 0。

## 独立验证

命令：

```sh
python3 /var/minis/workspace/status12-metrics-check.py
```

结果：6/6 通过，耗时约 0.2 秒。

- 四份 Swift 文件 tree-sitter 无 ERROR / missing 节点：数据层、VM、SSE 接线、独立 XCTest 样例。
- UI 字段与静态入口契约、counts.total 分母、传入 connection 优先级。
- 新运行 reset / 停止 freeze / active+runID 隔离接线。
- SSE 一个起点和成功/取消/失败三个终点。
- 工具真实终态、无数据 nil、codeChanges nil、未使用工具上限或会话累计速度。
- 现有同步 build group 自动纳入。

工程外测试文件：

- `/var/minis/workspace/status12-metrics-check.py`：已执行的六项源契约与语法检查。
- `/var/minis/workspace/status12-metrics-tests.swift`：六个 XCTest 用例，覆盖无数据 nil、真实终态计数、多流间等待排除、停止冻结及迟到回调、跨轮 reset、压缩保留与 UUID 去重。供 Mac 上加入测试 target 执行。

环境无 Swift 编译器和 Apple SDK，未执行 XCTest、Swift 类型检查、Xcode build 或设备验证。tree-sitter 与源契约检查通过不等同于编译/运行通过；主线程打包时仍需进行 Xcode 编译和实际流式/停止/恢复交互验证。
