#!/usr/bin/env python3
"""Assemble the app's verified dependency/resource cache from actual recipe builds.
Recipes are reviewed local build commands, never a cached final Minis executable.
This is NOT a resolver or a replacement for missing native asset/Swift tools.
"""
import argparse,hashlib,importlib.util,json,os,plistlib,re,shlex,shutil,subprocess,sys,tempfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
class CacheError(ValueError):pass

def driver(root):
 s=importlib.util.spec_from_file_location('minis_cache_consumer',root/'tools/minis-compile.py');d=importlib.util.module_from_spec(s);s.loader.exec_module(d);return d

def need(v,msg):
 if not v:raise CacheError(msg)

def load(recipe,root):
 value=json.loads(recipe.read_text());need(value.get('schemaVersion')==1,'Expected app-cache recipe schemaVersion1')
 need(value.get('modules') and isinstance(value['modules'],list),'Recipe must declare dependency modules')
 d=driver(root);project=d.load_project(root);targets=project.inventory('Minis','Release')
 ids=set();providers=set()
 for row in value['modules']:
  ident=row.get('id');need(isinstance(ident,str) and re.fullmatch(r'[A-Za-z0-9_.+-]+',ident) and ident not in ids,'Invalid/duplicate module id');ids.add(ident)
  need(row.get('kind') in ('native','package'),'Module kind must be native or package')
  need(row.get('provides') and not providers.intersection(row['provides']),'Missing/ambiguous provider');providers.update(row['provides'])
  need(row.get('sourceRoots') and row.get('inputs'),'Each dependency needs source roots and build recipe inputs')
  need(row.get('producer') and row.get('commands'),'Every dependency must declare actual build argv and producer metadata')
  for command in row['commands']:check_command(command)
  for item in row['sourceRoots']+row['inputs']:
   p=Path(item['path']);p=p if p.is_absolute() else root/p
   need(not p.resolve().is_relative_to(project.base.resolve()),'App target source is not dependency provenance')
   d.verify_hash(p,item['sha256'])
 for row in value.get('compiledResources',[]):
  need(row.get('target') in {t['name'] for t in targets},'Unknown resource target')
  need(row.get('commands') and row.get('producer'),'Compiled resources require real reviewed producer commands')
  need(row.get('inputs') and row.get('outputs'),'Compiled resources require complete inputs/outputs')
  for path,sha in row['inputs'].items():d.verify_hash(root/d.relative_path(path),sha)
  for command in row['commands']:check_command(command)
 required={'package:'+p['product'] for t in targets for p in t['packages']}
 need(required<=providers,'Recipe missing package providers: '+', '.join(sorted(required-providers)))
 return value,d,project,targets

def check_command(command):
 need(isinstance(command,dict) and isinstance(command.get('argv'),list) and command['argv'],'Expected {argv:[...],cwd:...}')
 need(all(isinstance(x,str) and '\x00' not in x and '\n' not in x for x in command['argv']),'Command arguments must be single-line strings')
 need(Path(command['argv'][0]).name not in ('xcodebuild','xcrun'),'Mac/Xcode commands are not an on-device cache producer')
 need(not command.get('environment') or isinstance(command['environment'],dict),'Invalid environment dictionary')

