"""Read-only discovery tests; no device compiler execution or installation."""
import importlib.util, json, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
ROOT=Path(__file__).resolve().parents[2]
spec=importlib.util.spec_from_file_location('external_swift_components',ROOT/'tools/inspect-apelin-components.py')
m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)

class ExternalSwiftTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name);self.prefix=self.root/'jb'
        self.env=patch.dict(m.os.environ,{},clear=True);self.env.start();self.addCleanup(self.env.stop)
        self.which=patch.object(m.shutil,'which',return_value=None).start();self.addCleanup(patch.stopall)

    def inspect(self,registry=None,status=None,bin_path=None):
        return m.inspect(bin_path,registry or [],status or [],self.prefix)

    def compiler(self,relative='usr/bin/swiftc-5.9.2'):
        p=self.prefix/relative;p.parent.mkdir(parents=True,exist_ok=True)
        p.write_text('# fixture; must never be executed\n');p.chmod(0o755);return p

    def test_versioned_path_without_unsuffixed_swiftc_is_found(self):
        p=self.compiler();self.which.side_effect=lambda name:str(p) if name=='swiftc-5.9.2' else None
        d=self.inspect();self.assertTrue(d['swiftCompilerFound'])
        self.assertFalse(d['compilerExecuted']);self.assertFalse(d['compilerAutomaticallySelected'])
        self.assertEqual(d['compilerCandidates'][0]['runtimeVersion'],None)
        self.assertIsNone(d['compilerCandidates'][0]['matchesCLT153Swift510'])

    def test_fixed_llvm16_directory_is_not_mislabeled_apelin(self):
        p=self.compiler('usr/lib/llvm-16/bin/swiftc');d=self.inspect()
        candidate=next(x for x in d['compilerCandidates'] if x['path']==str(p))
        self.assertIn('not an Apelin CLT component',candidate['origin'])
        self.assertFalse(candidate['projectCompatibilityVerified'])

    def test_package_record_does_not_imply_available_or_runnable_compiler(self):
        status=self.root/'status';status.write_text('Package: swift-5.9.2\nVersion: 5.9.2~RELEASE\nArchitecture: iphoneos-arm64\nStatus: install ok installed\n\n')
        d=self.inspect(status=[status]);self.assertFalse(d['swiftCompilerFound'])
        self.assertTrue(d['packages']['records'][0]['installed']);self.assertFalse(d['runtimeVersionVerified'])
        self.assertIn('metadata alone',' '.join(d['interpretation']))

    def test_package_output_is_a_strict_field_allowlist(self):
        status=self.root/'status';status.write_text('Package: swift\nVersion: 5.9.2\nStatus: deinstall ok config-files\nX-Secret: NEVER_INCLUDE_TOKEN\nDescription: NEVER_INCLUDE_DESCRIPTION\n continuation NEVER_INCLUDE_CONTINUATION\n\nPackage: private-customer-package\nVersion: NEVER_INCLUDE_OTHER_PACKAGE\n\n')
        value=m.package_inventory([status]);text=json.dumps(value)
        self.assertEqual(len(value['records']),1);self.assertFalse(value['records'][0]['installed'])
        self.assertNotIn('NEVER_INCLUDE',text);self.assertNotIn('private-customer',text)
        self.assertFalse(value['queriedViaSubprocess'])

    def test_crlf_package_status_and_missing_files_are_supported(self):
        status=self.root/'status';status.write_bytes(b'Package: swift-5.7.2\r\nVersion: 5.7.2~RELEASE\r\nStatus: install ok installed\r\n\r\nPackage: libllvm14\r\nVersion: 14\r\n\r\n')
        value=m.package_inventory([status,self.root/'missing'])
        self.assertEqual([x['Package'] for x in value['records']],['swift-5.7.2','libllvm14'])
        self.assertFalse(value['absenceIsProofOfNotInstalled'])

    def test_oversized_package_file_is_rejected_without_reading_contents(self):
        status=self.root/'status'
        with status.open('wb') as stream:stream.truncate(16*1024*1024+1)
        value=m.package_inventory([status]);self.assertFalse(value['records'])
        self.assertIn('read limit',value['readErrors'][0]['error'])

    def test_broken_versioned_link_is_not_abi_failure(self):
        p=self.prefix/'usr/bin/swiftc-5.9.2';p.parent.mkdir(parents=True);p.symlink_to('missing-frontend')
        d=self.inspect();self.assertFalse(d['swiftCompilerFound'])
        self.assertIn('symlink',' '.join(d['interpretation']));self.assertFalse(d['SDKImportVerified'])

    def test_malformed_registry_is_reported_not_crashed(self):
        for content in ('[]','{"toolchains":{}}','{"toolchains":null}'):
            registry=self.root/'registry.json';registry.write_text(content)
            d=self.inspect(registry=[registry]);self.assertIn('error',d['registryRecords'][0])
            self.assertFalse(d['compilerExecuted'])

    def test_registry_size_cap_does_not_hide_fixed_rootless_compiler(self):
        self.compiler('usr/lib/llvm-16/bin/swiftc')
        registry=self.root/'registry.json';registry.write_text(json.dumps({'toolchains':[{'id':str(i),'path':str(self.root/str(i))} for i in range(64)]}))
        d=self.inspect(registry=[registry]);self.assertTrue(d['swiftCompilerFound'])
        self.assertLessEqual(len(d['toolchains']),96)

    def test_environment_only_supplies_declared_path_not_secret_dump(self):
        p=self.compiler();m.os.environ['APELIN_TOOLCHAIN_BIN']=str(p.parent)
        m.os.environ['PRIVATE_TOKEN']='NEVER_INCLUDE_ENVIRONMENT_TOKEN'
        d=self.inspect();self.assertNotIn('NEVER_INCLUDE_ENVIRONMENT_TOKEN',json.dumps(d))
        self.assertFalse(d['installedOrModified']);self.assertFalse(d['fullMinisBuildVerified'])

    def test_directory_named_swiftc_is_not_a_compiler(self):
        p=self.prefix/'usr/bin/swiftc';p.mkdir(parents=True)
        d=self.inspect();self.assertFalse(d['swiftCompilerFound'])
        self.assertFalse(next(x for tc in d['toolchains'] for x in tc['binaries'] if x['path']==str(p))['regularFile'])

    def test_symbolic_link_cycle_is_reported_without_crash_or_execution(self):
        p=self.prefix/'usr/bin/swiftc';p.parent.mkdir(parents=True);p.symlink_to('swiftc')
        d=self.inspect();self.assertFalse(d['swiftCompilerFound']);self.assertFalse(d['compilerExecuted'])
        row=next(x for tc in d['toolchains'] for x in tc['binaries'] if x['path']==str(p))
        self.assertIn('error',row)

if __name__=='__main__':unittest.main()
