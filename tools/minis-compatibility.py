#!/usr/bin/env python3
"""Read-only CLT/SDK/host/source compatibility diagnostics; no build or install."""
import argparse,importlib.util,json,os,plistlib,re,shutil,subprocess,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]

def version(text):
    match=re.fullmatch(r'\s*(\d+(?:\.\d+){0,2})\s*',str(text))
    if not match:raise ValueError('Invalid version: '+repr(text))
    values=[int(x) for x in match[1].split('.')]
    return tuple((values+[0,0,0])[:3])

def read_sdk(path):
    if not path:return {'available':False,'reason':'SDKROOT is not set'}
    path=Path(path)
    if not path.is_dir():return {'available':False,'path':str(path),'reason':'SDK directory does not exist'}
    data={}
    for name in ('SDKSettings.json','SDKSettings.plist'):
        file=path/name
        if not file.is_file():continue
        try:
            data=json.loads(file.read_text()) if name.endswith('.json') else plistlib.loads(file.read_bytes())
            break
        except (OSError,ValueError,plistlib.InvalidFileException):continue
    platform=str(data.get('CanonicalName',''))
    sdk_version=data.get('Version')
    if not sdk_version:
        m=re.fullmatch(r'iphoneos(\d+(?:\.\d+){0,2})',platform)
        if m:sdk_version=m[1]
    return {'available':bool(data),'path':str(path),'canonicalName':platform,'version':str(sdk_version or ''),'deviceSDK':platform.startswith('iphoneos') and 'simulator' not in platform}

def source_graph(root,scope='all'):
    scopes={'all':None,'mainapp':['mainapp'],'devkit':['Apelind','WorkerEnvironment','WorkerBuild','WorkerAgent','WorkerDiagnostics','WorkerLogReader']}
    if scope not in scopes:raise ValueError('Unknown source scope: '+str(scope))
    try:
        spec=importlib.util.spec_from_file_location('minis_selected_source_requirements',root/'tools/devkit-source-requirements.py')
        module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
        return module.report(root,build_targets=scopes[scope])
    except (OSError,ValueError,KeyError,TypeError,ImportError) as e:
        return {'requiredPackages':[],'unusedPackages':[],'unresolvedExternalDependencies':[],'requirements':{},'blockers':[{'code':'source-inventory-failed','message':str(e)}],'minimumToolsVersionComplete':False}

def source_rows(root,graph):
    rows=[]
    for row in graph['requiredPackages']:
        path=Path(row['manifest']);display=path.relative_to(root).as_posix() if path.is_relative_to(root) else str(path)
        modes=row.get('declaredLanguageModes',[])
        rows.append({'package':row['name'],'path':display,'minimumToolsVersion':row['minimumToolsVersion'],'declaredLanguageModes':modes,'swift6LanguageMode':bool(modes) and all(version(mode)[0]>=6 for mode in modes),'selectedTargets':row['selectedTargets'],'scope':'selected native product/target compile closure; not whole bundled tree'})
    return rows

def source_requirements(root,scope='all'):
    root=Path(root);return source_rows(root,source_graph(root,scope))

def observed_host():
    native=sys.platform=='darwin' and os.uname().machine in ('arm64','aarch64')
    info={}
    file=Path('/System/Library/CoreServices/SystemVersion.plist')
    if native and file.is_file():
        try:info=plistlib.loads(file.read_bytes())
        except (OSError,ValueError,plistlib.InvalidFileException):pass
    return {'nativeDarwinArm64':native,'productName':info.get('ProductName'),'version':info.get('ProductVersion'),'deviceIOS':native and info.get('ProductName') in ('iPhone OS','iOS','iPadOS'),'observedOnCurrentHost':True}

PROFILES = {'dopamine-rootless-clt15.3': 'compatibility.json', 'roothide-swift5.9.2-sdk17.2': 'compatibility-swift592.json'}

