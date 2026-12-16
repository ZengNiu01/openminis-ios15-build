#!/usr/bin/env python3
"""Shared read-only roots for nativeFileRead (1.15.16): production C opener plus
static checks on the Swift/protocol wiring. No Apple SDK, no Xcode, no device.

Part 1 executes the real DevelopmentInputScope.c through ctypes against
filesystem fixtures that mirror the app layout (shared/memory/skills plus one
host directory per external mount) and asserts the read-only contract:
only existing regular single-link non-hidden files below a declared root, never
a link, never a FIFO/device/directory, never a write, never a copy of a 2 GiB
file, and never a per-chat bucket through this entry point.

Part 2 checks the Swift/protocol sources textually: the read-only open path is
separate from the session path, no write flag appears on either, the paging
handler keeps pread + before/after fstat, and the reply still carries no host
path, device or inode. Everything is runnable here; nothing is skipped.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import ctypes
import errno
import fcntl
import os
import re
import shutil
import socket
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
DEVKIT = HERE.parent
ROOT = DEVKIT.parents[2]
MAXIMUM = 2 * 1024 ** 3          # 2 GiB: readable page by page, never copied
PAGE = 256 * 1024


class ReadOnlyRoot(ctypes.Structure):
    _fields_ = [('guest', ctypes.c_char_p), ('host', ctypes.c_char_p)]


class SharedReadOnlyOpener(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory(prefix='.shared16-', dir=HERE)
        output = Path(cls.build.name) / 'scope.so'
        subprocess.run([shutil.which('cc') or 'cc', '-Wall', '-Wextra', '-Werror', '-std=c11',
                        '-D_GNU_SOURCE', '-fPIC', '-shared', str(DEVKIT / 'DevelopmentInputScope.c'),
                        '-o', str(output)], check=True)
        cls.lib = ctypes.CDLL(str(output), use_errno=True)
        cls.lib.minis_dev_open_readonly_input.argtypes = [ctypes.c_char_p, ctypes.POINTER(ReadOnlyRoot),
                                                          ctypes.c_size_t, ctypes.c_uint64]
        cls.lib.minis_dev_open_readonly_input.restype = ctypes.c_int
        cls.lib.minis_dev_open_session_input.argtypes = [ctypes.c_char_p] * 6 + [ctypes.c_uint64]
        cls.lib.minis_dev_open_session_input.restype = ctypes.c_int

    @classmethod
    def tearDownClass(cls):
        cls.build.cleanup()

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='shared-ro-')
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        # App-resolved host directories: the three global roots + two mounts.
        self.shared = self.base / 'app/shared'
        self.memory = self.base / 'app/memory'
        self.skills = self.base / 'app/skills'
        self.vault_a = self.base / 'external/vaultA'
        self.vault_b = self.base / 'external/vaultB'
        for directory in (self.shared, self.memory, self.skills, self.vault_a, self.vault_b):
            directory.mkdir(parents=True)
        (self.shared / 'notes.md').write_text('shared:notes')
        (self.memory / 'SOUL.md').write_text('memory:soul')
        (self.skills / 'SKILL.md').write_text('skills:skill')
        (self.vault_a / 'index.md').write_text('vaultA:index')
        (self.vault_b / 'other.md').write_text('vaultB:other')
        (self.shared / 'sub').mkdir()
        (self.shared / 'sub/inside.txt').write_text('shared:inside')
        (self.shared / '.env').write_text('SECRET=1')
        (self.shared / '.git').mkdir()
        (self.shared / '.git/config').write_text('hidden-dir')
        # Per-chat data that this entry point must never reach.
        self.library = self.base / 'Library'
        self.session = self.library / 'MinisChat/minis/chat-A/workspace'
        for bucket in ('workspace', 'attachments', 'offloads', 'browser'):
            (self.library / 'MinisChat/minis/chat-A' / bucket).mkdir(parents=True, exist_ok=True)
        (self.session / 'private.pkg').write_text('chat-A:workspace')

    # -- helpers ---------------------------------------------------------
    def roots(self, extra=()):
        return [('/var/minis/shared', str(self.shared)),
                ('/var/minis/memory', str(self.memory)),
                ('/var/minis/skills', str(self.skills)),
                ('/var/minis/mounts/vaultA', str(self.vault_a)),
                ('/var/minis/mounts/vaultB', str(self.vault_b))] + list(extra)

    def open_raw(self, argument, roots=None, maximum=MAXIMUM):
        roots = self.roots() if roots is None else roots
        table = (ReadOnlyRoot * len(roots))()
        keep = []
        for index, (guest, host) in enumerate(roots):
            guest_bytes = guest.encode()
            keep.append(guest_bytes)
            table[index].guest = guest_bytes
            if host is not None:
                host_bytes = host.encode()
                keep.append(host_bytes)
                table[index].host = host_bytes
        fd = self.lib.minis_dev_open_readonly_input(argument.encode(), table, len(roots), maximum)
        if fd < 0:
            raise OSError(ctypes.get_errno(), os.strerror(ctypes.get_errno()))
        return fd

    def open_bytes(self, argument, roots=None, maximum=MAXIMUM):
        fd = self.open_raw(argument, roots, maximum)
        try:
            return os.pread(fd, 4096, 0)
        finally:
            os.close(fd)

    def refused(self, argument, roots=None, maximum=MAXIMUM, code=None):
        with self.assertRaises(OSError) as caught:
            fd = self.open_raw(argument, roots, maximum)
            os.close(fd)
        if code is not None:
            self.assertEqual(caught.exception.errno, code)
        return caught.exception.errno

    # -- the contract ----------------------------------------------------
    def test_guest_and_host_spellings_open_the_same_real_file(self):
        for guest, host, expected in (
                ('/var/minis/shared/notes.md', self.shared / 'notes.md', b'shared:notes'),
                ('/var/minis/memory/SOUL.md', self.memory / 'SOUL.md', b'memory:soul'),
                ('/var/minis/skills/SKILL.md', self.skills / 'SKILL.md', b'skills:skill'),
                ('/var/minis/mounts/vaultA/index.md', self.vault_a / 'index.md', b'vaultA:index'),
                ('/var/minis/mounts/vaultB/other.md', self.vault_b / 'other.md', b'vaultB:other'),
                ('/var/minis/shared/sub/inside.txt', self.shared / 'sub/inside.txt', b'shared:inside')):
            self.assertEqual(self.open_bytes(guest), expected, guest)
            self.assertEqual(self.open_bytes(str(host)), expected, str(host))
            self.assertEqual(self.open_bytes('/private' + guest), expected, 'private' + guest)

    def test_descriptor_is_read_only_and_lands_inside_the_root(self):
        fd = self.open_raw('/var/minis/mounts/vaultA/index.md')
        self.assertEqual(fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE, os.O_RDONLY)
        with self.assertRaises(OSError) as caught:
            os.write(fd, b'x')
        self.assertIn(caught.exception.errno, (errno.EBADF, errno.EACCES, errno.EINVAL))
        self.assertEqual((self.vault_a / 'index.md').read_text(), 'vaultA:index')
        self.assertTrue(os.readlink('/proc/self/fd/%d' % fd).startswith(str(self.vault_a.resolve())))
        os.close(fd)

    def test_mounts_stay_inside_their_own_host_directory(self):
        # A mount name resolves to that mount's own root, never through a link.
        self.assertEqual(self.open_bytes('/var/minis/mounts/vaultA/index.md'), b'vaultA:index')
        (self.vault_a / 'escape').symlink_to(self.vault_b, target_is_directory=True)
        self.refused('/var/minis/mounts/vaultA/escape/other.md')
        # The host spelling of another mount is not this mount's root.
        self.refused(str(self.vault_b / 'other.md'),
                     roots=[('/var/minis/mounts/vaultA', str(self.vault_a))])
        # An inactive mount (no host) is absent, not redirected.
        self.refused('/var/minis/mounts/vaultB/other.md',
                     roots=self.roots()[:-1] + [('/var/minis/mounts/vaultB', None)], code=errno.ENOENT)

    def test_links_special_files_and_directories_fail_closed(self):
        (self.shared / 'link').symlink_to(self.shared / 'notes.md')
        (self.shared / 'dirlink').symlink_to(self.memory, target_is_directory=True)
        os.link(self.shared / 'notes.md', self.shared / 'hardlink')
        # A FIFO when the host permits one, and always a Unix socket: neither is
        # a regular file, so neither may be handed out as a readable input.
        specials = []
        try:
            os.mkfifo(self.shared / 'fifo')
            specials.append('fifo')
        except OSError:
            self.assertFalse((self.shared / 'fifo').exists())
        listener = socket.socket(socket.AF_UNIX)
        listener.bind(str(self.shared / 'socket'))
        listener.close()
        specials.append('socket')
        self.assertTrue((self.shared / 'link').is_symlink())
        self.assertTrue(os.path.samefile(self.shared / 'notes.md', self.shared / 'hardlink'))
        self.assertEqual(os.stat(self.shared / 'hardlink').st_nlink, 2)
        for name in ['link', 'dirlink/SOUL.md', 'hardlink', 'sub'] + specials:
            self.refused('/var/minis/shared/' + name)
        # A character device is refused even when the root itself holds one.
        self.refused('/var/minis/shared/null', roots=[('/var/minis/shared', '/dev')])
        self.refused('/var/minis/shared/zero', roots=[('/var/minis/shared', '/dev')])

    def test_hidden_components_and_traversal_are_refused(self):
        for path in ('/var/minis/shared/.env', '/var/minis/shared/.git/config',
                     '/var/minis/shared/sub/.hidden', '/var/minis/shared/../memory/SOUL.md',
                     '/var/minis/shared/./notes.md', '/var/minis/shared//notes.md',
                     '/var/minis/shared/notes.md/', '/var/minis/shared', '/var/minis/sharedX/notes.md',
                     '/var/minis/shared/a\\b', '/etc/passwd', '/var/minis/workspace/private.pkg',
                     '/var/minis/mounts/.secret/x.md', '/var/minis/mounts/vaultA', '', 'notes.md'):
            self.refused(path)

    def test_per_chat_buckets_can_never_become_a_read_only_root(self):
        for guest in ('/var/minis/workspace', '/var/minis/attachments', '/var/minis/offloads',
                      '/var/minis/browser', '/var/minis/workspace/sub'):
            self.refused('/var/minis/shared/notes.md', roots=[(guest, str(self.session))], code=errno.EINVAL)
        # ... and a root that is not under /var/minis at all is refused too.
        self.refused('/var/minis/shared/notes.md', roots=[('/tmp/root', str(self.shared))], code=errno.EINVAL)
        # The session opener keeps its own four-bucket scope: it still opens
        # this chat's own file, and it still refuses the global read-only roots,
        # so the two entry points are not interchangeable.
        library = self.library
        anchors = [str(library / 'MinisChat/minis/chat-A' / bucket).encode()
                   for bucket in ('workspace', 'attachments', 'offloads', 'browser')]
        fd = self.lib.minis_dev_open_session_input(
            str(self.session / 'private.pkg').encode(), str(library).encode(), *anchors, MAXIMUM)
        self.assertGreaterEqual(fd, 0)
        self.assertEqual(os.pread(fd, 64, 0), b'chat-A:workspace')
        os.close(fd)
        for global_path in ('/var/minis/shared/notes.md', '/var/minis/mounts/vaultA/index.md'):
            self.assertLess(self.lib.minis_dev_open_session_input(
                global_path.encode(), str(library).encode(), *anchors, MAXIMUM), 0)

    def test_two_gib_file_is_paged_in_place_without_copying(self):
        big = self.vault_a / 'huge.bin'
        with open(big, 'wb') as handle:
            handle.truncate(MAXIMUM)          # sparse: no allocation on the host
            handle.seek(0)
            handle.write(b'HEAD')
        self.assertEqual(big.stat().st_size, MAXIMUM)
        before = _rss()
        fd = self.open_raw('/var/minis/mounts/vaultA/huge.bin', maximum=MAXIMUM)
        try:
            self.assertEqual(fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE, os.O_RDONLY)
            page = os.pread(fd, PAGE, 0)
            self.assertEqual(len(page), PAGE)
            self.assertEqual(page[:4], b'HEAD')
            self.assertEqual(os.pread(fd, PAGE, MAXIMUM - PAGE)[-4:], b'\0\0\0\0')
        finally:
            os.close(fd)
        self.assertLess(_rss() - before, 8 * 1024 * 1024, 'a 2 GiB page read must not copy the file')
        # Above the documented 2 GiB allowance the file is refused, not copied.
        bigger = self.vault_a / 'bigger.bin'
        with open(bigger, 'wb') as handle:
            handle.truncate(MAXIMUM + 1)
        self.refused('/var/minis/mounts/vaultA/bigger.bin', code=errno.EFBIG)
        (self.shared / 'small').write_bytes(b'x' * 4097)
        self.refused('/var/minis/shared/small', maximum=4096, code=errno.EFBIG)

    def test_concurrent_reads_across_mounts_stay_isolated(self):
        paths = ['/var/minis/mounts/vaultA/index.md', '/var/minis/mounts/vaultB/other.md',
                 '/var/minis/shared/notes.md', '/var/minis/memory/SOUL.md'] * 25
        expected = [b'vaultA:index', b'vaultB:other', b'shared:notes', b'memory:soul'] * 25
        with ThreadPoolExecutor(max_workers=8) as pool:
            self.assertEqual(list(pool.map(self.open_bytes, paths)), expected)

    def test_nothing_was_written_or_created(self):
        self.assertEqual(sorted(p.name for p in self.shared.iterdir()),
                         ['.env', '.git', 'notes.md', 'sub'])
        self.assertEqual((self.shared / 'notes.md').read_text(), 'shared:notes')
        self.assertEqual((self.vault_a / 'index.md').read_text(), 'vaultA:index')


def _open(fd):
    try:
        os.fstat(fd)
        return True
    except OSError:
        return False


def _rss():
    with open('/proc/self/statm') as handle:
        return int(handle.read().split()[1]) * os.sysconf('SC_PAGE_SIZE')


class SharedReadOnlySources(unittest.TestCase):
    """No Xcode here: the Swift wiring is asserted textually, never "verified"."""

    def source(self, relative):
        return (ROOT / relative).read_text()

    def test_c_opener_walks_without_following_links(self):
        c = self.source('src/ios/DevelopmentKit/DevelopmentInputScope.c')
        header = self.source('src/ios/DevelopmentKit/DevelopmentInputScope.h')
        self.assertIn('int minis_dev_open_readonly_input(', c)
        self.assertIn('int minis_dev_open_readonly_input(', header)
        self.assertIn('minis_dev_readonly_root', header)
        self.assertIn('O_NOFOLLOW', c)
        self.assertIn('O_DIRECTORY', c)
        self.assertIn('hidden_component', c)
        self.assertIn('session_bucket_guest', c)
        self.assertIn('S_ISREG', c)
        self.assertIn('metadata.st_nlink != 1', c)
        self.assertIn('EFBIG', c)
        self.assertIn('realpath(anchor, canonical)', c)
        for write_flag in ('O_WRONLY', 'O_RDWR', 'O_CREAT', 'O_TRUNC', 'unlink(', 'rename('):
            self.assertNotIn(write_flag, c)

    def test_swift_read_only_path_is_separate_from_the_session_path(self):
        swift = self.source('src/ios/DevelopmentKit/DevelopmentSessionInput.swift')
        self.assertIn('minis_dev_open_readonly_input(path, entries, entries.count, maximumBytes)', swift)
        self.assertIn('minis_dev_open_session_input(path, library.path', swift)
        self.assertIn('static func openReadOnly(', swift)
        self.assertIn('ticket.local(mutation: false)', swift)
        self.assertIn('static let maximumBytes: UInt64 = 2 * 1024 * 1024 * 1024', swift)
        self.assertIn('minisSharedLinuxDir', swift)
        self.assertIn('minisMemoryLinuxDir', swift)
        self.assertIn('minisSkillsLinuxDir', swift)
        self.assertIn('minisMountsLinuxDir', swift)
        self.assertIn('validMountName', swift)
        self.assertIn('MinisFsRouter.shared.sid(for: ticket.fsContext) == sid', swift)
        for write_flag in ('O_WRONLY', 'O_RDWR', 'O_CREAT', 'removeItem', 'createDirectory'):
            self.assertNotIn(write_flag, swift)

    def test_native_file_read_alone_claims_the_global_roots(self):
        swift = self.source('src/ios/DevelopmentKit/DevelopmentNativeInput.swift')
        self.assertIn('if operation == "nativeFileRead", DevelopmentReadOnlyRoots.claims(path)', swift)
        self.assertIn('return try DevelopmentSessionInput.openReadOnly(path, ticket: ticket)', swift)
        self.assertIn('return try DevelopmentSessionInput.open(path, ticket: ticket, maximumBytes: maximum)', swift)
        claims = swift.index('DevelopmentReadOnlyRoots.claims(path)')
        self.assertLess(claims, swift.index('DevelopmentSessionInput.open(path, ticket: ticket'))

    def test_paging_handler_is_read_only_pread_with_before_and_after_fstat(self):
        handler = self.source('DevKit/Apelin/Apelind/Dispatch/FilesHandler.swift')
        self.assertIn('pread(fd,', handler)
        self.assertIn('fcntl(fd, F_GETFL)', handler)
        self.assertIn('flags & O_ACCMODE == O_RDONLY', handler)
        self.assertIn('fstat(fd, &before)', handler)
        self.assertIn('fstat(fd, &after)', handler)
        self.assertIn('before.st_nlink == 1', handler)
        self.assertIn('before.st_dev == after.st_dev', handler)
        self.assertIn('before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec', handler)
        self.assertIn('read.length <= NativeFileReadRequest.maximumLength', handler)
        self.assertIn('offset is past the end of the file', handler)
        for write_flag in ('O_WRONLY', 'O_RDWR', 'O_CREAT', 'O_TRUNC', 'ftruncate', 'unlink', 'rename('):
            self.assertNotIn(write_flag, handler)

    def test_protocol_schema_text_and_reply_fields(self):
        files = self.source('DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProtocol/Operations/Files.swift')
        self.assertIn('READ-ONLY', files)
        self.assertIn('/var/minis/shared', files)
        self.assertIn('/var/minis/mounts/<name>', files)
        self.assertIn('no write', files)
        self.assertIn('arbitrary device path', files)
        self.assertIn('public static let maximumLength = 256 * 1024', files)
        body = files.split('public struct NativeFileReadResponse', 1)[1].split('\n}', 1)[0]
        fields = set(re.findall(r'^\s+public var (\w+):', body, re.M))
        self.assertEqual(fields, {'offset', 'bytesRead', 'nextOffset', 'size', 'eof', 'encoding', 'text', 'base64'})
        for leaked in ('path', 'device', 'inode', 'url', 'owner'):
            self.assertNotIn(leaked, fields)
        # The request keeps its exact key set; no host-side field was added.
        request = files.split('public struct NativeFileReadRequest', 1)[1].split('\n}', 1)[0]
        self.assertEqual(set(re.findall(r'^\s+public var (\w+):', request, re.M)),
                         {'input', 'offset', 'length', 'encoding'})


if __name__ == '__main__':
    unittest.main(verbosity=2)
