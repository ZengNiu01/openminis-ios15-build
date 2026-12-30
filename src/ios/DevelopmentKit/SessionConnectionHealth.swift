import Foundation
import SwiftUI
import UIKit
import Network
import AudioToolbox
import UserNotifications

/// Route availability is not a server handshake. Only a received model event
/// or an actual native reply can mark that channel connected.
@MainActor final class SessionConnectionHealth: ObservableObject {
    static let shared = SessionConnectionHealth()
    enum Channel: String { case model, native }
    struct State {
        var connected = false
        var detail = "尚未验证连接"
        var started = Date()
        var cycle = 0
        var activeTools: [String: String] = [:]
        var recovery = false
        var modelConnected = false
        var nativeConnected = false
        var lane: Channel = .model
        var requesting = false
        var requestToken: UUID?
    }
    @Published private(set) var states: [String: State] = [:]
    @Published private(set) var routeAvailable = true
    private let monitor = NWPathMonitor()
    private var nativeOnline = false
    private var lastResumeNotice: TimeInterval?
    private var routeGraceTask: Task<Void, Never>?
    private var connectionFailureSince: [String: Date] = [:]
    private var requestTimings: [String: ConnectionRetryTiming.Snapshot] = [:]
    private var failureGraceTasks: [String: Task<Void, Never>] = [:]
    private var establishmentObservers: [String: Task<Void, Never>] = [:]
    private(set) var routeUnavailableSince: Date?
    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let observed = Date()
            let available = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                self.routeAvailable = available
                if available {
                    if self.routeUnavailableSince != nil {
                        for sid in self.states.keys {
                            SessionAttentionCenter.shared.clearProgressNotices(sessionID: sid, networkOnly: true)
                        }
                    }
                    self.routeUnavailableSince = nil
                }
                else if self.routeUnavailableSince == nil { self.routeUnavailableSince = observed }
                self.routeGraceTask?.cancel()
                self.routeGraceTask = nil
                // NWPath is advisory: VPN/Wi-Fi changes can report unavailable
                // while an established HTTP stream is still delivering. Never
                // cancel that stream or overwrite the native/tool lane here.
                if !available, let unavailableSince = self.routeUnavailableSince {
                    self.routeGraceTask = Task { @MainActor [weak self] in
                        do { try await Task.sleep(nanoseconds: UInt64(ConnectionRetryTiming.feedbackGraceSeconds * 1_000_000_000)) }
                        catch { return }
                        guard let self, !Task.isCancelled, !self.routeAvailable,
                              self.routeUnavailableSince == unavailableSince else { return }
                        for (sid, state) in self.states where state.requesting && state.lane == .model && state.activeTools.isEmpty {
                            SessionAttentionCenter.shared.publish(sessionID: sid, kind: "connection",
                                title: "网络路径暂时不可用", message: "仍在等待当前模型请求；网络检测不会取消正在进行的思考或工具任务。",
                                key: "route-" + (state.requestToken?.uuidString ?? sid),
                                occurredAt: unavailableSince.addingTimeInterval(TimeInterval(ConnectionRetryTiming.feedbackGraceSeconds)))
                        }
                    }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "minis.connection.path"))
    }
    func begin(_ sid: String, token: UUID = UUID(), timing: ConnectionRetryTiming.Snapshot = ConnectionRetryTiming.snapshot) {
        failureGraceTasks.removeValue(forKey: sid)?.cancel()
        establishmentObservers.removeValue(forKey: sid)?.cancel()
        SessionAttentionCenter.shared.clearProgressNotices(sessionID: sid, networkOnly: true)
        requestTimings[sid] = timing
        var state = states[sid] ?? State()
        state.modelConnected = false
        if state.activeTools.isEmpty { state.lane = .model }
        state.requesting = true; state.started = Date(); state.requestToken = token
        // Keep the prior visible state during the 30-second feedback grace.
        // A new model wait must not flash the globe over a working tool lane.
        if state.activeTools.isEmpty { state.detail = "正在思考…" }
        states[sid] = state
        // Covers providers that await headers before returning their lazy stream.
        // This task observes only; it never owns/cancels the provider request.
        establishmentObservers[sid] = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return }
                guard let self, self.states[sid]?.requestToken == token,
                      self.states[sid]?.requesting == true,
                      self.states[sid]?.modelConnected == false else { return }
                self.waiting(sid, token: token, since: state.started)
            }
        }
    }
    func received(_ sid: String, channel: Channel = .model, token: UUID? = nil, observedAt: Date = Date()) {
        var state = states[sid] ?? State()
        if channel == .model {
            if let token, state.requestToken != token { return }
            // Streaming thousands of deltas must not re-render the chat every
            // token. Publish only the initial verified connection transition.
            guard !state.modelConnected || state.recovery || state.detail == "正在重新连接" else { return }
            // A verified header after a real drop is the only point where
            // "auto-continued" is true — not the retry countdown, not a
            // scheduled attempt. Announce exactly that transition.
            let resumedAfterDrop = state.recovery || state.detail == "正在重新连接" || connectionFailureSince[sid] != nil
            establishmentObservers.removeValue(forKey: sid)?.cancel()
            state.modelConnected = true; state.recovery = false
            connectionFailureSince[sid] = nil
            failureGraceTasks.removeValue(forKey: sid)?.cancel()
            SessionAttentionCenter.shared.clearProgressNotices(sessionID: sid, networkOnly: true)
            let now = ProcessInfo.processInfo.systemUptime
            if resumedAfterDrop, state.requesting, state.lane == .model, state.activeTools.isEmpty,
               let accepted = token, accepted == state.requestToken,
               SessionAttentionCenter.shared.visibleSessionID == sid,
               !BackgroundKeepAliveManager.shared.userIsAway, !SessionLockStore.shared.appIsLocked,
               AttentionDelivery.fresh(observedAt, at: Date(), duration: 3),
               lastResumeNotice.map({ now - $0 >= 30 }) ?? true {
                lastResumeNotice = now
                SessionAttentionCenter.shared.publish(
                    sessionID: sid, kind: "resumed", title: "会话已自动继续",
                    message: "模型连接已真正接通，本轮继续执行。",
                    key: "resumed-" + accepted.uuidString, system: false, duration: 3, occurredAt: observedAt)
            }
            guard state.activeTools.isEmpty, state.lane == .model else { states[sid] = state; return }
            state.detail = "正在思考…"
            SessionAttentionCenter.shared.resolve(sessionID: sid, kind: "connection")
        } else {
            state.nativeConnected = true
            guard state.lane == .native else { states[sid] = state; return }
            state.recovery = false
            SessionAttentionCenter.shared.resolve(sessionID: sid, kind: "connection")
        }
        state.connected = true
        states[sid] = state
    }
    func awaitingTool(_ sid: String, operation: String, connected: Bool?) {
        var state = states[sid] ?? State()
        let verified = connected ?? nativeOnline
        state.lane = .native; state.nativeConnected = verified; state.connected = verified
        state.started = Date()
        state.detail = operation
        states[sid] = state
    }
    func finishStream(_ sid: String, token: UUID) {
        guard states[sid]?.requestToken == token, states[sid]?.recovery != true else { return }
        establishmentObservers.removeValue(forKey: sid)?.cancel()
        states[sid]?.requesting = false
        // Ending consumption is not proof of an unavailable route. Error
        // recovery owns the delayed failure UI; a successful response keeps
        // its verified connection while the tool/next model phase takes over.
    }
    func disconnected(_ sid: String, detail: String, token: UUID? = nil) {
        guard var state = states[sid] else { return }
        if let token, state.requestToken != token { return }
        if connectionFailureSince[sid] == nil { connectionFailureSince[sid] = Date() }
        let failedSince = connectionFailureSince[sid]!
        let requestToken = state.requestToken
        if failureGraceTasks[sid] == nil {
            failureGraceTasks[sid] = Task { @MainActor [weak self] in
                let threshold = max(60, self?.requestTimings[sid]?.waitSeconds ?? 60)
                let remaining = max(0, threshold - Date().timeIntervalSince(failedSince))
                if remaining > 0 {
                    do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
                    catch { return }
                }
                guard let self, !Task.isCancelled, self.states[sid]?.requestToken == requestToken,
                      self.connectionFailureSince[sid] == failedSince,
                      self.states[sid]?.modelConnected == false,
                      self.states[sid]?.lane == .model, self.states[sid]?.activeTools.isEmpty == true else { return }
                self.states[sid]?.connected = false
                self.states[sid]?.detail = "连接已断开"
                self.states[sid]?.recovery = false
            }
        }
        // Record the transport failure immediately, but delay reconnecting UI
        // until it has remained failed for the feedback threshold. Real tools own their lane.
        state.modelConnected = false
        if Date().timeIntervalSince(connectionFailureSince[sid]!) >= max(60, requestTimings[sid]?.waitSeconds ?? 60),
           state.lane == .model, state.activeTools.isEmpty {
            state.connected = false; state.detail = "连接已断开"; state.recovery = false
        }
        states[sid] = state
    }
    func toolStarted(_ sid: String, id: String, title: String) {
        var state = states[sid] ?? State()
        state.requesting = false
        state.connected = state.lane == .native && nativeOnline
        state.activeTools[id] = String(title.prefix(120))
        state.detail = "正在执行：" + String(title.prefix(120))
        states[sid] = state
    }
    func toolEnded(_ sid: String, id: String) {
        guard var state = states[sid] else { return }
        state.activeTools.removeValue(forKey: id)
        if state.activeTools.isEmpty {
            state.connected = state.lane == .native && nativeOnline
            state.nativeConnected = nativeOnline; state.modelConnected = false
        }
        state.detail = state.activeTools.values.first.map { "正在执行：" + $0 } ?? "工具已返回，准备继续推理"
        states[sid] = state
    }
    func nativePhase(_ sid: String, operation: String) {
        var state = states[sid] ?? State()
        state.detail = "原生引擎：" + operation
        states[sid] = state
    }
    func nativeTransportChanged(_ connected: Bool) {
        nativeOnline = connected
        for sid in Array(states.keys) where states[sid]?.lane == .native {
            states[sid]?.nativeConnected = connected
            states[sid]?.connected = connected
            if !connected { states[sid]?.detail = "原生连接断开，等待重新握手" }
        }
    }
    func stopped(_ sid: String) {
        SessionAttentionCenter.shared.clearProgressNotices(sessionID: sid, networkOnly: true)
        states[sid]?.activeTools.removeAll()
        states[sid]?.recovery = false
        states[sid]?.requesting = false
        states[sid]?.requestToken = nil
        establishmentObservers.removeValue(forKey: sid)?.cancel()
        failureGraceTasks.removeValue(forKey: sid)?.cancel()
        connectionFailureSince[sid] = nil
        requestTimings[sid] = nil
        let connected = states[sid]?.lane == .native && nativeOnline
        states[sid]?.connected = connected
        states[sid]?.detail = "会话已暂停／本轮结束"
    }
    func status(_ sid: String) -> State { states[sid] ?? State() }
    /// A threshold changes the caption only; it never changes transport,
    /// cancellation, tool execution, or retry scheduling.
    func waiting(_ sid: String, token: UUID, since: Date, at now: Date = Date()) {
        guard var state = states[sid], state.requestToken == token,
              state.requesting, state.lane == .model, state.activeTools.isEmpty else { return }
        let elapsed = now.timeIntervalSince(since)
        let timing = requestTimings[sid] ?? ConnectionRetryTiming.snapshot
        guard elapsed >= max(60, timing.waitSeconds) else { return }
        guard state.detail != "正在重新连接" else { return }
        state.detail = "正在重新连接"
        // This is an observational wait, not a failed/paused request.
        states[sid] = state
    }
    /// A real transport failure cannot be repaired by sleeping and replaying
    /// the whole agent loop. Preserve committed tools and return the error.
    func recover(_ sid: String, runID: UUID, cancelled: @escaping @MainActor () -> Bool) async throws {
        try Task.checkCancellation()
        guard !cancelled(), let state = states[sid] else { throw CancellationError() }
        establishmentObservers.removeValue(forKey: sid)?.cancel()
        if state.lane == .model && state.activeTools.isEmpty {
            states[sid]?.modelConnected = false
            states[sid]?.requesting = false
        }
        SessionAttentionCenter.shared.publish(sessionID: sid, kind: "connection", title: "模型连接已断开",
            message: "当前请求已返回连接错误，当前进度与已完成工具保留；没有自动暂停计时或自动重发。可手动继续。",
            key: "connection-failed-" + runID.uuidString)
        throw ChatConnectionLost(message: "模型连接已断开；当前进度已保留，可手动继续。")
    }

}

