#!/usr/bin/env python3
"""Execute the production C scope matcher/opener with per-chat routing fixtures.
No Apple SDK: the real Swift router/selector wiring is checked separately.
The production C shared library is built under DevelopmentKit/Tests. Filesystem
fixtures use short system-temp paths so extraction depth does not affect host
symlink creation. All temporary outputs are cleaned; no checks are skipped.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import ctypes
import errno
import os
import shutil
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent

class RoutedInputTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory(prefix='.input-test-', dir=HERE)
        output = Path(cls.build.name)/'scope.so'
        subprocess.run([shutil.which('cc') or 'cc', '-Wall', '-Wextra', '-Werror', '-std=c11',
                        '-D_GNU_SOURCE', '-fPIC', '-shared', str(ROOT/'DevelopmentInputScope.c'),
                        '-o', str(output)], check=True)
        cls.lib = ctypes.CDLL(str(output), use_errno=True)
        cls.lib.minis_dev_input_relative.argtypes = [ctypes.c_char_p]*3 + [ctypes.c_char_p, ctypes.c_size_t]
        cls.lib.minis_dev_input_relative.restype = ctypes.c_int
        cls.lib.minis_dev_open_routed_input.argtypes = [ctypes.c_char_p]*4 + [ctypes.c_uint64]
        cls.lib.minis_dev_open_routed_input.restype = ctypes.c_int

    @classmethod
    def tearDownClass(cls): cls.build.cleanup()

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='mroute-')
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.library = self.base/'Library'
        # Same context -> sid -> Library/MinisChat/minis/<sid>/<bucket> contract
        # as MinisFsRouter; no global active-chat state and no fallback root.
        self.sessions = {11: 'chat-A', 22: 'chat-B'}
        for sid in self.sessions.values():
            for bucket in ('workspace', 'attachments'):
                path = self.library/'MinisChat/minis'/sid/bucket
                path.mkdir(parents=True)
                (path/'input.pkg').write_text(sid + ':' + bucket)
        self.shadow = self.base/'Documents/alpine-rootfs/data/var/minis/workspace/input.pkg'
        self.shadow.parent.mkdir(parents=True)
        self.shadow.write_text('STALE FAKEFS SHADOW')

    def anchor(self, context, bucket):
        if context == 0 or context not in self.sessions: raise PermissionError('unscoped caller')
        return self.library/'MinisChat/minis'/self.sessions[context]/bucket

    def open(self, context, argument, maximum=2*1024**3):
        args = [str(argument), str(self.library), str(self.anchor(context, 'workspace')),
                str(self.anchor(context, 'attachments'))]
        fd = self.lib.minis_dev_open_routed_input(*(s.encode() for s in args), maximum)
        if fd < 0: raise OSError(ctypes.get_errno(), os.strerror(ctypes.get_errno()))
        try: return os.read(fd, 1024)
        finally: os.close(fd)

    def match(self, argument, guest, host):
        result = ctypes.create_string_buffer(4096)
        rc = self.lib.minis_dev_input_relative(argument.encode(), guest.encode(), host.encode(), result, len(result))
        if rc < 0: raise OSError(ctypes.get_errno(), 'path refused')
        return result.value.decode()

    def test_guest_and_pretranslated_forms_open_the_same_actual_file(self):
        for bucket in ('workspace', 'attachments'):
            expected = ('chat-A:' + bucket).encode()
            self.assertEqual(self.open(11, '/var/minis/' + bucket + '/input.pkg'), expected)
            self.assertEqual(self.open(11, self.anchor(11, bucket)/'input.pkg'), expected)

    def test_var_private_var_aliases_in_both_directions(self):
        base = '/var/mobile/Containers/Data/Application/APP/Library/MinisChat/minis/chat-A/workspace'
        for host in (base, '/private' + base):
            for argument in (base + '/sub/input.pkg', '/private' + base + '/sub/input.pkg',
                             '/var/minis/workspace/sub/input.pkg', '/private/var/minis/workspace/sub/input.pkg'):
                self.assertEqual(self.match(argument, '/var/minis/workspace', host), 'sub/input.pkg')

    def test_concurrent_contexts_do_not_read_each_others_workspace(self):
        contexts = [11, 22] * 40
        with ThreadPoolExecutor(max_workers=8) as pool:
            data = list(pool.map(lambda context: self.open(context, '/var/minis/workspace/input.pkg'), contexts))
        self.assertEqual(data, [(self.sessions[c] + ':workspace').encode() for c in contexts])
        for a, b in ((11, 22), (22, 11)):
            with self.assertRaises(OSError): self.open(a, self.anchor(b, 'workspace')/'input.pkg')

    def test_no_fakefs_shadow_or_arbitrary_translated_host_fallback(self):
        self.assertEqual(self.open(11, '/var/minis/workspace/input.pkg'), b'chat-A:workspace')
        with self.assertRaises(OSError): self.open(11, self.shadow)
        with self.assertRaises(OSError): self.open(11, '/etc/passwd')
        (self.anchor(11, 'workspace')/'input.pkg').unlink()
        with self.assertRaises(OSError): self.open(11, '/var/minis/workspace/input.pkg')
        self.assertTrue(self.shadow.exists())  # no fallback to the still-present shadow

    def test_unknown_or_zero_context_never_inherits_another_chat(self):
        for context in (0, 999):
            with self.assertRaises(PermissionError): self.open(context, '/var/minis/workspace/input.pkg')

    def test_links_special_files_and_oversize_input_fail_closed(self):
        workspace = self.anchor(11, 'workspace')
        self.assertTrue(workspace.is_dir());self.assertTrue(self.shadow.is_file())
        (workspace/'symlink').symlink_to(self.shadow)
        (workspace/'directory-link').symlink_to(self.anchor(22, 'workspace'), target_is_directory=True)
        os.link(self.shadow, workspace/'hardlink')
        self.assertTrue((workspace/'symlink').is_symlink())
        self.assertTrue((workspace/'directory-link').is_symlink())
        self.assertTrue(os.path.samefile(self.shadow, workspace/'hardlink'))
        (workspace/'directory').mkdir()
        # Exercise the production configurable byte limit without allocating
        # a multi-GiB file on hosts whose truncate does not create sparse files.
        (workspace/'oversize').write_bytes(b'x' * 4097)
        with self.assertRaises(OSError): self.open(11, '/var/minis/workspace/oversize', maximum=4096)
        for name in ('symlink', 'directory-link/input.pkg', 'hardlink', 'directory'):
            with self.assertRaises(OSError): self.open(11, '/var/minis/workspace/' + name)
        # Session/bucket anchors themselves may not be symlinked either.
        attachment = self.anchor(11, 'attachments')
        shutil.rmtree(attachment)
        attachment.symlink_to(self.anchor(22, 'attachments'), target_is_directory=True)
        with self.assertRaises(OSError): self.open(11, '/var/minis/attachments/input.pkg')

    def test_reject_traversal_prefix_confusion_and_noncanonical_components(self):
        for path in ('/var/minis/workspace/../attachments/input.pkg', '/var/minis/workspace//input.pkg',
                     '/var/minis/workspace/./input.pkg', '/var/minis/workspaceX/input.pkg',
                     '/var/minis/workspace', '/var/minis/workspace/input.pkg/',
                     '/var/minis/workspace/a\\b', '/var/minis/mounts/input.pkg'):
            with self.assertRaises(OSError): self.open(11, path)

if __name__ == '__main__': unittest.main(verbosity=2)
