"""压缩倒计时：估计值不得由陈旧样本无限外推。"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[4]
SRC = (ROOT / 'src/ios/Agent/Chat/CompactTimeEstimate.swift').read_text(encoding='utf-8')
YAML = (ROOT / 'codemagic.yaml').read_text(encoding='utf-8')
FRONTEND = os.environ.get('SWIFT_FRONTEND') or shutil.which('swift-frontend') or '/tmp/swift173/swift'
SWIFT = [FRONTEND, '-interpret'] if Path(FRONTEND).is_file() else [shutil.which('swift')]


class CompactEtaTests(unittest.TestCase):
    def test_recent_sample_caps_the_estimate(self):
        self.assertIn('static let maxSamples = 3', SRC)
        self.assertIn('static let recentCapFactor = 1.2', SRC)
        self.assertIn('let recentProportional = latest.seconds * n / max(1, x(latest))', SRC)
        self.assertIn('let capped = min(raw, recentProportional * recentCapFactor)', SRC)

    def test_request_measurement_and_commit_only_sampling(self):
        comp = (ROOT / 'src/ios/Agent/Chat/AIChatViewModel+Compaction.swift').read_text()
        self.assertNotIn('ContextSizeMeter.estimateTokens(toCompact)', comp)
        self.assertIn('ContextSizeMeter.estimateTokens(compactUserMessage) + ContextSizeMeter.estimateTokens(systemPrompt)', comp)
        self.assertIn('model: entry.id, size: segmentSize', comp)
        self.assertIn('compactEstimate.receive(characters: text.count, at: now)', comp)
        self.assertIn('compactEstimate.finishSegment(', comp)
        self.assertNotIn(' + addedTime', comp)
        self.assertIn('self.compactEstimate.persist(scope: sessionId)', comp.split('let success = compactProgressCommitted')[1].split('self.compactStartedAt = nil')[0].split('if success {')[1])
        self.assertLess(comp.index('persistedMarker.summary == marker.summary'), comp.index('compactProgressCommitted = true'))

    def test_estimate_still_has_a_floor(self):
        self.assertIn('return max(minimumSeconds, capped)', SRC)
        self.assertIn('static let minimumSeconds: Double = 5', SRC)

    def test_runtime_values(self):
        if not SWIFT[0]:
            self.skipTest('local swift toolchain not available')
        body = SRC + '''

func out(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "nil" }
let stale = [CompactTimeSample(count: 100, seconds: 360), CompactTimeSample(count: 90, seconds: 70)]
print(out(CompactTimeEstimate.fit(stale, count: 90)))
let two = [CompactTimeSample(count: 50, seconds: 40), CompactTimeSample(count: 90, seconds: 75)]
print(out(CompactTimeEstimate.fit(two, count: 90)))
let byTokens = [CompactTimeSample(count: 100, seconds: 60, tokens: 20000), CompactTimeSample(count: 90, seconds: 70, tokens: 12000)]
print(out(CompactTimeEstimate.fitTokens(byTokens, tokens: 6000)))
print(out(CompactTimeEstimate.fitTokens([CompactTimeSample(count: 100, seconds: 60)], tokens: 6000)))
'''
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'Estimate.swift'
            path.write_text(body)
            result = subprocess.run([*SWIFT, str(path)], capture_output=True, text=True, timeout=180)
        self.assertEqual(result.returncode, 0, result.stderr[-400:])
        lines = [line.strip() for line in result.stdout.strip().splitlines() if line.strip()]
        self.assertEqual(len(lines), 4)
        stale_value = float(lines[0])
        self.assertLess(stale_value, 100.0, 'stale 6-minute sample must not drive the estimate')
        self.assertGreater(stale_value, 60.0)
        self.assertAlmostEqual(float(lines[1]), 78.8, delta=2.0)
        self.assertAlmostEqual(float(lines[2]), 35.0, delta=2.0)
        self.assertEqual(lines[3], 'nil')

    def test_live_estimate_scenarios(self):
        if not SWIFT[0]:
            self.skipTest('local swift toolchain not available')
        vm = (ROOT / 'src/ios/Agent/Chat/AIChatViewModel.swift').read_text()
        timing = vm[vm.index('    var compactTimingText:'):vm.index('    /// Separate from the existing token-capacity')]
        body = SRC + '''
struct Preview {
    var compactEstimate = CompactLiveEstimate()
    var compactProgressCommitted = false
    var compactElapsedSeconds = 20
    var compactProgressTotal = 100, compactProgressCompleted = 0
''' + timing + r'''
}
typealias ETA = CompactTimeEstimate
let session = UUID().uuidString, model = UUID().uuidString
let sample = CompactTimeSample(count: 100, seconds: 70, tokens: 20000,
                               firstTextSeconds: 10, characters: 3000)
let slow = CompactTimeSample(count: 100, seconds: 360, tokens: 20000,
                             firstTextSeconds: 30, characters: 3000)
let malformed = CompactTimeSample(count: 100, seconds: 2, tokens: 20000,
                                  firstTextSeconds: 3, characters: 100)
let keys = ETA.keys(scope: session, model: model)
defer { for key in keys { UserDefaults.standard.removeObject(forKey: key) } }
precondition(ETA.forecast(samples: [malformed], tokens: 20000) == nil)
precondition(ETA.forecast(samples: [sample, slow, sample], tokens: 20000)?.duration == 70)
precondition(ETA.forecast(samples: [sample], tokens: 2_000_000)?.duration == 140)
var live = CompactLiveEstimate()
live.begin(scope: session, model: model, size: 100, tokens: 20000, at: 0)
live.tick(at: 20, completed: 0, total: 100)
precondition(!live.hasForecast && live.remaining == nil && live.fraction == 0)
ETA.record(sample, scope: session, model: model)
precondition(ETA.forecast(scope: session, model: model + "other", count: 100, tokens: 20000, recent: []) == nil)
precondition(ETA.forecast(scope: session + "other", model: model, count: 100, tokens: 20000, recent: [])?.duration == 70)
var delayed = CompactLiveEstimate()
delayed.begin(scope: session, model: model, size: 100, tokens: 20000, at: 0)
delayed.tick(at: 26, completed: 0, total: 100)
precondition(delayed.overdue && delayed.remaining == nil && delayed.fraction < 0.25)
delayed.receive(characters: 50, at: 27)
delayed.tick(at: 27, completed: 0, total: 100)
precondition(!delayed.overdue && delayed.remaining == 59)
for speed in [100, 25] {
    var stream = CompactLiveEstimate()
    stream.begin(scope: session, model: model, size: 100, tokens: 20000, at: 0)
    stream.tick(at: 0, completed: 0, total: 100)
    precondition(stream.remaining == 70)
    for t in 10...20 {
        stream.receive(characters: 1 + (t - 10) * speed, at: Double(t))
        let before = stream.fraction
        stream.tick(at: Double(t), completed: 0, total: 100)
        precondition(stream.fraction >= before && stream.fraction < 1)
    }
    let expected = speed == 100 ? 20 : 110
    precondition(Int(ceil(stream.remaining!)) == expected)
    var shown = Preview(compactEstimate: stream)
    print(speed, shown.compactTimingText)
    let before = stream.fraction
    stream.tick(at: 40, completed: 0, total: 100)
    precondition(stream.waitingForData && stream.remaining == nil && before == stream.fraction)
    stream.receive(characters: 1100, at: 41)
    stream.tick(at: 41, completed: 0, total: 100)
    precondition(!stream.waitingForData && stream.remaining == 1900 / Double(speed))
    stream.receive(characters: 3050, at: 43)
    stream.tick(at: 43, completed: 0, total: 100)
    precondition(stream.overdue && stream.remaining == nil && stream.fraction < 0.97)
    stream.finishSegment(at: 44, completed: 100, total: 100)
    shown.compactEstimate = stream
    shown.compactProgressCompleted = 100
    precondition(shown.compactProgressFraction == 0.97 && !shown.compactTimingText.contains("剩余"))
    shown.compactProgressCommitted = true
    precondition(shown.compactProgressFraction == 1)
}
// Retry with two halves, never save the discarded parent or uncommitted children.
var split = CompactLiveEstimate()
split.begin(scope: session, model: model, size: 100, tokens: 20000, at: 0)
split.receive(characters: 1100, at: 5)
split.tick(at: 5, completed: 0, total: 100)
let before = split.fraction
for n in 0...1 {
    let start = 10.0 + Double(n) * 30
    split.begin(scope: session, model: model, size: 50, tokens: 10000, at: start)
    split.tick(at: start, completed: 50 * n, total: 100)
    precondition(split.fraction >= before && split.remaining! > 0)
    split.receive(characters: 1, at: start + 5)
    split.receive(characters: 1050, at: start + 25)
    split.finishSegment(at: start + 26, completed: 50 * (n + 1), total: 100)
}
precondition(split.characters == 2100 && split.fraction == 0.97)
precondition(ETA.load(key: keys[0]) == [sample])
split.persist(scope: session)
let saved = ETA.load(key: keys[0])
precondition(saved.count == 3 && saved.last?.seconds == 26 && saved.last?.firstTextSeconds == 5)
precondition(saved.last?.characters == 1050 && saved.last?.tokens == 10000)
'''
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'LiveEstimate.swift'
            path.write_text(body)
            subprocess.run([*SWIFT, str(path)], check=True, timeout=120)

    def test_version_bumped(self):
        self.assertRegex(YAML, r'CLOUD_PACKAGE_VERSION: "1\.15\.\d+"')


if __name__ == '__main__':
    unittest.main()