def report(root=ROOT,sdk=None,swiftc=None,inspect_only=False,host=None,source_scope='all',profile_name='dopamine-rootless-clt15.3'):
    if profile_name not in PROFILES:raise ValueError('Unknown compatibility profile: '+str(profile_name))
    root=Path(root);profile=json.loads((root/'Packaging/MinisDevKit'/PROFILES[profile_name]).read_text())
    external_swift = profile_name == 'roothide-swift5.9.2-sdk17.2'
    graph=source_graph(root,source_scope)
    host=observed_host() if host is None else dict(host)
    result={'schemaVersion':1,'profile':profile['profile'],'inspectedOnly':inspect_only,'userReportedHost':{'device':profile.get('userBuildDevice'),'ios':profile.get('userBuildHostIOS'),'toolchainRuntimeProbed':profile.get('userToolchainRuntimeProbed',False),'withinDeclaredSwiftHostMinimum':bool(profile.get('userBuildHostIOS')) and version(profile['userBuildHostIOS'])>=version(profile['swiftHostMinimum'])},'host':host,'sdk':read_sdk(sdk),'compiler':{'queried':False},'selectedSDK':profile['preferredAvailableSDK'],'SDKChoices':[],'sourcePackages':source_rows(root,graph),'sourceDependencyGraph':{'scope':source_scope,'requirements':graph.get('requirements',{}),'unusedPackages':graph.get('unusedPackages',[]),'unresolvedExternalDependencies':graph.get('unresolvedExternalDependencies',[]),'blockers':graph.get('blockers',[]),'minimumToolsVersionComplete':graph.get('minimumToolsVersionComplete',False)},'checks':[],'buildAttempted':False,'fullAppCompatibilityVerified':False,'needsIOS15Port':not profile['iOS15PortComplete']}
    result['latestDeviceReport']=profile.get('latestDeviceReport')
    result['bootstrapClaim']=profile['bootstrap']
    result['expectedSwiftVersion']=profile['expectedSwiftVersion']
    result['swiftHostMinimumBasis']=profile['swiftHostMinimumBasis']
    def check(id,ok,message,kind='environment'):
        result['checks'].append({'id':id,'status':'observed' if ok else 'blocked','kind':kind,'message':message})
    for v in profile['userAvailableSDKs']:
        valid=version(v)<=version(profile['maximumDeclaredSDK'])
        result['SDKChoices'].append({'version':v,'withinCLTDeclaredCeiling':valid,'preferred':v==profile['preferredAvailableSDK'],'verifiedCLT153Pair':v in ('17.2','17.4'),'reason':'Verified CLT15.3 pair' if v=='17.2' else 'Exceeds CLT15.3 SDK ceiling17.4' if not valid else 'Not selected for this complete Swift app; old SDK alone does not backport newer APIs'})
    if not inspect_only:
        check('host.nativeIOS',host.get('deviceIOS') is True,'CLT15.3 Swift compilation must run in native iOS arm64, not the Alpine/iSH guest')
        host_version=host.get('version')
        host_ok=bool(host_version) and version(host_version)>=version(profile['swiftHostMinimum'])
        check('host.swiftMinimum',host_ok,('This project has a user-reported Swift5.9.2/SDK17.2 typecheck on the stated iOS16.1.1 host, not an upstream support-floor guarantee or complete application acceptance.' if external_swift else 'Apelin CLT15.3 Swift5.10 verified support policy starts at iOS17.3.1. Earlier hosts are unverified; this is not a proof of a hard iOS16 ABI impossibility. Stock setup may withhold the Swift component.'))
        selected=result['sdk']
        check('sdk.device',selected.get('available') and selected.get('deviceSDK'),'A real selected iPhoneOS SDK is required, not Simulator/macOS or only a version string')
        v=selected.get('version');sdk_ok=bool(v) and version(v)<=version(profile['maximumDeclaredSDK'])
        check('sdk.cltCeiling',sdk_ok,('This external Swift5.9.2 profile selects the user-reported SDK17.2 pair; other SDK interfaces need separate acceptance.' if external_swift else 'CLT15.3 declares SDK ceiling17.4; choose the already installed17.2 instead of17.5'))
        check('sdk.selected172',v==profile['preferredAvailableSDK'],'This source profile selects SDK17.2. Other SDKs need a separate source/typecheck compatibility profile.')
        # Stock profile does not launch an unverified older-host compiler automatically.
        if host.get('deviceIOS') and host_ok:
            executable=swiftc or (shutil.which('swiftc-5.9.2') if external_swift else None) or (str(Path(os.environ['APELIN_TOOLCHAIN_BIN'])/'swiftc') if os.environ.get('APELIN_TOOLCHAIN_BIN') else shutil.which('swiftc'))
            if executable:
                try:
                    p=subprocess.run([str(executable),'--version'],capture_output=True,text=True,timeout=20)
                    text=(p.stdout+p.stderr).strip()[:3000]
                    m=re.search(r'(?:Apple )?Swift version (\d+\.\d+(?:\.\d+)?)',text)
                    result['compiler']={'queried':True,'path':str(executable),'exitCode':p.returncode,'version':m[1] if m else None,'description':text}
                    matches=bool(m) and (version(m[1])==version(profile['expectedSwiftVersion']) if profile.get('compilerVersionExact') else version(m[1])[:2]==version(profile['expectedSwiftVersion'])[:2])
                    check(profile.get('compilerCheckID','compiler.swift510'),p.returncode==0 and matches,'Selected profile requires a successfully launched Swift'+profile['expectedSwiftVersion']+' compiler; --version is not semantic application compilation')
                except (OSError,subprocess.SubprocessError) as e:check('compiler.available',False,str(e))
            else:check('compiler.available',False,'No native swiftc found in APELIN_TOOLCHAIN_BIN or PATH')
        else:result['compiler']['notQueriedReason']='Host is not verified compatible; native Swift was not launched'
    for row in result['sourcePackages']:
        check('source.tools.'+row['package'],version(row['minimumToolsVersion'])<=version(profile['expectedSwiftVersion']),'Selected '+row['package']+' declares SwiftPM tools '+row['minimumToolsVersion']+'; current compiler profile is'+profile['expectedSwiftVersion']+'. These are manifest requirements, not semantic source compilation.','source')
        if row['declaredLanguageModes']:
            mode=min(row['declaredLanguageModes'],key=version)
            check('source.language.'+row['package'],version(mode)[0]<=version(profile['expectedSwiftVersion'])[0],'Selected '+row['package']+' has declared language mode lower bound '+mode+'; real source syntax/SDK compatibility is unverified.','source')
    check('source.graph.resolved',not graph.get('blockers'), 'Selected product/target graph must have no unresolved dependencies or opaque graph syntax. Source inventory is not SwiftPM resolution.','source')
    requirements=graph.get('requirements',{});envelope=requirements.get('declarationEnvelopeToolsVersionLowerBound')
    if envelope:check('source.manifestEnvelope.tools',version(envelope)<=version(profile['expectedSwiftVersion']),'Separate package-declaration resolution envelope has known tools lower bound '+envelope+'. This is not the compile-target closure or proof that SwiftPM must evaluate every declared package.','source')
    check('runtime.ios15',profile['iOS15PortComplete'],'Requested iOS15 runtime is not yet ported: Minis/appengine minimum16.0 and iOS16 SwiftUI APIs; the Widget now has a16.0 bundle floor with ActivityKit16.1/16.2 API dispatch.','runtime')
    result['environmentBlocked']=sum(x['status']=='blocked' and x['kind']=='environment' for x in result['checks'])
    result['sourceBlocked']=sum(x['status']=='blocked' and x['kind']=='source' for x in result['checks'])
    result['runtimeBlocked']=sum(x['status']=='blocked' and x['kind']=='runtime' for x in result['checks'])
    result['sourceBuildReady']=False
    return result

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--inspect',action='store_true',help='source/profile metadata only; never launches compiler');p.add_argument('--sdk',type=Path,default=Path(os.environ['SDKROOT']) if os.environ.get('SDKROOT') else None);p.add_argument('--swiftc');p.add_argument('--root',type=Path,default=ROOT);p.add_argument('--source-scope',choices=('all','mainapp','devkit'),default='all',help='report a specific source scope; complete device build always checks all');p.add_argument('--report',type=Path)
    p.add_argument('--profile',choices=tuple(PROFILES),default='dopamine-rootless-clt15.3',help='stock CLT policy or separately reported external Swift5.9.2 project profile')
    a=p.parse_args()
    try:
        value=report(a.root,a.sdk,a.swiftc,a.inspect,source_scope=a.source_scope,profile_name=a.profile);text=json.dumps(value,ensure_ascii=False,indent=2)+'\n'
        if a.report:a.report.parent.mkdir(parents=True,exist_ok=True);a.report.write_text(text)
        print(text,end='');return 0 if a.inspect else 2
    except (OSError,ValueError,KeyError,TypeError) as e:print(json.dumps({'sourceBuildReady':False,'error':str(e)},ensure_ascii=False));return 2
if __name__=='__main__':raise SystemExit(main())
