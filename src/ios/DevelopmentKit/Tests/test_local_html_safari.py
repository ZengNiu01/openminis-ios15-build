"""Source-contract regression checks, not Swift execution or UIKit/JS tests.
Run: python3 -B src/ios/DevelopmentKit/Tests/test_local_html_safari.py
The compiled device transport delta suite is a separate, recorded acceptance.
"""
from pathlib import Path
import re
import unittest

IOS = Path(__file__).resolve().parents[2]
DEV = IOS / 'DevelopmentKit'
OBJC = (DEV / 'MinisLocalHTMLServer.m').read_text()
HEADER = (DEV / 'MinisLocalHTMLServer.h').read_text()
SWIFT = (DEV / 'LocalHTMLSafariPreview.swift').read_text()
PREVIEW = (IOS / 'Views/Chat/WebPreviewSheet.swift').read_text()
BRIDGE = (IOS / 'MinisApp-Bridging-Header.h').read_text()
PBX = (IOS / 'Minis.xcodeproj/project.pbxproj').read_text()

def between(text, start, end):
    return text.split(start, 1)[1].split(end, 1)[0]

class SourceContracts(unittest.TestCase):
    def test_01_physical_selection_uses_kernel_spelling(self):
        c = between(OBJC, '+ (NSURL *)canonicalFileURLForPreview:', '- (BOOL)startWithFileURL:')
        self.assertIn('realpath(input, NULL)', c)
        self.assertIn('fileURLWithFileSystemRepresentation:physical', c)
        self.assertIn('free(physical)', c)
        self.assertIn('NS_SWIFT_NAME(canonicalFileURL(for:))', HEADER)
        self.assertIn('MinisLocalHTMLServer.canonicalFileURL(for: fileURL)', SWIFT)
        self.assertNotIn('.resolvingSymlinksInPath()', SWIFT)

    def test_02_selection_is_retained_and_fails_closed(self):
        self.assertIn('@StateObject private var session: LocalHTMLPreviewSession', SWIFT)
        self.assertIn('StateObject(wrappedValue: LocalHTMLPreviewSession(fileURL: fileURL))', SWIFT)
        self.assertIn('private let hasPhysicalSelection: Bool', SWIFT)
        self.assertIn('guard hasPhysicalSelection else', SWIFT)
        start = between(SWIFT, '    func start() {', '    func didLoad(')
        self.assertIn('candidate.start(fileURL: fileURL, approvedDirectoryURL: approvedDirectoryURL)', start)
        retry = between(SWIFT, '    func retry() {', '    func stop(')
        self.assertIn('start()', retry)
        self.assertNotIn('canonicalFileURL', retry)

    def test_03_approved_root_is_opened_component_by_component(self):
        pin = between(OBJC, 'static int MLPinnedDirectory(', '@interface MinisLocalHTMLServer')
        self.assertIn('open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)', pin)
        self.assertIn('openat(current, part.fileSystemRepresentation,', pin)
        self.assertIn('O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW', pin)
        self.assertIn('fileURL.URLByDeletingLastPathComponent.path isEqualToString:directoryURL.path', OBJC)
        self.assertIn('_root = MLPinnedDirectory(directoryURL)', OBJC)

    def test_04_worker_capabilities_keep_cloexec(self):
        self.assertNotRegex(OBJC, r'\bdup\s*\(')
        self.assertIn('fcntl(root, F_DUPFD_CLOEXEC, 0)', OBJC)
        self.assertIn('fcntl(_root, F_DUPFD_CLOEXEC, 0)', OBJC)
        self.assertIn('fcntl(client, F_SETFD, FD_CLOEXEC) < 0', OBJC)

    def test_05_io_model_is_explicit_and_retries_bounded(self):
        self.assertIn('fcntl(client, F_SETFL, flags | O_NONBLOCK) < 0', OBJC)
        self.assertIn('setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE', OBJC)
        self.assertGreaterEqual(OBJC.count('errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK'), 2)
        self.assertIn('CLOCK_MONOTONIC', OBJC)
        self.assertNotIn('SO_RCVTIMEO', OBJC)

    def test_06_deadlines_never_reset_per_read_or_send(self):
        self.assertIn('const double headerDeadline = acceptedAt + 3.0;', OBJC)
        self.assertIn('const double deadline = acceptedAt + 13.0;', OBJC)
        self.assertIn('MLMaxHeaderBytes - bytes.length), headerDeadline)', OBJC)
        self.assertIn('MLReply(client, 200, mime, size, deadline)', OBJC)
        self.assertIn('MLSend(client, chunk, (size_t)n, deadline)', OBJC)
        self.assertIn('while (remaining > 0 && MLClock() < deadline)', OBJC)
        self.assertIn('if (_used || _stopped) return NO;', OBJC)

    def test_07_read_only_resource_boundaries_remain(self):
        self.assertIn('INADDR_LOOPBACK', OBJC)
        self.assertIn('MLMaxFileBytes = 16 * 1024 * 1024', OBJC)
        self.assertIn('MLMaxHeaderBytes = 8192', OBJC)
        self.assertIn('_clients.count < 8', OBJC)
        self.assertIn('st.st_nlink != 1', OBJC)
        self.assertIn('!S_ISREG(st.st_mode)', OBJC)
        self.assertIn('[@[@"GET", @"HEAD"] containsObject:method]', OBJC)
        self.assertIn('shutdown(client.intValue, SHUT_RDWR)', OBJC)

    def test_08_no_listener_before_explicit_directory_approval(self):
        self.assertIn('Text(approvedDirectoryURL.path)', SWIFT)
        self.assertIn('网页仍可联网', SWIFT)
        self.assertIn('只读', SWIFT)
        self.assertIn('Button("我信任此 HTML，开始预览") {\n                            session.start()', SWIFT)
        self.assertNotIn('.onAppear', SWIFT)
        self.assertIn('Button("查看 HTML 源码（不运行脚本）") { showSource = true }', SWIFT)

    def test_09_final_ownership_and_explicit_shutdown(self):
        self.assertNotIn('.onDisappear', SWIFT)
        self.assertIn('deinit { server?.stop() }', SWIFT)
        self.assertIn('Button("关闭") { session.stop(); dismiss() }', SWIFT)
        stop = between(SWIFT, '    func stop(message: String? = nil) {', '\n    }')
        self.assertLess(stop.index('request = nil'), stop.index('transport.stop()'))

    def test_10_inactive_is_not_background(self):
        change = between(SWIFT, '.onChange(of: scenePhase)', '.sheet(isPresented: $showSource)')
        self.assertIn('phase == .background, session.request != nil', change)
        self.assertNotIn('phase == .inactive', change)
        self.assertIn('self.request?.id == current.id', SWIFT)

    def test_11_stale_done_and_load_cannot_stop_new_request(self):
        finish = between(SWIFT, '    func finish(id: UUID) -> Bool {', '    func retry()')
        self.assertIn('guard request?.id == id else { return false }', finish)
        self.assertIn('if session.finish(id: request.id) { dismiss() }', SWIFT)
        loaded = between(SWIFT, '    func didLoad(', '    func finish(')
        self.assertIn('guard request?.id == id else { return }', loaded)
        self.assertIn('if !succeeded', loaded)

    def test_12_dismantled_coordinator_rejects_late_callbacks(self):
        self.assertIn('func invalidate() { active = false }', SWIFT)
        self.assertGreaterEqual(SWIFT.count('guard active else { return }'), 2)
        self.assertIn('coordinator.invalidate()\n        controller.delegate = nil', SWIFT)

    def test_13_manual_fallback_stays_local_html_only(self):
        stopped = between(PREVIEW, '    private func stopped(', '\n    }')
        self.assertIn('holder.localFile && holder.originalURL.isFileURL', stopped)
        self.assertIn('["html", "htm"].contains(holder.originalURL.pathExtension.lowercased())', stopped)
        self.assertIn('Button("兼容模式打开 HTML") { showLocalHTML = true }', stopped)
        self.assertIn('.fullScreenCover(isPresented: $showLocalHTML)', PREVIEW)
        self.assertIn('LocalHTMLSafariPreview(fileURL: holder.originalURL)', PREVIEW)
        self.assertNotIn('BrowserUseManager', SWIFT)
        self.assertNotIn('evaluateJavaScript', SWIFT)

    def test_14_build_wiring_uses_existing_app_sync_group(self):
        self.assertIn('#import "DevelopmentKit/MinisLocalHTMLServer.h"', BRIDGE)
        self.assertIn('path = DevelopmentKit;', PBX)
        self.assertIn('membershipExceptions = (Tests, README.md, "Minis-Jailbreak.entitlements", );', PBX)
        self.assertIn('NS_SWIFT_NAME(start(fileURL:approvedDirectoryURL:))', HEADER)

if __name__ == '__main__':
    unittest.main(verbosity=2)
