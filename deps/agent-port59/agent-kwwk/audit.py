#!/usr/bin/env python3
"""Condition-aware source evidence only; not Swift parsing/typechecking."""
from pathlib import Path
import argparse,json,re
from port import BASE,ROOT,sha,write

# Explicit product selection for AgentWorker. Package targets retained outside
# this set are reported separately; no claim they all build under 5.9.
TARGETS={'ApelinAgent':['ApelinAgent','ApelinAgentWorker'],'kwwk':['KWWKAuth','KWWKAI','KWWKAgent','KWWKMCP'],'swift-crypto':['Crypto'],'swift-nio-http2':['NIOHTTP2','NIOHPACK'],'swift-nio-ssl':['NIOSSL'],'swift-nio':['NIO','NIOCore','NIOPosix','NIOConcurrencyHelpers','NIOHTTP1','NIOTLS','NIOFoundationCompat','_NIOBase64','_NIODataStructures'],'swift-atomics':['Atomics'],'swift-collections':['DequeModule','InternalCollectionsUtilities']}
PATTERNS={'typedThrows':r'\bthrows\s*\(','unsafeIsolation':r'\bnonisolated\s*\(\s*unsafe\s*\)','sending':r'\bsending\b','noncopyable':r'~\s*Copyable','newIsolationMacro':r'#isolation\b','retroactive':r'@retroactive\b','synchronization':r'\bimport\s+Synchronization\b','swiftTesting':r'\bimport\s+Testing\b'}

def scrub(data):
    # AST comment/string intervals prevent prose and fixture text from becoming
    # code findings. Byte offsets stay unchanged for accurate source lines.
    from port import FDT
    buf=bytearray(data)
    for n in FDT.nodes(FDT.PARSER.parse(data).root_node):
        if 'comment' in n.type or n.type in ('line_string_literal','multi_line_string_literal'):
            for i in range(n.start_byte,n.end_byte):
                if buf[i]!=10:buf[i]=32
    return bytes(buf).decode()

def audit(output=None):
    port=json.loads((BASE/'port.json').read_text());sources={r['identity']:ROOT/r['source'] for r in port['upstream']}
    findings=[];counts={};api=[]
    for package,targets in TARGETS.items():
        src=(Path(output)/package if output else sources.get(package))
        if src is None or not src.exists():continue
        for target in targets:
            paths=sorted((src/'Sources'/target).rglob('*.swift'));counts[package+'/'+target]=len(paths)
            for f in paths:
                rel=str(f.relative_to(src));candidate=BASE/'overlay'/package/rel
                data=(candidate if not output and candidate.exists() else f).read_bytes()
                code=scrub(data);lines=code.splitlines();original_lines=data.decode().splitlines();stack=[]
                for i,line in enumerate(lines,1):
                    raw=original_lines[i-1]
                    if line.lstrip().startswith('#if '):stack.append(raw.strip()[4:])
                    elif line.lstrip().startswith('#elseif '):
                        if stack:stack[-1]='ELSEIF '+raw.strip()[8:]
                    elif line.lstrip().startswith('#else'):
                        if stack:stack[-1]='ELSE OF ('+stack[-1]+')'
                    elif line.lstrip().startswith('#endif'):
                        if stack:stack.pop()
                    for kind,pattern in PATTERNS.items():
                        if re.search(pattern,line):
                            # Record enclosing conditions without pretending this
                            # text walk is Swift's conditional compiler evaluator.
                            guards=list(stack);status='requires-native-parser-or-typecheck'
                            if package=='swift-crypto' and any('ELSE OF (CRYPTO_IN_SWIFTPM && !CRYPTO_IN_SWIFTPM_FORCE_BUILD_API)'==x for x in guards):
                                status='inactive-in-Apple-default-CryptoKit-mode; old-parser-skip-needs-verification'
                            elif any(re.search(r'compiler\(>=\s*(6|5\.10)',x) and not x.startswith('ELSE OF') for x in guards):
                                status='modern-compiler-guarded'
                            findings.append({'package':package,'target':target,'path':rel,'line':i,'kind':kind,'conditions':guards,'classification':status,'source':raw.strip()})
                    if re.search(r'\.makeStream\(|Task\.sleep\(for:|\.nonisolated\(|\b(SHA256|P256|Curve25519|AES|HMAC)\b',line):
                        api.append({'package':package,'target':target,'path':rel,'line':i,'source':raw.strip(),'status':'native API/SDK check pending'})
    result={'swift59SemanticCompilationVerified':False,'kind':'source evidence, not a compiler diagnostic','productionTargetSwiftFiles':counts,'syntaxFindings':findings,'APIReviewSites':api,'dependencyDecision':[
      {'package':'swift-crypto','version':'4.5.2','required':'>=4.0.0,<5.0.0','decision':'retain exact original; Apple Crypto exports CryptoKit when CRYPTO_IN_SWIFTPM && !CRYPTO_IN_SWIFTPM_FORCE_BUILD_API','remaining':'Swift5.9 parser handling of inactive typed throws and iOS17.2 CryptoKit API availability'},
      {'package':'swift-nio-http2','version':'1.46.0','required':'>=1.44.0,<2.0.0','decision':'retain exact original; NIO >=2.82 and Atomics >=1.0.2 met by assembled2.98/1.2'},
      {'package':'swift-nio-ssl','version':'2.37.5','required':'>=2.37.0,<3.0.0','decision':'retain exact original; NIO>=2.98 met; X509 dependency only NIOSSLTests; two unsafe pointer annotations guarded with full initializer preserved'},
      {'package':'swift-argument-parser','version':'1.8.2','required':'>=1.5.0,<2.0.0','decision':'retained; CLI not reachable from AgentWorker; unguarded typed throws remains a genuine CLI build blocker'},
      {'package':'swift-certificates/swift-asn1','version':'1.19.4/1.7.3','decision':'full source retained, manifest evaluation still required; CryptoExtras and NIOSSLTests are not AgentWorker production dependencies'}],
      'unresolved':['All selected manifests require native SwiftPM5.9 evaluation; local graph is not a resolver result','Swift5 actor isolation and Sendable diagnostics for every production target','External ApelinKit/ApelinToolHost source dependency closure belongs to other ports','Original Swift Testing tests retained and not converted; separate XCTest regression package provided','No SSL/HTTP2/OAuth runtime or iOS16 native execution performed','Tree-sitter AST is not Swift5.9 parser; conditional findings are evidence, not pass/fail compilation']}
    write(BASE/'reachability.json',(json.dumps(result,indent=2)+'\n').encode())
    print(json.dumps({'productionTargetsScanned':len(counts),'syntaxEvidence':len(findings),'APIReviewSites':len(api),'semanticCompilation':False}))
    return result
if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--assembled',type=Path);a=p.parse_args();audit(a.assembled)
