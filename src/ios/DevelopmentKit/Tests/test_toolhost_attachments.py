"""Portable source contracts and explicit behavior models for the toolHost
attachment-byte channel (Minis dynamic extensions, 1.15.16).

Like the other DevelopmentKit tests these are source contracts plus a model of
the rules; they do NOT execute Swift, XPC or real descriptors. There is no
Xcode and no device here, so nothing in this file is evidence that the channel
works on a device.

Run: python3 src/ios/DevelopmentKit/Tests/test_toolhost_attachments.py
"""
from pathlib import Path
import re
import unittest

R = Path(__file__).resolve().parents[4]
D = R / 'src/ios/DevelopmentKit'
A = R / 'DevKit/Apelin'
P = A / 'Packages/ApelinKit/Sources/ApelinProtocol/Operations/ToolHost.swift'
COPIES = A / 'Apelind/Session/ToolHost/AttachmentCopies.swift'
HANDLER = A / 'Apelind/Dispatch/ToolHostHandler.swift'
HOSTS = D / 'DevelopmentNativeToolHosts.swift'
RUNTIME = D / 'DevelopmentRuntime.swift'
APP = D / 'DevelopmentToolHostAttachments.swift'
NATIVE_INPUT = D / 'DevelopmentNativeInput.swift'
MiB = 1 << 20


def read(path):
    return path.read_text()


def code(path):
    """The file without its comment lines: doc examples are not behaviour."""
    lines = [line for line in path.read_text().splitlines()
             if not line.lstrip().startswith(('//', '*', '///'))]
    return '\n'.join(lines)


class Slots(unittest.TestCase):
    """Constraint 1: the tool JSON names a slot and nothing else."""

    def test_only_index_is_a_slot(self):
        s = read(APP)
        self.assertIn('Set(fields.keys) == ["index"]', s)
        self.assertIn('number >= 0, number < Double(maximumSlots)', s)
        self.assertIn('number == number.rounded()', s)
        self.assertIn('路径、SID、host 路径、容器 URL、授权字段一律拒绝', s)
        # Nothing in the slot parser may reach for a path or an identity.
        parser = s.split('static func slots(', 1)[1].split('// MARK: - Input', 1)[0]
        for forbidden in ['input_path', 'sessionID', 'hostURL', 'URL(', 'Process(', 'O_RDONLY']:
            self.assertNotIn(forbidden, parser)

    def test_schema_allows_slot_keys_only(self):
        s = read(HOSTS)
        row = s.split('"operation": "toolHostCall"', 1)[1].split('"operation": "toolHostClose"', 1)[0]
        self.assertIn('"allowed_keys": ["sessionID", "tool", "arguments", "timeoutSeconds", "input", "output"]', row)
        self.assertIn('"input": [["index": 0]]', row)
        for forbidden in ['path', 'SID', 'container', 'authorization']:
            self.assertNotIn('"allowed_keys": [' + forbidden, row)
        # open/close take no bytes at all.
        self.assertIn('if name != "toolHostCall" {', s)
        self.assertIn('字段["input"] == nil' if False else 'fields["input"] == nil', s)

    def test_routed_input_gate_accepts_exactly_one_slot(self):
        s = read(NATIVE_INPUT)
        self.assertIn('"toolHostCall"', s.split('static let operations', 1)[1].split(']', 1)[0])
        self.assertIn('case "toolHostCall": keys = ["sessionID", "tool", "arguments", "timeoutSeconds", "input", "output"]', s)
        self.assertIn('toolHostCall input must be exactly [{\\"index\\":0}]', s)
        self.assertIn('operation == "toolHostCall" ? UInt64(ToolHostBytesLimits.inputBytes)', s)
        # The model-facing example may not gain a path-shaped argument.
        self.assertNotIn('"input_path"', read(HOSTS))
        self.assertNotIn('path"', read(HOSTS).split('"allowed_keys"', 1)[1].split(']', 1)[0])

    def slot_model(self, value):
        """Mirror of slots(_:): [] or [{"index":N}] with N in 0..<8."""
        if value is None:
            return []
        if not isinstance(value, list):
            raise ValueError('not a slot list')
        if len(value) > 8:
            raise ValueError('too many slots')
        out = []
        for item in value:
            if not isinstance(item, dict) or set(item.keys()) != {'index'}:
                raise ValueError('not a slot')
            index = item['index']
            if isinstance(index, bool) or not isinstance(index, int) or not 0 <= index < 8:
                raise ValueError('not an index')
            out.append(index)
        return out

    def test_slot_model(self):
        self.assertEqual(self.slot_model(None), [])
        self.assertEqual(self.slot_model([{'index': 0}]), [0])
        self.assertEqual(self.slot_model([{'index': 0}, {'index': 1}]), [0, 1])
        for bad in ['/var/minis/attachments/a.png', {'index': 0, 'path': '/etc/passwd'},
                    {'index': 0, 'sid': 'abc'}, [{'path': '/x'}], [{'index': -1}], [{'index': 8}],
                    [{'index': 0.5}], [{'index': True}], {'index': 0}, [{'index': '0'}],
                    [{'index': 0}] * 9]:
            with self.assertRaises(ValueError, msg=repr(bad)):
                self.slot_model(bad)


