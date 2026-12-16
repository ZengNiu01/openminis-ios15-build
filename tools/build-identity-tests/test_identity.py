"""Source/install identity fixtures only; no Apple builds, credentials or device I/O."""
import importlib.util
import json
from pathlib import Path
import plistlib
import shutil
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('build_identity_fixture', ROOT / 'tools/build-identity.py')
identity = importlib.util.module_from_spec(spec)
spec.loader.exec_module(identity)
FILES = [
    'tools/apelin-preflight.py', '.github/workflows/cloud-build.yml', 'scripts/cloud-build.sh',
    'Packaging/MinisDevKit/profiles.json', 'Packaging/MinisDevKit/Minis.entitlements', 'Packaging/MinisDevKit/Daemon.entitlements',
    'Packaging/MinisDevKit/postinst', 'Packaging/MinisDevKit/prerm', 'Packaging/MinisDevKit/postrm',
    'src/ios/Minis.xcodeproj/project.pbxproj', 'src/ios/Info.plist', 'src/ios/Minis.entitlements',
    'src/ios/ShareExtension/ShareExtension.entitlements', 'src/ios/FileProvider/FileProvider.entitlements',
    'src/ios/AgentWidget/AgentWidget.entitlements', 'src/ios/FileProvider/Info.plist',
    'src/ios/DevelopmentKit/Upstream/AppProtocol.swift', 'DevKit/Apelin/Shared/Protocol/AppProtocol.swift',
    'DevKit/Apelin/Apelin.xcodeproj/project.pbxproj', 'DevKit/Apelin/Packaging/com.zengniu.minis.devkitd.plist',
    'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinCore/DataFolder.swift',
    'DevKit/Apelin/Packages/ApelinAgent/Sources/ApelinAgent/Paths/ApelinDataRoot.swift',
    'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProtocol/Worker/WorkerRole.swift',
    'DevKit/Apelin/Apelind/main.swift', 'DevKit/Apelin/Apelind/Session/SessionHost.swift',
] + ['DevKit/Apelin/Packaging/Workers/apelin-' + worker + '.entitlements' for worker in ('environment', 'build', 'agent', 'diagnostics', 'log-reader')]


class IdentityTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        for name in FILES:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, path)

    def test_actual_source_build_install_wiring(self):
        report = identity.audit(ROOT)
        self.assertEqual(report['failed'], 0, [r for r in report['checks'] if not r['passed']])
        self.assertFalse(report['macOSBuildExecuted'])
        self.assertFalse(report['deviceTested'])

    def test_small_fixture_and_legacy_package_id_rejected(self):
        self.assertEqual(identity.audit(self.root)['failed'], 0)
        path = self.root / 'Packaging/MinisDevKit/profiles.json'
        p = json.loads(path.read_text()); p['packageID'] = 'dev.openminis.devkit'
        path.write_text(json.dumps(p))
        self.assertGreater(identity.audit(self.root)['failed'], 0)

    def test_old_launch_label_rejected(self):
        path = self.root / 'DevKit/Apelin/Packaging/com.zengniu.minis.devkitd.plist'
        p = plistlib.loads(path.read_bytes()); p['Label'] = 'dev.openminis.devkitd'
        path.write_bytes(plistlib.dumps(p))
        self.assertIn({'name': 'launchd-contract', 'passed': False}, identity.audit(self.root)['checks'])

    def test_old_keychain_and_group_rejected(self):
        path = self.root / 'Packaging/MinisDevKit/Minis.entitlements'
        p = plistlib.loads(path.read_bytes())
        p['keychain-access-groups'] = ['com.openminis.app']
        p['com.apple.security.application-groups'] = ['group.com.openminis.app']
        path.write_bytes(plistlib.dumps(p))
        self.assertGreaterEqual(identity.audit(self.root)['failed'], 3)

    def test_workflow_must_use_checkout_not_hidden_release_source(self):
        path = self.root / '.github/workflows/cloud-build.yml'
        path.write_text(path.read_text() + '\n# ASSET_URL source.tar.gz\n')
        self.assertIn({'name': 'checkout-not-release-asset', 'passed': False}, identity.audit(self.root)['checks'])

    def test_old_runtime_literals_are_reported_not_suppressed(self):
        path = self.root / 'src/ios/Shared/DeepLinkRouter.swift'
        path.parent.mkdir(parents=True)
        path.write_text('let externalScheme = "zengniu-minis"\n')
        path = self.root / 'src/ios/Shared/LegacyStorage.swift'
        path.write_text('let group = "group.com.openminis.app"\n')
        report = identity.audit(self.root, runtime=True)
        self.assertGreater(report['failed'], 0)
        self.assertTrue(any('LegacyStorage.swift' in line for line in report['pendingRuntimeLiterals']))
        self.assertFalse(report['macOSBuildExecuted'])

    def test_stable_template_exception_does_not_hide_old_service(self):
        path = self.root / 'src/ios/DevelopmentKit/DevelopmentNewProjectView.swift'
        path.write_text('let id = "dev.openminis.devkit.workspace/empty"\n')
        router = self.root / 'src/ios/Shared/DeepLinkRouter.swift'
        router.parent.mkdir(parents=True, exist_ok=True)
        router.write_text('let scheme = "zengniu-minis"\n')
        self.assertEqual(identity.audit(self.root, runtime=True)['failed'], 0)
        path.write_text(path.read_text() + 'let service = "dev.openminis.devkit.service"\n')
        report = identity.audit(self.root, runtime=True)
        self.assertGreater(report['failed'], 0)
        self.assertTrue(any('service' in row for row in report['pendingRuntimeLiterals']))

    def test_synced_tests_exclusion_is_on_exact_development_group(self):
        path = self.root / 'src/ios/Minis.xcodeproj/project.pbxproj'
        original = path.read_text()
        old = 'D3E000000000000000000020 /* DevelopmentKit */ = {isa = PBXFileSystemSynchronizedRootGroup; exceptions = (D3E000000000000000000021, ); explicitFileTypes = {}; explicitFolders = (Tests, );'
        self.assertEqual(original.count(old), 1)
        path.write_text(original.replace(old, old.replace('(Tests, )', '()')))
        self.assertIn({'name': 'DevelopmentKit:explicitFolders', 'passed': False}, identity.audit(self.root)['checks'])


if __name__ == '__main__':
    unittest.main()
