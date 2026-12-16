import Foundation

/// UI feedback grace and request timeouts are independent. Settings are captured
/// once per connection attempt, never changed by model/tool-supplied prose.
public enum ConnectionRetryTiming {
    static let waitKey = "minis.connection.waitSeconds"
    static let pauseKey = "minis.connection.pauseSeconds"
    static let foreverKey = "minis.connection.waitForever"
    public static let feedbackGraceSeconds: TimeInterval = 30
    public struct Snapshot: Sendable, Equatable {
        public let waitSeconds: TimeInterval
        public let pauseSeconds: TimeInterval
        public let waitForever: Bool
        public init(waitSeconds: TimeInterval, pauseSeconds: TimeInterval, waitForever: Bool = true) {
            self.waitSeconds = waitSeconds; self.pauseSeconds = pauseSeconds; self.waitForever = waitForever
        }
    }
    public static var waitSeconds: TimeInterval { snapshot.waitSeconds }
    public static var pauseSeconds: TimeInterval { snapshot.pauseSeconds }
    public static var snapshot: Snapshot {
        let defaults = UserDefaults.standard
        let wait = defaults.double(forKey: waitKey)
        // Latest user choice: wait is a presentation threshold only. Old
        // auto-pause preferences cannot reactivate client request deadlines.
        return Snapshot(waitSeconds: wait.isFinite && (60...3600).contains(wait) ? wait : 60,
                        pauseSeconds: 0, waitForever: true)
    }

    struct Command: Equatable {
        var waitSeconds: Int?
        var pauseSeconds: Int?
        var waitForever: Bool? = nil
        var notice: String {
            if pauseSeconds != nil || waitForever == false {
                return "网络计时自动暂停功能已移除；继续等待当前请求，不会因到时而中断或按间隔重发。"
            }
            if let waitSeconds {
                return "连接提示阈值已设为\(waitSeconds)秒；此前显示“正在思考…”，仅在仍未建立连接或确实断开时显示重连提示，不触发自动暂停。"
            }
            return "保持一直等待：网络计时不触发自动暂停和重试；可手动停止，真实断开仍报告错误。"
        }
    }

    static func parse(_ text: String) -> Command? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["网络一直等待", "连接一直等待", "一直等待", "关闭网络自动暂停", "去除网络自动暂停", "取消网络自动暂停", "关闭网络自动重试", "网络持续等待"].contains(value) {
            return Command(waitSeconds: nil, pauseSeconds: nil, waitForever: true)
        }
        if ["恢复网络自动重试", "开启网络自动重试", "开启网络自动暂停"].contains(value) {
            return Command(waitSeconds: nil, pauseSeconds: nil, waitForever: false)
        }
        let prefix = #"(?:请)?(?:把|将)?\s*"#
        let assign = #"(?:时间|时长)?\s*(?:(?:设置|调整|修改|改)(?:成|为)?|设为|改为|为)?\s*"#
        let count = #"([0-9零一二两三四五六七八九十百]+)\s*(分钟|分|秒)"#
        if let groups = match("^" + prefix + #"(?:连接|联网|网络)(?:默认)?等待"# + assign + count + #"\s*(?:[，,、 ]|并|然后)*\s*(?:连接|重试|网络)?暂停"# + assign + count + #"\s*[。！!]?\s*$"#, value),
           let wait = seconds(groups[0], groups[1]), let pause = seconds(groups[2], groups[3]),
           (60...3600).contains(wait), (0...300).contains(pause) {
            return Command(waitSeconds: wait, pauseSeconds: pause)
        }
        if let groups = match("^" + prefix + #"(?:连接|联网|网络)(?:默认)?等待"# + assign + count + #"\s*[。！!]?\s*$"#, value),
           let wait = seconds(groups[0], groups[1]), (60...3600).contains(wait) {
            return Command(waitSeconds: wait, pauseSeconds: nil)
        }
        if let groups = match("^" + prefix + #"(?:连接|重试|网络)暂停"# + assign + count + #"\s*[。！!]?\s*$"#, value),
           let pause = seconds(groups[0], groups[1]), (0...300).contains(pause) {
            return Command(waitSeconds: nil, pauseSeconds: pause)
        }
        return nil
    }
    private static func match(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let hit = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        var values: [String] = []
        for i in 1..<hit.numberOfRanges {
            guard let range = Range(hit.range(at: i), in: text) else { return nil }
            values.append(String(text[range]))
        }
        return values
    }
    private static func seconds(_ value: String, _ unit: String) -> Int? {
        guard let n = number(value), n <= 3600 else { return nil }
        return unit == "秒" ? n : n * 60
    }
    private static func number(_ value: String) -> Int? {
        if let n = Int(value), n >= 0 { return n }
        let digits: [Character: Int] = ["零":0,"一":1,"二":2,"两":2,"三":3,"四":4,"五":5,"六":6,"七":7,"八":8,"九":9]
        if value.count == 1 { return value.first.flatMap { digits[$0] } }
        var total = 0, current = 0
        for c in value {
            if let digit = digits[c] { current = digit }
            else if c == "十" { total += max(1, current) * 10; current = 0 }
            else if c == "百" { total += max(1, current) * 100; current = 0 }
            else { return nil }
        }
        return total + current
    }
    static func apply(_ command: Command) {
        // A legacy pause/restore command cannot undo the explicit removal.
        UserDefaults.standard.set(true, forKey: foreverKey)
        UserDefaults.standard.removeObject(forKey: pauseKey)
        if let wait = command.waitSeconds, (60...3600).contains(wait) {
            UserDefaults.standard.set(wait, forKey: waitKey)
        }
    }
}
