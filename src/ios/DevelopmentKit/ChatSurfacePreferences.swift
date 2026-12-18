import Foundation

/// Presentation-only chat surface preferences. They never change execution,
/// connection health, tool routing, or the stored wallpaper bytes.
public enum ChatSurfacePreferences {
    public static let statusStripStyleKey = "chat.statusStrip.backgroundStyle"
    public static let composerSurfaceModeKey = "chat.composer.surfaceMode"
    public static let topSurfaceModeKey = "chat.top.surfaceMode"
    /// The output metrics occupy two existing places: the small glass badge in
    /// the message area and the right end of the status strip. These keys only
    /// swap which value sits where, and which of the two may be hidden.
    public static let outputTokensVisibleKey = "chat.statusStrip.outputTokensVisible"
    public static let outputSpeedVisibleKey = "chat.statusStrip.outputSpeedVisible"
    public static let outputMetricPlacementKey = "chat.statusStrip.outputMetricPlacement"
    /// Optional user cap for the context progress bar, in tokens. 0 = follow
    /// the model's native window. This is the same number the bar measures
    /// against and the same cap the context policy uses, so "the bar reached
    /// the top" and "compaction starts" can never disagree.
    public static let contextProgressLimitKey = "chat.contextProgress.limitTokens"
    /// Hard floor and the four presets offered by the lightning panel.
    public static let contextProgressMinimum = 50_000
    public static let contextProgressPresets = [150_000, 200_000, 350_000, 500_000]

    /// 0 means "no user cap". Values below the floor are clamped, so a hand
    /// edited preference can never make the bar trigger compaction at 1 token.
    public static var contextProgressLimit: Int {
        let raw = UserDefaults.standard.integer(forKey: contextProgressLimitKey)
        guard raw > 0 else { return 0 }
        return max(contextProgressMinimum, raw)
    }

    public static func setContextProgressLimit(_ tokens: Int?) {
        let d = UserDefaults.standard
        guard let tokens, tokens > 0 else {
            d.removeObject(forKey: contextProgressLimitKey)
            return
        }
        d.set(max(contextProgressMinimum, tokens), forKey: contextProgressLimitKey)
    }

    /// The limit that actually binds for a model whose native window is
    /// `native`, plus whether the user's value is the one doing the binding.
    ///
    /// A user value at or above the native window cannot raise the model's own
    /// ceiling, so it binds nothing: reporting it as "set" while the bar still
    /// measures against the native window is exactly what made repeated
    /// changes look like they did nothing. Both the lightning panel and
    /// `resolvedContextWindow` read this, so the number shown and the number
    /// used can never disagree.
    ///
    /// A value equal to the native window counts as the user's cap: the number
    /// that binds is the same either way, and calling it "not applied" made the
    /// page warn about a limit that was never above the model's.
    public static func effectiveContextProgressLimit(native: Int) -> (limit: Int, isUserCap: Bool) {
        let userValue = contextProgressLimit
        guard userValue > 0 else { return (native, false) }
        guard native > 0 else { return (userValue, true) }
        return userValue <= native ? (userValue, true) : (native, false)
    }

    /// How a token count is written next to the context progress bar and in the
    /// limit settings. `kilo` was the implicit default before this option
    /// existed; it is kept only so a stored value still parses, and `kilo`
    /// itself is no longer offered — the bar goes back to the plain 万 form.
    public enum TokenDisplayStyle: String, Sendable, CaseIterable {
        /// Digits below 10 000, then 1 万 / 1.2 万 / 15 万.
        case tenThousand
        /// Retired: 1 万k / 1.5 万k. Only reachable through a legacy stored
        /// value, which is migrated to `tenThousand` below.
        case kilo
        /// `tenThousand` plus a `tok` suffix: 100tok / 1000tok / 1.2 万tok.
        case tok

        /// `kilo` is deliberately absent: the k suffix is not offered any more.
        public static var allCases: [TokenDisplayStyle] { [.tenThousand, .tok] }

        public var title: String {
            switch self {
            case .tenThousand: return "万"
            case .kilo: return "k"
            case .tok: return "tok"
            }
        }
        public var detail: String {
            switch self {
            case .tenThousand: return "9999 以内直接写数字，1 万起写 1 万、1.2 万、15 万。"
            case .kilo: return "9999 以内直接写数字，1 万起写 1 万k、1.5 万k、100 万k。"
            case .tok: return "9999 以内写 100tok、1000tok；1 万起写 1 万tok、1.2 万tok。"
            }
        }
    }

    public static let tokenDisplayStyleKey = "chat.tokenDisplay.style"

    /// `tenThousand` when nothing has been chosen — the bar reads 1.2 万 rather
    /// than 1.2 万k. A stored `kilo` cannot be told apart from the old implicit
    /// default, so it migrates to the same place instead of leaving an install
    /// stuck on the k suffix.
    public static var tokenDisplayStyle: TokenDisplayStyle {
        guard let raw = UserDefaults.standard.string(forKey: tokenDisplayStyleKey),
              let style = TokenDisplayStyle(rawValue: raw) else { return .tenThousand }
        return style == .kilo ? .tenThousand : style
    }

