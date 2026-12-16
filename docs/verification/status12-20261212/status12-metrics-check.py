from pathlib import Path
import json
import unittest
from tree_sitter import Language, Parser
import tree_sitter_swift

ROOT = Path('/var/minis/workspace/mdv/src/ios')
METRICS = ROOT / 'DevelopmentKit/ChatRunStatusMetrics.swift'
VM = ROOT / 'Agent/Chat/AIChatViewModel.swift'
SSE = ROOT / 'Agent/Chat/AIChatViewModel+SSEStream.swift'
TEST = Path('/var/minis/workspace/status12-metrics-tests.swift')
parser = Parser(Language(tree_sitter_swift.language()))

class MetricsSourceContract(unittest.TestCase):
    def test_swift_syntax(self):
        for path in [METRICS, VM, SSE, TEST, ROOT / 'Agent/Chat/FileToolIO.swift',
                     ROOT / 'Agent/Chat/AIChatViewModel+FileTools.swift',
                     ROOT / 'Agent/Chat/AIChatViewModel+ConcurrentTools.swift']:
            tree = parser.parse(path.read_bytes())
            problems = []
            def visit(n):
                if n.type == 'ERROR' or n.is_missing:
                    problems.append((n.type, n.start_point.row + 1))
                for child in n.children:
                    visit(child)
            visit(tree.root_node)
            self.assertEqual(problems, [], str(path))

    def test_ui_contract(self):
        source = METRICS.read_text()
        for field in ['completedTools', 'totalTools', 'contextFraction', 'toolFraction',
                      'stateTitle', 'stateKind', 'addedLines', 'removedLines',
                      'tokensPerSecond', 'speedEstimated']:
            self.assertIn('var ' + field + ':', source.replace('let ', 'var '))
        self.assertIn('static func snapshot(vm: AIChatViewModel,', source)
        self.assertIn('connection?.recovery ??', source)
        self.assertNotIn('total: tools.count', source)

    def test_reset_and_stop_hooks(self):
        vm = VM.read_text()
        self.assertIn('chatRunMetrics.begin(run: receivedOutputRunID', vm)
        self.assertIn('chatRunMetrics.finish(at: Date()', vm)
        self.assertIn('guard receivedOutputRunActive, run == receivedOutputRunID', vm)
        self.assertIn('chatRunMetrics.record(run: run, tokens: receivedOutputTokens, estimated: receivedOutputEstimated)', vm)
        source = METRICS.read_text()
        for reset in ['knownTools.removeAll()', 'clocks.removeAll()', 'tokens = nil', 'frozenToolCounts = nil']:
            self.assertIn(reset, source)
        self.assertIn('if let frozenToolCounts { return frozenToolCounts }', source)

    def test_all_stream_terminal_paths_wired(self):
        sse = SSE.read_text()
        self.assertEqual(sse.count('chatRunMetrics.startStream('), 1)
        self.assertEqual(sse.count('chatRunMetrics.endStream('), 3)
        source = METRICS.read_text()
        self.assertIn('guard active, runID == run', source)
        self.assertIn('clock.end ?? now', source)
        self.assertIn('duration.isFinite, duration > 0', source)

    def test_no_fabricated_metrics(self):
        source = METRICS.read_text()
        self.assertIn('guard unknownCodeChangeTools.isEmpty else { return nil }', source)
        self.assertIn('case .shellTool, .delegateTool, .memoryTool: return nil', source)
        io = (ROOT / 'Agent/Chat/FileToolIO.swift').read_text()
        self.assertIn('b.difference(from: a)', io)
        self.assertIn('onChange(after.flatMap { lineChanges(before: data, after: $0) })', io)
        self.assertIn('return lineChanges(before: before, after: after)', io)
        tools = (ROOT / 'Agent/Chat/AIChatViewModel+ConcurrentTools.swift').read_text()
        self.assertEqual(tools.count('chatRunMetrics.recordCodeChange('), 2)
        self.assertIn('case .success?, .failed?, .cancelled?: return count + 1', source)
        self.assertIn('case .streaming?, .running?, nil: return count', source)
        self.assertIn('total > 0 else { return nil }', source)
        self.assertNotIn('toolAutomationMode', source)
        self.assertNotIn('sessionStreamDuration', source)
        self.assertNotIn('tool.toolStatus =', source)

    def test_build_group_automatically_includes_file(self):
        pbx = (ROOT / 'Minis.xcodeproj/project.pbxproj').read_text()
        self.assertIn('isa = PBXFileSystemSynchronizedRootGroup;', pbx)
        self.assertIn('path = DevelopmentKit;', pbx)
        self.assertIn('membershipExceptions = (Tests, README.md,', pbx)
        self.assertNotIn('ChatRunStatusMetrics.swift', pbx)

if __name__ == '__main__':
    unittest.main(verbosity=2)
