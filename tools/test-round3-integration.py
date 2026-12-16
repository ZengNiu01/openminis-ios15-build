"""Reviewed round3 source/CI contracts; no macOS or device execution."""
from pathlib import Path
import hashlib,json,subprocess,unittest
R=Path(__file__).resolve().parents[1]
E=R/'docs/verification/root-integration-20261209/round3'
class Round3(unittest.TestCase):
 def test_input_checksums_and_six_merged_files(self):
  d=json.loads((E/'merge-report.json').read_text());self.assertTrue(d['allInputSHA256SUMSPassed']);self.assertEqual(d['sourceFilesMerged'],6)
  for row in d['files']:
   with self.subTest(path=row['path']):self.assertEqual(hashlib.sha256((R/row['path']).read_bytes()).hexdigest(),row['mergedSHA256'])
 def test_ffmpeg_host_and_device_compilers_are_separate(self):
  s=(R/'deps/build_ffmpeg.sh').read_text()
  for text in ['--host-cc="$(xcrun --sdk macosx -f clang)"','--host-ld=','--host-cflags=','--host-ldflags=','--sysroot="$IOS_SDK"','--cc="$CC"','xcrun vtool -show-build ffbuild/bin2c','codesign --verify --verbose=2 ffbuild/bin2c','test -s ffbuild/cloud-host-probe.c']:self.assertIn(text,s)
  self.assertLess(s.index('make V=1 ffbuild/bin2c'),s.index('make -j$(sysctl -n hw.ncpu)'))
  self.assertEqual(subprocess.run(['bash','-n',str(R/'deps/build_ffmpeg.sh')],capture_output=True).returncode,0)
 def test_widget_legacy_and_live_branch_preserved(self):
  s=(R/'src/ios/AgentWidget/AgentWidgetBundle.swift').read_text()
  self.assertIn('availableWidgets()',s);self.assertIn('if #available(iOSApplicationExtension 16.1, *)',s)
  for text in ['return WidgetBundleBuilder.buildBlock(AgentLiveActivityWidget())','return WidgetBundleBuilder.buildBlock(MinisLegacyLaunchWidget())']:self.assertIn(text,s)
 def test_initial_load_preserves_routing(self):
  s=(R/'src/ios/Views/ContentView/ContentView.swift').read_text()
  for text in ['.task { await performInitialLoad() }','@MainActor\n    private func performInitialLoad() async','let loadedSessions: [ChatSession]','String(notificationTarget.prefix(8))','shareTargetPrefix','quickActionPending','notificationTarget','CrashReporter.shared.shouldBypassSessionRestore','shareAlreadyHandled','didInitialLoad = true','await refreshRemoteDeviceSessions()']:self.assertIn(text,s)
 def test_generics_use_system_toolbar_in_guard(self):
  s=(R/'src/ios/Views/ContentView/Support/MacOS27GlassWorkaround.swift').read_text()
  self.assertIn('.toolbarBackground(background, for: .navigationBar)',s)
  self.assertIn('if #available(iOS 26.0, *), MacOS27GlassWorkaround.isActive',s)
 def test_json_qualification_and_overlay_hash(self):
  paths=['DevKit/Apelin/Packages/ApelinAgent/Sources/ApelinAgent/Tools/ToolRunner.swift','deps/agent-port59/agent-kwwk/overlay/ApelinAgent/Sources/ApelinAgent/Tools/ToolRunner.swift']
  for path in paths:self.assertEqual((R/path).read_text().count('KWWKAI.JSONValue'),8)
  d=json.loads((R/'deps/agent-port59/agent-kwwk/port.json').read_text());row=next(x for x in d['changes'] if x['package']=='ApelinAgent' and x['path']=='Sources/ApelinAgent/Tools/ToolRunner.swift')
  self.assertEqual(hashlib.sha256((R/paths[1]).read_bytes()).hexdigest(),row['overlaySHA256'])
  self.assertFalse(d['reviewedSourceAdjustments20261209']['historicalInventoriesRebased'])
 def test_current_ci_environment_and_intel_choice(self):
  s=(R/'.github/workflows/cloud-build.yml').read_text()
  for text in ['options: [macos-26, macos-26-intel]','default: macos-26',"runs-on: ${{ inputs.runner || 'macos-26' }}","python-version: '3.12'","go-version: '1.25.5'",'GOEXPERIMENT: nojsonv2','xcodebuild -downloadComponent MetalToolchain','scripts/cloud-diagnostics.sh','contents: read']:self.assertIn(text,s)
  self.assertNotIn('cloud-round3-parts',s);self.assertNotIn('contents: write',s)
 def test_history_not_build_claim(self):
  d=json.loads((E/'merge-report.json').read_text());self.assertIn('no new macOS/device execution',d['kind'])
  self.assertTrue((E/'input/logs/run3-cloud-logs.zip').is_file())
if __name__=='__main__':unittest.main(verbosity=2)