    public static func setTokenDisplayStyle(_ style: TokenDisplayStyle) {
        UserDefaults.standard.set(style.rawValue, forKey: tokenDisplayStyleKey)
    }

    /// The single token formatter shared by the progress bar, the lightning
    /// panel and the limit page, so one setting can never make them disagree.
    public static func formatTokens(_ tokens: Int, style: TokenDisplayStyle? = nil) -> String {
        let value = max(0, tokens)
        switch style ?? tokenDisplayStyle {
        case .kilo:
            return value >= 10_000 ? wan(value) + "k" : "\(value)"
        case .tenThousand:
            return value >= 10_000 ? wan(value) : "\(value)"
        case .tok:
            return value >= 10_000 ? wan(value) + "tok" : "\(value)tok"
        }
    }

    /// 10 000 → 1 万, 11 000 → 1.1 万, 150 000 → 15 万. Trailing .0 is dropped
    /// so a whole number never reads as "15.0 万".
    private static func wan(_ value: Int) -> String {
        let text = String(format: "%.1f", Double(value) / 10_000)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + "万"
    }

    public enum OutputMetricPlacement: String, Sendable, CaseIterable {
        case tokensInBadge
        case speedInBadge
        public var title: String { self == .tokensInBadge ? "Token 数在徽标、速度在状态条右端" : "速度在徽标、Token 数在状态条右端" }
        public var detail: String {
            self == .tokensInBadge
                ? "上方玻璃徽标显示本轮输出 Token 数，状态条右端显示输出速度。"
                : "已对调：上方玻璃徽标显示输出速度，状态条右端显示本轮输出 Token 数。"
        }
    }

    public enum StatusStripStyle: String, Sendable, CaseIterable {
        case leather
        case native
        public var title: String { self == .leather ? "皮革背景" : "原生背景" }
    }

    public enum SurfaceMode: String, Sendable, CaseIterable {
        case native
        case wallpaper
        public var title: String { self == .native ? "原生背景" : "跟随壁纸透明" }
    }

    public struct Snapshot: Sendable, Equatable {
        public let statusStripStyle: StatusStripStyle
        public let composerSurfaceMode: SurfaceMode
        public let topSurfaceMode: SurfaceMode
    }

    public static var snapshot: Snapshot {
        let d = UserDefaults.standard
        return Snapshot(
            statusStripStyle: StatusStripStyle(rawValue: d.string(forKey: statusStripStyleKey) ?? "") ?? .leather,
            composerSurfaceMode: SurfaceMode(rawValue: d.string(forKey: composerSurfaceModeKey) ?? "") ?? .wallpaper,
            topSurfaceMode: SurfaceMode(rawValue: d.string(forKey: topSurfaceModeKey) ?? "") ?? .wallpaper
        )
    }

    /// Which of the two output values may be shown. Both places exist already;
    /// hiding one only removes that value, never the other place's content.
    public struct OutputMetrics: Sendable, Equatable {
        public let tokensVisible: Bool
        public let speedVisible: Bool
        public let placement: OutputMetricPlacement

        /// At least one value always stays visible, so the strip and badge are
        /// never both emptied by a stale or hand-edited preference.
        public var normalized: OutputMetrics {
            tokensVisible || speedVisible ? self : OutputMetrics(tokensVisible: true, speedVisible: false, placement: placement)
        }
        public var badgeShowsTokens: Bool { placement == .tokensInBadge }
        public var badgeVisible: Bool { badgeShowsTokens ? tokensVisible : speedVisible }
        public var stripVisible: Bool { badgeShowsTokens ? speedVisible : tokensVisible }
    }

    public static var outputMetrics: OutputMetrics {
        let d = UserDefaults.standard
        func flag(_ key: String) -> Bool {
            d.object(forKey: key) == nil ? true : d.bool(forKey: key)
        }
        let metrics = OutputMetrics(
            tokensVisible: flag(outputTokensVisibleKey),
            speedVisible: flag(outputSpeedVisibleKey),
            placement: OutputMetricPlacement(rawValue: d.string(forKey: outputMetricPlacementKey) ?? "") ?? .tokensInBadge
        )
        let normalized = metrics.normalized
        if normalized != metrics { persist(normalized) }
        return normalized
    }

    /// Returns a user-facing reason when the change is refused, else nil.
    public static func setOutputVisible(tokens: Bool? = nil, speed: Bool? = nil) -> String? {
        var metrics = outputMetrics
        let nextTokens = tokens ?? metrics.tokensVisible
        let nextSpeed = speed ?? metrics.speedVisible
        guard nextTokens || nextSpeed else {
            return "Token 数与输出速度至少保留一项显示，不能同时关闭。"
        }
        metrics = OutputMetrics(tokensVisible: nextTokens, speedVisible: nextSpeed, placement: metrics.placement)
        persist(metrics)
        return nil
    }

    public static func swapOutputMetricPlacement() {
        var metrics = outputMetrics
        metrics = OutputMetrics(tokensVisible: metrics.tokensVisible, speedVisible: metrics.speedVisible,
                                placement: metrics.placement == .tokensInBadge ? .speedInBadge : .tokensInBadge)
        persist(metrics)
    }

