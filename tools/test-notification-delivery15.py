#!/usr/bin/env python3
"""System-notification delivery: authorization, explanation, native task follow.

Source contracts only (Linux host): no Swift execution, Xcode build or device run.
"""
from pathlib import Path
import unittest

R = Path(__file__).resolve().parents[1]
I = R / "src/ios"
STATE = (I / "Shared/NotificationPermissionState.swift").read_text()
APP = (I / "AppDelegate.swift").read_text()
BKAM = (I / "Agent/Background/BackgroundKeepAliveManager.swift").read_text()
SETTINGS = (I / "Views/Settings/EnhancedBackgroundSettingsView.swift").read_text()
FOLLOW = (I / "DevelopmentKit/DevelopmentTaskAttention.swift").read_text()
RUNTIME = (I / "DevelopmentKit/DevelopmentRuntime.swift").read_text()


class Authorization(unittest.TestCase):
    def test_status_maps_the_system_answer(self):
        for raw in ["case .notDetermined", "case .denied", "case .authorized",
                    "case .provisional", "case .ephemeral"]:
            self.assertIn(raw, STATE)
        self.assertIn("self == .authorized || self == .provisional || self == .ephemeral", STATE)

    def test_asks_only_when_the_system_has_never_asked(self):
        self.assertIn("case .notDetermined, .unknown:", STATE)
        self.assertIn("requestAuthorization(options: [.alert, .sound, .badge])", STATE)
        self.assertIn("guard !self.requestInFlight else", STATE)
        self.assertIn("if reason == .launch, didPromptAtLaunch", STATE)

    def test_launch_asks_only_when_the_toggle_is_on(self):
        self.assertIn("NotificationPermissionState.shared.observeActivation()", APP)
        self.assertIn("if BackgroundKeepAliveManager.shared.backgroundNotificationsEnabled {", APP)
        self.assertIn("ensureAuthorization(reason: .launch)", APP)
        # Registered before didFinishLaunching returns, next to the tap delegate.
        self.assertLess(APP.index("ShortcutNotificationDelegate.shared.register()"),
                        APP.index("ensureAuthorization(reason: .launch)"))

    def test_denial_is_explained_once_in_app(self):
        self.assertIn('key: "notification-permission"', STATE)
        self.assertIn("system: false", STATE)
        self.assertIn('"notifications.permission.deniedHintShown.v1"', STATE)
        self.assertIn("UserDefaults.standard.set(true, forKey: Self.deniedHintKey)", STATE)


class Delivery(unittest.TestCase):
    def test_delivery_asks_then_delivers_instead_of_dropping(self):
        notify = BKAM.split("private func notify(_ event: Event)", 1)[1].split("private func deliver(", 1)[0]
        self.assertIn("if status == .notDetermined || status == .unknown {", notify)
        self.assertIn("ensureAuthorization(reason: .delivery)", notify)
        self.assertIn("guard resolved.isDeliverable else { return }", notify)
        self.assertIn("self.deliver(event, center: center)", notify)
        self.assertIn("explainDeniedOnce()", notify)
        # The old silent drop is gone.
        self.assertNotIn("guard settings.authorizationStatus == .authorized", notify)

    def test_dedupe_mark_is_taken_only_when_posting(self):
        notify = BKAM.split("private func notify(_ event: Event)", 1)[1].split("private func deliver(", 1)[0]
        self.assertNotIn("notified.insert", notify)
        deliver = BKAM.split("private func deliver(_ event: Event", 1)[1].split("struct SessionAttentionBanners", 1)[0]
        self.assertLess(deliver.index("notified.insert(event.id)"), deliver.index("center.add("))
        self.assertIn("self.notified.remove(event.id)", deliver)

    def test_completion_event_still_published_with_system_flag(self):
        self.assertIn('title: outcome == .completed ? "会话已完成："', BKAM)
        self.assertIn('key: "outcome-"', BKAM)
        self.assertIn("system: Bool = true", BKAM)

    def test_settings_show_the_real_state(self):
        self.assertIn("notificationPermission.status.title", SETTINGS)
        self.assertIn("notificationPermission.status.explanation", SETTINGS)
        self.assertIn("if notificationPermission.status == .denied {", SETTINGS)
        self.assertIn("UIApplication.openSettingsURLString", SETTINGS)
        self.assertIn("ensureAuthorization(reason: .userGesture)", SETTINGS)


class NativeTaskFollow(unittest.TestCase):
    def test_follows_every_task_starting_operation(self):
        for op in ['"buildStart"', '"installPackage"', '"environmentPrepare"', '"nativeRunStart"']:
            self.assertIn(op, FOLLOW)
        self.assertIn("try await DevelopmentAPI.send(BuildAttachRequest(", FOLLOW)
        self.assertIn("try await DevelopmentAPI.send(EnvironmentAttachRequest(", FOLLOW)
        self.assertIn("try await DevelopmentAPI.send(NativeRunAttachRequest(", FOLLOW)

    def test_announces_once_and_only_at_terminal_state(self):
        self.assertIn("if batch.state.isTerminal {", FOLLOW)
        self.assertIn("guard !announced.contains(taskID) else { return }", FOLLOW)
        self.assertIn('key: "native-task-" + taskID', FOLLOW)
        self.assertIn("system: true", FOLLOW)
        self.assertIn('kind: "outcome"', FOLLOW)
        self.assertIn("batch.state == .succeeded", FOLLOW)

    def test_polling_is_bounded(self):
        self.assertIn("lifetime: TimeInterval = 60 * 60", FOLLOW)
        self.assertIn("pollWait = 15_000", FOLLOW)
        self.assertIn("if misses >= 6 { break }", FOLLOW)

    def test_runtime_observes_every_result(self):
        self.assertIn("DevelopmentTaskAttention.shared.observe(operation: name, envelope: result, sessionID: ticket.sessionID)", RUNTIME)


class Packaging(unittest.TestCase):
    def test_app_is_not_a_platform_application(self):
        ent = (R / "Packaging/MinisDevKit/Minis.entitlements").read_text()
        # A platform-application binary is a system app: iOS never lists it in
        # Settings > Notifications and silently refuses registration.
        self.assertNotIn("<key>platform-application</key>", ent)
        self.assertNotIn("com.apple.private.usernotifications.bundle-identifiers", ent.split("<!--")[0])
        self.assertIn("不会出现在", ent)

    def test_real_refusal_reason_is_surfaced(self):
        self.assertIn("lastError", STATE)
        self.assertIn("系统拒绝注册通知：", STATE)
        self.assertIn("notificationPermission.lastError", SETTINGS)


class Syntax(unittest.TestCase):
    def test_parses(self):
        from tree_sitter import Language, Parser
        import tree_sitter_swift
        p = Parser(Language(tree_sitter_swift.language()))
        for f in ["src/ios/Shared/NotificationPermissionState.swift", "src/ios/AppDelegate.swift",
                  "src/ios/Agent/Background/BackgroundKeepAliveManager.swift",
                  "src/ios/Views/Settings/EnhancedBackgroundSettingsView.swift",
                  "src/ios/DevelopmentKit/DevelopmentTaskAttention.swift",
                  "src/ios/DevelopmentKit/DevelopmentRuntime.swift"]:
            tree = p.parse((R / f).read_bytes())
            bad, stack = [], [tree.root_node]
            while stack:
                n = stack.pop()
                if n.type == "ERROR" or n.is_missing:
                    bad.append((n.start_point, n.type))
                stack += n.children
            self.assertEqual(bad, [], f)


if __name__ == "__main__":
    unittest.main(verbosity=2)
