#!/usr/bin/env python3
"""Offline SpendSummarySheet checks. A Swift host also runs the actual formatter."""
from pathlib import Path
import re
import shutil
import subprocess
import unittest

UI = (Path(__file__).resolve().parents[1] / 'SpendSummarySheet.swift').read_text()

# Raw tokens, Chinese, decimal international. Include both sides of half-up carries.
CASES = [
    (100_364_700, '1.0036亿', '100.3647M'),
    (50_002_422, '5000.2422万', '50.0024M'),
    (134_820_000, '1.3482亿', '134.82M'),
    (1_000_000, '100万', '1M'),
    (10_002_442, '1000.2442万', '10.0024M'),
    (1_024_420_000, '10.2442亿', '1.0244B'),
    (0, '0', '0'),
    (999, '999', '999'),
    (1_000, '1000', '1K'),
    (9_999, '9999', '9.999K'),
    (10_000, '1万', '10K'),
    (10_001, '1.0001万', '10.001K'),
    (999_999, '99.9999万', '999.999K'),
    (1_000_049, '100.0049万', '1M'),
    (1_000_050, '100.005万', '1.0001M'),
    (99_999_999, '9999.9999万', '100M'),
    (100_000_000, '1亿', '100M'),
    (100_004_999, '1亿', '100.005M'),
    (100_005_000, '1.0001亿', '100.005M'),
    (999_999_949, '10亿', '999.9999M'),
    (999_999_950, '10亿', '1B'),
    (1_000_000_000, '10亿', '1B'),
    (999_999_949_999, '9999.9995亿', '999.9999B'),
    (999_999_950_000, '9999.9995亿', '1T'),
    (999_999_994_999, '9999.9999亿', '1T'),
    (999_999_995_000, '1万亿', '1T'),
    (1_000_000_000_000, '1万亿', '1T'),
    (1_234_567_849_949_999_999, '1234567.8499万亿', '1234567.8499T'),
    (1_234_567_849_950_000_000, '1234567.85万亿', '1234567.85T'),
    (2**63 - 1, '9223372.0369万亿', '9223372.0369T'),
    (-2**63, '-9223372.0369万亿', '-9223372.0369T'),
]


class SpendTokenUnits(unittest.TestCase):
    def test_shared_selection(self):
        self.assertIn('static let preferenceKey = "spendSummary.tokenUnit"', UI)
        for view in ('SpendSummarySheet', 'SpendDetail'):
            body = UI.split(f'struct {view}: View {{', 1)[1].split('\n}', 1)[0]
            self.assertIn('@AppStorage(SpendTokenUnit.preferenceKey) private var unit: SpendTokenUnit = .chinese', body)
            self.assertIn('SpendTokenUnitPicker(unit: $unit)', body)
        self.assertIn('Picker("Token 单位", selection: $unit)', UI)
        for tag in ('chinese', 'international'):
            self.assertIn(f'.tag(SpendTokenUnit.{tag})', UI)

    def test_all_display_paths(self):
        for call in ('SpendColumns(tokens: data.tokenTotals', 'SpendProviderCard(data: data, account: a',
                     'SpendColumns(tokens: [today.tokens, yesterday, total]',
                     'SpendMetrics(t: p.value.tokens', 'SpendMetrics(t: row.value.tokens'):
            self.assertIn(call + ', unit: unit)', UI)
        for field in ('tokens[i].total', 't.total', 't.input', 't.output', 't.read', 't.write',
                      'd.value.tokens.total', 'item.value.tokens.total'):
            self.assertIn(f'unit.format({field})', UI)
            self.assertNotIn(f'{field}.formatted(', UI)

    def test_measurements_not_scaled(self):
        self.assertIn(r'\(t.count) 条', UI)
        self.assertIn('Int(t.hit * 100)', UI)
        self.assertIn('Double(d.value.tokens.total)', UI)
        self.assertIn('$0.value.tokens.total > $1.value.tokens.total', UI)
        self.assertIn('SpendUI.money(p.value, divisor: n)', UI)
        self.assertIn('code.isEmpty ? unit.format(item.value.tokens.total) + " Token" : SpendUI.money(item.value)', UI)

    @unittest.skipUnless(shutil.which('swift'), 'Swift interpreter required')
    def test_swift_formatter(self):
        # Exercise the sheet's pure Swift enum directly, without SwiftUI or a second implementation.
        formatter = re.search(r'^private enum SpendTokenUnit: String \{.*?^\}', UI, re.M | re.S)
        self.assertIsNotNone(formatter)
        rows = CASES + CASES[::-1]
        numbers = ', '.join(str(n) for n, _, _ in rows)
        program = formatter.group() + f'\nlet counts: [Int] = [{numbers}]\n' + '''
for n in counts {
    print(SpendTokenUnit.chinese.format(n), SpendTokenUnit.international.format(n))
}
'''
        lines = subprocess.check_output(['swift', '-'], input=program, text=True, timeout=60).splitlines()
        self.assertEqual(len(lines), len(rows))
        for (n, chinese, international), line in zip(rows, lines):
            with self.subTest(tokens=n):
                self.assertEqual(line, f'{chinese} {international}')


if __name__ == '__main__':
    unittest.main()
