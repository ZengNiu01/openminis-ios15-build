#!/usr/bin/env python3
"""Validate production source invariants; run actual Swift fixtures if swiftc exists.
No Swift compiler => fixtures explicitly SKIPPED, never reported as execution.
"""
from pathlib import Path
import shutil
import subprocess
import tempfile

IOS = Path(__file__).resolve().parents[2]
CHAT = IOS / 'Agent/Chat'
boundary = (CHAT / 'AIChatViewModel+ToolCountCompaction.swift').read_text()
compact = (CHAT / 'AIChatViewModel+Compaction.swift').read_text()
state = (CHAT / 'AIChatViewModel.swift').read_text()
footer = (IOS / 'Agent/MessageList/CollectionViewMessageListV3/Cells/BridgedAssistantFooterV3.swift').read_text()
bridge = (IOS / 'Agent/MessageList/CollectionViewMessageListV3/Coordinator/MessageListV3Coordinator+BridgeUpdates.swift').read_text()
old = (IOS / 'Views/Chat/ChatMessageViews.swift').read_text()
banner = (IOS / 'Views/Chat/AIChatView/AIChatView+Banners.swift').read_text()
loop = (CHAT / 'AIChatViewModel+AgentLoop.swift').read_text()

def check(label, ok):
    assert ok, label
    print('PASS:', label)

# These checks also run when the host has no Swift compiler.
core_loop = loop.split('private func runAgentLoopCore(', 1)[1].split('\n    }', 1)[0]
owner_capture = 'let launchRunOwner = launchOwner'
check('tool checkpoint captures this attempt in the same function before suspension',
      loop.count(owner_capture) == 1 and owner_capture in core_loop.split('await ', 1)[0]
      and core_loop.index(owner_capture) < core_loop.index('checkpoint(launchRunOwner,')
      < core_loop.index('withTaskGroup(of: (Int, ToolExecOutcome)', core_loop.index('currentBatchAssistantRaw = deferredAssistantRaw')))
route = boundary.split('func compactToolCountBoundaryIfNeeded()', 1)[1].split('let before = cachedLatestMarker', 1)[0]
check('queued manual uses the same seamless route unless continuing or falling back',
      'if !continueAfter, ToolCountAutomationMode.seamless(scope: projectSettingsScope), '
      '!ToolCountAutomationMode.seamlessFallback(scope: automationScope) {' in ' '.join(route.split()) and
      'let split = streamingRow == anchor' in ' '.join(route.split())
      and 'startSeamlessCompaction(anchor: anchor, batch: batch) return split && seamlessCompactionScheduled' in ' '.join(route.split())
      and 'wasAutomatic' not in route)
check('manual and continuation cannot both claim a running batch',
      boundary.count('!toolContinuationBusy, !toolBoundaryRequestPending else { return }') == 2 and
      route.index('let continueAfter = !toolCountManualCompactPending') < route.index('clearQueuedToolCompactionRequests()'))
check('turn end and change of an existing session discard queued requests',
      'clearQueuedToolCompactionRequests()' in state.split('else if !isProcessing && oldValue {', 1)[1][:220] and
      'if oldValue != nil { clearQueuedToolCompactionRequests() }' in state)
check('late or idle seamless summary never owns foreground processing',
      'let ownsProcessing = !seamless && !isProcessing' in compact and
      all('if ownsProcessing { isProcessing = ' + flag + ' }' in compact for flag in ['true', 'false']))
check('opening the settings sheet does not clear seamless fallback',
      '.onChange(of: seamlessEnabled)' not in boundary and
      'ToolCountAutomationMode.setSeamless(value, scope: vm.projectSettingsScope, sessionScope: vm.automationScope)' in boundary)

check('a send queued during seamless compaction is handed off only after release',
      'if seamlessCompactionScheduled { drainAfterSeamless = true return }' in ' '.join(compact.split()) and
      'if !Task.isCancelled, !self.userDidCancel, self.sessionId == batch.sessionID' in boundary and
      boundary.index('self.seamlessCompactionScheduled = false') < boundary.index('self.startDrainIfIdle(reason: "after-seamless")'))

