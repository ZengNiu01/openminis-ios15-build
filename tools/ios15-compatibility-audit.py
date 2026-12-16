#!/usr/bin/env python3
"""Inventory iOS16+ source dependencies; presence is a review candidate, not proof of an unguarded call."""
from pathlib import Path
import argparse,json,re
ROOT=Path(__file__).resolve().parents[1]
RULES={
 'input-modifiers':r'\.(autocorrectionDisabled|scrollIndicators|scrollDismissesKeyboard)\s*\(',
 'modern-delay':r'Task\.sleep\(for:|:\s*Duration\b',
 'uikit-hosting':r'\b(UIHostingConfiguration|UIEditMenuInteraction|UIFindInteraction|UICalendarView)\b',
 'modern-text':r'\b(LocalizedStringResource|Transferable|ImageRenderer)\b',
 'navigation':r'\b(NavigationStack|NavigationPath|NavigationSplitView|NavigationSplitViewVisibility)\b',
 'controls':r'\b(LabeledContent|ShareLink|PhotosPicker|PhotosPickerItem|Grid|GridRow)\b',
 'modifiers':r'\.(presentationDetents|presentationDragIndicator|scrollContentBackground|toolbarBackground|toolbarColorScheme|scrollDisabled|contentTransition|navigationDestination)\s*\(',
 'system-frameworks':r'^import (ActivityKit|AppIntents|Charts|WeatherKit)\b'
}
def audit(root=ROOT):
 rows=[]
 for p in sorted((root/'src/ios').rglob('*.swift')):
  if any(x in p.parts for x in ['MinisTests','MinisTestHost','Tests']):continue
  for i,line in enumerate(p.read_text().splitlines(),1):
   if line.lstrip().startswith('//'):continue
   for kind,pattern in RULES.items():
    if re.search(pattern,line):rows.append({'path':p.relative_to(root).as_posix(),'line':i,'kind':kind,'source':line.strip()[:220]})
 return {'target':'15.0','kind':'source compatibility review candidates; no Swift type checking','candidateFiles':len({x['path'] for x in rows}),'candidates':rows,'ios15InstallVerified':False,'ios15RuntimeVerified':False,'required':['iOS15 SwiftUI navigation compatibility','iOS16+ controls and framework availability guards','app/appex/engine and transitive binary minimum OS <=15','actual Xcode15-target compilation and iOS15 device acceptance']}
def main():
 p=argparse.ArgumentParser();p.add_argument('--output',type=Path);a=p.parse_args();r=audit()
 if a.output:a.output.parent.mkdir(parents=True,exist_ok=True);a.output.write_text(json.dumps(r,indent=2,ensure_ascii=False)+'\n')
 print(json.dumps({'target':r['target'],'candidateFiles':r['candidateFiles'],'candidates':len(r['candidates']),'ios15InstallVerified':False,'ios15RuntimeVerified':False},indent=2))
if __name__=='__main__':main()
