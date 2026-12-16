#!/usr/bin/env python3
"""Output-metric placement/visibility contracts for the chat status surfaces.

The two values keep their own places: the glass badge in the message area and
the right end of the leather strip. "Swap" exchanges what each place shows; at
most one of the two may be hidden. Linux host: source contracts only, no Swift
execution, Xcode build or device run.
"""
from pathlib import Path
import unittest, re

R = Path(__file__).resolve().parents[1]
I = R / "src/ios"
PREFS = (I / "DevelopmentKit/ChatSurfacePreferences.swift").read_text()
STRIP = (I / "DevelopmentKit/ChatRunStatusStrip.swift").read_text()
AREA = (I / "Views/Chat/AIChatView/AIChatView+MessagesArea.swift").read_text()
VIEW = (I / "Views/Chat/AIChatView/AIChatView.swift").read_text()


class MetricPlacement(unittest.TestCase):
    def test_three_keys_are_distinct_and_default_to_badge_tokens(self):
        for key in ["chat.statusStrip.outputTokensVisible",
                    "chat.statusStrip.outputSpeedVisible",
                    "chat.statusStrip.outputMetricPlacement"]:
            self.assertEqual(PREFS.count('"%s"' % key), 1, key)
        self.assertIn("d.object(forKey: key) == nil ? true : d.bool(forKey: key)", PREFS)
        self.assertIn('?? .tokensInBadge', PREFS)
        self.assertIn("case tokensInBadge", PREFS)
        self.assertIn("case speedInBadge", PREFS)

    def test_normalized_keeps_at_least_one_value_visible(self):
        # Mirrors OutputMetrics.normalized: both false is repaired to tokens.
        def normalized(tokens, speed):
            return (tokens, speed) if (tokens or speed) else (True, False)
        self.assertEqual(normalized(False, False), (True, False))
        self.assertEqual(normalized(False, True), (False, True))
        self.assertEqual(normalized(True, True), (True, True))
        self.assertIn("tokensVisible || speedVisible ? self : OutputMetrics(tokensVisible: true, speedVisible: false, placement: placement)", PREFS)
        self.assertIn("if normalized != metrics { persist(normalized) }", PREFS)

    def test_refusing_to_close_both_and_never_persisting_double_false(self):
        self.assertIn("guard nextTokens || nextSpeed else {", PREFS)
        self.assertIn("不能同时关闭", PREFS)
        block = PREFS.split("public static func setOutputVisible", 1)[1].split("public static func swapOutputMetricPlacement", 1)[0]
        # The refusal returns before persist(_:) is reached.
        self.assertLess(block.index("return \"Token 数与输出速度至少保留一项显示"), block.index("persist(metrics)"))

    def test_swap_only_exchanges_placement(self):
        block = PREFS.split("public static func swapOutputMetricPlacement", 1)[1].split("private static func persist", 1)[0]
        self.assertIn("tokensVisible: metrics.tokensVisible, speedVisible: metrics.speedVisible", block)
        self.assertIn(".tokensInBadge ? .speedInBadge : .tokensInBadge", block)

    def test_badge_and_strip_visibility_follow_placement(self):
        self.assertIn("var badgeShowsTokens: Bool { placement == .tokensInBadge }", PREFS)
        self.assertIn("var badgeVisible: Bool { badgeShowsTokens ? tokensVisible : speedVisible }", PREFS)
        self.assertIn("var stripVisible: Bool { badgeShowsTokens ? speedVisible : tokensVisible }", PREFS)
        self.assertIn("placement == .tokensInBadge ? outputSpeedVisible : outputTokensVisible", STRIP)
        self.assertIn("placement == .tokensInBadge ? outputTokensVisible : outputSpeedVisible", STRIP)


