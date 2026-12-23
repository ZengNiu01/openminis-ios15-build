import Foundation

enum ToolCountAutomationMode: String, CaseIterable {
    case off, custom, compact90, compact200, compact300
    case continue300, continue500, continue700

    /// [T-tool-compact-custom] 自定义轮数：50…999，默认 90。
    /// 存在 UserDefaults 里，切换会话也保留；读数时永远 clamp 回区间。
    static let customThresholdKey = "toolAutomation.customThreshold"
    static let customRange = 50...999
    static let customDefault = 90

    static var customThreshold: Int {
        get {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: customThresholdKey) != nil else { return customDefault }
            return min(customRange.upperBound, max(customRange.lowerBound, defaults.integer(forKey: customThresholdKey)))
        }
        set {
            UserDefaults.standard.set(min(customRange.upperBound, max(customRange.lowerBound, newValue)),
                                      forKey: customThresholdKey)
        }
    }

    var threshold: Int? {
        switch self {
        case .off: return nil
        case .custom: return Self.customThreshold
        case .compact90: return 90
        case .compact200: return 200
        case .compact300, .continue300: return 300
        case .continue500: return 500
        case .continue700: return 700
        }
    }
    var continuesInNewSession: Bool { self == .continue300 || self == .continue500 || self == .continue700 }
    var title: String {
        switch self {
        case .off: return "关闭自动"
        case .custom: return "每 \(Self.customThreshold) 次自动压缩（自定义）"
        case .continue300: return "300 轮后新会话续接"
        case .continue500: return "500 轮后新会话续接"
        case .continue700: return "700 轮后新会话续接"
        default: return "每 \(threshold ?? 90) 次自动压缩"
        }
    }
    var detail: String {
        if self == .off { return "不按次数触发；上下文快满时自动压缩并继续" }
        if self == .custom { return "在 \(Self.customRange.lowerBound)–\(Self.customRange.upperBound) 之间自选次数；改数字立即生效" }
        if continuesInNewSession { return "按工具栏右侧总数触发；摘要成功后新建会话继续，继承此模式，新会话从零累计" }
        return "按工具栏右侧总数触发；在当前会话压缩，成功后继续，可重复。工具批次结束后检查"
    }
    static func stored(sessionID: String?) -> Self {
        let defaults = UserDefaults.standard
        func restored(_ key: String) -> Self? {
            guard let value = defaults.string(forKey: key) else { return nil }
            if ["compact30", "compact50", "compact70"].contains(value) {
                defaults.set(Self.compact90.rawValue, forKey: key)
                return .compact90
            }
            if value == "compact100" {
                defaults.set(Self.compact200.rawValue, forKey: key)
                return .compact200
            }
            return Self(rawValue: value)
        }
        if let sessionID, let mode = restored("toolAutomation.mode.\(sessionID)") { return mode }
        if let mode = restored("toolAutomation.defaultMode") { return mode }
        return defaults.bool(forKey: "autoCompactEvery90Tools") ? .compact90 : .off
    }
}
