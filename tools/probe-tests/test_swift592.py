"""Shell control-flow fixtures only; these do NOT run a Swift compiler/Apple SDK."""
import json,os,shutil,subprocess,sys,tempfile,unittest
from pathlib import Path
SCRIPT=Path(__file__).resolve().parents[1]/'probe-swift592.sh'

class Swift592ProbeTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix='sp592-')
        self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name)
        self.bin=self.root/'bin';self.bin.mkdir()
        self.sdk=self.root/'iPhone OS 17.2.sdk'
        (self.sdk/'System/Library/Frameworks/SwiftUI.framework').mkdir(parents=True)
        self.tmp=self.root/'scratch';self.tmp.mkdir()
        self.log=self.root/'calls.jsonl'
        # Isolated PATH, not a reflection of the host's installed Swift tools.
        for name in ('cat','rm','mktemp'):
            (self.bin/name).symlink_to(shutil.which(name))
        self.make_shell(self.bin/'uname','printf Darwin')
        self.make_shell(self.bin/'sysctl','printf "iPhone14,3\\n"')
        self.compiler=self.root/'tool chain'/'swiftc-5.9.2'
        self.make_compiler(self.compiler)
        self.env={'PATH':str(self.bin),'HOME':str(self.root),'SDKROOT':str(self.sdk),'TMPDIR':str(self.tmp),
                  'PROBE_TEST_LOG':str(self.log),'PROBE_TEST_CONFIG':'{}',
                  'SECRET_TEST_CANARY':'probe-must-not-dump-environment'}
    def make_shell(self,path,body):
        path.parent.mkdir(parents=True,exist_ok=True);path.write_text('#!/bin/sh\n'+body+'\n');path.chmod(0o755)
    def make_compiler(self,path):
        code='''import json,os,signal,sys
from pathlib import Path
config=json.loads(os.environ['PROBE_TEST_CONFIG'])
with open(os.environ['PROBE_TEST_LOG'],'a') as f: f.write(json.dumps(sys.argv[1:])+'\\n')
if sys.argv[1:]==['--version']:
 print(config.get('version','Apple Swift version 5.9.2 (fixture only)'))
 sys.exit(config.get('version_exit',0))
args=sys.argv[1:]
cache=Path(args[args.index('-module-cache-path')+1]);cache.mkdir()
(cache/'fixture').write_text('not an Apple module')
if config.get('signal_parent'): os.kill(os.getppid(),signal.SIGTERM)
sys.exit(config.get('typecheck_exit',0))
'''
        path.parent.mkdir(parents=True,exist_ok=True);path.write_text('#!'+sys.executable+'\n'+code);path.chmod(0o755)
    def run_probe(self,args=None,config=None,env=None):
        environment=self.env.copy();environment.update(env or {})
        environment['PROBE_TEST_CONFIG']=json.dumps(config or {})
        args=['--swiftc',str(self.compiler)] if args is None else args
        result=subprocess.run(['/bin/sh',str(SCRIPT),*args],env=environment,capture_output=True,text=True,timeout=15)
        self.assertNotIn(self.env['SECRET_TEST_CANARY'],result.stdout+result.stderr)
        return result
    def calls(self):return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []
    def assert_clean(self):self.assertEqual(list(self.tmp.iterdir()),[])
    def test_exact_version_and_sdk_typecheck_argv(self):
        r=self.run_probe();self.assertEqual(r.returncode,0,r.stdout+r.stderr)
        calls=self.calls();self.assertEqual(calls[0],['--version']);self.assertEqual(len(calls),2)
        args=calls[1];self.assertEqual(args[:6],['-swift-version','5','-target','arm64-apple-ios16.0','-sdk',str(self.sdk)])
        self.assertIn('-typecheck',args);self.assertNotIn('-o',args)
        self.assertIn('swiftui_typecheck_exit=0',r.stdout);self.assertIn('full_minis_build_verified=false',r.stdout)
        self.assert_clean()
    def test_non_darwin_never_executes_compiler(self):
        self.make_shell(self.bin/'uname','printf Linux')
        r=self.run_probe();self.assertEqual(r.returncode,2);self.assertIn('wrong_host',r.stdout);self.assertEqual(self.calls(),[])
    def test_darwin_non_ios_machine_is_not_device_evidence(self):
        self.make_shell(self.bin/'sysctl','printf "arm64\\n"')
        r=self.run_probe();self.assertEqual(r.returncode,2);self.assertIn('ios_device_unverified',r.stdout)
        self.assertEqual(self.calls(),[])
    def test_source_write_failure_never_runs_typecheck(self):
        (self.bin/'cat').unlink();self.make_shell(self.bin/'cat','exit 1')
        r=self.run_probe();self.assertEqual(r.returncode,2);self.assertIn('probe_source_write_failed',r.stdout)
        self.assertEqual(self.calls(),[['--version']]);self.assert_clean()
    def test_help_never_executes_compiler(self):
        r=self.run_probe(['--help']);self.assertEqual(r.returncode,0);self.assertEqual(self.calls(),[])
    def test_invalid_arguments_fail_closed(self):
        for args in (['--swiftc'],['--sdk',''],['--bogus']):
            with self.subTest(args=args):self.assertEqual(self.run_probe(args).returncode,2)
        self.assertEqual(self.calls(),[])
    def test_relative_compiler_is_not_executed(self):
        r=self.run_probe(['--swiftc','relative/swiftc']);self.assertEqual(r.returncode,2);self.assertEqual(self.calls(),[])
    def test_broken_or_nonexecutable_compiler(self):
        broken=self.root/'broken';broken.symlink_to(self.root/'absent')
        r=self.run_probe(['--swiftc',str(broken)]);self.assertEqual(r.returncode,2)
        self.compiler.chmod(0o644);r=self.run_probe();self.assertEqual(r.returncode,2);self.assertEqual(self.calls(),[])
    def test_wrong_versions_do_not_reach_sdk_check(self):
        for version in ('5.7.2','5.9.20','6.1','5.9.2.1'):
            with self.subTest(version=version):
                self.log.unlink(missing_ok=True)
                r=self.run_probe(config={'version':'Swift version '+version+' (fixture)'})
                self.assertEqual(r.returncode,2);self.assertIn('compiler_version_mismatch',r.stdout)
                self.assertEqual(self.calls(),[['--version']]);self.assert_clean()
    def test_compiler_launch_failure(self):
        r=self.run_probe(config={'version_exit':127});self.assertEqual(r.returncode,2)
        self.assertIn('compiler_start_failed',r.stdout);self.assertEqual(self.calls(),[['--version']]);self.assert_clean()
    def test_missing_sdk_stops_before_typecheck(self):
        r=self.run_probe(env={'SDKROOT':''});self.assertEqual(r.returncode,2);self.assertIn('sdk_missing',r.stdout)
        self.assertEqual(self.calls(),[['--version']]);self.assert_clean()
    def test_sdk_without_swiftui_stops_before_typecheck(self):
        r=self.run_probe(['--swiftc',str(self.compiler),'--sdk',str(self.root)])
        self.assertEqual(r.returncode,2);self.assertIn('sdk_swiftui_missing',r.stdout);self.assertEqual(self.calls(),[['--version']])
    def test_explicit_sdk_overrides_environment(self):
        r=self.run_probe(['--swiftc',str(self.compiler),'--sdk',str(self.sdk)],env={'SDKROOT':'/missing'})
        self.assertEqual(r.returncode,0);self.assert_clean()
    def test_versioned_native_path_does_not_require_var_jb(self):
        (self.bin/'swiftc-5.9.2').symlink_to(self.compiler)
        self.make_shell(self.bin/'swiftc','exit 99')
        r=self.run_probe([]);self.assertEqual(r.returncode,0,r.stdout+r.stderr)
        self.assertIn('compiler='+str(self.bin/'swiftc-5.9.2'),r.stdout);self.assertEqual(len(self.calls()),2);self.assert_clean()
    def test_project_bound_directory(self):
        r=self.run_probe([],env={'APELIN_TOOLCHAIN_BIN':str(self.compiler.parent)})
        self.assertEqual(r.returncode,0,r.stdout+r.stderr);self.assert_clean()
    def test_explicit_environment_compiler(self):
        r=self.run_probe([],env={'MINIS_PROBE_SWIFTC':str(self.compiler)})
        self.assertEqual(r.returncode,0,r.stdout+r.stderr);self.assert_clean()
    def test_typecheck_failure_preserves_diagnostic_code_and_cleans(self):
        r=self.run_probe(config={'typecheck_exit':17});self.assertEqual(r.returncode,2)
        self.assertIn('swiftui_typecheck_exit=17',r.stdout);self.assertIn('sdk_typecheck_failed',r.stdout);self.assert_clean()
    def test_signal_terminates_and_cleans(self):
        r=self.run_probe(config={'signal_parent':True});self.assertEqual(r.returncode,143,r.stdout+r.stderr);self.assert_clean()

if __name__=='__main__':unittest.main()
