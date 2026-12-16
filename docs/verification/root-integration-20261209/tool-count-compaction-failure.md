# 工具次数压缩失败继续与完整诊断

已直接修复工程源码，未打包。未写入 AIChatViewModel+AgentLoop.swift、+Fallback.swift、ConcurrentTools、ToolDefinitions、SystemPrompt、环境或附件相关文件。

## 行为

- 工具数达到 30/30 等阈值后，如果压缩没有产生新的摘要标记，不再抛出 Minis.ToolCountCompaction Code=1，改为返回 false，继续当前代理循环。
- 失败不创建新会话、不调用新会话续接、不清空或重建 agentHistory、不修改已有摘要、不重放已执行工具、不消费 queued prompts。
- 本会话后续工具次数自动压缩被抑制，按 sessionId 保存到 UserDefaults；重新打开会话仍不会在每个工具边界重试。自动模式的原始选择保持不变。
- 顶部提示“已跳过自动压缩，正在继续当前会话”；处理结束后显示“已跳过自动压缩，保留当前会话”。完整说明明确自动模式仍保留，可手动压缩或重新选择模式重试。
- 用户明确点击工具栏手动压缩、新会话续接、重新选择自动模式时允许重试；压缩成功清除失败抑制和诊断。新会话使用独立状态。
- Task cancellation、用户 Stop 和摘要 CancellationError 仍停止，不转成跳过继续。
- 现有上下文容量检查、硬上限停止及溢出后的单次压缩恢复不受此次工具次数分支修改影响。

## 诊断与历史错误

- 新版聊天底部错误行从横排两行截断改成整行八行预览，详情和重试按钮另起一行。
- 新版底部、旧 ChatMessageRow、顶部错误 banner 均提供“查看完整详情”。详情弹窗使用 ScrollView，全文无行数限制，可选择文本、复制全部和关闭。
- 新增完整诊断弹窗放在零尺寸 overlay，打开详情不会扩高 collection cell；FooterHeightShape 增加 errorText、hasRetryAction，复用现有 invalidateFooterHeightCaches 清理 cell 和 layout 高度缓存。
- 摘要失败保留原错误描述、String(reflecting:)、NSError domain/code/userInfo；诊断按会话保存，重新打开仍可查看。可选压缩遗留的失败状态行移除，由非阻塞提示承载完整诊断。
- 历史 Minis.ToolCountCompaction Code=1 错误的尾部气泡“重试”走专用恢复：抑制自动压缩，调用保留已提交内容的 resume()，不走普通 retry() 的尾部 assistant 历史回滚。
- 不自动恢复已经成为历史中间行的失败，避免截断之后的新提示；Code=2、Code=10、普通提供商错误不走此恢复路径。

## 修改文件

1. src/ios/Agent/Chat/AIChatViewModel+ToolCountCompaction.swift：失败非阻塞、会话级抑制、诊断保存、旧错误恢复。
2. src/ios/Agent/Chat/AIChatViewModel+Compaction.swift：每次尝试诊断、取消标识、成功清理。
3. src/ios/Agent/Chat/AIChatViewModel.swift：少量诊断状态及 sessionId 切换清理。
4. src/ios/Agent/MessageList/CollectionViewMessageListV3/Cells/BridgedAssistantFooterV3.swift：新版气泡完整诊断入口、布局。
5. src/ios/Agent/MessageList/CollectionViewMessageListV3/Coordinator/MessageListV3Coordinator+BridgeUpdates.swift：旧 Code=1 的安全恢复回调、错误高度缓存变化检测。
6. src/ios/Views/Chat/ChatMessageViews.swift：共用完整诊断弹窗、旧气泡入口。
7. src/ios/Views/Chat/AIChatView/AIChatView+Banners.swift：顶部详情与非阻塞跳过提示。

新增测试文件：

- src/ios/MinisTests/Standalone/ToolCountCompactionFailureTests.swift
- src/ios/MinisTests/Standalone/verify_tool_count_compaction.py

## 已执行验证

运行：

```sh
python3 src/ios/MinisTests/Standalone/verify_tool_count_compaction.py
```

15 条生产源码不变量检查通过；8 个 Swift 文件经 tree-sitter-swift 解析无语法错误。源码检查覆盖非阻塞 return false、抑制重复压缩、保留历史/摘要/队列、会话隔离、取消优先、硬上下文保护仍存在、旧错误恢复、三个错误入口、全文滚动复制及原生高度失效路径。

当前环境没有 swift、swiftc、xcodebuild。实际 Swift 控制流夹具明确标为 SKIP，未运行 iOS 编译、类型检查、模拟器或真机，不声称已经通过这些验证。

Swift 夹具通过验证脚本从生产文件截取整个 VM extension，仅去除 SwiftUI 工具栏视图和 import SwiftUI，配合轻量宿主编译运行；不复制生产函数。具备 Swift 的环境运行同一 Python 命令即可实际覆盖：失败后 100 个工具边界只尝试一次、重开会话保持抑制及完整诊断、新会话隔离、手动重试、成功清理、新会话续接失败不创建会话、取消/Stop、旧 Code=1 安全恢复及非尾部保护。

## 仍需集成环境验收

- 用可控制的摘要失败提供商运行 30 工具阈值：后续正常模型请求继续、工具不重跑、无新会话，摘要请求不在每个工具边界再次发出。
- 300/500 新会话续接模式摘要失败留在原会话；成功时仍可正常续接。
- 摘要期间 Stop，确认无后续模型请求和自动恢复。
- 硬上下文溢出仍有限次恢复或停止。
- 重新打开截图中的历史 Code=1 会话，点击重试，应保留已有工具结果并恢复；中间旧错误不触发历史重放。
- 小屏幕、大字体、长多行诊断：新版气泡/旧路径/顶部均能打开详情，滚动至末尾并复制完整原文；检查列表重开与错误内容更新后的高度。
