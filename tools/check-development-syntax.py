from pathlib import Path
from tree_sitter import Language,Parser
import tree_sitter_swift,json
root=Path(__file__).resolve().parents[1]
p=Parser(Language(tree_sitter_swift.language()))
files=list((root/'src/ios/DevelopmentKit').glob('Development*.swift'))
files.extend((root/'src/ios/DevelopmentKit').glob('MinisLegacy*.swift'))
extra=['src/ios/Views/ContentView/ContentView.swift','src/ios/Views/ContentView/ContentView+Navigation.swift','src/ios/Views/ContentView/ContentView+SessionList.swift','src/ios/Views/ContentView/ContentView+SidebarGrouping.swift','src/ios/Views/Chat/AIChatView/AIChatView.swift','src/ios/Views/Chat/AIChatView/AIChatView+TrailingMenu.swift','src/ios/Views/Chat/AIChatView/Toolbar/ChatToolbarHost.swift','src/ios/Agent/Chat/ChatLifecycleSupport.swift','src/ios/Agent/Chat/AIChatViewModel+Persistence.swift','src/ios/Agent/Chat/AIChatViewModel+SystemPrompt.swift','src/ios/Agent/Chat/ChatStore+SessionDeletion.swift','src/ios/Agent/Jobs/HelperRunner.swift','src/ios/Agent/Jobs/ScheduledJobRunner.swift','DevKit/Apelin/Packages/ApelinKit/Sources/ApelinBuild/Pipeline/ExternalBuildApproval.swift','DevKit/Apelin/Packages/ApelinKit/Sources/ApelinBuild/Worker/BuildWorker.swift','DevKit/Apelin/Packages/ApelinKit/Tests/ApelinBuildTests/ExternalBuildTests.swift']
extra.extend(["src/ios/Agent/Chat/AIChatViewModel.swift", "src/ios/Agent/Chat/AIChatViewModel+AgentLoop.swift", "src/ios/Agent/Chat/AIChatViewModel+ToolCountCompaction.swift", "src/ios/Agent/Chat/AIChatViewModel+ToolContinuation.swift", "src/ios/Agent/Chat/ToolCountAutomationMode.swift", "src/ios/Views/Chat/AIChatView/AIChatView+Banners.swift", "src/ios/Views/Chat/AIChatView/AIChatView+NavigationTitle.swift"])
extra.extend(['src/ios/Agent/Chat/AIChatViewModel+ToolDefinitions.swift', 'src/ios/Agent/Chat/AIChatViewModel+ConcurrentTools.swift'])
extra.extend([
 'src/ios/DevelopmentKit/MinisDevBridge.swift', 'src/ios/DevelopmentKit/MinisApelinSkills.swift',
 'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProtocol/Operations/SourceArchive.swift',
 'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProtocol/AppOperation.swift',
 'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinEnvironment/SourceArchiveImport.swift',
 'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinEnvironment/SourceZIPDirectory.swift',
 'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinEnvironment/SourceArchiveFormat.swift',
 'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinEnvironment/SourceTARDirectory.swift',
 'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinEnvironment/ArchiveExtractor.swift',
 'DevKit/Apelin/Packages/ApelinKit/Sources/ApelinEnvironment/EnvironmentWorker.swift',
 'DevKit/Apelin/Packages/ApelinKit/Tests/ApelinEnvironmentTests/SourceArchiveTests.swift',
 'DevKit/Apelin/Packages/ApelinKit/Tests/ApelinConsoleTests/ServiceTableTests.swift',
 'DevKit/Apelin/Apelind/Dispatch/TransferHandler.swift', 'DevKit/Apelin/Apelind/Session/TaskResume.swift',
])
files.extend(root/x for x in dict.fromkeys(extra))
errors=[]
for f in files:
 tree=p.parse(f.read_bytes())
 stack=[tree.root_node]
 while stack:
  n=stack.pop()
  if n.type=='ERROR' or n.is_missing: errors.append({'file':str(f.relative_to(root)),'line':n.start_point.row+1,'type':n.type,'text':n.text.decode(errors='replace')[:140]})
  stack.extend(n.children)
# Two exact tree-sitter limitations independently reproduced in the restored baseline TAR.
# Keep them visible; a changed file/type/text triple is a new failure.
known={('src/ios/Views/ContentView/ContentView+SessionList.swift','ERROR','#endif'),('src/ios/Agent/Jobs/ScheduledJobRunner.swift','ERROR','')}
known_rows=[row for row in errors if (row['file'],row['type'],row['text']) in known]
new_rows=[row for row in errors if row not in known_rows]
result={'scope':'Swift syntax trees only; no Apple SDK or Swift type checking','files':len(files),'errors':errors,'newErrors':new_rows,'knownBaselineParserLimitations':known_rows,'baselineArchiveSHA256':'02c329933e3491c0a7e6346fbffecfce7bf4961347d418bb1014814ae1465c94'}
(root/'docs/verification/integration-20261208/swift-syntax.json').write_text(json.dumps(result,indent=2)+'\n')
print(json.dumps(result,indent=2))
raise SystemExit(bool(new_rows))
