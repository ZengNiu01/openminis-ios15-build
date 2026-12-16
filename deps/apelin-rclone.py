#!/usr/bin/env python3
"""Build ONE rclone+Tailscale iOS c-archive natively; create device XCFramework."""
import argparse,hashlib,importlib.util,json,os,plistlib,re,shlex,shutil,subprocess,sys,tempfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
class BuildError(ValueError):pass

def need(ok,message):
    if not ok:raise BuildError(message)

def sha(p):
    with Path(p).open('rb') as f:return hashlib.file_digest(f,'sha256').hexdigest()

def plan(args):
    need(re.fullmatch(r'(15|16|17|18|26|27)\.[0-9]+(?:\.[0-9]+)?',args.minimum),'Unsupported deployment target')
    src=ROOT/'deps/rclone-mobile'
    need((src/'go.mod').is_file() and (src/'go.sum').is_file(),'Missing fixed rclone module source/lockfile')
    go_mod=(src/'go.mod').read_text()
    need('go 1.25.5' in go_mod,'Review changed Go toolchain requirement before building')
    need(all(re.fullmatch(r'[A-Za-z0-9_]+',x) for x in args.tags.split(',') if x),'Invalid Go build tags')
    need('ts_omit_acme' not in args.tags.split(','),'ts_omit_acme breaks the linked tsnet module')
    cc=shlex.split(args.cc)
    need(cc and not any('\x00' in x or '\n' in x for x in cc),'Invalid CC')
    flags=['-target','arm64-apple-ios'+args.minimum,'-isysroot',str(args.sdk)]
    output=args.work/'device/librclone.a'
    env={'CGO_ENABLED':'1','GOOS':'ios','GOARCH':'arm64','GOTOOLCHAIN':'local','CC':shlex.join(cc+flags),'GOPROXY':'https://proxy.golang.org,direct' if args.allow_network else 'off','GOSUMDB':'sum.golang.org' if args.allow_network else 'off'}
    command=[args.go,'build','-mod=readonly','-buildmode=c-archive','-trimpath','-ldflags=-s -w']
    if args.tags:command+=['-tags',args.tags]
    command+=['-o',str(output),'./librclone']
    return {'schemaVersion':1,'mode':'plan','buildPerformed':False,'buildSucceeded':False,'source':str(src),'sourceInputs':{'go.mod':sha(src/'go.mod'),'go.sum':sha(src/'go.sum')},'environment':env,'argv':command,'output':str(output),'xcframework':str(ROOT/'deps/frameworks/Rclone.xcframework'),'networkAllowed':args.allow_network}

def run(argv,cwd,env):
    p=subprocess.run(argv,cwd=cwd,env=env,check=False)
    need(p.returncode==0,'Command failed ('+str(p.returncode)+'): '+shlex.join(argv))

def build(args):
    p=plan(args)
    need(sys.platform=='darwin' and os.uname().machine in ('arm64','aarch64'),'Actual build requires native Darwin arm64 Python, not Alpine iSH')
    os_info=plistlib.loads(Path('/System/Library/CoreServices/SystemVersion.plist').read_bytes())
    need(os_info.get('ProductName') in ('iPhone OS','iOS','iPadOS'),'Actual build requires iOS/iPadOS')
    sdk=args.sdk.resolve();need((sdk/'SDKSettings.plist').is_file(),'SDKROOT must identify actual iPhoneOS SDK')
    sdk_info=plistlib.loads((sdk/'SDKSettings.plist').read_bytes());need(sdk_info.get('CanonicalName','').startswith('iphoneos'),'Simulator/macOS SDK is not accepted')
    need(shutil.which(args.go) is not None,'Missing native Go 1.25.5+; no automatic download')
    ver=subprocess.run([args.go,'version'],capture_output=True,text=True,check=True).stdout
    v=re.search(r'go(\d+)\.(\d+)(?:\.(\d+))?',ver);need(v is not None and tuple(int(x or 0) for x in v.groups())>=(1,25,5),'Need Go1.25.5+')
    output=ROOT/'deps/frameworks/Rclone.xcframework'
    need(not output.exists() and not output.is_symlink(),'Output already exists; no stale overwrite')
    args.work=args.work.resolve();need(not args.work.exists(),'Use a fresh --work directory')
    args.work.mkdir(parents=True);p=plan(args);src=Path(p['source'])
    env={k:v for k,v in os.environ.items() if k in ('PATH','HOME','TMPDIR','GOMODCACHE','GOCACHE','GOROOT','LANG')};env.update(p['environment'])
    run(p['argv'],src,env)
    archive=Path(p['output']);header=archive.with_suffix('.h')
    need(archive.is_file() and header.is_file(),'Go omitted c-archive/header output')
    spec=importlib.util.spec_from_file_location('native_archive',ROOT/'deps/apelin-native.py');native=importlib.util.module_from_spec(spec);spec.loader.exec_module(native)
    # Same production validator as iSH: actual iOS arm64 Mach-O members required.
    native.validate_archive(archive)
    need('Rclone' in header.read_text() or 'rclone' in header.read_text(),'Generated C header does not declare rclone bridge')
    need(p['sourceInputs']==plan(args)['sourceInputs'],'Module lockfile changed during build')
    output.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.rclone-',dir=output.parent) as temporary:
        staging=Path(temporary)/'Rclone.xcframework';slice=staging/'ios-arm64';(slice/'Headers').mkdir(parents=True)
        shutil.copy2(archive,slice/'librclone.a');shutil.copy2(header,slice/'Headers/librclone.h')
        info={'CFBundlePackageType':'XFWK','XCFrameworkFormatVersion':'1.0','AvailableLibraries':[{'LibraryIdentifier':'ios-arm64','LibraryPath':'librclone.a','HeadersPath':'Headers','SupportedArchitectures':['arm64'],'SupportedPlatform':'ios'}]}
        (staging/'Info.plist').write_bytes(plistlib.dumps(info));staging.rename(output)
    return {'schemaVersion':1,'buildPerformed':True,'buildSucceeded':True,'kind':'rclone-dependency-only','fullMinisBuilt':False,'sourceInputs':p['sourceInputs'],'goVersion':ver.strip(),'sdkSettingsSha256':sha(sdk/'SDKSettings.plist'),'archiveSha256':sha(output/'ios-arm64/librclone.a'),'headerSha256':sha(output/'ios-arm64/Headers/librclone.h'),'output':str(output),'signed':False,'installed':False}

def main():
    p=argparse.ArgumentParser(description=__doc__);mode=p.add_mutually_exclusive_group(required=True);mode.add_argument('--plan',action='store_true');mode.add_argument('--build',action='store_true')
    p.add_argument('--sdk',type=Path,default=Path(os.environ.get('SDKROOT','/SDKROOT_REQUIRED')));p.add_argument('--cc',default=os.environ.get('CC','clang'));p.add_argument('--go',default='go');p.add_argument('--minimum',default='16.0');p.add_argument('--tags',default='ts_omit_logtail,ts_omit_portmapper');p.add_argument('--allow-network',action='store_true');p.add_argument('--work',type=Path,default=ROOT/'deps/.apelin-rclone')
    a=p.parse_args()
    try:print(json.dumps(build(a) if a.build else plan(a),indent=2));return 0
    except (BuildError,OSError,ValueError,AttributeError,subprocess.SubprocessError) as e:print(json.dumps({'buildPerformed':False,'buildSucceeded':False,'error':str(e)}),file=sys.stderr);return 2
if __name__=='__main__':raise SystemExit(main())