start = boundary.index('guard cachedLatestMarker?.id != before else {')
end = boundary.index('resetToolCountCompactionSuppression()', start)
failed = boundary[start:end]
check('optional failure returns false instead of throwing/pause',
      'return false' in failed and 'throw ' not in failed and '会话已暂停' not in failed)
check('failure suppresses future automatic boundaries and preserves mode',
      'toolCountAutomaticCompactionSuppressed = true' in failed and
      'guard !toolCountAutomaticCompactionSuppressed else { return false }' in boundary and
      'toolAutomationMode =' not in failed)
check('failure never changes history, summary, queues, or creates a session',
      all(x not in failed for x in ['agentHistory.', 'cachedLatestMarker =', 'promptQueue.', 'continueToolTaskInNewSession(']))
check('suppression is persisted by session ID',
      boundary.count('toolAutomation.skippedAfterFailure.\\(sessionId)') == 2)
check('explicit action re-arms and success clears suppression',
      'func setToolAutomationMode(_ mode: ToolCountAutomationMode) {\n        resetToolCountCompactionSuppression()' in boundary and
      'func requestToolbarCompaction()' in boundary and
      'self.cachedLatestMarker = marker\n        lastCompactAttemptDiagnostic = nil\n        resetToolCountCompactionSuppression()' in compact)
check('task cancellation checked before skip and continuation',
      boundary.index('if userDidCancel || lastCompactAttemptWasCancelled') < start and
      boundary.index('try Task.checkCancellation()', boundary.index('await compactBefore')) < start)
check('diagnostic keeps structured status and code, not repeated raw bodies',
      all(x in compact for x in ['CompactFailure(error)', 'case .transientError(_, let status)', 'ns.code', 'Bad Gateway']) and
      all(x not in compact for x in ['String(reflecting: error)', 'nsError.userInfo', 'error.localizedDescription']))
check('existing context-capacity and hard overflow handling remain',
      'checkContextBeforeSend' in loop and 'noteContextOverflow' in loop and
      'guard cachedLatestMarker?.id != previous else {\n                automaticCapacityCompactionFailed = true\n                throw error' in loop)
check('trigger and increment share the raw marker, never UI baselines',
      'CompactTurnWindow.count(in: agentHistory, after: cachedLatestMarker)' in boundary and
      'CompactTurnWindow.start(in: agentHistory, after: cachedLatestMarker)' in compact and
      'rebaseTurnCount' not in compact + boundary and 'turnBaseline' not in boundary)
check('pin completed batch before yielding; reject edits, allow appended tail',
      'let batch = CompactBatchBoundary(' in boundary and 'seamless: true, batch: batch, seamlessToolPreviewIDs: seamlessToolPreviewIDs' in ' '.join(boundary.split()) and
      'firstKeptMessageId = batch.endID' in compact and '== batchRowIDs' in compact and
      'guard batch != nil || !toCompactUI.isEmpty' in compact and
      'if let upper = messages.firstIndex(where: { $0.id == chatMessageId && !$0.isQueued })' in compact)
check('settings read the actual counter, marker date, count, and persistent diagnostics',
      all(x in boundary for x in ['let turns = vm.modelReplyTurnCount', 'threshold - turns',
          'marker.createdAt.formatted', 'compactMarkerCount(sessionId: sid)', 'vm.compactionSettingsDiagnostic']))
check('legacy recovery resumes without retry history rollback',
      'recoverLegacyToolCountCompactionFailure()' in bridge and
      'canResume = true\n        resume()' in boundary and
      'guard messages.last?.id == tail.id else { return }' in boundary)
check('session switch clears diagnostic-only transient state',
      'toolCountCompactionSkipNotice = nil' in state and 'lastCompactAttemptWasCancelled = false' in state)
check('all error surfaces offer full details',
      all('ChatErrorDetailsButton(error: error)' in source for source in [footer, old, banner]))