struct SessionConnectionBadge: View {
    let sessionID: String
    @ObservedObject private var health = SessionConnectionHealth.shared
    var body: some View {
        Text(health.status(sessionID).connected ? "💻" : "🌐")
            .font(.system(size: 13)).frame(width: 18, height: 20)
            .accessibilityLabel(health.status(sessionID).detail)
    }
}
struct SessionExecutionCaption: View {
    let sessionID: String
    @ObservedObject private var health = SessionConnectionHealth.shared
    var body: some View {
        Text(health.status(sessionID).detail).font(.caption).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.tail)
            .transaction { $0.animation = nil }
            .accessibilityLabel(health.status(sessionID).detail)
    }
}

struct ChatConnectionLost: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    static func matches(_ error: Error) -> Bool {
        if error is ChatConnectionLost { return true }
        if let url = error as? URLError {
            return [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut].contains(url.code)
        }
        if let llm = error as? LLMError {
            if case .networkError(let underlying) = llm { return matches(underlying) }
            if case .transientError(let message, let code) = llm, code == nil,
               message.contains("stream stalled mid-generation") { return true }
        }
        if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error { return matches(underlying) }
        return false
    }
}

@MainActor enum MinisCue {
    /// One cue per in-app banner family. The raw value is also the WAV base
    /// name (`minis-<rawValue>.wav`), so adding a kind only needs a new file
    /// plus a case here — no call site has to know the mapping.
    enum Kind: String, CaseIterable {
        case confirmation, exception, connection, notification
        case build, install, network, paused, resumed, respring, compact, error, success

