#!/usr/bin/env python3
"""Offline source/protocol checks. NOT an Apple-SDK compile or device test."""
from pathlib import Path
import re
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
ENGINE = Path(sys.argv.pop(1)) if len(sys.argv) > 1 else ROOT.parents[2] / 'DevKit/Apelin'
PROTOCOL = ENGINE / 'Packages/ApelinKit/Sources/ApelinProtocol'

class DevelopmentSourceTests(unittest.TestCase):
    def text(self, name): return (ROOT / name).read_text()

    def test_transport_is_namespaced_and_minis_only(self):
        app = self.text('Upstream/AppProtocol.swift')
        self.assertIn('"com.zengniu.minis.devkit.service"', app)
        self.assertIn('"com.zengniu.minis.devkit.client"', app)
        self.assertIn('["/Applications/ZengniuMinis.app/ZengniuMinis"]', app)
        for file in ROOT.rglob('*'):
            if file.suffix in ('.swift', '.h', '.m'):
                self.assertNotIn('wiki.qaq.apelin', file.read_text(), str(file))
        self.assertIn('Copyright (c) 2026 OwnGoal Studio', self.text('Upstream/LICENSE.Apelin'))

    def test_request_names_and_fields_match_current_engine(self):
        schemas = self.text('DevelopmentOperations.swift')
        samples = re.findall(r'entry\((\w+Request)\(', schemas)
        self.assertEqual(len(samples), 25)
        types = ''.join(p.read_text() for p in (PROTOCOL/'Operations').glob('*.swift'))
        operation = (PROTOCOL/'AppOperation.swift').read_text()
        for name in samples:
            self.assertRegex(types, rf'public struct {name}: (?:OperationRequest|TaskAttachRequest|TaskCancelRequest)')
            self.assertIn(f'{name}.self', operation)
        self.assertIn('DescriptorSlot(index: 0)', schemas)
        self.assertIn('public init(index: Int)', operation)

    def test_whitelist_preserves_host_only_fields(self):
        samples = re.findall(r'entry\((\w+Request)\(', self.text('DevelopmentOperations.swift'))
        for forbidden in ('PtyOpenRequest', 'FileReadRequest', 'ProtectedEditOpenRequest',
                          'ProtectedEditCommitRequest', 'AgentApproveRequest', 'AgentRunCodeRequest',
                          'DevicePasscodeSaveRequest', 'UIActionRequest', 'CaptureScreenRequest'):
            self.assertNotIn(forbidden, samples)
        self.assertIn('"projectID configuration bootstrap"', self.text('DevelopmentOperations.swift'))
        coverage = self.text("DevelopmentOperations+Coverage.swift")
        for forbidden in (".protectedEditOpen:", ".protectedEditCommit:", ".agentApprove:", ".agentRunCode:", ".refusedBundleIDs:"):
            self.assertNotIn(forbidden, coverage)
        for required in (".gitPush:", ".distributionPublish:", ".ptyOpen:", ".devicePasscodeSave:", ".transferInspect:"):
            self.assertIn(required, coverage)
        self.assertNotIn("approvedBuildDigest", coverage.split("static let additionalKeys", 1)[1].split("static func", 1)[0])
        runtime = self.text('DevelopmentRuntime.swift')
        self.assertIn('Set(fields.keys).isSubset(of: entry.keys)', runtime)
        self.assertIn('protected["approvedBuildDigest"] = .string(digests.build)', runtime)
        self.assertIn('check.passed, let digests = check.descriptionDigests', runtime)

    def test_opt_in_and_root_confirmation_cannot_be_supplied_by_json(self):
        self.assertIn('bool(forKey: key)', self.text('MinisDevBridge.swift'))
        self.assertNotIn('register(defaults:', self.text('MinisDevBridge.swift'))
        operations = self.text('DevelopmentOperations.swift')
        section = operations.split('static func needsApproval', 1)[1].split('static let files', 1)[0]
        for operation in ('captureScreen', 'readUITree', 'uiAction', 'installPackage', 'removePackage', 'respring'):
            self.assertIn('.' + operation, section)
        for operation in ('toolchainSetup', 'sdkImport', 'transferImport', 'projectCreate', 'buildStart', 'gitPush'):
            self.assertNotIn('.' + operation, section)
        self.assertIn('default: return false', section)
        self.assertIn('request["trigger"]?.stringValue == "respring"', section)
        gate = self.text('DevelopmentApprovalGate.swift')
        self.assertIn('UIApplication.shared.applicationState == .active', gate)
        self.assertIn('expiresAt.timeIntervalSinceNow', gate)
        self.assertIn('ticket.confirmationWindow', gate)
        self.assertNotIn('semaphore', gate.lower().replace('never a semaphore', ''))

    def test_expired_work_has_dispatch_permit_and_no_main_wait(self):
        client = self.text('Upstream/DaemonClient.swift')
        self.assertIn('try permit.dispatch(request.operation, enqueue)', client)
        self.assertIn('guard let permit else', client)
        bridge = self.text('MinisDevBridge.swift')
        self.assertIn('guard !ended, ProcessInfo.processInfo.systemUptime < deadline', bridge)
        self.assertIn('outcome_unknown', bridge)
        native = self.text('MinisDevOffload.m')
        self.assertLess(native.index('[NSThread isMainThread]'), native.index('[MinisDevBridge beginWithOperation:'))
        self.assertIn('[ticket waitBoundSeconds] * NSEC_PER_SEC', native)
        self.assertIn('[ticket expire]', native)

    def test_project_file_access_is_anchored_and_bounded(self):
        files = self.text('DevelopmentProjectFiles.swift')
        for required in ('O_NOFOLLOW', 'openat(', 'F_GETPATH', 'AT_SYMLINK_NOFOLLOW', 'metadata.st_nlink == 1',
                         'metadata.st_mode & S_IFMT == S_IFREG', 'maximumBytes = 1024 * 1024', 'renameat(', 'O_EXCL'):
            self.assertIn(required, files)
        self.assertIn('"Documents", at: homeFD.rawValue', files)
        self.assertIn('directory("Projects", at: data.rawValue)', files)
        self.assertIn('json?["projectID"] as? String == projectID', files)
        self.assertIn('json?["projectID"] as? String == scope.id', files)
        self.assertNotIn('Data(contentsOf:', files)
        self.assertNotIn('write(to:', files)

    def test_guest_input_uses_only_the_issuing_router_context(self):
        native = self.text('MinisDevOffload.m')
        bridge = self.text('MinisDevBridge.swift')
        routing = self.text('DevelopmentSessionInput.swift')
        self.assertNotIn('noff_resolve_host_path(', native + bridge + routing)
        self.assertLess(native.index('const uint64_t fsContext = noff_current_fs_context();'),
                        native.index('[MinisDevBridge beginWithOperation:'))
        self.assertIn('inputPath:inputPath fsContext:fsContext', native)
        self.assertIn('MinisFsRouter.shared.sid(for: fsContext)', bridge)
        self.assertIn('hostURL(forGuest: "/var/minis/workspace", sid: sid)', routing)
        self.assertIn('hostURL(forGuest: "/var/minis/attachments", sid: sid)', routing)
        self.assertIn('.libraryDirectory', routing)
        self.assertNotIn('DispatchQueue.main', routing)
        self.assertNotIn('semaphore', routing)
        self.assertIn('minis_dev_open_session_input', routing)
        for bucket in ('offloads', 'browser'):
            self.assertIn(f'hostURL(forGuest: "/var/minis/{bucket}", sid: sid)', routing)
        core = self.text('DevelopmentInputScope.c')
        self.assertIn('O_NOFOLLOW', core)
        self.assertIn('openat(current, part, flags)', core)
        self.assertIn('verify_opened(fd, expected)', core)

    def test_project_grants_are_scoped_to_chat_and_context(self):
        bridge = self.text('MinisDevBridge.swift')
        runtime = self.text('DevelopmentRuntime.swift')
        identity = self.text('DevelopmentSessionInput.swift')
        self.assertIn('let fsContext: UInt64', bridge)
        self.assertIn('let sessionID: String?', bridge)
        self.assertIn('caller != .unscopedCLI', bridge)
        self.assertIn('self.caller = .manualUser', bridge)
        self.assertIn('case chat(context: UInt64, sessionID: String)', identity)
        self.assertIn('DevelopmentProjectFiles.scope(name: name, projectID: id)', runtime)
        self.assertIn('requiresPrompt(operation: name, ticket: ticket, removalTarget: removalTarget)', runtime)
        self.assertIn('try DevelopmentNativePermissions.checkUnchanged(permissions)', runtime)
        self.assertIn('requiresEveryTime: screenConsent', runtime)
        self.assertIn('permissions.asksBeforeScreen', runtime)
        self.assertIn('awaitChatAgreement: nil', self.text('DevelopmentApprovalGate.swift'))
        self.assertNotIn('awaitingChatAgreement', self.text('DevelopmentApprovalGate.swift'))
        self.assertIn('if DevelopmentOperations.needsApproval(operation, request: request)', runtime)
        self.assertIn('terminal.caller == ticket.caller', runtime)
        gate = self.text('DevelopmentApprovalGate.swift')
        self.assertIn('allowsSession(ticket.sessionID)', gate)
        self.assertIn('UUID(uuidString: sessionID)', gate)

if __name__ == '__main__':
    unittest.main(verbosity=2)
