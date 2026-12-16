from pathlib import Path
import os, fcntl, tempfile, hashlib, json
from tree_sitter import Language, Parser
import tree_sitter_swift
R=Path('/var/minis/workspace/mdv')
D=R/'src/ios/DevelopmentKit'
H=R/'DevKit/Apelin/Apelind'
p=Parser(Language(tree_sitter_swift.language()))
files=[D/(n+'.swift') for n in ['DevelopmentRuntime','DevelopmentAgentSessions','DevelopmentApprovalGate','DevelopmentNativeSettingsPermissions','DevelopmentNativeExecution','DevelopmentNativePermissions','DevelopmentNativeToolHosts']]+[H/'Dispatch/AgentHandler.swift',H/'Session/Agent/NativeExecution.swift',H/'Session/Agent/AgentRunCode.swift']
results=[]
for f in files:
 text=f.read_text()
 # tree-sitter cannot parse a body-less @_silgen_name C declaration.
 if f.name=='AgentRunCode.swift':
  text=text.replace(') -> Int32\n\n/// `agentRunCode`',') -> Int32 { 0 }\n\n/// `agentRunCode`',1)
 assert not p.parse(text.encode()).root_node.has_error,f
 results.append('syntax: '+str(f.relative_to(R)))
runtime=(D/'DevelopmentRuntime.swift').read_text();helper=(D/'DevelopmentNativeExecution.swift').read_text();handler=(H/'Dispatch/AgentHandler.swift').read_text();native=(H/'Session/Agent/NativeExecution.swift').read_text();run=(H/'Session/Agent/AgentRunCode.swift').read_text();gate=(D/'DevelopmentApprovalGate.swift').read_text();agent=(D/'DevelopmentAgentSessions.swift').read_text()
checks={
 'helper rejects caller fields': 'Set(fields.keys).isSubset(of: allowed)' in helper and 'allowed = ["executionID", "projectID", "spec", "workingDirectory", "timeoutSeconds", "asRoot", "input"]' in helper,
 'runtime routes runner': 'DevelopmentNativeExecution.execute(name, fields: fields, input: input' in runtime,
 'runner has no provider lookup': not any(s in helper+native for s in ['agentOpen(', 'selectProvider(', 'AgentAccountListRequest(']),
 'host requires app': 'guard request.caller == .app,' in handler,
 'worker command remains worker-only': 'guard case let .worker(.agent, instance) = request.caller, instance == run.sessionID' in handler,
 'root single-use unless full': 'let needsRootConsent = run.asRoot && permissions.mode != .full' in helper and 'requiresEveryTime: true' in helper and 'DevelopmentRootOwnerCheck.confirm()' in helper,
 'screen independent': 'permissions.asksBeforeScreen && ScreenConsent.usesScreen(run.spec)' in helper,
 'stable fingerprint': 'outputFormatting.insert(.sortedKeys)' in native,
 'dedupe persisted record': 'records(kind: .nativeRun)' in native and 'fingerprint' in native and 'return TaskHandle(taskID: record.id' in native,
 'stop before publish': native.index('let stops = AgentRunCode.stopCount') < native.index('registry.create('),
 'strict task ownership': 'record.resume?["callerSessionID"]?.stringValue == sid else' in native,
 'original descriptor retained': 'F_DUPFD_CLOEXEC, 64' in run and 'input: input,' in run,
 'output action before fd3': run.index('adddup2(&actions, out[1], 1)') < run.index('adddup2(&actions, inherited, 3)'),
 'agent uses actual saved settings': 'approvalMode: permissions.mode' in agent and 'asksBeforeScreen: permissions.asksBeforeScreen' in agent,
 'uninstall target bound': 'target == removalTarget.packageID || target == removalTarget.displayName' in gate and 'packages.filter { $0.displayName == name }.count == 1' in runtime,
 'install input checked': 'slot = install.input?.index' in runtime,
}
tools=(D/'DevelopmentNativeToolHosts.swift').read_text()
client=(R/'DevKit/Apelin/Packages/ApelinToolHost/Sources/ApelinToolHost/ToolHostClient.swift').read_text()
checks.update({
 'runtime routes tool hosts': 'DevelopmentNativeToolHosts.shared.execute(name, fields: fields, input: input' in runtime,
 'tool host has closed keys and no input': 'guard input == nil' in tools and 'Set(fields.keys).isSubset(of: Set(allowed))' in tools,
 'tool session bound to captured caller': 'let session = sessions[id], session.caller == ticket.caller' in tools,
 'tool names from real open response': 'session.opened.tools.first(where: { $0.name == toolName })' in tools,
 'tool schema kept and host validates': '"tools": try value(opened.tools)' in tools and 'ToolSchemaValidator.problem(with: arguments, against: schema)' in client,
 'tool close invalidates before await': tools.index('sessions.removeValue(forKey: id)') < tools.index('send(.toolHostClose'),
 'tool no automatic replay': 'tool_host_busy' in tools and 'busy.remove(id)' in tools,
 'tool host no provider': not any(s in tools for s in ['agentOpen(', 'selectProvider(', 'AgentAccountListRequest(']),
 'tool output explicitly metadata only': '"bytesDelivered": false' in tools and '"outputAttachmentBytesSupported": false' in tools,
 'missing data root uses real home': 'errno == ENOENT, let home = CanonicalPath.resolve(host.home)' in native and 'path = home' in native,
 'no fake project creation': not any(s in native for s in ['ProjectCreateRequest', 'createDirectory(', 'mkdir(']),
 'native file read input and safe recovery': 'slot = try request.decode(NativeFileReadRequest.self).input.index' in runtime and '"nativeFileRead"]' in runtime,
})
assert all(checks.values()), checks
results += ['contract: '+s for s in checks]
# Linux POSIX behavior probe of the identical high-FD and file-action order.
# This checks bytes/inode identity without asserting iOS/Darwin availability.
with tempfile.TemporaryFile() as f:
 data=b'raw attachment\x00\xff\n'+bytes(range(256))*10
 f.write(data);f.flush();f.seek(0)
 inherited=fcntl.fcntl(f.fileno(),fcntl.F_DUPFD_CLOEXEC,64)
 out=os.pipe();err=os.pipe()
 actions=[(os.POSIX_SPAWN_DUP2,out[1],1),(os.POSIX_SPAWN_DUP2,err[1],2),(os.POSIX_SPAWN_DUP2,inherited,0),(os.POSIX_SPAWN_DUP2,inherited,3)]
 code='import os; a=os.fstat(0); b=os.fstat(3); assert (a.st_dev,a.st_ino)==(b.st_dev,b.st_ino); d=os.read(0,100000); os.write(1,d); os.write(2,str(os.fstat(3).st_size).encode())'
 pid=os.posix_spawn('/usr/bin/python3',['python3','-c',code],dict(os.environ),file_actions=actions)
 os.close(out[1]);os.close(err[1]);os.close(inherited)
 read=os.read(out[0],100000);size=os.read(err[0],1000);_,status=os.waitpid(pid,0)
 os.close(out[0]);os.close(err[0])
 assert status==0 and read==data and int(size)==len(data)
 results.append('POSIX input probe: raw bytes including NUL/0xff, same stdin/FD3 inode, output pipes intact')
print(json.dumps({'passed':len(results),'results':results,'limitations':['tree-sitter syntax, not Swift typecheck','POSIX descriptor probe ran on Linux, not Darwin','no Xcode/device tests','ToolHost input attachments unsupported; output attachment metadata only']},ensure_ascii=False,indent=2))
