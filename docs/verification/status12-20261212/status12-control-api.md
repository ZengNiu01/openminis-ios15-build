# 已固定的执行控制 API

新增文件 `src/ios/DevelopmentKit/ChatExecutionControl.swift`，全部 UI / gate 状态在 MainActor。

```swift
enum ChatExecutionMode: String, CaseIterable { case auto, step, plan /* title, description */ }
enum ChatThinkingStyle: String, CaseIterable { case userDefault, automatic /* 默认 / 自动，title, description */ }
@MainActor final class ChatExecutionControl: ObservableObject {
    static let shared: ChatExecutionControl
    func mode(for sessionID: String) -> ChatExecutionMode
    func setMode(_ mode: ChatExecutionMode, for sessionID: String)
    func style(for sessionID: String) -> ChatThinkingStyle
    func style(for vm: AIChatViewModel) -> ChatThinkingStyle // 独立的会话思考偏好
    func selectedStyle(for vm: AIChatViewModel) -> ChatThinkingStyle? // 兼容方法，同 style
    func selectionDescription(for vm: AIChatViewModel) -> String
    func lastSelection(for sessionID: String) -> ThinkingSelection?
    struct ThinkingSelection { let level: ThinkingLevel; let reason: String }
    func canApproveOnce(for sessionID: String) -> Bool
    // 只记录会话思考偏好并清除旧选择回执；不修改 currentThinkingLevel 或用户配置。
    @discardableResult func setStyle(_ style: ChatThinkingStyle, vm: AIChatViewModel) -> String?
    func capabilities(for vm: AIChatViewModel) -> [ChatThinkingStyle: String]
    // capabilities 字典只包含“不支持”的选项及原因；缺键代表支持。
    func pending(for sessionID: String) -> [PendingStep]
    func approveOnce(for sessionID: String)
    func cancelPending(for sessionID: String)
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

UI 请 `@ObservedObject var execution = ChatExecutionControl.shared`，用 `vm.executionControlSessionID` 查询模式/pending；草稿自动迁移到真实 sessionID。setMode 用于自动执行/手动逐步/仅规划。思考按钮仅 `userDefault` 默认、`automatic` 自动；选中用 style(for: vm)；setStyle(_:vm:) 只存独立会话偏好，不改用户 thinkingLevel/模型/provider/权限。默认严格遵循现有用户思考档位；自动在每次主对话模型请求中按任务复杂度、工具错误与阶段，从当前模型支持的有序等级中选择 low/medium/high 附近的有效等级。仅一个支持档位就复用；无可调思考则 off 并正常请求。选择结果直接进入 provider thinkingLevel 参数；当前流与其限流重试保持原请求快照。selectionDescription(for:vm) 显示实际等级与原因，辅助压缩/标题请求沿现设置。capabilities 当前返回空字典，因为两个偏好对所有模型均可用。pending 数组按实际入闸顺序；继续按钮请 `.disabled(!execution.canApproveOnce(for: sid))`，避免前一工具执行中显示可点；approveOnce 只放行首项，不预授权。cancelPending 取消本轮全部等待，原生 Full 权限独立。
