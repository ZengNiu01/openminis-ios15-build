"""Offline regression tests: no Xcode, network, or real caches required."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('cache', ROOT / 'scripts/cloud-cache.py')
cache = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cache)


class Policy(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        cache.OUT = self.base
        cache.WORK = self.base / 'work'
        cache.DEPS = cache.WORK / 'source/deps'
        cache.WORK.mkdir()

    def fixture(self):
        for name in ('libs/libish.a', 'libs/libish_aot.a', 'libs/libish_emu.a', 'libs/libfakefs.a',
                     'include/ish/ish.h', 'include/ish/fs/devices.h', 'resources/libvdso.so.elf',
                     'frameworks/Rclone.xcframework/Info.plist', 'frameworks/FFmpeg.framework/FFmpeg'):
            path = cache.DEPS / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b'abc')
        (self.base / 'evidence').mkdir()
        (self.base / 'evidence/native-inputs.json').write_text('{}')
        cache.main('seal', 'key')

    def test_valid_and_stale(self):
        self.assertNotEqual(cache.native_check('key'), 'verified')
        self.fixture()
        self.assertEqual(cache.native_check('key'), 'verified')
        self.assertNotEqual(cache.native_check('new'), 'verified')

    def test_corrupted_archive_same_length(self):
        self.fixture()
        (cache.DEPS / 'libs/libish.a').write_bytes(b'def')
        self.assertNotEqual(cache.native_check('key'), 'verified')

    def test_missing_vdso(self):
        self.fixture()
        (cache.DEPS / 'resources/libvdso.so.elf').unlink()
        self.assertNotEqual(cache.native_check('key'), 'verified')

    def test_bad_manifest(self):
        (cache.WORK / 'native-manifest.json').write_text('{')
        self.assertNotEqual(cache.native_check('key'), 'verified')

    def test_cas_boundary(self):
        self.assertFalse(cache.cas_size(self.base, 1)[0])
        (self.base / 'a').write_bytes(b'a' * (1024 * 1024))
        self.assertTrue(cache.cas_size(self.base, 1)[0])
        (self.base / 'b').write_bytes(b'b')
        self.assertFalse(cache.cas_size(self.base, 1)[0])

    def test_evidence_not_inferred_from_directory(self):
        path = self.base / 'log'
        path.write_text('compilation cache: 100 MiB\ncache hit')
        self.assertIn('unconfirmed', cache.app_stats(path))
        path.write_text('remark: compilation cache hit\nremark: backend cache miss\n')
        self.assertIn('hits=1, misses=1', cache.app_stats(path))

    def test_checkout_state(self):
        base = cache.WORK / 'app-packages'
        base.mkdir()
        dep = {'packageRef': {'identity': 'abc'}, 'state': {'checkoutState': {'revision': 'def'}}, 'subpath': 'abc'}
        (base / 'workspace-state.json').write_text(json.dumps({'object': {'dependencies': [dep]}}))
        self.assertEqual(cache.checkout_state('app'), {})
        (base / 'checkouts/abc').mkdir(parents=True)
        self.assertEqual(cache.checkout_state('app'), {'abc': 'def'})

    def test_compatibility(self):
        yml = (ROOT / '.github/workflows/build.yml').read_text()
        build = (ROOT / 'scripts/cloud-build.sh').read_text()
        self.assertIn('restore-keys: minis-engine-', yml)
        self.assertLess(yml.index('id: legacy'), yml.index('id: native_cache'))
        self.assertLess(yml.index('shasum -a 256 -c SHA256SUMS'), yml.index('actions/cache/save@v4'))
        self.assertIn('steps.cas.outputs.cache-primary-key', yml)
        self.assertIn('-configuration Release', build)
        self.assertGreaterEqual(build.count('-onlyUsePackageVersionsFromResolvedFile'), 4)
        self.assertIn('phase done "$code"', build)


if __name__ == '__main__':
    unittest.main()
