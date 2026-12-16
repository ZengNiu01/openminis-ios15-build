from pathlib import Path
from tree_sitter import Language, Parser
import tree_sitter_swift, json
root=Path('/var/minis/workspace/mdv')
files=['src/ios/DevelopmentKit/ChatExecutionControl.swift','src/ios/Agent/Chat/AIChatViewModel.swift','src/ios/Agent/Chat/AIChatViewModel+ConcurrentTools.swift','src/ios/Agent/Chat/AIChatViewModel+AgentLoop.swift','src/ios/Agent/Chat/AIChatViewModel+SystemPrompt.swift','src/ios/Agent/Chat/AIChatViewModel+Fallback.swift']
p=Parser(Language(tree_sitter_swift.language()))
errors=[]
for name in files:
    tree=p.parse((root/name).read_bytes()); stack=[tree.root_node]
    while stack:
        n=stack.pop()
        if n.type=='ERROR' or n.is_missing: errors.append({'file':name,'line':n.start_point.row+1,'type':n.type,'text':n.text.decode()[:100]})
        stack.extend(n.children)
control=(root/files[0]).read_text(); tools=(root/files[2]).read_text(); fallback=(root/files[5]).read_text()
checks={
    'no_fast_deep_product_cases': 'case fast' not in control and 'case deep' not in control,
    'style_does_not_write_user_thinking': 'setThinkingLevel(' not in control and 'setInferenceConfig(' not in control,
    'gate_before_native_shell_file_dispatch': tools.index('waitBeforeTool(')<tools.index('switch tu.name'),
    'plan_hard_refusal': 'case .plan: throw GateError.planning' in control,
    'per_task_cancellation_handler': 'withTaskCancellationHandler' in control,
    'one_tool_active_per_session': 'active[sessionID] == nil' in control,
    'automatic_effective_value_sent_to_request': 'thinkingLevel: effectiveLevel' in fallback,
    'supported_levels_sorted': 'selectableThinkingLevels.sorted()' in control,
    'request_snapshot_preserved': 'retryRequest?.thinkingLevel' in fallback,
    'no_native_permission_mode_changes': 'agent.permissionMode' not in control,
}
result={'swiftSyntaxErrors':errors,'sourceContractChecks':checks,'scope':'Swift tree-sitter syntax and production-source contract checks; no Apple SDK Swift typecheck or device runtime'}
Path('/var/minis/workspace/status12-execution-validation.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
print(json.dumps(result,ensure_ascii=False,indent=2))
raise SystemExit(bool(errors) or not all(checks.values()))
