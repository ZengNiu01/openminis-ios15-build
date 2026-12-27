"""实时活动空卡片修复与系统通知保留在通知中心。"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[4]
IOS = ROOT / 'src/ios'
BKA = (IOS / 'Agent/Background/BackgroundKeepAliveManager.swift').read_text(encoding='utf-8')
LA = (IOS / 'Agent/Background/AgentLiveActivityManager.swift').read_text(encoding='utf-8')
WIDGET = (IOS / 'AgentWidget/AgentLiveActivityWidget.swift').read_text(encoding='utf-8')
SETTINGS = (IOS / 'Views/Settings/EnhancedBackgroundSettingsView.swift').read_text(encoding='utf-8')
TASK_ATTENTION = (IOS / 'DevelopmentKit/DevelopmentTaskAttention.swift').read_text(encoding='utf-8')
COMPACTION = (IOS / 'Agent/Chat/AIChatViewModel+Compaction.swift').read_text(encoding='utf-8')
SEND_INTENT = (IOS / 'Agent/Intents/SendPromptIntent.swift').read_text(encoding='utf-8')
YAML = (ROOT / 'codemagic.yaml').read_text(encoding='utf-8')


class LiveActivityCardTests(unittest.TestCase):
    def test_switch_works_without_keep_alive(self):
        # 实时活动开关独立于保活总开关：保活关闭时 isActive 永远为 false。
        body = BKA[BKA.index('func updateLiveActivityIfNeeded'):]
        body = body[:body.index('let sessions = SessionActivityTracker.shared.liveActivitySessions')]
        self.assertIn('let liveActivityWanted = liveActivityEnabled', body)
        self.assertIn('!SessionActivityTracker.shared.busySessions.isEmpty', body)
        self.assertIn('AgentLiveActivityManager.isAudioActive()', body)
        self.assertIn('guard isActive || liveActivityWanted else', body)

    def test_busy_set_change_refreshes_card_when_keep_alive_is_off(self):
        tail = BKA[BKA.index('if busyChanged {\n            evaluateContinuedProcessing'):]
        tail = tail[:tail.index('// MARK: - App Icon Badge')]
        self.assertIn('if liveActivityEnabled, !isActive, !sessions.isEmpty {', tail)
        self.assertIn('updateLiveActivityIfNeeded(source: "busySessions")', tail)

    def test_snapshots_never_empty_while_busy(self):
        body = BKA[BKA.index('private func buildSessionSnapshots'):]
        body = body[:body.index('/// [T-la-refresh-5s]')]
        # 不再在 iOS 16.2 以下直接返回空数组。
        self.assertNotIn('guard #available(iOS 16.2, *) else { return [] }', body)
        self.assertIn('if !running.isEmpty || !waiting.isEmpty {', body)
        self.assertIn('return running + waiting', body)
        # 没有循环卡片时给每个忙碌会话一张占位卡（标题来自已知标题，绝不空）。
        self.assertIn('let fallback = tracker.busySessions.subtracting(tracker.scheduledSessions).sorted()', body)
        self.assertIn('return fallback', body)
        self.assertIn('private func snapshotTitle', body)
        self.assertIn('return tracker.knownTitles[sessionID] ?? ""', body)

    def test_manager_keeps_caller_sessions_and_never_pushes_empty_card(self):
        self.assertEqual(LA.count('if filteredInput.isEmpty, !sessions.isEmpty {'), 2)
        self.assertIn('[LiveActivity][start] tracker filter matched none', LA)
        self.assertIn('[LiveActivity][update] tracker filter matched none', LA)
        self.assertIn('if sessions.isEmpty, !Self.isAudioActive(), !awaitingDismissal {', LA)

    def test_scheduled_card_contract_unchanged(self):
        # ScheduledActiveSessionTests 的源码断言依赖这些字面量。
        self.assertEqual(LA.count('SessionActivityTracker.shared.liveActivitySessions'), 6)
        self.assertNotIn('SessionActivityTracker.shared.activeSessions', LA)
        self.assertIn('let running = tracker.activeSessions.sorted().map', BKA)
        self.assertIn('for: tracker.scheduledSessions.subtracting(tracker.activeSessions).sorted(),', BKA)

    def test_widget_shows_count_and_text(self):
        self.assertIn('var displayedActiveCount: Int {', WIDGET)
        self.assertIn('max(activeSessionCount, sessions.filter { !$0.isCompleted }.count)', WIDGET)
        self.assertNotIn('context.state.activeSessionCount', WIDGET)
        self.assertNotIn('Text("\\(state.activeSessionCount)")', WIDGET)
        self.assertIn('var preparingStatusText: String {', WIDGET)
        # 没有会话行时给出状态文字，而不是只剩一个 0。
        self.assertEqual(WIDGET.count('state.preparingStatusText'), 2)
        self.assertIn('} else if !state.allCompleted {', WIDGET)
        self.assertIn('} else if !context.state.allCompleted {', WIDGET)
        self.assertIn('live_activity.count.one', WIDGET)
        self.assertIn('live_activity.count.other', WIDGET)

    def test_settings_warns_when_system_denies_live_activities(self):
        self.assertIn('static var systemLiveActivityEnabled: Bool {', LA)
        self.assertIn('ActivityAuthorizationInfo().areActivitiesEnabled', LA)
        self.assertIn('if keepAlive.liveActivityEnabled && !AgentLiveActivityManager.systemLiveActivityEnabled {', SETTINGS)


class NotificationCenterTests(unittest.TestCase):
    def test_foreground_delivery_also_lands_in_notification_center(self):
        body = SEND_INTENT[SEND_INTENT.index('willPresent notification'):]
        self.assertIn('[.banner, .sound, .list]', body)
        self.assertNotIn('[.banner, .sound]', body)
        self.assertIn('completionHandler([.banner, .sound, .list])', body)

    def test_start_notices_are_kept_after_the_task_resolves(self):
        self.assertIn('func resolve(sessionID: String?, kind: String, removeSystem: Bool = true)', BKA)
        self.assertIn('func resolveKey(sessionID: String?, key: String, removeSystem: Bool = true)', BKA)
        self.assertIn('func dismiss(_ id: String, removeSystem: Bool)', BKA)
        self.assertIn('if removeSystem {', BKA)
        self.assertIn('key: "native-task-start-" + taskID,\n                                                     removeSystem: false)', TASK_ATTENTION)
        self.assertIn('kind: "compacting",\n                                                  removeSystem: false)', COMPACTION)

    def test_start_notices_only_say_that_the_task_started(self):
        self.assertIn('message: "任务已在后台开始运行。"', TASK_ATTENTION)
        self.assertNotIn('完成或失败会再次通知', TASK_ATTENTION)
        self.assertIn('title: "会话压缩已开始", message: "正在整理历史并生成摘要。"', COMPACTION)
        self.assertNotIn('正在压缩会话', COMPACTION)

    def test_failure_is_still_announced_on_real_failure(self):
        # 结果通知仍然按终态发送：成功/失败/取消各有文案。
        self.assertIn('let title = succeeded ? "\\(track.label)完成：\\(where_)" : "\\(track.label)未完成：\\(where_)"', TASK_ATTENTION)
        self.assertIn('kind: success ? "compactComplete" : "compactFailed"', COMPACTION)

    def test_version_bumped(self):
        self.assertRegex(YAML, r'CLOUD_PACKAGE_VERSION: "1\.15\.\d+"')


if __name__ == '__main__':
    unittest.main()
