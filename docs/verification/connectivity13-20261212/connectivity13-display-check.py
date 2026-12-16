from pathlib import Path
import ctypes as C
import json
import re
from tree_sitter import Language, Parser
import tree_sitter_swift

root = Path('/var/minis/workspace/mdv')
prefs_path = root/'src/ios/DevelopmentKit/ConnectionDisplayPreferences.swift'
view_path = root/'src/ios/Views/Chat/AIChatView/AIChatView+MessagesArea.swift'
prefs, view = prefs_path.read_text(), view_path.read_text()
parser = Parser(Language(tree_sitter_swift.language()))
errors = []
for f in [prefs_path, view_path]:
    stack = [parser.parse(f.read_bytes()).root_node]
    while stack:
        n = stack.pop()
        if n.type == 'ERROR' or n.is_missing:
            errors.append({'file':str(f.relative_to(root)), 'line': n.start_point.row+1, 'type':n.type})
        stack.extend(n.children)

# NSRegularExpression uses ICU. Exercise production rule strings with the local
# ICU implementation, including its exact \A / \z anchors; no Python-regex proxy.
icu = C.CDLL('libicui18n.so.74')
open_rx = icu.uregex_open_74
open_rx.argtypes = [C.POINTER(C.c_uint16),C.c_int32,C.c_uint32,C.c_void_p,C.POINTER(C.c_int32)]
open_rx.restype = C.c_void_p
set_text = icu.uregex_setText_74
set_text.argtypes = [C.c_void_p,C.POINTER(C.c_uint16),C.c_int32,C.POINTER(C.c_int32)]
matches = icu.uregex_matches_74
matches.argtypes = [C.c_void_p,C.c_int32,C.POINTER(C.c_int32)]
matches.restype = C.c_int8
close = icu.uregex_close_74
close.argtypes = [C.c_void_p]
def utf16(s):
    b=s.encode('utf-16-le')
    return (C.c_uint16*(len(b)//2)).from_buffer_copy(b), len(b)//2
rules=re.findall(r'\(#"(.*?)"#, \.(icon|thinking)\(\.(\w+)\)\)', prefs)
assert len(rules)==5
compiled=[]
for pattern, kind, style in rules:
    pattern=r'\A(?:请)?(?:'+pattern+r')[。！!]?\z'
    chars,n=utf16(pattern); error=C.c_int32(0)
    rx=open_rx(chars,n,0,None,C.byref(error))
    assert error.value<=0 and rx, (pattern,error.value)
    compiled.append((rx,kind+'.'+style))
def parse(s):
    s=s.strip().lower().replace(' ','').replace('　','')
    if not s or len(s)>64 or any(c in s for c in '\r\n\u0085\u2028\u2029'):
        return None
    for rx,result in compiled:
        chars,n=utf16(s); error=C.c_int32(0)
        set_text(rx,chars,n,C.byref(error))
        hit=matches(rx,0,C.byref(error))
        assert error.value<=0
        if hit: return result
    return None
positive={
 '显示地球图标':'icon.globe', '显示连接图标':'icon.connection',
 '请显示地球图标。':'icon.globe', '切换到连接状态图标！':'icon.connection',
 '换成全球图标':'icon.globe', '使用网络连接图标':'icon.connection',
 '恢复默认Minis思考字样':'thinking.minisDefault',
 '恢复默认 Minis 思考字样':'thinking.minisDefault',
 '恢复默认思考显示':'thinking.minisDefault', '还原Minis思考样式':'thinking.minisDefault',
 '使用Minis思考文字':'thinking.minisDefault',
 '使用Ape思考字样':'thinking.apelin', '切换Ape思考显示':'thinking.apelin',
 '切换到APELIN思考样式!':'thinking.apelin', '请使用 Ape 思考字样。':'thinking.apelin',
 '  显示连接图标  ':'icon.connection',
}
negative=[
 '不要显示地球图标','不使用Ape思考字样','取消显示连接图标',
 '我不想恢复默认Minis思考字样','显示地球图标吗','显示地球图标？',
 '“显示地球图标”','「显示连接图标」','"使用Ape思考字样"',
 '`显示地球图标`','> 显示连接图标','用户说显示地球图标','例如显示连接图标',
 '他说：恢复默认Minis思考字样','请解释显示地球图标',
 '显示地球图标并使用Ape思考字样','显示地球图标，显示连接图标',
 '显示地球图标\n使用Ape思考字样','显示地球图标\n不要执行',
 '使用Ape思考字样但是不要执行','如果可以就显示地球图标',
 '显示地球图标；','显示地球图标。显示连接图标','恢复默认Minis思考字样并重试',
 '运行shell显示地球图标','连接图标','Ape思考显示','',
 '显示地球图标\t使用Ape思考字样','显示地球图标\u2028显示连接图标',
]
failures=[]
for text,wanted in positive.items():
    if parse(text)!=wanted: failures.append({'text':text,'wanted':wanted,'actual':parse(text)})
for text in negative:
    if parse(text) is not None: failures.append({'text':text,'wanted':None,'actual':parse(text)})
for rx,_ in compiled: close(rx)
wrapper=view[view.index('struct SessionThinkingPresentation:'):view.index('/// Apelin ReceivedTokensView/')]
row=view[view.index('if vm.isProcessing || vm.receivedOutputTokens > 0'):view.index('if !allToolBlocks.isEmpty')]
parent=(root/'src/ios/Views/Chat/AIChatView/AIChatView.swift').read_text()
native=(root/'src/ios/Views/Chat/AssistantBlockView.swift').read_text().split('struct TypingIndicator: View {',1)[1].split('// MARK: - Thinking Level Sheet',1)[0]
checks={
 'separate_persistent_keys': 'minis.connectionDisplay.iconStyle' in prefs and 'minis.connectionDisplay.thinkingStyle' in prefs,
 'minis_and_globe_defaults': '?? .globe' in prefs and '?? .minisDefault' in prefs,
 'app_storage_live_updates': wrapper.count('@AppStorage(')==2,
 'native_font_size_weight_color': all(s in wrapper and s in native for s in ['.font(.system(size: 15, weight: .medium))','.foregroundStyle(ChatColors.tertiaryText)']),
 'unlimited_wrapping_natural_height': '.lineLimit(nil).fixedSize(horizontal: false, vertical: true)' in wrapper,
 'all_tools_before_model_caption': '.activeTools.sorted' in wrapper and wrapper.index('!state.activeTools.isEmpty')<wrapper.index('return "正在思考…"'),
 'native_status_before_model_caption': wrapper.index('state.lane == .native { return state.detail }')<wrapper.index('return "正在思考…"'),
 'ape_pending_wait_not_failure': 'if state.detail == "正在重新连接" { return state.detail }' in wrapper and 'return "正在思考…"' in wrapper,
 'neutral_pending_color': 'return state.recovery ? .orange : .secondary' in wrapper,
 'no_presentation_network_actions': not any(s in wrapper+prefs for s in ['.recover(', '.cancel(', '.begin(', '.send(', 'Task.sleep(', 'NWPathMonitor(', 'URLSession']),
 'separate_caption_and_counter_rows': 'VStack(alignment: .leading, spacing: 5)' in row and 'HStack(spacing: 6)' in row,
 'no_new_overlay_offset': '.overlay' not in row+wrapper and '.offset(' not in row+wrapper,
 'parent_measures_complete_stack': 'VStack(spacing: 0) { floatingToolPreview }' in parent and 'floatingBarHeight = newH' in parent,
 'leather_status_strip_preserved': 'ChatRunStatusStrip(vm: vm)' in view,
}
result={'swiftSyntaxErrors': errors, 'icuRegexPositiveCases':len(positive), 'icuRegexRejectionCases':len(negative),
        'regexFailures': failures, 'sourceContractChecks':checks,
        'scope':'Production Swift syntax + actual ICU regex rules + source contracts. No Swift compiler, Apple SDK, UserDefaults runtime or iOS device layout test.'}
Path('/var/minis/workspace/connectivity13-display-validation.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
print(json.dumps(result,ensure_ascii=False,indent=2))
raise SystemExit(bool(errors or failures) or not all(checks.values()))
