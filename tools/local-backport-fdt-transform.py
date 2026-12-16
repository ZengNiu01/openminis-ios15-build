#!/usr/bin/env python3
"""Narrow AST-based 5.9 source transforms; never a Swift type checker.

Functions are importable for negative tests. Run only with --apply against the
three owned packages. All input is read before a scoped replacement is written.
"""
from pathlib import Path
import argparse, re, json
import tree_sitter as ts
import tree_sitter_swift as sw
PARSER = ts.Parser(ts.Language(sw.language()))
PACKAGES = ('ApelinFormats', 'ApelinToolchain', 'ApelinDiagnostics')

def nodes(n):
    yield n
    for c in n.children:
        yield from nodes(c)

def edits_apply(data, edits):
    last = len(data) + 1
    for a, b, text in sorted(edits, reverse=True):
        if b > last:
            raise ValueError('overlapping edits')
        data = data[:a] + text.encode() + data[b:]
        last = a
    return data

def strip_call_commas(data):
    edits = []
    for n in nodes(PARSER.parse(data).root_node):
        # Inspect real punctuation tokens, including init/protocol/function
        # types and tuple expressions. String/comment text is never a token.
        children = [c for c in n.children if 'comment' not in c.type]
        for i, c in enumerate(children):
            if c.type == ')' and i and children[i-1].type == ',':
                prev = children[i-1]
                edits.append((prev.start_byte, prev.end_byte, ''))
    return edits_apply(data, edits), len(edits)

def text(data, n):
    return data[n.start_byte:n.end_byte].decode()

def testing_macros(data):
    # Replace only macro tokens / the throws label, preserving all expressions,
    # expected error values, async/try sites, trailing closures and messages.
    edits=[]; counts={'expect':0,'require':0,'throws':0}
    for n in nodes(PARSER.parse(data).root_node):
        if n.type != 'macro_invocation': continue
        ident=next((c for c in n.children if c.type=='simple_identifier'),None)
        if ident is None or text(data,ident) not in ('expect','require'): continue
        kind=text(data,ident); counts[kind]+=1
        name='localExpect' if kind=='expect' else 'localRequire'
        suffix=next(c for c in n.children if c.type=='call_suffix')
        args=next((c for c in suffix.children if c.type=='value_arguments'),None)
        if args is not None:
            first=next((c for c in args.children if c.type=='value_argument'),None)
            label=next((c for c in first.children if c.type=='value_argument_label'),None) if first else None
            if label and text(data,label)=='throws':
                name='localExpectThrows'; counts['throws']+=1
                colon=next(c for c in first.children if c.type==':')
                edits.append((label.start_byte,colon.end_byte,''))
        edits.append((n.start_byte,ident.end_byte,name))
    return edits_apply(data,edits),counts

