import Foundation

/// App-global presentation preferences, independent of execution/thinking levels
/// and connection retry timing. Only the real user-message send path may apply
/// parsed commands; model output, quoted messages and tool results must not.
public enum ConnectionDisplayPreferences {
    public static let iconStyleKey = "minis.connectionDisplay.iconStyle"
    public static let thinkingStyleKey = "minis.connectionDisplay.thinkingStyle"

    public enum IconStyle: String, Sendable, CaseIterable {
        case globe, connection
    }
    public enum ThinkingStyle: String, Sendable, CaseIterable {
        case minisDefault, apelin
    }
    public struct Snapshot: Sendable, Equatable {
        public let iconStyle: IconStyle
        public let thinkingStyle: ThinkingStyle
    }
    public static var snapshot: Snapshot {
        let defaults = UserDefaults.standard
        return Snapshot(
            iconStyle: defaults.string(forKey: iconStyleKey).flatMap(IconStyle.init(rawValue:)) ?? .globe,
            thinkingStyle: defaults.string(forKey: thinkingStyleKey).flatMap(ThinkingStyle.init(rawValue:)) ?? .minisDefault
        )
    }

    public enum Command: Sendable, Equatable {
        case icon(IconStyle)
        case thinking(ThinkingStyle)

        public var notice: String {
            let selection: String
            switch self {
            case .icon(.globe): selection = "已切换为地球连接图标"
            case .icon(.connection): selection = "已切换为连接状态图标"
            case .thinking(.minisDefault): selection = "已恢复默认 Minis 思考字样"
            case .thinking(.apelin): selection = "已切换为 Ape 详细思考显示"
            }
            return selection + "。这是全局显示偏好，已保存并立即应用于所有会话；工具状态照常显示，不改变模型思考等级、执行模式或网络重试。"
        }
    }

    /// Accept one explicit imperative, never a substring in ordinary prose.
    /// Anchored allowlists reject quotes, negations, questions and mixed commands.
    public static func parse(_ text: String) -> Command? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
        guard !value.isEmpty, value.count <= 64,
              value.rangeOfCharacter(from: .newlines) == nil else { return nil }
        let rules: [(String, Command)] = [
            (#"(?:显示|使用|换成|改成|切换(?:为|成|到)?)(?:地球|全球)图标"#, .icon(.globe)),
            (#"(?:显示|使用|换成|改成|切换(?:为|成|到)?)(?:连接|网络连接|连接状态)图标"#, .icon(.connection)),
            (#"(?:恢复|还原)(?:默认)?(?:minis)?思考(?:字样|文字|显示|样式)"#, .thinking(.minisDefault)),
            (#"(?:使用|显示|切换(?:为|成|到)?)(?:默认)?minis思考(?:字样|文字|显示|样式)"#, .thinking(.minisDefault)),
            (#"(?:使用|显示|换成|改成|切换(?:为|成|到)?)(?:ape|apelin)思考(?:字样|文字|显示|样式)"#, .thinking(.apelin))
        ]
        for (pattern, command) in rules {
            let anchored = #"\A(?:请)?(?:"# + pattern + #")[。！!]?\z"#
            guard let regex = try? NSRegularExpression(pattern: anchored) else { continue }
            if regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil {
                return command
            }
        }
        return nil
    }

    public static func parse(text: String) -> Command? { parse(text) }

    /// UserDefaults writes are observed by the presentation views' @AppStorage.
    /// No networking, cancellation, probing or request scheduling occurs here.
    public static func apply(_ command: Command) {
        switch command {
        case .icon(let style): UserDefaults.standard.set(style.rawValue, forKey: iconStyleKey)
        case .thinking(let style): UserDefaults.standard.set(style.rawValue, forKey: thinkingStyleKey)
        }
    }
}