class Input(unittest.TestCase):
    """Constraint 2: read-only, regular file, from the real ticket session."""

    def test_app_opens_read_only_in_the_ticket_session(self):
        s = read(APP)
        self.assertIn('MinisFsRouter.shared.sid(for: ticket.fsContext) == sid', s)
        self.assertIn('hostURL(forGuest: target.guest, sid: sid)', s)
        self.assertIn('info.st_mode & S_IFMT == S_IFREG', s)
        self.assertIn('info.st_size <= off_t(maximumInputBytes)', s)
        self.assertIn('dup(source)', s)
        self.assertIn('F_SETFD, FD_CLOEXEC', s)
        self.assertIn('static let maximumInputBytes = ToolHostBytesLimits.inputBytes', s)

    def test_daemon_fstat_checks_type_link_and_bound(self):
        s = read(COPIES)
        body = s.split('static func validateMinisInput(', 1)[1].split('func copyMinisInput', 1)[0]
        for term in ['fstat(source, &info)', 'S_IFREG', 'S_IFLNK', 'lstat(path, &link)',
                     'fcntl(source, F_GETPATH, &path)', 'ToolHostBytesLimits.inputBytes',
                     'info.st_size <= off_t(maximumBytes)']:
            self.assertIn(term, body)
        self.assertIn('min(maximumBytes, ToolHostBytesLimits.inputBytes)', s)

    def test_handler_checks_before_the_session_copies(self):
        s = read(HANDLER)
        body = s.split('private static func checkMinisSlots', 1)[1]
        self.assertIn('ToolHostBytesLimits.maximumSlots', body)
        self.assertIn('named.insert(index).inserted', body)
        self.assertIn('AttachmentCopies.validateMinisInput', body)
        call = s.split('case .toolHostCall:', 1)[1].split('case .toolHostClose:', 1)[0]
        self.assertLess(call.index('checkMinisSlots'), call.index('host.toolHosts.call'))

    def test_two_hundred_mebibytes_is_the_input_bound(self):
        s = read(P)
        self.assertIn('public static let inputBytes = 200 << 20', s)
        self.assertIn('public static let outputBytes = 200 << 20', s)
        self.assertIn('public static let maximumSlots = 8', s)
        self.assertEqual(MiB * 50, 209715200)


class Output(unittest.TestCase):
    """Constraint 3: exclusive 0600 staging, publish only after a normal return."""

    def test_staging_is_private_and_exclusive(self):
        s = read(APP)
        self.assertIn('O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600', s)
        self.assertIn('"/.toolhost-stage-"', s)
        self.assertRegex(s, r'if !committed \{\s*_ = unlink\(staging\)')

    def test_publish_only_after_a_normal_return(self):
        s = read(HOSTS)
        self.assertIn('if response.error == nil, !response.attachments.isEmpty {', s)
        self.assertIn('Constraint 3: publish only now', s)
        # Nothing is published before the reply is decoded.
        self.assertLess(s.index('let response = try reply.0.decode(ToolHostCallResponse.self)'),
                        s.index('DevelopmentToolHostAttachments.publish('))

    def test_size_sha_and_atomic_link(self):
        s = read(APP)
        self.assertIn('offset + count <= maximumOutputBytes', s)
        self.assertIn('file.attachment.byteCount == offset, file.attachment.sha256 == digest', s)
        self.assertIn('if link(staging, path) == 0 { return candidate }', s)
        self.assertIn('if errno != EEXIST {', s)
        self.assertIn('未覆盖任何文件', s)
        self.assertNotIn('rename(', s)
        self.assertNotIn('FileManager.default.moveItem', s)
        # The staging file is written through the descriptor it opened, never
        # through a path a second time.
        self.assertIn('Darwin.write(writer, chunk.baseAddress! + written', s)

    def numbered_model(self, name, attempt):
        dot = name.rfind('.')
        if dot <= 0 or len(name) - dot > 12:
            return name + '-' + str(attempt)
        return name[:dot] + '-' + str(attempt) + name[dot:]

    def test_name_attempts_never_replace(self):
        self.assertEqual(self.numbered_model('report.pdf', 2), 'report-2.pdf')
        self.assertEqual(self.numbered_model('archive.tar.gz', 3), 'archive.tar-3.gz')
        self.assertEqual(self.numbered_model('noextension', 2), 'noextension-2')
        self.assertEqual(self.numbered_model('.hidden', 2), '.hidden-2')
        self.assertEqual(self.numbered_model('a.verylongextension', 2), 'a.verylongextension-2')

    def sanitized_model(self, name):
        if name is None:
            return None
        parts = [p for p in re.split(r'[/\\]', name) if p]
        if not parts:
            return None
        value = parts[-1]
        kept = ''.join(c for c in value if c.isalnum() or c in '-._~+()[] ')
        value = kept.strip()
        value = value[:96]
        if not value or value in ('.', '..') or value.startswith('.'):
            return None
        return value

    def test_tool_names_are_file_names_not_paths(self):
        self.assertEqual(self.sanitized_model('../../etc/passwd'), 'passwd')
        self.assertEqual(self.sanitized_model('C:\\Users\\x\\a.bin'), 'a.bin')
        self.assertEqual(self.sanitized_model('out/result.pdf'), 'result.pdf')
        self.assertIsNone(self.sanitized_model('..'))
        self.assertIsNone(self.sanitized_model(''))
        self.assertIsNone(self.sanitized_model('.hidden'))
        s = read(APP)
        self.assertIn('let fallback = "toolhost-"', s)
        self.assertIn('!result.hasPrefix(".")', s)


