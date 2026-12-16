#!/usr/bin/env python3
"""Synthetic native-control regressions. No Xcode invocation or Apple acceptance."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import io

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('native', ROOT / 'tools/cloud-native.py')
native = importlib.util.module_from_spec(spec)
spec.loader.exec_module(native)


class NativeTests(unittest.TestCase):
    def test_actual_source_resources(self):
        native.resources(ROOT)

    def test_changed_resource_rejected(self):
        with tempfile.TemporaryDirectory() as t:
            p = Path(t) / 'deps/resources'
            p.mkdir(parents=True)
            (p / 'alpine-rootfs.zip').write_bytes(b'not the original')
            with self.assertRaises(SystemExit):
                native.resources(Path(t))

    def test_existing_work_never_overwritten(self):
        with tempfile.TemporaryDirectory() as t:
            p = Path(t)
            sentinel = p / 'sentinel'
            sentinel.write_text('keep')
            with self.assertRaises(SystemExit):
                native.stage(p, p)
            self.assertEqual(sentinel.read_text(), 'keep')

    def test_corrupt_cache_rejected_before_network(self):
        with tempfile.TemporaryDirectory() as t:
            p = Path(t)
            (p / native.LOCK['sources'][0]['archive']).write_bytes(b'corrupt')
            with patch.object(native.subprocess, 'run') as run:
                with self.assertRaises(SystemExit):
                    native.fetch(p)
                run.assert_not_called()

    def test_unsafe_archive_rejected(self):
        with tempfile.TemporaryDirectory() as t:
            p = Path(t)
            with tarfile.open(p / 'bad.tar', 'w') as tar:
                member = tarfile.TarInfo('root/../escape')
                member.size = 1
                tar.addfile(member, io.BytesIO(b'x'))
            with self.assertRaises(SystemExit):
                native.unpack(p / 'bad.tar', p / 'dest')
            self.assertFalse((p / 'escape').exists())

    def test_plan_runs_without_xcode(self):
        result = subprocess.run(['bash', str(ROOT / 'scripts/cloud-native.sh'), '--plan'], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(json.loads(result.stdout)['sources']), 5)

    def test_linux_refuses_build(self):
        if os.uname().sysname != 'Linux':
            self.skipTest('Linux refusal requires Linux')
        result = subprocess.run(['bash', str(ROOT / 'scripts/cloud-native.sh'), '--check'], capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Actual macOS', result.stderr)

    def test_verify_uses_arch_listing_and_rejects_missing_arm64(self):
        with tempfile.TemporaryDirectory() as t:
            root = Path(t)
            for name in ('libish.a', 'libish_emu.a', 'libfakefs.a', 'libish_aot.a'):
                path = root / 'deps/libs' / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b'!<arch>\nfixture')
            reply = subprocess.CompletedProcess([], 0, stdout='x86_64\n', stderr='')
            with patch.object(native.subprocess, 'run', return_value=reply) as command:
                with self.assertRaisesRegex(SystemExit, 'does not contain arm64'):
                    native.verify(root)
                argv = command.call_args.args[0]
                self.assertEqual(argv[:3], ['xcrun', 'lipo', '-archs'])
                self.assertNotIn('-verify_arch', argv)

    def test_synthetic_macos_preflight(self):
        # Mock only external tools, keeping actual shell branches, Python SDK
        # comparison, resource ZIP/hash verification, and failure propagation.
        with tempfile.TemporaryDirectory() as t:
            p = Path(t)
            llvm = p / 'llvm/bin'
            llvm.mkdir(parents=True)
            for name in ('clang', 'ld.lld'):
                f = llvm / name
                f.write_text('#!/bin/sh\nexit 0\n')
                f.chmod(0o755)
            commands = {
                'uname': 'echo Darwin',
                'xcode-select': 'echo /mock/Xcode.app/Contents/Developer',
                'xcodebuild': 'echo "Xcode synthetic"',
                'xcrun': 'case "$*" in *--show-sdk-version*) echo "${MOCK_SDK:-26.2}";; *metal*) [ "${MOCK_METAL:-ok}" = ok ];; *) echo /mock/sdk;; esac',
                'brew': f'echo "{p / "llvm"}"',
                'pkg-config': 'exit 0',
                'go': 'case "$*" in "env GOVERSION") echo go1.25.5;; *) echo "go synthetic (not compiled)";; esac',
                'meson': 'exit 0', 'ninja': 'exit 0', 'rsync': 'exit 0',
            }
            for name, body in commands.items():
                f = p / name
                f.write_text('#!/bin/sh\n' + body + '\n')
                f.chmod(0o755)
            env = dict(os.environ, PATH=str(p) + ':' + os.environ['PATH'])
            command = ['bash', str(ROOT / 'scripts/cloud-native.sh'), '--check']
            ok = subprocess.run(command, env=env, capture_output=True, text=True)
            self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
            self.assertIn('no native compilation', ok.stdout)
            old = subprocess.run(command, env=dict(env, MOCK_SDK='18.0'), capture_output=True, text=True)
            self.assertNotEqual(old.returncode, 0)
            self.assertIn('26.2 required', old.stderr)
            metal = subprocess.run(command, env=dict(env, MOCK_METAL='missing'), capture_output=True, text=True)
            self.assertNotEqual(metal.returncode, 0)


if __name__ == '__main__':
    unittest.main(verbosity=2)
