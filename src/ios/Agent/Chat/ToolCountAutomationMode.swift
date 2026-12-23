import Foundation

enum ToolCountAutomationMode: String, CaseIterable {
    case off, custom, compact85, compact90, compact200, compact300
    case continue300, continue500, continue700

    /// [T-compact-per-session] 自动压缩的档位与自定义轮数都是**每个会话独立**的，
    /// 不写全局默认值：在一个会话里改设置，不会影响其它会话，新会话也从关闭开始。
    ///
    /// [T-compact-turn-limit] 所有档位的计数口径统一为「模型回复轮次」
    /// （本段内 assistant 消息数），不再按工具栏工具块数。Codex / ChatGPT 后端
    /// 对同一会话有约 100 轮上限，但这里**不做任何钳制**：用户设多少就执行多少，
    /// 上限只在设置页提示。
    static let customRange = 50...999
    static let customDefault = 85

    static let codexServerTurnLimit = 100
    static let codexSafeTurnThreshold = 85

    static func modeKey(scope: String) -> String { "toolAutomation.mode.\(scope)" }
    static func customThresholdKey(scope: String) -> String { "toolAutomation.customThreshold.\(scope)" }
    /// [T-compact-seamless] 每次成功压缩时记下「当时已有的 assistant 总条数」作为基线。
    /// 之后的轮次 = 当前总条数 - 基线。这样即使无感压缩不插入分隔线、不改 UI，
    /// 计数也会立刻归零，不会因为阈值仍满足而反复触发。
    static func turnBaselineKey(scope: String) -> String { "toolAutomation.turnBase.\(scope)" }

    /// [T-compact-seamless] 无感压缩开关，按会话存，**默认关闭**：
    /// 关闭时就是现在的行为（等压缩完成再继续）；只有显式打开才后台压缩。
    static func seamlessKey(scope: String) -> String { "toolAutomation.seamless.\(scope)" }

    static func seamless(scope: String) -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: seamlessKey(scope: scope)) != nil else { return false }
        return defaults.bool(forKey: seamlessKey(scope: scope))
    }

    static func setSeamless(_ value: Bool, scope: String) {
        UserDefaults.standard.set(value, forKey: seamlessKey(scope: scope))
    }

    static func turnBaseline(scope: String) -> Int {
        UserDefaults.standard.integer(forKey: turnBaselineKey(scope: scope))
    }

    static func setTurnBaseline(_ value: Int, scope: String) {
        UserDefaults.standard.set(max(0, value), forKey: turnBaselineKey(scope: scope))
    }

    /// 该会话的自定义轮数；未设置过时用默认 85。
    static func customThreshold(scope: String) -> Int {
        let defaults = UserDefaults.standard
        let key = customThresholdKey(scope: scope)
        guard defaults.object(forKey: key) != nil else { return customDefault }
        return min(customRange.upperBound, max(customRange.lowerBound, defaults.integer(forKey: key)))
    }

    static func setCustomThreshold(_ value: Int, scope: String) {
        let clamped = min(customRange.upperBound, max(customRange.lowerBound, value))
        UserDefaults.standard.set(clamped, forKey: customThresholdKey(scope: scope))
    }

    /// 用户声明的档位值；`custom` 取该会话自己的数字。
    func threshold(scope: String) -> Int? {
        switch self {
        case .off: return nil
        case .custom: return Self.customThreshold(scope: scope)
        case .compact85: return 85
        case .compact90: return 90
        case .compact200: return 200
        case .compact300, .continue300: return 300
        case .continue500: return 500
        case .continue700: return 700
        }
    }

    /// 实际生效值 = 用户设定值，不做服务端上限钳制。
    func effectiveThreshold(scope: String, codexTurnLimitApplies: Bool) -> Int? {
        threshold(scope: scope)
    }

    /// 仅用于提示：设定值是否高于 Codex 后端常见的 100 轮上限。
    func isAboveCodexServerLimit(scope: String, codexTurnLimitApplies: Bool) -> Bool {
        guard codexTurnLimitApplies, let declared = threshold(scope: scope) else { return false }
        return declared > Self.codexServerTurnLimit
    }

    var continuesInNewSession: Bool { self == .continue300 || self == .continue500 || self == .continue700 }

    func title(scope: String) -> String {
        switch self {
        case .off: return "关闭自动"
        case .custom: return "每 \(Self.customThreshold(scope: scope)) 轮自动压缩（自定义）"
        case .continue300: return "300 轮后新会话续接"
        case .continue500: return "500 轮后新会话续接"
        case .continue700: return "700 轮后新会话续接"
        default: return "每 \(threshold(scope: scope) ?? 85) 轮自动压缩"
        }
    }

    var detail: String {
        if self == .off { return "不按轮次触发；上下文快满时自动压缩并继续" }
        if self == .custom { return "按模型回复轮次计；可在 \(Self.customRange.lowerBound)–\(Self.customRange.upperBound) 之间自选，改数字立即生效" }
        if continuesInNewSession { return "按模型回复轮次触发；摘要成功后新建会话继续，继承此模式，新会话从零累计" }
        return "按模型回复轮次触发；在当前会话压缩，成功后继续，可重复。工具批次结束后检查"
    }

    /// 只读该会话自己的设定；没有就是关闭，不回落全局值。
    static func stored(sessionID: String?) -> Self {
        guard let sessionID else { return .off }
        let defaults = UserDefaults.standard
        let key = modeKey(scope: sessionID)
        guard let value = defaults.string(forKey: key) else { return .off }
        // 旧档位迁移：30/50/70 落到 85；100 落到 200。
        if ["compact30", "compact50", "compact70"].contains(value) {
            defaults.set(Self.compact85.rawValue, forKey: key)
            return .compact85
        }
        if value == "compact100" {
            defaults.set(Self.compact200.rawValue, forKey: key)
            return .compact200
        }
        return Self(rawValue: value) ?? .off
    }
}