import Foundation

import Combine
import SQLite3
import UIKit

/// Restores only this installation's last in-flight primary conversations.
@MainActor
final class LaunchResumeCoordinator {
    static let shared = LaunchResumeCoordinator()
    private let sessionKey = "minis.launchResume.session"
    private let stampKey = "minis.launchResume.stamp"
    /// A marker older than this is not worth auto-continuing: the user has
    /// almost certainly moved on. One day is deliberately generous.
    private let maxAge: TimeInterval = 24 * 60 * 60

    private var prepared = false
    private var draining = false
    private var requested = false
    private var lockObserver: AnyCancellable?
    private let runs: ColdLaunchRuns

    private init() {
        let fm = FileManager.default
        var directory = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory)
            .appendingPathComponent("LaunchResume", isDirectory: true)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try? directory.setResourceValues(options)
        runs = ColdLaunchRuns(file: directory.appendingPathComponent("active-v1.json"))
    }

    func begin(_ vm: AIChatViewModel) {
        guard vm.launchOwner == nil, vm.isProcessing, !vm.compactionBlocksMainTurn, vm.helperConfig == nil,
              vm.remoteDeviceId == nil, let sid = vm.sessionId, !sid.isEmpty,
              !sid.hasPrefix("remote:"), !ViewModelCache.isChildJobSession(sid) else { return }
        let owner = runs.start(session: sid, project: DevelopmentWorkspaceStore.shared.projectID(for: sid))
        vm.launchOwner = owner
        // A retry or resume can reuse the last committed user turn without
        // appending a row. Normal sends arm only with their NEW user message.
        if vm.turnStartedByRetry { checkpointHistory(vm) }
    }

    func checkpointHistory(_ vm: AIChatViewModel) {
        guard let owner = vm.launchOwner, owner.session == vm.sessionId,
              let tail = vm.agentHistory.last, tail.role == .user, let id = tail.dbMessageId else { return }
        runs.checkpoint(owner, anchor: id)
    }

    func checkpoint(_ owner: ColdLaunchRuns.Owner?, id: String?, toolBatch: Bool = false) {
        guard let owner else { return }
        runs.checkpoint(owner, anchor: id, expectsResults: toolBatch)
    }

    func end(_ vm: AIChatViewModel) {
        if let owner = vm.launchOwner { runs.finish(owner) }
        vm.launchOwner = nil
    }

    /// Navigation is merely a hint. Even a Home / share / deep-link launch
    /// must restore other running chats without switching their projects.
    func prepare(sessions: [ChatSession], bypass: Bool) -> String? {
        guard !prepared else { return nil }
        prepared = true
        let local = Set(sessions.filter { !$0.isChild && !$0.isRemote }.map(\.id))
        let legacy = takeLegacyNavigationHint()
        for entry in runs.newestFirst where bypass || !local.contains(entry.owner.session) {
            runs.consume(entry)
        }
        guard !bypass else { return nil }
        let candidate = runs.newestFirst.first { allowed($0.owner.session) && bindingMatches($0) }
        if !runs.pending.isEmpty {
            lockObserver = SessionLockStore.shared.objectWillChange.sink { [weak self] _ in
                Task { @MainActor in self?.resumePending() }
            }
            resumePending()
        }
        if let candidate { return candidate.owner.session }
        if let legacy, local.contains(legacy), allowed(legacy) { return legacy }
        return nil
    }

    private func allowed(_ sid: String) -> Bool {
        let locks = SessionLockStore.shared
        return !locks.appIsLocked && (!locks.globalEnabled || locks.isCurrentlyUnlocked(sid))
    }

    private func bindingMatches(_ entry: ColdLaunchRuns.Entry) -> Bool {
        let ws = DevelopmentWorkspaceStore.shared
        guard ws.projectID(for: entry.owner.session) == entry.owner.project else { return false }
        if let project = entry.owner.project { return !ws.deletingProjectIDs.contains(project) }
        return true
    }

    // Foreground/unlock notifications only drain the frozen launch set. A
    // notification racing an await requests one more pass, never a second pump.
    func resumePending() {
        guard prepared, !runs.pending.isEmpty, UIApplication.shared.applicationState == .active,
              !SessionLockStore.shared.appIsLocked else { return }
        if draining { requested = true; return }
        draining = true
        Task { @MainActor in
            defer {
                self.draining = false
                if self.runs.pending.isEmpty { self.lockObserver = nil }
            }
            await MountedFoldersManager.shared.ensureActivated(timeout: 12)
            let ws = DevelopmentWorkspaceStore.shared
            if self.runs.pending.values.contains(where: { $0.owner.project != nil && ws.project(for: $0.owner.session) == nil }) {
                await ws.reload(silently: true)
            }
            repeat {
                self.requested = false
                for entry in self.runs.newestFirst {
                    await self.restore(entry)
                }
            } while self.requested
        }
    }

    private func eligible(_ entry: ColdLaunchRuns.Entry) -> Bool {
        let sid = entry.owner.session
        guard runs.pending[sid] == entry, UIApplication.shared.applicationState == .active,
              allowed(sid) else { return false } // deferred until foreground or unlock
        guard bindingMatches(entry), !ViewModelCache.isChildJobSession(sid),
              !SessionActivityTracker.shared.isBusy(sid),
              !UserAskCenter.shared.hasPendingAsk(inSession: sid) else {
            runs.consume(entry)
            return false
        }
        if entry.owner.project != nil, DevelopmentWorkspaceStore.shared.project(for: sid) == nil {
            if DevelopmentWorkspaceStore.shared.error == nil { runs.consume(entry) }
            return false
        }
        return true
    }

    private func restore(_ entry: ColdLaunchRuns.Entry) async {
        guard eligible(entry) else { return }
        let sid = entry.owner.session
        guard let expected = await ChatStore.shared.coldLaunchTail(sid) else {
            runs.consume(entry)
            return
        }
        guard eligible(entry) else { return }
        let cache = ViewModelCache.shared
        let vm = cache.getOrCreate(for: sid).vm
        guard idle(vm, sid) else { runs.consume(entry); return }
        if vm.isLoadingSession || !vm.hasCompletedInitialLoad || vm.messages.isEmpty {
            await vm.loadSession(forLaunchRecovery: true)
        }
        guard eligible(entry) else { return }
        // A user stop, another VM, deletion, a sync edit, or a recovered ask
        // may have won while the history was being read. No await after claim.
        let current = await ChatStore.shared.coldLaunchTail(sid)
        guard eligible(entry) else { return }
        guard cache.get(for: sid) === vm, idle(vm, sid), current == expected,
              vm.hasCompletedInitialLoad, !vm.isLoadingSession, vm.canResume,
              vm.agentHistory.last?.dbMessageId == expected,
              matches(entry, vm) else { runs.consume(entry); return }
        guard runs.consume(entry) else { return }
        vm.resume()
        if AIChatViewModel.activeSessionId == sid { vm.forceScrollToBottom.send() }
    }

    private func idle(_ vm: AIChatViewModel, _ sid: String) -> Bool {
        vm.sessionId == sid && vm.remoteDeviceId == nil && vm.helperConfig == nil &&
        !vm.isProcessing && !vm.isCompacting && !vm.seamlessCompactionScheduled &&
        !vm.isTruncatingForRetry && !vm.userDidCancel && !vm.isDrainingQueue
    }

    private func matches(_ entry: ColdLaunchRuns.Entry, _ vm: AIChatViewModel) -> Bool {
        let history = vm.agentHistory
        guard let tail = history.last, tail.role == .user, !tail.parts.isEmpty,
              let last = vm.messages.last else { return false }
        let receipts = tail.parts.compactMap { part -> String? in
            if case .toolResult(let id, _, _, _, _, _, _, _, _) = part { return id }
            return nil
        }
        guard last.role == .assistant || (last.role == .user && last.historyAnchorId == tail.anchorId),
              let tailID = tail.dbMessageId else { return false }
        let assistant = history.dropLast().last
        let calls = assistant?.parts.compactMap { part -> String? in
            if case .toolUse(let id, _, _, _) = part { return id }
            return nil
        } ?? []
        let previous = assistant?.role == .assistant && assistant?.isInterrupted == false ? assistant?.dbMessageId : nil
        return entry.matches(tail: tailID, visibleUser: last.role == .user, assistant: previous,
                             calls: calls, receipts: receipts, partCount: tail.parts.count)
    }

    // Old single-slot markers have no message or project ownership: they
    // may select the old chat on upgrade but cannot authorize execution.
    private func takeLegacyNavigationHint() -> String? {
        let defaults = UserDefaults.standard
        defer {
            defaults.removeObject(forKey: sessionKey)
            defaults.removeObject(forKey: stampKey)
        }
        guard let sid = defaults.string(forKey: sessionKey), !sid.isEmpty else { return nil }
        let stamp = defaults.double(forKey: stampKey)
        guard stamp > 0, Date().timeIntervalSince1970 - stamp <= maxAge else { return nil }
        return sid
    }
}

extension ChatStore {
    /// Same order as loadMessages. Check existence and the actual LAST row,
    /// not the last user row before a finished response or a pending ask.
    func coldLaunchTail(_ sid: String) -> String? {
        let sql = """
            SELECT m.id, m.role FROM messages m JOIN sessions s ON s.id = m.session_id
            WHERE m.session_id = ? AND s.parent_session_id IS NULL
            ORDER BY m.sort_order DESC, m.created_at DESC, m.id DESC LIMIT 1
            """
        var statement: OpaquePointer?
        guard let db, sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, sid, -1, transient)
        guard sqlite3_step(statement) == SQLITE_ROW,
              Self.colText(statement, 1) == MessageRole.user.rawValue else { return nil }
        return Self.colText(statement, 0)
    }
}
