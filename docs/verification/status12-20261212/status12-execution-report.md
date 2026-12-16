# 1.15.12 执行调度与自动思考接线报告

已完成生产源代码接线；最终思考选项是“默认 / 自动”，没有保留“快速 / 深入”产品选项。API 合约同步在 `/var/minis/workspace/status12-control-api.md`，面板源码已使用 `canApproveOnce`、`selectionDescription` 和最新枚举。

## 修改范围

新增：

- `src/ios/DevelopmentKit/ChatExecutionControl.swift`

精确局部修改：

- `src/ios/Agent/Chat/AIChatViewModel.swift`：草稿模式迁移到真实 SID；已有 `userDidCancel` 变为 true 时立即取消逐步等待。
- `src/ios/Agent/Chat/AIChatViewModel+ConcurrentTools.swift`：在 `executeSingleToolUse` 的实际工具路由 switch 之前调用共享闸门；拒绝/取消返回配对的既有 tool result，不生成 user_ask 或额外确认工具卡。
- `src/ios/Agent/Chat/AIChatViewModel+AgentLoop.swift`：绑定 run 生命周期；每个模型请求更新模式提示，规划时剥离模型请求的工具集合；推理回传计量使用自动选择的真实等级。
- `src/ios/Agent/Chat/AIChatViewModel+SystemPrompt.swift`：执行模式提示替换方法、规划模式请求工具过滤方法。
- `src/ios/Agent/Chat/AIChatViewModel+Fallback.swift`：必要的 Provider 参数接线。所有主对话请求、普通重试、组回退最终共用 `streamWithRateLimitRetry`，在这里把真实 `effectiveLevel` 放入不可变 request 的 `thinkingLevel`；自动模式下跳过旧回退分支的用户档位写回。

没有修改 StatusStrip、Metrics、Assets、版本或打包文件；没有覆盖并行指标代理的局部改动。未执行打包或发布。

## 实际行为

### 自动执行 / 手动逐步 / 仅规划

`ChatExecutionControl.shared` 是 MainActor ObservableObject，全部队列与许可在 MainActor 管理。按真实 SID 隔离；草稿使用 VM 稳定键并在晋升时迁移。

- 自动执行：沿用已有并发流程，原有原生权限仍然执行。
- 手动逐步：每个工具进入真实共享入口时挂起 continuation。pending 含真实 toolID、toolName、title。一次继续仅放行队首一项；同会话前一项执行期间 `canApproveOnce` 为 false，连点不会积累预授权。该项完成释放许可，下一项需要再次继续。
- 仅规划：共享闸门硬拒绝所有工具，包括只读、Shell、文件、浏览器、代理及 `apelin_native`。模型请求也撤去 callable tools，提示直接给出计划。原生分支创建 ticket/执行请求之前已经过闸门。
- 切换模式：等待中的 step→auto 恢复原调度，step→plan 明确拒绝；auto→step 在下次入闸开始等待。修复了 step→auto→step 快速切换时，自动唤醒的旧 waiter 误被当作单次批准的竞态：恢复时重新检查并重新入闸。
- 停止与 Task cancellation：当前停止状态立即清除队列；逐项 cancellation handler 清理 waiter，无同步锁等待、无 MainActor 阻塞。被取消的工具仍返回配对结果，现有批次收集器提交后终止。
- 已提交原生事务：模式切换只影响后续入闸，不触发原生 cancel，不重放已提交事务。原生 Strict/Relaxed/Full 与逐步调度完全独立；Full 不绕过逐步。

### 默认 / 自动思考

