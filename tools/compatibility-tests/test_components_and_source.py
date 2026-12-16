"""Portable routing/conditional-source tests, NOT Apple SDK semantic compilation."""
import importlib.util,json,re,subprocess,tempfile,unittest
from pathlib import Path
from unittest.mock import patch
ROOT=Path(__file__).resolve().parents[2]
s=importlib.util.spec_from_file_location('components',ROOT/'tools/inspect-apelin-components.py');m=importlib.util.module_from_spec(s);s.loader.exec_module(m)

def swift510_branch(source):
    # Select compiler conditions in reviewed changed files. Other compile
    # conditions are treated as active; this does not evaluate Swift semantics.
    result=[];stack=[];active=True
    for line in source.splitlines():
        text=line.strip()
        if text.startswith('#if '):
            condition=text[4:]
            found=re.fullmatch(r'compiler\(>=(\d+)\.(\d+)\)',condition)
            truth=(5,10)>=(int(found[1]),int(found[2])) if found else condition!='DEBUG'
            stack.append((active,truth));active=active and truth
        elif text=='#else':
            parent,truth=stack[-1];active=parent and not truth
        elif text.startswith('#elseif '):raise AssertionError('Unsupported test selector, extend fixture')
        elif text=='#endif':active=stack.pop()[0]
        elif active:result.append(line)
    if stack:raise AssertionError('Unbalanced conditional compilation')
    return '\n'.join(result)

class ComponentsTests(unittest.TestCase):
 def test_c_only_registry_is_not_a_swift_install(self):
  with tempfile.TemporaryDirectory() as t:
   base=Path(t);reg=base/'registry.json';tc=base/'tc';(tc/'usr/bin').mkdir(parents=True);(tc/'usr/bin/clang').write_text('fixture')
   reg.write_text(json.dumps({'toolchains':[{'id':'fixture','version':'15.3','path':str(tc),'components':[{'kind':'c','selfCheckPassed':True}],'apiKey':'NEVER_OUTPUT_THIS'}]}))
   with patch.object(m.shutil,'which',return_value=None),patch.dict(m.os.environ,{},clear=True):d=m.inspect(None,[reg])
   self.assertFalse(d['swiftCompilerFound']);self.assertFalse(d['compilerExecuted']);self.assertIn('no Swift component',' '.join(d['interpretation']));self.assertNotIn('NEVER_OUTPUT_THIS',json.dumps(d))
 def test_existing_non_path_compiler_is_reported_without_execution(self):
  with tempfile.TemporaryDirectory() as t:
   p=Path(t);f=p/'swiftc';f.write_text('fixture, never run');f.chmod(0o755)
   with patch.object(m.shutil,'which',return_value=None),patch.dict(m.os.environ,{},clear=True):d=m.inspect(p,[])
   self.assertTrue(d['swiftCompilerFound']);self.assertIn('not on PATH',' '.join(d['interpretation']));self.assertFalse(d['installedOrModified'])
 def test_broken_link_is_distinct_from_host_abi_failure(self):
  with tempfile.TemporaryDirectory() as t:
   p=Path(t);(p/'swiftc').symlink_to('swift-frontend')
   with patch.object(m.shutil,'which',return_value=None),patch.dict(m.os.environ,{},clear=True):d=m.inspect(p,[])
   self.assertFalse(d['swiftCompilerFound']);self.assertIn('symlink',' '.join(d['interpretation']))

class SourceFallbackTests(unittest.TestCase):
 def test_reviewed_swift510_branch_has_no_undeclared_modern_symbols(self):
  files=['Agent/Background/BackgroundKeepAliveManager.swift','Views/Chat/MinisMediaViews.swift','Views/Chat/Markdown/TextKit/SelectableMarkdownTextView.swift','Views/ContentView/Sidebar/SidebarSurfaces.swift','Views/ContentView/ContentView+FAB.swift','Views/Chat/AIChatView/Composer/ComposerSurface.swift','Views/Chat/ChatShareSelectionView.swift','Views/Chat/ChatMessageViews.swift','Views/Chat/ToolLiveSheet.swift','Views/Chat/AIChatView/AIChatView+InputPopups.swift','Views/ContentView/Support/MacOS27GlassWorkaround.swift','Views/Chat/AIChatView/Toolbar/NavBarModifiers.swift','Views/ContentView/Sidebar/SidebarDebugProbes.swift']
  forbidden=r'\.glassEffect\(|\.glassEffectID\(|toolbarBackgroundVisibility\(|scrollEdgeEffectHidden\(|onScrollPhaseChange\s*\{|writingToolsBehavior\s*=|\.presentationSizing\(|@retroactive|\bas\? BGContinuedProcessingTask|\bBGContinuedProcessingTaskRequest\('
  for rel in files:
   with self.subTest(path=rel):
    active=swift510_branch((ROOT/'src/ios'/rel).read_text());active='\n'.join(x for x in active.splitlines() if not x.lstrip().startswith('//'))
    self.assertIsNone(re.search(forbidden,active),rel)
 def test_geometry_callbacks_are_preserved_via_named_adapter(self):
  root=ROOT/'src/ios/Views/Chat';files=[root/'ChatMessageViews.swift',root/'AIChatView/AIChatView+InputBar.swift',root/'AIChatView/Toolbar/NavBarModifiers.swift',root/'AIChatView/AIChatView+MessagesArea.swift',root/'AIChatView/AIChatView.swift']
  active='\n'.join(swift510_branch(p.read_text()) for p in files)
  # Navbar has duplicated compiler branches; selected path still has one call.
  self.assertEqual(len(re.findall(r'^\s*\.minisOnGeometryChange\(',active,re.M)),6)
  adapter=(root/'AIChatView/MinisGeometryCompatibility.swift').read_text();old=swift510_branch(adapter)
  self.assertIn('GeometryReader',old);self.assertIn('.onPreferenceChange',old);self.assertIn('await Task.yield()',old);self.assertIn('deliveryToken == token',old);self.assertIn('.onDisappear',old)
 def test_sdk172_healthkit_preprocessor_removes_only_new_sdk_declarations(self):
  source=(ROOT/'src/ios/NativeOffloads/HealthKitOffload.m').read_text()
  source=re.sub(r'^\s*#\s*(?:import|include).*$', '',source,flags=re.M)
  p=subprocess.run(['clang','-E','-P','-x','objective-c','-D__IPHONE_OS_VERSION_MAX_ALLOWED=170200','-'],input=source,text=True,capture_output=True)
  self.assertEqual(p.returncode,0,p.stderr)
  code=p.stdout
  for token in ('HKScoredAssessmentType *','NSArray<HKStateOfMind *>','HKQuantityTypeIdentifierWorkoutEffortScore','HKElectrocardiogramSymptomsStatusPresent','HKCategoryTypeIdentifierHypertensionEvent'):
   self.assertNotIn(token,code)
  self.assertIn('cmd_assessment',code);self.assertIn('require an iOS 18+ SDK and runtime',code);self.assertIn('HKQuantityTypeIdentifierCyclingPower',code)
if __name__=='__main__':unittest.main()
