import Foundation

enum ToolCountAutomationMode: String, CaseIterable {
    case off, custom, compact65, compact300
    case continue300, continue500, continue700

    /// 选项按项目共享；计数、摘要边界、错误与降级仍属于各自会话。
    /// [T-compact-turn-limit] 所有档位的计数口径统一为「模型回复轮次」
    /// （本段内 assistant 消息数），不再按工具栏工具块数。Codex / ChatGPT 后端
    /// 对同一会话有约 100 轮上限，但这里**不做任何钳制**：用户设多少就执行多少，
    /// 上限只在设置页提示。
    static let customRange = 50...999
    static let customDefault = 65

    static let codexServerTurnLimit = 100
    static let codexSafeTurnThreshold = 65

    static func modeKey(scope: String) -> String { "toolAutomation.mode.\(scope)" }
    static func customThresholdKey(scope: String) -> String { "toolAutomation.customThreshold.\(scope)" }
    // 旧的 turnBase 是界面气泡数，不能换算成模型轮次。由持久化摘要边界取代。

    /// [T-compact-seamless] 无感压缩开关，按项目存，**默认关闭**：
    /// 关闭时就是现在的行为（等压缩完成再继续）；只有显式打开才后台压缩。
    static func seamlessKey(scope: String) -> String { "toolAutomation.seamless.\(scope)" }