class StripRendering(unittest.TestCase):
    def test_strip_renders_either_value_and_hides_cleanly(self):
        self.assertIn("if placement == .tokensInBadge { speed(snapshot) } else { tokens(snapshot) }", STRIP)
        self.assertIn("if stripMetricVisible {", STRIP)
        single = STRIP.split("HStack(spacing: small ? 5 : 8)", 1)[1].split(".font(.system(size: size", 1)[0]
        # Separator lives inside the conditional, so hiding leaves no stray bar.
        self.assertIn("if stripMetricVisible {\n                                separator\n                                stripMetric(snapshot)\n                            }", single)
        self.assertNotIn("speed(snapshot)", single)

    def test_tokens_use_real_snapshot_and_show_placeholder_not_zero(self):
        block = STRIP.split("private func tokens(", 1)[1].split("private func speed(", 1)[0]
        self.assertIn("snapshot.outputTokens.map", block)
        self.assertIn('?? "— ↓"', block)
        self.assertIn("snapshot.speedEstimated", block)
        self.assertNotIn("vm.receivedOutputTokens", block)

    def test_badge_renders_by_placement_with_live_timeline(self):
        self.assertIn("badgeOutputMetric", AREA)
        self.assertIn("TimelineView(.periodic(from: .now, by: 1)) { _ in\n                    HStack(spacing: 6) {", AREA)
        badge = AREA.split("private var badgeOutputMetric", 1)[1].split("/// Whether the floating tool preview", 1)[0]
        self.assertIn("if badgeOutputPlacement == .tokensInBadge {", badge)
        self.assertIn("if outputTokensVisible {", badge)
        self.assertIn("} else if outputSpeedVisible {", badge)
        self.assertIn("MinisReceivedTokensView(", badge)
        self.assertIn("snapshot.tokensPerSecond.map", badge)
        # Only one value per place: the speed branch must not also draw tokens.
        self.assertEqual(badge.count("MinisReceivedTokensView("), 1)

    def test_accessibility_label_follows_placement(self):
        self.assertIn('accessibilityLabel("本轮输出 Token 数，"', STRIP)
        self.assertIn('accessibilityLabel("模型输出速度，"', STRIP)
        self.assertIn('accessibilityLabel("模型输出速度，"', AREA)
        self.assertIn('accessibilityLabel("本轮收到输出Token，', AREA)

    def test_chat_view_observes_same_keys(self):
        for name in ["outputTokensVisible", "outputSpeedVisible", "outputMetricPlacement"]:
            self.assertEqual(VIEW.count("var %s" % name), 1, name)
        self.assertIn("@AppStorage(ChatSurfacePreferences.outputMetricPlacementKey)", VIEW)


class SettingsPage(unittest.TestCase):
    def test_running_metrics_page_has_both_toggles_and_swap(self):
        details = STRIP.split('Section("状态条输出显示")', 1)[1].split('Section("代码与输出")', 1)[0]
        self.assertIn('Toggle("本轮输出 Token 数"', details)
        self.assertIn('Toggle("输出速度"', details)
        self.assertIn('Label("交换这两项所在位置", systemImage: "arrow.left.arrow.right")', details)
        self.assertIn("ChatSurfacePreferences.swapOutputMetricPlacement()", details)
        self.assertIn("至少保留一项", details)
        self.assertIn("不会把两项都放进状态条", details)
        self.assertIn("关闭后该处不占位，状态条自动收缩", details)
        # Toggles write through the guarded API, never straight to UserDefaults.
        self.assertIn("setOutputVisible(tokens: $0)", details)
        self.assertIn("setOutputVisible(speed: $0)", details)
        self.assertNotIn("outputTokensVisible = ", details)


class Syntax(unittest.TestCase):
    def test_parses(self):
        from tree_sitter import Language, Parser
        import tree_sitter_swift
        p = Parser(Language(tree_sitter_swift.language()))
        for f in ["src/ios/DevelopmentKit/ChatSurfacePreferences.swift",
                  "src/ios/DevelopmentKit/ChatRunStatusStrip.swift",
                  "src/ios/Views/Chat/AIChatView/AIChatView+MessagesArea.swift",
                  "src/ios/Views/Chat/AIChatView/AIChatView.swift"]:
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
