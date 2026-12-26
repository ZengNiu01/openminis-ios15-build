"""压缩倒计时：估计值不得由陈旧样本无限外推。"""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[4]
SRC = (ROOT / 'src/ios/Agent/Chat/CompactTimeEstimate.swift').read_text(encoding='utf-8')
YAML = (ROOT / 'codemagic.yaml').read_text(encoding='utf-8')
SWIFT = Path('/tmp/swift173/swift')


class CompactEtaTests(unittest.TestCase):
    def test_recent_sample_caps_the_estimate(self):
        self.assertIn('static let maxSamples = 3', SRC)
        self.assertIn('static let recentCapFactor = 1.2', SRC)
        self.assertIn('let recentProportional = latest.seconds * n / Double(max(1, latest.count))', SRC)
        self.assertIn('let capped = min(raw, recentProportional * recentCapFactor)', SRC)

    def test_estimate_still_has_a_floor(self):
        self.assertIn('return max(minimumSeconds, capped)', SRC)
        self.assertIn('static let minimumSeconds: Double = 5', SRC)

    def test_runtime_values(self):
        if not SWIFT.exists():
            self.skipTest('local swift toolchain not available')
        body = SRC + '''

func out(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "nil" }
let stale = [CompactTimeSample(count: 100, seconds: 360), CompactTimeSample(count: 90, seconds: 70)]
print(out(CompactTimeEstimate.fit(stale, count: 90)))
let two = [CompactTimeSample(count: 50, seconds: 40), CompactTimeSample(count: 90, seconds: 75)]
print(out(CompactTimeEstimate.fit(two, count: 90)))
print(out(CompactTimeEstimate.fit([], count: 90)))
'''
        with tempfile.NamedTemporaryFile('w', suffix='.swift', delete=False) as fh:
            fh.write(body)
            path = fh.name
        result = subprocess.run([str(SWIFT), '-interpret', path], capture_output=True, text=True, timeout=180)
        self.assertEqual(result.returncode, 0, result.stderr[-400:])
        lines = [line.strip() for line in result.stdout.strip().splitlines() if line.strip()]
        self.assertEqual(len(lines), 3)
        stale_value = float(lines[0])
        self.assertLess(stale_value, 100.0, 'stale 6-minute sample must not drive the estimate')
        self.assertGreater(stale_value, 60.0)
        self.assertAlmostEqual(float(lines[1]), 78.8, delta=2.0)
        self.assertEqual(lines[2], 'nil')

    def test_version_bumped(self):
        self.assertRegex(YAML, r'CLOUD_PACKAGE_VERSION: "1\.15\.\d+"')


if __name__ == '__main__':
    unittest.main()