    static func seamless(scope: String) -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: seamlessKey(scope: scope)) != nil else { return false }
        return defaults.bool(forKey: seamlessKey(scope: scope))
    }

    @MainActor static func setSeamless(_ value: Bool, scope: String, sessionScope: String) {
        UserDefaults.standard.set(value, forKey: seamlessKey(scope: scope))
        if value { setSeamlessFallback(false, scope: sessionScope) }
        NotificationCenter.default.post(name: settingsChanged, object: scope)
    }

    /// 旧版本对所有错误写同一个布尔值，无法仅据此判定为不可恢复。
    static func seamlessFallbackKey(scope: String) -> String {
        "toolAutomation.seamlessFallback.\(scope)"
    }

    // A fresh, non-transient failure uses its own key. Legacy booleans are
    // not an opt-out. Only consume one on an actual enabled session path,
    // never on opening settings or while background summaries are disabled.
    static func seamlessFallback(scope: String) -> Bool {
        UserDefaults.standard.bool(forKey: seamlessFallbackKey(scope: scope) + ".confirmed")
    }

    static func takeLegacyFallback(scope: String, enabled: Bool) -> Bool {
        guard enabled, !seamlessFallback(scope: scope) else { return false }
        let key = seamlessFallbackKey(scope: scope)
        guard UserDefaults.standard.bool(forKey: key) else { return false }
        UserDefaults.standard.removeObject(forKey: key)
        return true
    }

    static func setSeamlessFallback(_ value: Bool, scope: String) {
        let key = seamlessFallbackKey(scope: scope)
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.set(value, forKey: key + ".confirmed")
    }

    /// 项目的自定义轮数；未设置过时用默认 65。
    static func customThreshold(scope: String) -> Int {
        let defaults = UserDefaults.standard
        let key = customThresholdKey(scope: scope)
        guard defaults.object(forKey: key) != nil else { return customDefault }
        return min(customRange.upperBound, max(customRange.lowerBound, defaults.integer(forKey: key)))
    }

    @MainActor static func setCustomThreshold(_ value: Int, scope: String) {
        let clamped = min(customRange.upperBound, max(customRange.lowerBound, value))
        guard customThreshold(scope: scope) != clamped else { return }
        UserDefaults.standard.set(clamped, forKey: customThresholdKey(scope: scope))
        NotificationCenter.default.post(name: settingsChanged, object: scope)
    }

    /// [T-compact-custom-input] 输入框即时归一化：只留数字、最多三位。
    /// 这里刻意**不夹下界**：范围是 50...999，若输入时就夹，「8」会被立刻
    /// 改写成「50」，两位数永远打不进去。半截输入先原样保留，失焦或点完成
    /// 时再由 committedCustomValue 收回范围。
    static func inputDigits(_ text: String) -> String {
        String(text.filter(\.isNumber).prefix(3))
    }

    /// 失焦/完成时的最终值：空值回默认 65，越界收回 50...999。
    static func committedCustomValue(_ text: String) -> Int {
        let value = Int(inputDigits(text)) ?? customDefault
        return min(customRange.upperBound, max(customRange.lowerBound, value))
    }

    /// 用户声明的档位值；`custom` 取该项目的数字。
    func threshold(scope: String) -> Int? {
        switch self {
        case .off: return nil
        case .custom: return Self.customThreshold(scope: scope)
        case .compact65: return 65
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
        default: return "每 \(threshold(scope: scope) ?? Self.customDefault) 轮自动压缩"
        }
    }

    var detail: String {
        if self == .off { return "不按轮次触发；上下文快满时自动压缩并继续" }
        if self == .custom { return "按模型回复轮次计；可在 \(Self.customRange.lowerBound)–\(Self.customRange.upperBound) 之间自选，改数字立即生效" }
        if continuesInNewSession { return "按模型回复轮次触发；摘要成功后新建会话继续，继承此模式，新会话从零累计" }
        return "按模型回复轮次触发；在当前会话压缩，成功后继续，可重复。工具批次结束后检查"
    }

    static let settingsChanged = Notification.Name("toolAutomation.projectSettingsChanged")

    static func projectScope(_ projectID: String?) -> String {
        guard let projectID, !projectID.isEmpty else { return "unassigned" }
        return "project.\(projectID)"
    }

    /// 迁移只补空键。先尝试当前会话；从新草稿进入时，按稳定顺序查同项目旧会话。
    /// 模式与自定义数字成组迁移，不能把 A 的 custom 和 B 的数字拼成一组。
    @MainActor static func migrateIfNeeded(scope: String, currentID: String?,
                                           otherIDs: () -> [String]) {
        let d = UserDefaults.standard
        let marker = "toolAutomation.migrated.\(scope)"
        guard !d.bool(forKey: marker) else { return }
        var ids = currentID.map { [$0] } ?? []
        ids += otherIDs().filter { $0 != currentID }
        let mode = modeKey(scope: scope), custom = customThresholdKey(scope: scope)
        let toggle = seamlessKey(scope: scope)
        if d.object(forKey: mode) == nil,
           let id = ids.first(where: { d.string(forKey: modeKey(scope: $0)) != nil }) {
            if d.object(forKey: custom) == nil, let value = d.object(forKey: customThresholdKey(scope: id)) {
                d.set(value, forKey: custom)
            }
            d.set(d.string(forKey: modeKey(scope: id)), forKey: mode)
            _ = stored(scope: scope)
        }
        if d.object(forKey: custom) == nil, d.string(forKey: mode) != Self.custom.rawValue,
           let id = ids.first(where: { d.object(forKey: customThresholdKey(scope: $0)) != nil }) {
            d.set(d.integer(forKey: customThresholdKey(scope: id)), forKey: custom)
        }
        if d.object(forKey: toggle) == nil,
           let id = ids.first(where: { d.object(forKey: seamlessKey(scope: $0)) != nil }) {
            d.set(d.bool(forKey: seamlessKey(scope: id)), forKey: toggle)
        }
        if scope != "unassigned" || currentID != nil { d.set(true, forKey: marker) }
    }

    static func stored(scope: String) -> Self {
        let defaults = UserDefaults.standard
        let key = modeKey(scope: scope)
        guard let value = defaults.string(forKey: key) else { return .off }
        // 只迁移预设标识，不转换用户在自定义栏输入的同名数字。
        if ["compact30", "compact50", "compact70", "compact85", "compact90", "compact100", "compact200"].contains(value) {
            defaults.set(Self.compact65.rawValue, forKey: key)
            return .compact65
        }
        return Self(rawValue: value) ?? .off
    }
}