def build(args):
 root=args.root.resolve();recipe=args.recipe.resolve()
 d=driver(root);d.verify_hash(recipe,args.recipe_sha256)
 value,d,project,targets=load(recipe,root)
 cache=args.cache_dir.absolute()
 need(not cache.resolve().is_relative_to(root) and not root.is_relative_to(cache.resolve()),'Cache must not overlap source')
 commands=[c for row in value['modules']+value.get('compiledResources',[]) for c in row['commands']]
 if args.plan:
  return {'schemaVersion':1,'mode':'plan','cacheProduced':False,'compilationSucceeded':False,'commands':commands,'modules':[r['id'] for r in value['modules']],'remainingPrerequisites':'Actual native compilers, offline package source graph and asset/storyboard/string compilers must be provisioned. This recipe runner does not invent them.'}
 need(sys.platform=='darwin' and os.uname().machine in ('arm64','aarch64'),'Actual cache production requires native iOS arm64 Python')
 osv=plistlib.loads(Path('/System/Library/CoreServices/SystemVersion.plist').read_bytes());need(osv.get('ProductName') in ('iPhone OS','iOS','iPadOS'),'Actual cache production requires iOS/iPadOS')
 need(not cache.exists(),'Choose a new cache directory; no stale-output reuse')
 sdk=args.sdk.resolve();need((sdk/'SDKSettings.plist').is_file(),'SDKROOT must have actual SDKSettings.plist')
 sd=plistlib.loads((sdk/'SDKSettings.plist').read_bytes());need(sd.get('CanonicalName','').startswith('iphoneos'),'Expected iPhoneOS device SDK')
 tools={}
 for n,v in [('swiftc',args.swiftc),('clang',args.clang),('clangxx',args.clangxx)]:
  found=shutil.which(v) if '/' not in v else v
  need(found,'Missing native tool: '+v);tools[n]=Path(found).absolute()
 for n,p in tools.items():need(p.is_file() and os.access(p,os.X_OK),'Missing native tool: '+str(p))
 cache.mkdir(parents=True)
 replacements={'@ROOT@':str(root),'@CACHE@':str(cache),'@SDKROOT@':str(sdk),'@SWIFTC@':str(tools['swiftc']),'@CC@':str(tools['clang']),'@CXX@':str(tools['clangxx'])}
 def expand(text):
  for a,b in replacements.items():text=text.replace(a,b)
  need(not re.search(r'@[A-Z_]+@',text),'Unresolved recipe placeholder: '+text)
  return text
 # Provider credentials are not inherited by dependency build processes.
 env={k:v for k,v in os.environ.items() if k in ('PATH','HOME','TMPDIR','LANG','GOMODCACHE','GOCACHE','GOROOT')}
 env.update({'SDKROOT':str(sdk),'GIT_TERMINAL_PROMPT':'0','GIT_ALLOW_PROTOCOL':'file','GOPROXY':'off','GOTOOLCHAIN':'local'})
 for command in commands:
  argv=[expand(x) for x in command['argv']];cwd=Path(expand(command.get('cwd','@ROOT@')))
  local_env=dict(env)
  for k,v in command.get('environment',{}).items():
   need(re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]*',k) and isinstance(v,str),'Invalid recipe env')
   local_env[k]=expand(v)
  print('+ '+shlex.join(argv),file=sys.stderr,flush=True)
  result=subprocess.run(argv,cwd=cwd,env=local_env,check=False)
  need(result.returncode==0,'Dependency/resource command failed with exit'+str(result.returncode))
 # Producer cannot change the approved recipe or dependency inputs mid-build.
 d.verify_hash(recipe,args.recipe_sha256);load(recipe,root)
 manifest={k:v for k,v in value.items() if k not in ('modules','compiledResources')}
 manifest.update(schemaVersion=1,configuration='Release',platform='iphoneos',architecture='arm64',projectSha256=d.tree_hash(project.path),sdkSettingsSha256=d.tree_hash(sdk/'SDKSettings.plist'),toolchain={k+'Sha256':d.tree_hash(v) for k,v in tools.items()})
 def artifact(entry):
  result=dict(entry);p=cache/d.relative_path(result['path']);need(p.exists(),'Missing produced cache artifact: '+str(p));d.safe_artifact(p);result['sha256']=d.tree_hash(p);return result
 modules=[]
 for row in value['modules']:
  row={k:v for k,v in row.items() if k!='commands'}
  for field in ('includePaths','frameworkPaths','linkInputs','packageBundles'):row[field]=[artifact(e) for e in row.get(field,[])]
  row['recipeSha256']=d.digest(d.canonical(row['producer']));modules.append(row)
 resources=[]
 for row in value.get('compiledResources',[]):
  row={k:v for k,v in row.items() if k!='commands'}
  for field in ('outputs','generatedSwiftSources','partialInfoPlists'):row[field]=[artifact(e) for e in row.get(field,[])]
  resources.append(row)
 manifest['modules']=modules;manifest['compiledResources']=resources
 pending=cache/'app-cache.pending.json';pending.write_text(json.dumps(manifest,indent=2)+'\n')
 # Consumer validates ALL source/resource/provider requirements. Mere artifact
 # presence or successful arbitrary commands never suffice for a published cache.
 pin=d.tree_hash(pending);d.Cache(pending,pin,root,project,targets,sdk,tools)
 plan_args=d.arguments(['--root',str(root),'--sdk',str(sdk),'--swiftc',str(tools['swiftc']),'--clang',str(tools['clang']),'--clangxx',str(tools['clangxx']),'--cache',str(pending),'--cache-sha256',pin,'--output',str(cache.parent/(cache.name+'-compile-validation')),'--report',str(cache.parent/(cache.name+'-validation.report.json')),'--plan'])
 d.Driver(plan_args) # validates complete resources, symbols and emitted argv; no compiler called.
 final=cache/'app-cache.json';pending.rename(final)
 return {'schemaVersion':1,'cacheProduced':True,'minisCompiled':False,'cache':str(final),'sha256':d.tree_hash(final),'commandsExecuted':len(commands)}

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--root',type=Path,default=ROOT);p.add_argument('--recipe',type=Path,required=True);p.add_argument('--recipe-sha256',required=True);p.add_argument('--cache-dir',type=Path,required=True);p.add_argument('--sdk',type=Path,default=Path(os.environ.get('SDKROOT','/SDKROOT_REQUIRED')))
 p.add_argument('--swiftc',default='swiftc');p.add_argument('--clang',default='clang');p.add_argument('--clangxx',default='clang++');a=p.add_mutually_exclusive_group(required=True);a.add_argument('--plan',action='store_true');a.add_argument('--build',action='store_true');args=p.parse_args()
 try:print(json.dumps(build(args),indent=2));return 0
 except (CacheError,OSError,ValueError,TypeError,KeyError) as e:print(json.dumps({'cacheProduced':False,'minisCompiled':False,'error':str(e)}),file=sys.stderr);return 2
if __name__=='__main__':raise SystemExit(main())