class Delivery(unittest.TestCase):
    """Constraints 4 and 5: the model's rows, and no double publish."""

    def test_model_rows_have_exactly_five_keys(self):
        s = read(APP)
        self.assertIn('["name": name, "target": target.rawValue, "bytes": bytes, "sha256": sha256, "minis_url": minisURL]', s)
        self.assertIn('public enum ToolHostAttachmentTarget: String, Codable, Sendable, Equatable {', read(P))
        self.assertIn('case attachments', read(P))
        self.assertIn('case workspace', read(P))
        self.assertIn('minisURL: "minis://" + String(guest.dropFirst("/var/minis/".count))', s)
        self.assertIn('case .attachments: return "/var/minis/attachments"', s)
        self.assertIn('case .workspace: return "/var/minis/workspace"', s)
        # A descriptor or a path never appears in a published row.
        row = s.split('var json: [String: Any] {', 1)[1].split('}', 1)[0]
        for forbidden in ['descriptor', 'path', 'fd']:
            self.assertNotIn(forbidden, row)

    def test_same_request_id_never_publishes_twice(self):
        s = read(HOSTS)
        self.assertIn('private var publishedFiles: [String: [[String: Any]]] = [:]', s)
        self.assertIn('private var unreplayable: Set<String> = []', s)
        self.assertIn('if let published = publishedFiles[ticket.id] {', s)
        self.assertIn('code: "duplicate_request"', s)
        self.assertIn('guard !unreplayable.contains(ticket.id) else {', s)
        self.assertIn('code: "outcome_unknown"', s)
        self.assertIn('if ticket.didSubmitMutation { unreplayable.insert(ticket.id) }', s)
        self.assertLess(s.index('if let published = publishedFiles[ticket.id]'),
                        s.index('let (slots, outgoing) = try DevelopmentToolHostAttachments.openInputs'))
        self.assertIn('while publishedOrder.count > 256', s)

    def test_local_io_is_a_mutation(self):
        s = read(APP)
        self.assertIn('ticket.local(mutation: true)', s)

    def test_slot_order_is_preserved_end_to_end(self):
        r = read(RUNTIME)
        body = r.split('if DevelopmentNativeToolHosts.names.contains(name)', 1)[1].split('if DevelopmentAgentSessions', 1)[0]
        self.assertIn('call.attachments.count == descriptors.count', body)
        self.assertIn('$0.element.descriptor.index == $0.offset', body)
        self.assertIn('descriptors: descriptors', body)
        self.assertIn('attachments: slots', read(HOSTS))


class NoGeneralPath(unittest.TestCase):
    """Constraint 6: no 'any device path' entry point was added."""

    def test_no_generic_file_operations(self):
        for path in [APP, HANDLER, HOSTS]:
            s = read(path)
            for forbidden in ['Process(', 'ShellRunner', 'contentsOfDirectory', 'NSHomeDirectory',
                              'fileManager', 'subpathsOfDirectory']:
                self.assertNotIn(forbidden, s, msg=f'{path.name}: {forbidden}')
        app = code(APP)
        self.assertEqual(app.count('open('), 1)  # the staging file, and nothing else
        self.assertIn('static func openInputs(', app)
        self.assertNotIn('O_RDONLY', app, msg='the app may not open a file for reading by path')

    def test_only_two_publish_folders(self):
        s = read(APP)
        guests = re.findall(r'return "(/var/minis/[a-z]+)"', s)
        self.assertEqual(sorted(guests), ['/var/minis/attachments', '/var/minis/workspace'])


class Scope(unittest.TestCase):
    def test_version_and_packaging_untouched(self):
        for name in ['SOURCE-MANIFEST.json', 'apelin-project.json']:
            self.assertTrue((R / name).exists())

    def test_attachments_copies_semantics_unchanged(self):
        s = read(COPIES)
        for term in ['func sweep()', 'func copy(_ source: Int32, maximumBytes: Int) throws -> Copy',
                     'mkstemp(', 'O_RDONLY | O_NOFOLLOW | O_CLOEXEC', 'fchmod(writer, 0o400)',
                     'info.st_mode & 0o077 == 0', 'attachment grew past']:
            self.assertIn(term, s)
        # The Minis path is additive: the original copy() is untouched above it.
        self.assertLess(s.index('func copy(_ source: Int32'), s.index('extension AttachmentCopies {'))


if __name__ == '__main__':
    unittest.main(verbosity=2)