check('full details scroll/select/copy without a text limit',
      all(x in old for x in ['struct ChatErrorDetailsSheet', 'ScrollView {', '.lineLimit(nil)',
                           '.textSelection(.enabled)', 'Button("复制全部") { UIPasteboard.general.string = error }']))
check('V3 preview does not compete horizontally with retry action',
      'private func inlineError(_ error: String) -> some View {\n        VStack(alignment: .leading' in footer and
      '.lineLimit(2)' not in footer)
check('footer height invalidates when error text or retry availability changes',
      'errorText = message.error' in bridge and 'hasRetryAction = bridge.onRetry != nil' in bridge and
      'invalidateFooterHeightCaches(messageId: message.id)' in bridge)
check('details sheet is isolated on zero-size overlay',
      'Color.clear.frame(width: 0, height: 0)\n                .sheet(isPresented: $showingDetails)' in old)

# Parse changed Swift files if the optional grammar is installed. This is syntax
# validation only, not Swift type checking, app building or UI execution.
try:
    from tree_sitter import Language, Parser
    import tree_sitter_swift
except ImportError:
    print('SKIP: tree-sitter Swift grammar unavailable')
else:
    parser = Parser(Language(tree_sitter_swift.language()))
    for path in [CHAT / 'AIChatViewModel+ToolCountCompaction.swift',
                 CHAT / 'AIChatViewModel+Compaction.swift', CHAT / 'AIChatViewModel.swift',
                 IOS / 'Agent/MessageList/CollectionViewMessageListV3/Cells/BridgedAssistantFooterV3.swift',
                 IOS / 'Agent/MessageList/CollectionViewMessageListV3/Coordinator/MessageListV3Coordinator+BridgeUpdates.swift',
                 IOS / 'Views/Chat/ChatMessageViews.swift',
                 IOS / 'Views/Chat/AIChatView/AIChatView+Banners.swift',
                 Path(__file__).with_name('ToolCountCompactionFailureTests.swift')]:
        tree = parser.parse(path.read_bytes())
        errors = []
        def visit(node):
            if node.type == 'ERROR' or node.is_missing:
                errors.append((node.type, node.start_point, node.end_point))
            for child in node.children:
                visit(child)
        visit(tree.root_node)
        check('Swift syntax: ' + path.name, not errors)

swiftc = shutil.which('swiftc')
if not swiftc:
    print('SKIP: Swift production-control-flow fixtures (swiftc / Xcode unavailable)')
else:
    with tempfile.TemporaryDirectory() as tmp:
        production = Path(tmp) / 'ProductionBoundary.swift'
        # Strip SwiftUI controls only; the whole production VM extension is verbatim.
        production.write_text(boundary.split('@MainActor struct ToolCountCompactionControls')[0]
                              .replace('import SwiftUI\n', '').replace('import UIKit\n', ''))
        metrics = (IOS / 'DevelopmentKit/ChatRunStatusMetrics.swift').read_text()
        ledger = Path(tmp) / 'PreviewLedger.swift'
        ledger.write_text(metrics[:metrics.index('    @MainActor static func snapshot(')] +
                          metrics[metrics.index('    mutating func begin('):metrics.index('@MainActor extension AIChatViewModel')])
        errors = Path(tmp) / 'SummaryError.swift'
        errors.write_text('import Foundation\n#if canImport(FoundationNetworking)\nimport FoundationNetworking\n#endif\n' +
                          compact[compact.index('struct CompactFailure {'):compact.index('private let logger')])
        binary = Path(tmp) / 'boundary-tests'
        subprocess.run([swiftc, '-parse-as-library', str(production), str(ledger), str(errors),
                        str(IOS / 'Providers/LLMError.swift'), str(CHAT / 'ToolCountAutomationMode.swift'),
                        str(IOS / 'DevelopmentKit/ChatSurfacePreferences.swift'),
                        str(Path(__file__).with_name('ToolCountCompactionFailureTests.swift')),
                        '-o', str(binary)], check=True)
        subprocess.run([str(binary)], check=True)
