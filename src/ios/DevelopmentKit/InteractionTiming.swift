import Foundation
import SwiftUI

/// Shared wall-clock policy. Requests snapshot seconds once: changing the
/// setting never extends a prompt the user already saw.
enum InteractionTiming {
    static let confirmationKey = "minis.confirmation.timeoutSeconds"
    static let questionKey = "agent.tools.userAsk.timeoutMinutes"
    static var confirmationSeconds: TimeInterval {
        let value = UserDefaults.standard.double(forKey: confirmationKey)
        return value.isFinite && (5...3600).contains(value) ? value : 60
    }
    static var questionMinutes: Int {
        let value = UserDefaults.standard.object(forKey: questionKey) as? Int ?? 5
        return (1...1440).contains(value) ? value : 5
    }
    struct Command: Equatable {
        enum Kind: Equatable { case confirmation, question }
        let kind: Kind
        let seconds: Int
        var notice: String {
            let subject = kind == .confirmation ? "确认弹窗" : "问答"
            return subject + "倒计时已设为" + (seconds % 60 == 0 ? "\(seconds / 60)分钟" : "\(seconds)秒") + "，从下一次请求生效。"
        }
    }
    /// Fully anchored, real user input only. Negations, quotes, mixed tasks,
    /// tool output and model arguments never change local authorization policy.
    static func parse(_ text: String) -> Command? {
        let pattern = #"^(?:请)?(?:把|将)?\s*(确认弹窗|弹窗确认|用户提问|会话提问|提问|问答)(?:的)?\s*(?:倒计时(?:时间)?|超时时间|过期时间|时限)\s*(?:(?:设置|调整|修改|改)(?:成|为)?|设为|改为|为)?\s*([0-9一二两三四五六七八九十百]+)\s*(分钟|分|秒)\s*[。！!]?\s*$"#
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
              let subjectRange = Range(match.range(at: 1), in: normalized),
              let valueRange = Range(match.range(at: 2), in: normalized),
              let unitRange = Range(match.range(at: 3), in: normalized),
              let value = number(String(normalized[valueRange])), value > 0, value <= 86400 else { return nil }
        let kind: Command.Kind = normalized[subjectRange].contains("确认") ? .confirmation : .question
        let seconds = normalized[unitRange] == "秒" ? value : value * 60
        // Questions preserve existing minute-based settings and UI. Seconds
        // are accepted for confirmation; question minutes must be whole.
        if kind == .confirmation { guard (5...3600).contains(seconds) else { return nil } }
        else { guard (60...86400).contains(seconds), seconds % 60 == 0 else { return nil } }
        return Command(kind: kind, seconds: seconds)
    }
    private static func number(_ text: String) -> Int? {
        if let value = Int(text) { return value }
        let digits: [Character: Int] = ["一":1,"二":2,"两":2,"三":3,"四":4,"五":5,"六":6,"七":7,"八":8,"九":9]
        if text == "十" { return 10 }
        if text.count == 1 { return text.first.flatMap { digits[$0] } }
        if text.contains("十"), text.filter({ $0 == "十" }).count == 1 {
            let parts = text.split(separator: "十", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ $0.count <= 1 }) else { return nil }
            let tens: Int? = parts[0].isEmpty ? 1 : parts[0].first.flatMap { digits[$0] }
            let ones: Int? = parts[1].isEmpty ? 0 : parts[1].first.flatMap { digits[$0] }
            if let tens, let ones { return tens * 10 + ones }
        }
        return nil
    }
    static func apply(_ command: Command) {
        switch command.kind {
        case .confirmation: UserDefaults.standard.set(command.seconds, forKey: confirmationKey)
        case .question: UserDefaults.standard.set(command.seconds / 60, forKey: questionKey)
        }
    }
}

struct InteractionCountdown: View {
    let expiresAt: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int(ceil(expiresAt.timeIntervalSince(context.date))))
            Label(String(format: "%d:%02d", remaining / 60, remaining % 60), systemImage: "timer")
                .font(.caption.monospacedDigit()).foregroundColor(remaining <= 10 ? .orange : .secondary)
                .accessibilityLabel("剩余\(remaining)秒")
        }
    }
}


extension Notification.Name {
    static let interactionTimingChanged = Notification.Name("minis.interactionTimingChanged")
}
