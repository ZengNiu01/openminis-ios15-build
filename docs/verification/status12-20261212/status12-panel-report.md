任务详情玻璃面板已完成（2026-12-12）

生产代码变更仅新增 src/ios/DevelopmentKit/ChatRunControlPanel.swift；未修改其他工程文件。入口 ChatRunControlPanel(vm: AIChatViewModel)，自带独立 NavigationView、完成按钮与 @Environment dismiss，主线程 StatusStrip.sheet 可直接承接。顶部黄色闪电，系统 primary/secondary 文字，圆角玻璃卡片与独立选项按钮；iOS 26 glassEffect，iOS 15 ultraThinMaterial 降级，没有虚构 iOS 27 API。

真实数据：
- snapshot(vm:connection:now:) 每秒更新状态、工具计数、上下文比例、结束比例、已验证增删行、输出 Token 和速度，缺证据显示“暂无数据”。工具比例说明清楚：结束包括成功、失败、取消，不是整个任务预计完成百分比。
- 步骤只用 vm.chatRunMetrics.tools(visible:all:)。runID==nil 的恢复会话按最后已提交用户消息过滤 visible，避免历史 toolPreviewBlocks 冒充本轮；正常本轮由 metrics ledger 保留压缩前工具。
- 工具真实字段是 toolSummary/toolDescription/toolStartTime/toolDuration/toolUseId。vm.toolSnapshots 实际为 [ToolSnapshotItem]，按 id 对齐，持续时间兜底 snapshot.duration。待放行显示“尚未执行”、子代理队列显示“等待运行名额”，不在等待期间显示工具执行计时。
- AgentJobRegistry.shared.list() 按 target.parentSessionId 匹配本会话：全部活跃子代理 + 能和本轮 toolUseId 对上的已结束任务；排队直接读取 queuedDelegations，显示 queuedAt 真实等待时间、并发上限、状态、耗时、summary。会话名额等待读取 SessionConcurrencyManager.suspendedSessions 的真实位次。

执行控制已核实最新 /var/minis/workspace/status12-control-api.md 与生产控制文件：
- @ObservedObject ChatExecutionControl.shared；sid=vm.executionControlSessionID，支持草稿迁移。
- 执行三按钮 auto/step/plan -> mode(for:)/setMode(_:for:)；pending(for:) 顺序展示；“执行一步”调用 approveOnce(for:)，并使用 canApproveOnce(for:) 禁用上一项执行中的重复点击。
- 思考只有 userDefault/automatic 两按钮，已彻底移除 fast/deep。默认沿用用户保存档位；自动每请求按复杂度/错误/阶段从当前模型支持等级选择，不改保存 thinkingLevel/模型/权限。显示 vm.currentThinkingLevel.displayName 及 selectionDescription(for:) 的实际选择与原因。按钮实际调用 setStyle(_:vm:)；选中态 style(for:sid)，支持原因 capabilities(for:)。
- 文案完整换行，所有模式描述 fixedSize(horizontal:false,vertical:true)，没有 lineLimit 截断。说明后续请求生效、当前请求保留快照；辅助压缩请求沿用原设置。
- 原生权限读 DevelopmentNativePermissions.current.mode，@AppStorage 监听修改，实际 NavigationLink 推入 DevelopmentNativeSettingsPermissionsView。
- 完整说明 auto+Full、step+Full、plan+Full 的关系，Full 与执行调度分别保存；已提交 Irisin 事务不因切换而取消/回滚/重放。
- 停止调用 execution.cancelPending(for:) 与已实查 vm.cancel()；会停止本会话、子代理、队列。未发明暂停 API。

验证：tree-sitter Swift 解析此文件无 ERROR、无 missing node。当前环境没有 Apple SDK/SwiftUI typecheck，未声称完成 iOS 编译或真机视觉验收；请主线程随最终包执行构建。交接时执行控制最新实现已包含本面板所用全部方法和枚举。
