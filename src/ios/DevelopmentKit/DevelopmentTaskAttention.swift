import Foundation
import ApelinProtocol

/// Native work finishes in the daemon, often after the user has left the task
/// page — and only that page ever polled it. So a finished build, install or
/// native command announced nothing. This follows the tasks a chat started and
/// publishes one attention event on the terminal state; the existing delivery
/// path then posts a system notification when the user is away, under the
/// permission handling in `NotificationPermissionState`.
@MainActor
final class DevelopmentTaskAttention {
    static let shared = DevelopmentTaskAttention()

    private struct Track {
        let label: String
        let project: String
        let sid: String?
        let kind: Kind
    }
    private enum Kind { case build, environment, nativeRun }

    private var followers: [String: Task<Void, Never>] = [:]
    private var announced: Set<String> = []
    private static let lifetime: TimeInterval = 60 * 60
    private static let pollWait = 15_000

    /// Called with every successful host result. Only task-starting operations
    /// that return a task handle begin a follow; everything else is ignored.
    func observe(operation: String, envelope: Any, sessionID: String?) {
        guard let dictionary = envelope as? NSDictionary,
              let data = dictionary["data"] as? [String: Any],
              let taskID = data["taskID"] as? String, !taskID.isEmpty else { return }
        let track: Track
        switch operation {
        case "buildStart":
            track = Track(label: "构建", project: data["projectID"] as? String ?? "", sid: sessionID, kind: .build)
        case "installPackage":
            track = Track(label: "安装", project: data["projectID"] as? String ?? "", sid: sessionID, kind: .build)
        case "environmentPrepare", "environmentStart", "toolchainInstall", "sdkImport":
            track = Track(label: "环境准备", project: data["projectID"] as? String ?? "", sid: sessionID, kind: .environment)
        case "nativeRunStart":
            track = Track(label: "原生命令", project: data["projectID"] as? String ?? "", sid: sessionID, kind: .nativeRun)
        default:
            return
        }
        start(taskID: taskID, track: track)
    }

    private func start(taskID: String, track: Track) {
        guard followers[taskID] == nil else { return }
        // Announce the start as its own family, so "构建中" and "构建完成"
        // are distinguishable by icon, colour and cue — not only by wording.
        let startKind: String
        switch track.kind {
        case .build: startKind = track.label == "安装" ? "install" : "build"
        case .environment: startKind = "environment"
        case .nativeRun: startKind = "nativeRun"
        }
        // A new task makes the previous result in this session stale.
        SessionAttentionCenter.shared.clearCompletedTask(sessionID: track.sid)
        SessionAttentionCenter.shared.publish(
            sessionID: track.sid,
            kind: startKind,
            title: track.label + "已开始" + (track.project.isEmpty ? "" : "：" + String(track.project.prefix(24))),
            message: "任务已在后台开始运行。",
            key: "native-task-start-" + taskID,
            system: true,
            duration: 7
        )
        followers[taskID] = Task { [weak self] in
            let deadline = Date().addingTimeInterval(Self.lifetime)
            var cursor: EventSeq = .start
            var misses = 0
            while Date() < deadline, !Task.isCancelled {
                do {
                    let batch: TaskEventBatch
                    switch track.kind {
                    case .build:
                        batch = try await DevelopmentAPI.send(BuildAttachRequest(
                            taskID: TaskID(taskID), afterSeq: cursor, waitMilliseconds: Self.pollWait))
                    case .environment:
                        batch = try await DevelopmentAPI.send(EnvironmentAttachRequest(
                            taskID: TaskID(taskID), afterSeq: cursor, waitMilliseconds: Self.pollWait))
                    case .nativeRun:
                        batch = try await DevelopmentAPI.send(NativeRunAttachRequest(
                            taskID: TaskID(taskID), afterSeq: cursor, waitMilliseconds: Self.pollWait))
                    }
                    cursor = batch.lastSeq
                    misses = 0
                    if batch.state.isTerminal {
                        self?.announce(taskID: taskID, track: track, batch: batch)
                        break
                    }
                } catch {
                    // A lost attach is not a failed task: the daemon keeps the
                    // record. Retry a few times, then stop polling quietly.
                    misses += 1
                    if misses >= 6 { break }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
            self?.followers[taskID] = nil
            // The start event is the only thing keeping the native strip and
            // the status strip in "构建中"/"安装中": nothing else removed it,
            // so a finished task left both spinning and reading as in
            // progress forever. Cleared on every exit path — terminal state,
            // a lost attach, or the deadline.
            SessionAttentionCenter.shared.resolveKey(sessionID: track.sid,
                                                     key: "native-task-start-" + taskID,
                                                     removeSystem: false)
        }
    }

    private func announce(taskID: String, track: Track, batch: TaskEventBatch) {
        guard !announced.contains(taskID) else { return }
        announced.insert(taskID)
        let succeeded = batch.state == .succeeded
        if track.kind == .build {
            SessionAttentionCenter.shared.noteCompletedTask(
                sessionID: track.sid,
                kind: track.label == "安装" ? "install" : "build",
                succeeded: succeeded)
        }
        let where_ = track.project.isEmpty ? "当前项目" : String(track.project.prefix(24))
        let title = succeeded ? "\(track.label)完成：\(where_)" : "\(track.label)未完成：\(where_)"
        var message = succeeded ? "原生任务已成功结束。" : "原生任务结束状态：\(batch.state.rawValue)。"
        if let last = batch.events.last(where: { $0.kind == "stage" || $0.kind == "progress" }),
           let text = last.payload?.stringValue, !text.isEmpty {
            message += " " + String(text.prefix(160))
        }
        SessionAttentionCenter.shared.publish(
            sessionID: track.sid,
            kind: "outcome",
            title: title,
            message: message,
            key: "native-task-" + taskID,
            system: true
        )
    }

    /// Stops following (e.g. the user deleted the session).
    func cancel(sessionID: String) {
        for (id, task) in followers { task.cancel(); followers[id] = nil }
        _ = sessionID
    }
}
