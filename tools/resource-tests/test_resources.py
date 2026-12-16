"""Real catalog conversion and strict failure contracts; no Apple runtime claim."""
from pathlib import Path
import importlib.util,json,plistlib,unittest
R=Path(__file__).resolve().parents[2]
s=importlib.util.spec_from_file_location('resources',R/'tools/minis-resources.py');m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
class Resources(unittest.TestCase):
 def test_real_catalog_complete_and_deterministic(self):
  raw=(R/'src/ios/Localizable.xcstrings').read_bytes();out,c=m.compile_catalog(raw)
  self.assertEqual(c['entries'],3137);self.assertEqual(len(c['locales']),18);self.assertEqual(len(out),36)
  self.assertTrue(all(x['entries']==3137 for x in c['locales'].values()))
  self.assertEqual(len({x['keySetSha256'] for x in c['locales'].values()}),1)
  self.assertEqual(out,m.compile_catalog(raw)[0])
 def test_unicode_quotes_newlines_and_source_fallback(self):
  value='中文 "line"\nslash\\ emoji🦆'
  raw=json.dumps({'version':'1.0','sourceLanguage':'en','strings':{'key':{'localizations':{'en':{'stringUnit':{'state':'translated','value':value}},'zh-Hans':{'stringUnit':{'state':'translated','value':'中文'}}}},'other':{}}}).encode()
  out,c=m.compile_catalog(raw)
  self.assertEqual(m.OpenStep(out['en.lproj/Localizable.strings']).parse(),{'key':value,'other':'other'})
  self.assertEqual(c['locales']['zh-Hans']['entries'],2)
 def test_unsupported_structures_are_blocked(self):
  for node in ({'variations':{'device':{'mac':{'stringUnit':{'value':'x'}}}}},{'unknown':'value'}):
   raw=json.dumps({'version':'1.0','sourceLanguage':'en','strings':{'k':{'localizations':{'en':node}}}}).encode()
   with self.subTest(node=node),self.assertRaises(ValueError):m.compile_catalog(raw)
 def test_unsafe_locales_and_tables_are_blocked(self):
  raw=json.dumps({'version':'1.0','sourceLanguage':'../escape','strings':{}}).encode()
  with self.assertRaises(ValueError):m.compile_catalog(raw)
  for stem in ('../escape','/tmp/x','.'):
   with self.subTest(stem=stem),self.assertRaises(ValueError):m.compile_catalog(b'{}',stem)
 def test_actual_plural_outputs_are_real_plist_rules(self):
  out,c=m.compile_catalog((R/'src/ios/Localizable.xcstrings').read_bytes())
  for path,data in out.items():
   if path.endswith('.stringsdict'):
    rules=plistlib.loads(data);self.assertEqual(len(rules),1)
    for row in rules.values():self.assertIn('NSStringLocalizedFormatKey',row)
 def test_unknown_version_and_duplicate_keys_are_rejected(self):
  for raw in (b'{"version":"2.0","sourceLanguage":"en","strings":{}}',b'{"version":"1.0","version":"1.0","sourceLanguage":"en","strings":{}}'):
   with self.subTest(raw=raw),self.assertRaises(ValueError):m.compile_catalog(raw)
if __name__=='__main__':unittest.main()