        var title: String {
            switch self {
            case .confirmation: return "需要确认"
            case .exception: return "执行异常"
            case .connection: return "连接状态"
            case .notification: return "一般通知"
            case .build: return "构建"
            case .install: return "安装"
            case .network: return "网络错误"
            case .paused: return "已暂停"
            case .resumed: return "已恢复"
            case .respring: return "重启桌面"
            case .compact: return "上下文压缩"
            case .error: return "错误"
            case .success: return "成功"
            }
        }
    }
    private static var last = Date.distantPast
    private static var sounds: [String: SystemSoundID] = [:]
    private static var heardBanners: [String] = []
    private static var exceptionRuns: [String] = []
    static func exception(run: UUID) {
        let id = run.uuidString
        guard !exceptionRuns.contains(id) else { return }
        exceptionRuns.append(id)
        if exceptionRuns.count > 64 { exceptionRuns.removeFirst(exceptionRuns.count - 64) }
        play(.exception)
    }
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: "minis.shortCues.enabled") as? Bool ?? true
    }

    /// Per-family switches. A missing key means on, so an existing install keeps
    /// every cue it had and only an explicit off silences one family.
    static func kindEnabled(_ kind: Kind) -> Bool {
        UserDefaults.standard.object(forKey: "minis.shortCues.kind." + kind.rawValue) as? Bool ?? true
    }

    static func setKindEnabled(_ value: Bool, for kind: Kind) {
        UserDefaults.standard.set(value, forKey: "minis.shortCues.kind." + kind.rawValue)
    }

    static func play(_ kind: Kind) {
        guard enabled, kindEnabled(kind), UIApplication.shared.applicationState == .active,
              Date().timeIntervalSince(last) >= 1.5 else { return }
        var id = sounds[kind.rawValue] ?? 0
        if id == 0, let url = Bundle.main.url(forResource: "minis-" + kind.rawValue, withExtension: "wav") {
            guard AudioServicesCreateSystemSoundID(url as CFURL, &id) == 0 else { return }
            sounds[kind.rawValue] = id
        }
        guard id != 0 else { return }
        last = Date()
        AudioServicesPlaySystemSound(id)
    }
    static func banner(_ id: String, kind: Kind = .notification) {
        guard !heardBanners.contains(id) else { return }
        heardBanners.append(id)
        if heardBanners.count > 256 { heardBanners.removeFirst(heardBanners.count - 256) }
        play(kind)
    }
    static func notificationSound(_ kind: Kind) -> UNNotificationSound? {
        enabled ? UNNotificationSound(named: UNNotificationSoundName(rawValue: "minis-" + kind.rawValue + ".wav")) : nil
    }
}


/// Tracks a real response header, not "the URLSession exists". Task-local
/// scope prevents another session's response marking this request connected.
final class ModelConnectionProbe: @unchecked Sendable {
    @TaskLocal static var current: ModelConnectionProbe?
    let token = UUID()
    let startedAt = Date()
    let timing = ConnectionRetryTiming.snapshot
    private let lock = NSLock()
    private var headers = false
    func receivedHeaders() { lock.lock(); headers = true; lock.unlock() }
    var verified: Bool { lock.lock(); defer { lock.unlock() }; return headers }
}
