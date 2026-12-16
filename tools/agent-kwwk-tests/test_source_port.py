#!/usr/bin/env python3
"""Source-level acceptance. These tests never stand in for Swift compilation."""
from pathlib import Path
import importlib.util,json,unittest,tempfile,subprocess,sys,shutil
ROOT=Path(__file__).resolve().parents[2]
BASE=ROOT/'deps/agent-port59/agent-kwwk'
sys.path.insert(0,str(BASE))
import port

class SourcePortTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):cls.data=json.loads((BASE/'port.json').read_text())
    def test_all_originals_still_hash_bound(self):
        rows=port.verified_sources()
        for name,r in rows.items():
            self.assertEqual(r['files'],self.data['sourceInventories'][name])
    def test_overlay_and_patch_integrity(self):
        for row in self.data['changes']:
            with self.subTest(package=row['package'],path=row['path']):
                self.assertEqual(port.sha((BASE/'overlay'/row['package']/row['path']).read_bytes()),row['overlaySHA256'])
                self.assertEqual(port.sha((BASE/'patches'/row['package']/(row['path']+'.patch')).read_bytes()),row['patchSHA256'])
    def test_entire_agent_and_kwwk_production_implementation_preserved(self):
        for package in ('kwwk','ApelinAgent'):
            source=ROOT/next(r['source'] for r in self.data['upstream'] if r['identity']==package)
            for rel in self.data['sourceInventories'][package]:
                if not rel.startswith('Sources/') or not rel.endswith('.swift'):continue
                original=(source/rel).read_bytes();overlay=BASE/'overlay'/package/rel
                candidate=overlay.read_bytes() if overlay.exists() else original
                expected,count=port.commas(original)
                self.assertEqual(candidate,expected,package+'/'+rel)
                self.assertEqual(port.commas(candidate)[1],0)
    def test_comments_and_strings_and_tuple_call_parameters(self):
        source=b'// keep f(a,)\nlet s = "f(a,)"\nf(1, /* token */)\nfunc g(a: Int,) {}\n'
        changed,count=port.commas(source)
        self.assertEqual(count,2)
        self.assertIn(b'// keep f(a,)',changed)
        self.assertIn(b'"f(a,)"',changed)
        self.assertIn(b'f(1 /* token */)',changed)
        self.assertIn(b'g(a: Int)',changed)
        self.assertEqual(port.commas(changed),(changed,0))
    def test_concurrency_contracts_are_not_transformed(self):
        source=b'public actor Store { nonisolated let id = 1; func f(_ b: @Sendable () -> Void,) { b() } }'
        changed,count=port.commas(source)
        self.assertEqual(count,1)
        self.assertEqual(changed,source.replace(b'Void,)',b'Void)'))
    def test_ssl_full_initializer_and_modern_declaration_preserved(self):
        for rel in ('ByteBufferBIO.swift','CustomPrivateKey.swift'):
            row=next(r for r in self.data['changes'] if r['package']=='swift-nio-ssl' and r['path'].endswith(rel))
            data=(BASE/'overlay/swift-nio-ssl'/row['path']).read_text()
            self.assertIn('#if compiler(>=5.10)',data)
            original=(ROOT/'deps/agent-swift59/upstream/swift-nio-ssl'/row['path']).read_text()
            lines=original.splitlines(keepends=True)
            i=next(i for i,s in enumerate(lines) if 'nonisolated(unsafe)' in s)
            declaration=lines[i]+lines[i+1]
            self.assertIn(declaration,data)
            self.assertIn(declaration.replace('nonisolated(unsafe) ',''),data)
            self.assertEqual(data.count(lines[i+1]),original.count(lines[i+1])+1)
    def test_ssl_unreviewed_initializer_fails_closed(self):
        with self.assertRaises(ValueError):port.ssl_guard(b'nonisolated(unsafe) internal var changed = 1\n')
    def test_modern_original_manifests_preserved(self):
        for package in ('kwwk','ApelinAgent'):
            source=ROOT/next(r['source'] for r in self.data['upstream'] if r['identity']==package)
            self.assertEqual((source/'Package.swift').read_bytes(),(BASE/'overlay'/package/'Package@swift-6.1.swift').read_bytes())
    def test_candidate_manifest_keeps_products_and_targets(self):
        for package in ('kwwk','ApelinAgent'):
            source=ROOT/next(r['source'] for r in self.data['upstream'] if r['identity']==package)
            old=(source/'Package.swift').read_text();new=(BASE/'overlay'/package/'Package.swift').read_text()
            import re
            self.assertEqual(re.findall(r'(?<!package)name:\s*"([^"]+)"',old),re.findall(r'(?<!package)name:\s*"([^"]+)"',new))
            self.assertIn('swiftLanguageVersions: [.v5]',new)
            self.assertNotIn('swiftLanguageModes:',new)
            self.assertIn('.package(path: "../swift-nio")',new)
    def test_old_manifest_platform_spelling_preserves_android_condition(self):
        source=b'// swift-tools-version:6.1\nimport PackageDescription\nlet package = Package(name: "zlib", targets: [.target(name: "ZLibC", cSettings: [.define("X", .when(platforms: [.linux, .android, .macCatalyst]))])])\n'
        changed,_=port.manifest(source,'zlib')
        self.assertIn(b'.linux, .custom("android"), .macCatalyst',changed)
        self.assertNotIn(b'.android',changed)

    def test_missing_swift_runner_reports_not_executed(self):
        with tempfile.TemporaryDirectory() as temp:
            p=subprocess.run([sys.executable,str(Path(__file__).with_name('run_native.py')),'--assembled',temp,'--swift','/nonexistent/swift59'],capture_output=True,text=True)
            self.assertEqual(p.returncode,78)
            self.assertFalse(json.loads(p.stdout)['semanticCompilationExecuted'])

if __name__=='__main__':unittest.main(verbosity=2)