- 默认：返回原请求将使用的用户档位，沿用已有 currentThinkingLevel 与 Provider 的支持上限处理，不写用户设置。
- 自动：独立会话偏好，只在主对话每个新逻辑请求构建时选择真实支持等级。复杂关键词（调试、架构、并发、重构、证明、迁移等）或较长任务、近期工具失败优先 High；工具推进或中等长度任务优先 Medium；简单短任务优先 Low。对 `selectableThinkingLevels.sorted()` 选择目标以下最近支持档；无更低等级则取模型最低支持等级。
- 模型只有一个支持等级时复用并说明原因；无可调思考时发送 Off，正常继续请求，面板回执说明“当前模型无需可调思考档位”。未解析模型能力时保守沿用用户设置。
- 自动选择只作为请求值传给 provider，绝不调用 setThinkingLevel 或 setInferenceConfig，不改模型/provider/权限，不把选择写回 UserDefaults。
- 已发出的流与该逻辑请求的限流重试使用同一不可变 request snapshot，不因用户中途切换偏好而改变。下一个新逻辑模型请求读取新偏好。
- 压缩、标题等辅助请求沿用原路径与用户设置，不纳入自动策略。
- 面板通过 `selectionDescription(for: vm)` 或 `lastSelection(for: sid)` 看到实际等级与选择理由。

## 最终 UI API

```swift
enum ChatExecutionMode: String, CaseIterable, Identifiable {
    case auto, step, plan
    var title: String { get }
    var description: String { get }
}
enum ChatThinkingStyle: String, CaseIterable, Identifiable {
    case userDefault, automatic
    var title: String { get }
    var description: String { get }
}
@MainActor final class ChatExecutionControl: ObservableObject {
    static let shared: ChatExecutionControl
    func mode(for sessionID: String) -> ChatExecutionMode
    func setMode(_ mode: ChatExecutionMode, for sessionID: String)
    func style(for sessionID: String) -> ChatThinkingStyle
    func style(for vm: AIChatViewModel) -> ChatThinkingStyle
    @discardableResult func setStyle(_ style: ChatThinkingStyle, vm: AIChatViewModel) -> String?
    func capabilities(for vm: AIChatViewModel) -> [ChatThinkingStyle: String]
    func selectionDescription(for vm: AIChatViewModel) -> String
    func lastSelection(for sessionID: String) -> ThinkingSelection?
    func pending(for sessionID: String) -> [PendingStep]
    func canApproveOnce(for sessionID: String) -> Bool
    func approveOnce(for sessionID: String)
    func cancelPending(for sessionID: String)
    struct ThinkingSelection { let level: ThinkingLevel; let reason: String }
    struct PendingStep: Identifiable {
        let id: UUID
        let toolID: String
        let toolName: String
        let title: String
    }
}
extension AIChatViewModel {
    var executionControlSessionID: String { get }
}
```

`capabilities` 返回空字典，表示两个思考偏好对所有模型都可使用；无可调档位的模型会说明并正常请求，不禁用按钮。继续按钮使用 `.disabled(!execution.canApproveOnce(for: sid))`。

## 验证与边界

已运行 `python3 /var/minis/workspace/status12-execution-check.py`：6 个改动 Swift 文件语法树错误为 0，10 项源代码接线约束全部通过。检查包括规划硬拒绝位于路由前、逐任务取消 handler、同会话单 active 许可、真实 request 使用 effectiveLevel、有序支持等级、请求快照保留、没有旧快速/深入枚举、没有思考配置写入、没有原生权限修改。输出在 `/var/minis/workspace/status12-execution-validation.json`。

已运行工程 `python3 tools/check-development-syntax.py`：`newErrors: []`；两个仓库既有 tree-sitter 限制保持原样。日志在 `/var/minis/workspace/status12-execution-syntax.log`。

验证范围是生产源码语法和接线契约，当前 Linux 环境没有 swift/swiftc 或 Apple SDK，未完成 Swift 类型检查、iOS 构建、真机逐项继续/停止、原生 Full 逐步交互或真实 Provider 抓包验证。不能把这些静态检查称为真机行为通过。建议合入构建时验证：同一轮三个工具只放行一个、停止清空待确认、step→plan 无原生请求、Full+step 仍等待、自动等级进入实际请求且用户设置不变，以及流中切偏好仅影响后续新请求。
