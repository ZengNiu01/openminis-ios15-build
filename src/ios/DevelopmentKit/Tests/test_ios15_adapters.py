"""iOS15 adapter source and state-contract checks; NOT Apple SDK type checking."""
from pathlib import Path
import unittest,json
R=Path(__file__).resolve().parents[4]
D=R/'src/ios/DevelopmentKit'
class Adapters(unittest.TestCase):
 def test_labels_native_guard_and_legacy_content(self):
  for name in ['MinisLegacyControls.swift','MinisLegacyLabeledView.swift']:
   s=(D/name).read_text();self.assertIn('if #available(iOS 16.0, *)',s);self.assertIn('HStack(alignment: .firstTextBaseline)',s);self.assertIn('.accessibilityElement(children: .combine)',s)
 def test_share_uses_real_activity_controller(self):
  s=(D/'MinisLegacyControls.swift').read_text();self.assertIn('UIActivityViewController(activityItems: [item]',s);self.assertIn('.sheet(isPresented:',s)
 def test_original_photo_bytes_and_video_copy(self):
  s=(D/'MinisLegacyPhotoPicker.swift').read_text()
  for term in ['PHPickerConfiguration(photoLibrary: .shared())','config.preferredAssetRepresentationMode = .current','loadDataRepresentation','loadFileRepresentation','copyItem(at: url, to: copy)','config.selectionLimit = limit','config.selection = .ordered']:self.assertIn(term,s)
  self.assertNotIn('jpegData(',s)
 def test_photo_cancel_preserves_selection(self):
  s=(D/'MinisLegacyPhotoPicker.swift').read_text();self.assertIn('if !items.isEmpty { selection.wrappedValue = items }',s)
 def test_navigation_no_ios16_type_stored_in_legacy_path(self):
  s=(D/'MinisLegacyNavigation.swift').read_text();path=s.split('private final class')[0];self.assertNotIn(': SwiftUI.NavigationPath',path)
  self.assertIn('values: [AnyHashable]',path)
  self.assertIn('@available(iOS 16.0, *)\nprivate struct MinisModernNavigationHost',s)
  self.assertIn('SwiftUI.NavigationStack(path: nativePath)',s)
  self.assertIn('content.navigationDestination(for: type, destination: destination)',s)
  self.assertNotIn('.navigationDestination(for: AnyHashable.self)',s)
 def test_ios15_navigation_pop_updates_path(self):
  s=(D/'MinisLegacyNavigation.swift').read_text();self.assertIn('router.path.wrappedValue.removeLast(router.path.wrappedValue.count - depth)',s)
  self.assertIn('AnyView(destination(typed))',s)
 def test_native_sheet_backport(self):
  s=(D/'MinisLegacyPresentation.swift').read_text();self.assertIn('sheet.detents =',s);self.assertIn('.medium()',s);self.assertIn('prefersGrabberVisible',s)
 def test_native_minimum_propagated(self):
  s=(R/'deps/build_rclone_ios.sh').read_text();self.assertIn('CLOUD_MINIMUM_IOS',s);self.assertNotIn('version-min=16.0',s)
 def test_native_producers_not_patched_products(self):
  self.assertIn("MINIMUM_IOS)",(R/'scripts/cloud-package.py').read_text())
  self.assertIn('Bundle declares a newer minimum OS',(R/'scripts/cloud-package.py').read_text())
 def test_message_cells_have_real_legacy_host(self):
  s=(D/'MinisLegacyHostingConfiguration.swift').read_text()
  for term in ['UIContentConfiguration','UIHostingController<Content>','parent.addChild(host)','host.didMove(toParent: parent)','host.removeFromParent()','systemLayoutSizeFitting']:self.assertIn(term,s)
  caller=(R/'src/ios/Agent/MessageList/CollectionViewMessageListV3/Coordinator/MessageListV3Coordinator+CellConfiguration.swift').read_text()
  self.assertEqual(caller.count('let config = MinisHostingConfiguration {'),5)
 def test_weather_is_real_network_backend_not_fake(self):
  s=(D/'MinisLegacyWeather.swift').read_text()
  self.assertIn('URLSession.shared.dataTask',s);self.assertIn('https://api.open-meteo.com/v1/forecast',s)
  self.assertIn('"source": "Open-Meteo"',s);self.assertIn('"available": false',s)
  self.assertIn('MinisLegacyWeather.fetch',(R/'src/ios/NativeOffloads/WeatherOffloadBridge.swift').read_text())
 def test_legacy_widget_has_actual_deeplink(self):
  s=(R/'src/ios/AgentWidget/AgentWidgetBundle.swift').read_text();self.assertIn('MinisLegacyLaunchWidget()',s);self.assertIn('zengniu-minis://new_chat',s)
  self.assertIn('case "new_chat":',(R/'src/ios/Shared/DeepLinkRouter.swift').read_text())
 def test_toolchain_floor_is_prepared_not_silently_packaged(self):
  s=(R/'scripts/cloud-prepare.py').read_text();self.assertIn('ApelinToolchain/Configuration/Platforms.xcconfig',s)
  self.assertIn('IPHONEOS_DEPLOYMENT_TARGET = 15.0',s)
 def test_multiline_has_real_ios15_editor(self):
  s=(D/'MinisLegacyTextField.swift').read_text();self.assertIn('TextEditor(text: $text)',s);self.assertIn('if #available(iOS 16.0, *)',s)
  self.assertIn('scroll.keyboardDismissMode',s);self.assertIn('minisMultilineLimit',s)
  voice=(R/'src/ios/Views/Chat/Voice/InlineVoiceInputView.swift').read_text();self.assertIn('MinisMultilineTextField("", text: Binding(',voice)
 def test_autocorrect_and_scroll_are_guarded(self):
  s=(D/'MinisLegacyViewModifiers.swift').read_text();self.assertIn('disableAutocorrection(disabled)',s);self.assertIn('scroll.showsVerticalScrollIndicator = visible',s)
 def test_delay_uses_cancellable_ios15_sleep(self):
  s=(R/'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinCore/CompatibilityDelay.swift').read_text()
  self.assertIn('try Task.checkCancellation()',s);self.assertIn('Task<Never, Never>.sleep(nanoseconds:',s)
  self.assertIn('nanos >= Double(UInt64.max)',s);self.assertIn('max(0, nanos.rounded(.up))',s)
 def test_worker_deadline_keeps_cancellation_race(self):
  s=(R/'DevKit/Apelin/Packages/ApelinAgent/Sources/ApelinAgent/Session/Deadline.swift').read_text()
  self.assertIn('_ limit: CompatibilityDelay',s);self.assertIn('limit.sleep()',s);self.assertIn('withTaskCancellationHandler',s);self.assertNotIn('Task.sleep(for:',s)
 def test_legacy_adapters_in_synchronized_app_group(self):
  p=(R/'src/ios/Minis.xcodeproj/project.pbxproj').read_text();self.assertIn('path = DevelopmentKit;',p)
  for name in ['MinisLegacyControls.swift','MinisLegacyNavigation.swift','MinisLegacyPhotoPicker.swift','MinisLegacyPresentation.swift','MinisLegacySplitView.swift','MinisLegacyToolbar.swift']:self.assertTrue((D/name).is_file())
if __name__=='__main__':unittest.main(verbosity=2)
