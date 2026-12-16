from pathlib import Path
import re,json
from tree_sitter import Language,Parser
import tree_sitter_swift
source=Path(__file__).resolve().parents[1]
root=source/'src/ios/DevelopmentKit'
files=sorted([*root.glob('DevelopmentGit*.swift'),*root.glob('DevelopmentDistribution*.swift')])
testfiles=sorted((root/'Tests').glob('DevelopmentGit*.swift'))
parser=Parser(Language(tree_sitter_swift.language()))
errors=[]
for f in files+testfiles:
    tree=parser.parse(f.read_bytes())
    def walk(node):
        if node.type=='ERROR' or node.is_missing: errors.append((f.name,node.type,node.start_point))
        for child in node.children: walk(child)
    walk(tree.root_node)
text='\n'.join(f.read_text() for f in files)
git=['gitStatus','gitDiff','gitStage','gitUnstage','gitCommit','gitInit','gitClone','gitCloneInto','gitFetch','gitPull','gitPush','gitSettings','gitAuthorSet','gitCredentialSet','gitCredentialRemove','gitRepositoryCreate','gitIssueCreate','gitSquash','gitRemoteList','gitRemoteSet','gitRemoteRemove','gitResetPreview','gitResetToRemote']
distribution=['distributionRepositoryList','distributionRepositoryCreate','distributionRepositoryLink','distributionRepositoryUnlink','distributionPublish','distributionRelease']
missing=[name for name in git+distribution if '"'+name+'"' not in text and (name[0].upper()+name[1:]+'Request(') not in text]
assert not errors,errors
assert not missing,missing
assert 'SecureField(' in text
assert 'forceWithLease' in text and 'expectedRemoteCommit' in text and 'expectedHead' in text
assert 'afterSeq: cursor' in text and 'batch.finished' in text
assert 'Darwin.system' not in text and 'Process()' not in text
report={'syntax':'tree-sitter-swift only; NOT semantic Swift/Xcode compilation','swift_files':len(files),'test_sources_parsed_not_executed':len(testfiles),'git_operations':len(git),'distribution_operations':len(distribution),'missing':missing,'parse_errors':errors,'files':[f.name for f in files]}
print(json.dumps(report,ensure_ascii=False,indent=2))
(source/'docs/verification/integration-20261208/development-git-distribution-static-check.json').write_text(json.dumps(report,ensure_ascii=False,indent=2))
