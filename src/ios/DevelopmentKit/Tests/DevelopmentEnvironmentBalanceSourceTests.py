#!/usr/bin/env python3
"""Balance toolbar source/parse tests; not an iOS semantic build."""
from pathlib import Path
import unittest
import tree_sitter
import tree_sitter_swift
BASE = Path(__file__).resolve().parents[1]
TITLE = BASE.parent / 'Views/Chat/AIChatView/AIChatView+NavigationTitle.swift'
BALANCE = BASE / 'DevelopmentProviderBalance.swift'

class DevelopmentBalanceSourceTests(unittest.TestCase):
    def test_both_swift_sources_parse(self):
        parser = tree_sitter.Parser(tree_sitter.Language(tree_sitter_swift.language()))
        for path in [TITLE, BALANCE]:
            self.assertFalse(parser.parse(path.read_bytes()).root_node.has_error, path.name)

    def test_real_observable_subscription_not_snapshot_only(self):
        source = BALANCE.read_text()
        self.assertIn('@ObservedObject private var quota = QuotaStore.shared', source)
        self.assertIn('.quotaWatch(instanceId: instanceId', source)
        self.assertIn('quota.subjectId(for: instanceId)', source)
        self.assertIn('quota.pools(of: subject)', source)

    def test_exact_missing_balance_and_original_quota_semantics(self):
        source = BALANCE.read_text()
        self.assertIn('("余额不可用", .normal)', source)
        self.assertIn('QuotaFormat.amount(amount, unit: headline.pool.unit)', source)
        self.assertIn('QuotaToneRules.tone(headline.status)', source)
        self.assertIn('$0.kind == .prepaidBalance', source)
        self.assertIn('headline.status.freshness != .expired', source)
        self.assertNotIn('QuotaFormat.percent', source)
        self.assertNotIn('Double(', source)

    def test_nine_point_same_row_and_badges_padding_preserved(self):
        title = TITLE.read_text()
        self.assertIn('.font(.system(size: 9))', BALANCE.read_text())
        location = title.index('DevelopmentProviderBalance(instanceId:')
        self.assertLess(title.index('Text("\\(detail.providerLabel) · \\(detail.modelName)")'), location)
        self.assertLess(location, title.index('thinkingLevelBadge', location))
        self.assertIn('displayedSpeedTier.badgeSymbol', title)
        self.assertIn('.padding(.bottom, legacyLayout ? 1 : 4)', title[location:location + 250])
        self.assertIn('resolvedInstanceAndModel(for: vm.sessionId)?.instance.id ?? ""', title)

if __name__ == '__main__':
    unittest.main()
