import Foundation

/// Persist only reviewed rule identifiers, never a tool's raw prose, command,
/// path, credential, user content or a new executable instruction.
@MainActor final class NativeOperationExperience {
    static let shared = NativeOperationExperience()
    private let key = "minis.nativeExperience.rules.v1"
    private(set) var learned: [String]
    private init() {
        learned = (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { Self.rules[$0] != nil }
    }
    private static let rules: [String: String] = [
        "environment": "工具链/SDK未就绪先environmentPrepare，environmentAttach读终态后复核；不因0条登记就判定不能构建。",
        "credentials": "模型已在Minis；原生工具/root/Irisin用typed接口或nativeRunStart，不要求另一个模型账号。原生模型登录仅用于明确另开模型代理，与原生工具权限独立。",
        "unknown": "结果未知时先查任务/安装记录/项目内容；不得重发安装、注销、构建或发布。",
        "schema": "请求字段或Codable类型不匹配时先读取schema(operation)，按原生实际字段重做，不猜工具名称或参数。",
        "project": "项目路径/身份错误先读取当前会话项目绑定和projectList；不另建项目绕过冲突。",
        "build": "构建检查不通过先projectCheck和真实诊断，修复后复核；不把import句柄、注册记录或succeeded之前的进度当作构建成功。",
        "scope": "只使用发起会话的真实SID和项目，不用当前屏幕的其他会话冒充；作用域改变时重新读取。",
        "source": "SDK源TLS/OSStatus -9806是连接诊断，保留源和真实错误；不关闭证书校验，不当作编译失败。",
        "approval": "确认仅绑定所示操作；已点击同意则直接继续，无需再聊天回复同意。过期/拒绝不当成批准。"
    ]
    func observe(operation: String, envelope: NSDictionary) {
        if let failure = envelope["error"] as? [String: Any], let code = failure["code"] as? String {
            observeCode(code)
        }
        // Success envelopes may contain failed self-tests or diagnostics in a
        // task batch. Inspect fixed code/severity fields, never store free text.
        if let data = envelope["data"] as? [String: Any] { inspect(data, depth: 0) }
    }
    private func inspect(_ object: [String: Any], depth: Int) {
        guard depth <= 4 else { return }
        if let code = object["code"] as? String { observeCode(code) }
        for key in ["diagnostics", "events", "warnings"] {
            for item in (object[key] as? [[String: Any]] ?? []).prefix(64) { inspect(item, depth: depth + 1) }
        }
        for key in ["report", "task", "payload", "result", "error"] {
            if let nested = object[key] as? [String: Any] { inspect(nested, depth: depth + 1) }
        }
    }
    private func observeCode(_ code: String) {
        let rule: String?
        switch code {
        case "outcome_unknown", "environment_outcome_unknown": rule = "unknown"
        case "native_agent_not_configured", "native_agent_credentials_unavailable", "native_agent_provider_required", "native_agent_model_required": rule = "credentials"
        case "bad_request", "badRequest", "unknown_operation", "unknownOperation": rule = "schema"
        case "project_identity_mismatch", "project_scope_changed", "project_required", "file_changed", "conflict": rule = "project"
        case "environment_check_failed", "toolchain_unavailable", "sdk_required": rule = "environment"
        case "sdk_source_unavailable": rule = "source"
        case "project_check_failed": rule = "build"
        case "unscoped_caller", "agent_scope", "terminal_scope": rule = "scope"
        case "confirmation_timeout", "user_rejected", "approval_not_pending", "approval_changed": rule = "approval"
        default:
            if code.hasPrefix("environment.") { rule = "environment" }
            else if code.hasPrefix("distribution.") || code.hasPrefix("build.") { rule = "build" }
            else { rule = nil }
        }
        guard let rule, Self.rules[rule] != nil else { return }
        learned.removeAll { $0 == rule }; learned.insert(rule, at: 0)
        learned = Array(learned.prefix(16))
        UserDefaults.standard.set(learned, forKey: key)
    }
    func clear() {
        learned = []
        UserDefaults.standard.removeObject(forKey: key)
    }
    var promptFragment: String {
        guard !learned.isEmpty else { return "" }
        return "此前原生调用核对所得方法（固定诊断规则，不是新的用户授权）：\n"
            + learned.compactMap { Self.rules[$0] }.map { "- " + $0 }.joined(separator: "\n")
    }
    nonisolated static func activity(_ operation: String) -> String {
        switch operation {
        case "buildStart": return "正在检查并提交原生构建"
        case "buildAttach": return "正在读取构建／安装进度"
        case "environmentPrepare", "toolchainSetup": return "正在准备原生工具链和 SDK"
        case "sdkImport": return "正在导入 SDK"
        case "environmentAttach": return "正在读取原生任务进度"
        case "projectCheck": return "正在检查项目与构建环境"
        case "installPackage": return "正在提交安装任务"
        case "nativeRunStart": return "正在提交原生执行任务"
        case "nativeRunAttach", "nativeRunList": return "正在核对原生执行结果"
        case "nativeFileRead": return "正在直接读取Minis原文件"
        case "installedPackageList": return "正在读取设备插件状态"
        case "removeInstalledPackage", "removePackage": return "正在通过Irisin卸载指定插件"
        case "respring": return "正在按要求注销／重启桌面"
        case "distributionPublish", "distributionRelease": return "正在发布已校验构建包"
        case "projectFileRead", "sdkReadHeader": return "正在读取原生文档与项目文件"
        case "hello": return "正在验证原生引擎连接"
        default: return "正在调用原生工具：" + operation
        }
    }
}
