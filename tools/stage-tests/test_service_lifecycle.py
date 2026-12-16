"""Rendered maintenance-script fixtures; NEVER execute real iOS maintenance tools.
All data paths and resolved tools are redirected into a fresh temporary directory.
"""
import json,os,subprocess,sys,tempfile,unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
LABEL='com.zengniu.minis.devkitd'

class ServiceLifecycleTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix='msvc-');self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name);self.prefix=self.root/'bootstrap';self.bin=self.prefix/'usr/bin';self.bin.mkdir(parents=True)
        self.docs=self.root/'mobile/Documents';self.docs.mkdir(parents=True)
        self.data=self.docs/'com.zengniu.minis.devkit';self.data.mkdir()
        self.sentinel=self.data/'keep-project';self.sentinel.write_text('existing user data')
        self.state=self.root/'state.json';self.log=self.root/'calls.jsonl'
        self.tool(self.bin/'launchctl',r'''import json,os,sys
from pathlib import Path
p=Path(os.environ['SERVICE_TEST_STATE']);d=json.loads(p.read_text());a=sys.argv[1:]
with open(os.environ['SERVICE_TEST_LOG'],'a') as f:f.write(json.dumps(['launchctl',*a])+'\n')
code=0
if a[0]=='bootout':
 domains=list(d['jobs']) if len(a)==3 else [a[1].removesuffix('/com.zengniu.minis.devkitd')]
 if not d.get('stuck'):
  for domain in domains:
   if d.get('delay',0) and domain in d['jobs']:d.setdefault('pending',{}).setdefault(domain,d['delay'])
   else:d['jobs'].pop(domain,None)
elif a[0]=='print':
 domain=a[1].removesuffix('/com.zengniu.minis.devkitd')
 if domain in d.get('pending',{}):
  if d['pending'][domain]<=0:d['jobs'].pop(domain,None)
  else:d['pending'][domain]-=1
 code=0 if domain in d['jobs'] else 113
elif a[0]=='bootstrap':
 if d.get('bootstrap_fail'):
  print('fixture launchctl registration error',file=sys.stderr);code=37
 elif not d.get('no_job'):
  d['jobs'][d.get('redirect',a[1])]='new';code=d.get('bootstrap_exit',0)
p.write_text(json.dumps(d));sys.exit(code)
''')
        self.tool(self.bin/'uicache',r'''import json,os,sys
with open(os.environ['SERVICE_TEST_LOG'],'a') as f:f.write(json.dumps(['uicache',*sys.argv[1:]])+'\n')
''')
        (self.bin/'sleep').write_text('#!/bin/sh\nexit 0\n');(self.bin/'sleep').chmod(0o755)
        self.env={'PATH':str(self.bin),'SERVICE_TEST_STATE':str(self.state),'SERVICE_TEST_LOG':str(self.log)}
    def tool(self,path,body):path.write_text('#!'+sys.executable+'\n'+body);path.chmod(0o755)
    def run_script(self,name,args=(),jobs=None,**options):
        original=(ROOT/'Packaging/MinisDevKit'/name).read_text()
        self.assertIn("prefix='@PREFIX@'",original)
        rendered=original.replace('@PREFIX@',str(self.prefix)).replace('/var/mobile/Documents',str(self.docs))
        self.assertNotIn('/var/mobile',rendered)
        script=self.root/name;script.write_text(rendered)
        self.state.write_text(json.dumps({'jobs':{x:'old' for x in (jobs or [])},**options}))
        result=subprocess.run(['/bin/sh',str(script),*args],env=self.env,capture_output=True,text=True,timeout=120)
        self.assertEqual(self.sentinel.read_text(),'existing user data')
        return result
    def calls(self):return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []
    def assert_all_bootout_forms(self):
        rows=self.calls();plist=str(self.prefix/'Library/LaunchDaemons'/f'{LABEL}.plist')
        self.assertIn(['launchctl','bootout','system',plist],rows)
        for domain in ('system','user/501','gui/501'):
            self.assertIn(['launchctl','bootout',domain+'/'+LABEL],rows)
    def test_postinst_clears_all_old_domains_before_new_registration(self):
        r=self.run_script('postinst',jobs=['system','user/501','gui/501'])
        self.assertEqual(r.returncode,0,r.stderr);self.assert_all_bootout_forms()
        self.assertEqual(json.loads(self.state.read_text())['jobs'],{'system':'new'})
        calls=self.calls();first=next(i for i,c in enumerate(calls) if c[:2]==['launchctl','bootstrap'])
        self.assertGreater(first,max(i for i,c in enumerate(calls) if c[:2]==['launchctl','bootout']))
    def test_stuck_old_job_never_counts_as_install_success(self):
        r=self.run_script('postinst',jobs=['gui/501'],stuck=True)
        self.assertEqual(r.returncode,1);self.assertIn('did not finish unloading',r.stderr)
        self.assertFalse(any(c[:2]==['launchctl','bootstrap'] for c in self.calls()))
        self.assert_all_bootout_forms()
    def test_delayed_old_job_disappears_before_bootstrap(self):
        r=self.run_script('postinst',jobs=['user/501'],delay=2)
        self.assertEqual(r.returncode,0,r.stderr)
        self.assertEqual(json.loads(self.state.read_text())['jobs'],{'system':'new'})
    def test_roothide_redirected_gui_registration(self):
        r=self.run_script('postinst',redirect='gui/501',bootstrap_exit=5)
        self.assertEqual(r.returncode,0,r.stderr)
        self.assertEqual(json.loads(self.state.read_text())['jobs'],{'gui/501':'new'})
    def test_success_reply_without_job_does_not_pass(self):
        r=self.run_script('postinst',no_job=True)
        self.assertEqual(r.returncode,1);self.assertIn('Service registration failed',r.stderr)
        self.assertEqual(sum(c[:2]==['launchctl','bootstrap'] for c in self.calls()),30)
    def test_bootstrap_failure_keeps_actual_diagnostic(self):
        r=self.run_script('postinst',bootstrap_fail=True)
        self.assertEqual(r.returncode,1);self.assertIn('fixture launchctl registration error',r.stderr)
    def test_prerm_clears_all_domains_without_deleting_data(self):
        r=self.run_script('prerm',args=['remove'],jobs=['system','user/501','gui/501'])
        self.assertEqual(r.returncode,0,r.stderr);self.assert_all_bootout_forms()
        self.assertEqual(json.loads(self.state.read_text())['jobs'],{})
    def test_postrm_remove_and_purge_clear_jobs_and_preserve_data(self):
        for action in ('remove','purge'):
            with self.subTest(action=action):
                self.log.unlink(missing_ok=True)
                r=self.run_script('postrm',args=[action],jobs=['system','gui/501'])
                self.assertEqual(r.returncode,0,r.stderr);self.assert_all_bootout_forms()
                self.assertEqual(json.loads(self.state.read_text())['jobs'],{})
                self.assertIn(['uicache','-a'],self.calls())
    def test_postrm_upgrade_does_not_stop_replacement_job(self):
        r=self.run_script('postrm',args=['upgrade'],jobs=['system'])
        self.assertEqual(r.returncode,0,r.stderr);self.assertEqual(self.calls(),[])
        self.assertEqual(json.loads(self.state.read_text())['jobs'],{'system':'old'})

if __name__=='__main__':unittest.main()