    private static func persist(_ metrics: OutputMetrics) {
        let d = UserDefaults.standard
        d.set(metrics.tokensVisible, forKey: outputTokensVisibleKey)
        d.set(metrics.speedVisible, forKey: outputSpeedVisibleKey)
        d.set(metrics.placement.rawValue, forKey: outputMetricPlacementKey)
    }

    public enum Command: Sendable, Equatable {
        case statusStrip(StatusStripStyle)
        case composer(SurfaceMode)
        case top(SurfaceMode)

        public var notice: String {
            switch self {
            case .statusStrip(let style):
                return "状态条已切换为\(style.title)，文字、状态点、圆环和工具数据保持真实显示。"
            case .composer(let mode):
                return "输入框已切换为\(mode.title)，透明度跟随现有会话背景透明度设置。"
            case .top(let mode):
                return "顶部区域已切换为\(mode.title)，透明度跟随现有会话背景透明度设置。"
            }
        }
    }

    public static func parse(_ text: String) -> Command? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
        guard !value.isEmpty, value.count <= 80, !value.contains("\n") else { return nil }
        let rules: [(String, Command)] = [
            (#"(?:状态条|运行状态条)(?:使用|切换为|切换|换成|改成|改为|设为|设置为|为)?(?:皮革|皮质)(?:背景|样式)?"#, .statusStrip(.leather)),
            (#"(?:切换|改成|设置|选择)(?:状态条|运行状态条)(?:为|到)?(?:皮革|皮质)(?:背景|样式)?"#, .statusStrip(.leather)),
            (#"(?:状态条|运行状态条)(?:使用|切换为|切换|换成|改成|改为|设为|设置为|为)?(?:原生|系统)(?:背景|样式)?"#, .statusStrip(.native)),
            (#"(?:切换|改成|设置|选择)(?:状态条|运行状态条)(?:为|到)?(?:原生|系统)(?:背景|样式)?"#, .statusStrip(.native)),
            (#"(?:恢复|还原)(?:状态条|运行状态条)?(?:为)?原生(?:背景|样式)?"#, .statusStrip(.native)),
            (#"(?:输入框|输入栏|编辑框)(?:使用|恢复|还原|切换为|切换|换成|改成|改为|设为|设置为|为)?原生(?:背景)?"#, .composer(.native)),
            (#"(?:输入框|输入栏|编辑框)(?:使用|切换为|切换|换成|改成|改为|设为|设置为|为)?(?:跟随|适配)(?:自定义)?壁纸(?:显示)?(?:透明|透明度|背景)?"#, .composer(.wallpaper)),
            (#"(?:恢复|还原)(?:输入框|输入栏|编辑框)(?:为)?原生(?:背景)?"#, .composer(.native)),
            (#"(?:顶部区域|顶部栏|导航栏)(?:也)?(?:使用|恢复|还原|切换为|切换|换成|改成|改为|设为|设置为|为)?原生(?:背景)?"#, .top(.native)),
            (#"(?:顶部区域|顶部栏|导航栏)(?:也)?(?:使用|切换为|切换|换成|改成|改为|设为|设置为|为)?(?:跟随|适配)(?:自定义)?壁纸(?:显示)?(?:透明|透明度|背景)?"#, .top(.wallpaper)),
            (#"(?:恢复|还原)(?:顶部区域|顶部栏|导航栏)(?:为)?原生(?:背景)?"#, .top(.native))
        ]
        for (body, command) in rules {
            let pattern = #"\A(?:请)?(?:把|将)?"# + body + #"[。！!]?\z"#
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil else { continue }
            return command
        }
        return nil
    }

    public static func apply(_ command: Command) {
        let d = UserDefaults.standard
        switch command {
        case .statusStrip(let style): d.set(style.rawValue, forKey: statusStripStyleKey)
        case .composer(let mode): d.set(mode.rawValue, forKey: composerSurfaceModeKey)
        case .top(let mode): d.set(mode.rawValue, forKey: topSurfaceModeKey)
        }
    }

    /// A native surface follows the wallpaper's own opacity: the stronger the
    /// wallpaper, the more transparent the composer, top bar and native status
    /// strip become. At full wallpaper opacity the surfaces are fully
    /// transparent, leaving only their text and controls (which is what was
    /// asked for: "输入框全透明，跟随壁纸调节").
    public static var wallpaperSurfaceOpacity: Double {
        guard hasCustomWallpaper else { return 1 }
        let wallpaper = dBackgroundOpacity
        return min(1, max(0, 1 - wallpaper))
    }

    public static var hasCustomWallpaper: Bool {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ChatAppearance", isDirectory: true)
        return FileManager.default.fileExists(atPath: root.appendingPathComponent("background.original").path)
    }

    private static var dBackgroundOpacity: Double {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "chat.background.opacity") != nil else { return 1 }
        let value = defaults.double(forKey: "chat.background.opacity")
        return value.isFinite ? min(1, max(0, value)) : 1
    }
}