def test_declarations(data):
    edits=[]; cases=[]
    root=PARSER.parse(data).root_node
    for n in nodes(root):
        if n.type!='class_declaration': continue
        struct=next((c for c in n.children if c.type=='struct'),None)
        if struct is None: continue
        if not any(c.type=='function_declaration' and re.search(r'@Test\b',text(data,c)) for c in nodes(n)):
            continue
        for c in nodes(n):
            if c.type=='attribute' and text(data,c).startswith('@Suite'):
                if text(data,c)!='@Suite(.serialized)': raise ValueError('unhandled Suite trait')
                edits.append((c.start_byte,c.end_byte,''))
        name=next(c for c in n.children if c.type=='type_identifier')
        edits.append((struct.start_byte,name.end_byte,'final class '+text(data,name)+': XCTestCase'))
    for n in nodes(root):
        if n.type!='function_declaration': continue
        mods=next((c for c in n.children if c.type=='modifiers'),None)
        attrs=[c for c in mods.children if c.type=='attribute' and text(data,c).startswith('@Test')] if mods else []
        if not attrs: continue
        if len(attrs)!=1: raise ValueError('unexpected Test attributes')
        attr=attrs[0]; raw=text(data,attr)
        name=next(c for c in n.children if c.type=='simple_identifier')
        oldname=text(data,name); safe=re.sub(r'[^A-Za-z0-9_]+','_',oldname.strip('`')).strip('_')
        params=[c for c in n.children if c.type=='parameter']
        body=next(c for c in n.children if c.type=='function_body')
        enabled=None; arguments=[]
        # Attributes have ordinary expression children; parse their argument
        # spelling through a synthetic call to avoid comma/string heuristics.
        if '(' in raw:
            fake=('f'+raw[5:]).encode(); ft=PARSER.parse(fake)
            va=next(c for c in nodes(ft.root_node) if c.type=='value_arguments')
            for a in [c for c in va.children if c.type=='value_argument']:
                at=text(fake,a)
                if at.startswith('.enabled(if:'):
                    enabled=at[len('.enabled(if:'):-1].strip()
                elif at.startswith('arguments:'):
                    arguments.append(at[len('arguments:'):].strip())
                else: arguments.append(at)
        effect=data[next(c for c in n.children if c.type==')').end_byte:body.start_byte].decode().strip()
        if effect not in ('','throws','async throws','async'): raise ValueError('unexpected test effects '+effect)
        prefix=('try ' if 'throws' in effect else '')+('await ' if 'async' in effect else '')
        skip=('        try XCTSkipUnless('+enabled+', "Original Swift Testing enable condition")\n') if enabled else ''
        wrapper_effect=('async throws' if 'async' in effect else 'throws') if enabled else effect
        if not params:
            edits.append((attr.start_byte,attr.end_byte,''))
            edits.append((name.start_byte,name.end_byte,'test_'+safe))
            if enabled:
                effect_start=next(c for c in n.children if c.type==')').end_byte
                edits.append((effect_start,body.start_byte,' '+wrapper_effect+' '))
                edits.append((body.start_byte+1,body.start_byte+1,'\n'+skip))
        else:
            tuple_cases=len(arguments)==1 and len(params)>1
            if not tuple_cases and len(params)!=len(arguments): raise ValueError('parameter / argument arity '+raw)
            vars=['case'+str(i) for i in range(len(params))]
            call=[]
            for v,p in zip(vars,params):
                ids=[text(data,c) for c in p.children if c.type=='simple_identifier']
                label=ids[0]
                call.append(v if label=='_' else label+': '+v)
            # Contextual types on each array retain shorthand enum members.
            loops=[]
            types=[text(data,next(c for c in p.named_children if c.type not in ('simple_identifier','modifiers'))) for p in params]
            if tuple_cases:
                loops.append('        for ('+', '.join(vars)+') in ('+arguments[0]+' as [('+', '.join(types)+')]) {\n')
            else:
                for i,(ty,arg) in enumerate(zip(types,arguments)):
                    loops.append('        '+'    '*i+'for '+vars[i]+' in ('+arg+' as ['+ty+']) {\n')
            depth=len(loops)
            wrapper='func test_'+safe+'()'+(' '+wrapper_effect if wrapper_effect else '')+' {\n'+skip+''.join(loops)
            wrapper+='        '+'    '*depth+prefix+'case_'+safe+'('+', '.join(call)+')\n'
            wrapper+=''.join('        '+'    '*i+'}\n' for i in reversed(range(depth)))+'    }\n\n    private '
            edits.append((attr.start_byte,attr.end_byte,wrapper))
            edits.append((name.start_byte,name.end_byte,'case_'+safe))
        cases.append({'name':oldname,'xctest':'test_'+safe,'parameters':len(params),'enabled':enabled,'arguments':arguments})
    return edits_apply(data,edits),cases

def transform_tests(data):
    if b'import Testing' not in data: return data,[]
    data=data.replace(b'import Testing',b'import XCTest')
    data=data.replace(b'Issue.record(',b'XCTFail(')
    data,counts=testing_macros(data)
    data,cases=test_declarations(data)
    if b'@Test' in data or b'#expect' in data or b'#require' in data:
        raise ValueError('unconverted Testing token')
    return data,[dict(counts=counts,cases=cases)]

def main():
    ap=argparse.ArgumentParser(description=__doc__);ap.add_argument('--root',type=Path,default=Path(__file__).resolve().parents[1]);ap.add_argument('--apply',action='store_true');ap.add_argument('--report',type=Path)
    args=ap.parse_args(); result=[]
    for name in PACKAGES:
        for f in sorted((args.root/'DevKit/Apelin/Packages'/name).rglob('*.swift')):
            old=f.read_bytes();new,tests=transform_tests(old);new,count=strip_call_commas(new)
            if old!=new:
                result.append({'path':str(f.relative_to(args.root)),'call_commas_removed':count,'tests':tests})
                if args.apply:f.write_bytes(new)
    report={'applied':args.apply,'changes':result,'semantic_typecheck':False}
    if args.report: args.report.parent.mkdir(parents=True,exist_ok=True);args.report.write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps({'changed':len(result),'applied':args.apply}))
if __name__=='__main__':main()
