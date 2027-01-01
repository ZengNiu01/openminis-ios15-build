#!/usr/bin/env python3
"""Package successful Xcode device products; never build, install or start services."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import struct
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
EXTENSIONS = {
    'MinisShare.appex': ('com.zengniu.minis.app.ShareExtension', 'MinisShare', 'src/ios/ShareExtension/ShareExtension.entitlements'),
    'AgentWidgetExtension.appex': ('com.zengniu.minis.app.AgentWidget', 'AgentWidgetExtension', 'src/ios/AgentWidget/AgentWidget.entitlements'),
    'MinisFileProvider.appex': ('com.zengniu.minis.app.FileProvider', 'MinisFileProvider', 'src/ios/FileProvider/FileProvider.entitlements'),
}
WORKERS = ['apelin-environment', 'apelin-build', 'apelin-agent', 'apelin-diagnostics', 'apelin-log-reader']
MAGICS = {b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca', b'\xca\xfe\xba\xbf', b'\xbf\xba\xfe\xca', b'\xce\xfa\xed\xfe', b'\xfe\xed\xfa\xce'}
MINIMUM_IOS = os.environ.get('CLOUD_MINIMUM_IOS', '15.0')
if MINIMUM_IOS not in ('15.0', '16.0'):
    raise ValueError('CLOUD_MINIMUM_IOS must be 15.0 or 16.0')
DEPENDENCIES = 'firmware (>= %s), uikittools, launchctl, wiki.qaq.irisin (>= 4.7.3), wiki.qaq.fila, wiki.qaq.ighostvt (>= 1.6.19), com.icli.icli (>= 0.11.0)' % MINIMUM_IOS

class PackageError(ValueError):
    pass

def require(ok, message):
    if not ok:
        raise PackageError(message)

def run(command):
    result = subprocess.run([str(x) for x in command], capture_output=True)
    if result.returncode:
        raise PackageError('Command failed: %s\n%s' % (command[0], result.stderr.decode(errors='replace')[-3000:]))
    return result.stdout

def sha(path):
    h = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()

def files(root):
    require(root.is_dir() and not root.is_symlink(), 'Expected directory: ' + str(root))
    result = []
    for base, dirs, names in os.walk(root, followlinks=False):
        for name in dirs + names:
            p = Path(base) / name
            require(not p.is_symlink() and (p.is_file() or p.is_dir()), 'Symlink/special file rejected: ' + str(p))
            if p.is_file():
                result.append(p)
    return sorted(result)

def inventory(root):
    return {p.relative_to(root).as_posix(): sha(p) for p in files(root)}

def plist(path):
    require(path.is_file() and not path.is_symlink(), 'Missing plist: ' + str(path))
    return plistlib.loads(path.read_bytes())

def dyld_module():
    path = ROOT / 'tools/devkit-dyld.py'
    require(path.is_file(), 'Required repository dependency missing: ' + str(path))
    spec = importlib.util.spec_from_file_location('cloud_package_dyld', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

def image(path, kind=None):
    """Validate load commands via shared audit plus actual mapped __TEXT bytes."""
    require(path.is_file() and not path.is_symlink(), 'Expected regular Mach-O file: ' + str(path))
    info = dyld_module().read_image(path, MINIMUM_IOS)
    require(kind is None or info['kind'] == kind, 'Wrong Mach-O file type: ' + str(path))
    data = path.read_bytes()
    _, _, subtype, _, count, size, _, _ = struct.unpack_from('<8I', data)
    require(subtype & 0xffffff in (0, 2), 'Unsupported arm64 CPU subtype: ' + str(path))
    cursor = 32
    text = False
    for _ in range(count):
        cmd, length = struct.unpack_from('<II', data, cursor)
        if cmd == 0x19:
            require(length >= 72, 'Truncated segment: ' + str(path))
            segname, vmaddr, vmsize, offset, size, maxprot, prot, nsects, flags = struct.unpack_from('<16s4Q4I', data, cursor + 8)
            require(length == 72 + 80 * nsects and offset + size <= len(data), 'Invalid segment bounds: ' + str(path))
            if segname.rstrip(b'\0') == b'__TEXT' and prot & 4 and size > 32:
                text = True
        cursor += length
    require(text, 'No executable __TEXT segment (header-only fixture rejected): ' + str(path))
    for value in info['rpaths'] + info['installNames'] + [x['name'] for x in info['loads']]:
        require('libvroot' not in value and '/.jbroot-' not in value and '/private/preboot/' not in value,
                'Unreviewed virtual/random bootstrap path: ' + value)
    return info

def validate_app(app, profile):
    files(app)
    if MINIMUM_IOS == '15.0':
        for bundle in [app] + sorted(app.rglob('*.appex')):
            metadata = plist(bundle / 'Info.plist')
            declared = metadata.get('MinimumOSVersion')
            require(isinstance(declared, str) and dyld_module().version(declared) <= dyld_module().version(MINIMUM_IOS), 'Bundle declares a newer minimum OS: ' + str(bundle))
    require(app.name == profile['appBundle'] == 'ZengniuMinis.app', 'Expected ZengniuMinis.app')
    main = plist(app / 'Info.plist')
    require(main.get('CFBundleIdentifier') == profile['appBundleIdentifier'] == 'com.zengniu.minis.app'
            and main.get('CFBundleExecutable') == profile['appExecutable'] == 'ZengniuMinis', 'App identity mismatch')
    require(main.get('CFBundleShortVersionString') and main.get('CFBundleVersion'), 'Missing app version/build')
    require((app / 'PlugIns').is_dir(), 'Missing PlugIns')
    require({p.name for p in (app / 'PlugIns').iterdir()} == set(EXTENSIONS), 'Exact three reviewed appex required')
    require({p.relative_to(app).as_posix() for p in app.rglob('*.appex')} == {'PlugIns/' + n for n in EXTENSIONS}, 'Unexpected nested appex')
    require(not list(app.rglob('*.app')), 'Unexpected nested app')
    entries = {app / 'ZengniuMinis': ROOT / 'Packaging/MinisDevKit/Minis.entitlements'}
    for name, (identifier, executable, ent) in EXTENSIONS.items():
        folder = app / 'PlugIns' / name
        ext = plist(folder / 'Info.plist')
        require(ext.get('CFBundleIdentifier') == identifier and ext.get('CFBundleExecutable') == executable,
                'Extension identity/executable mismatch: ' + name)
        require(all(ext.get(k) == main[k] for k in ('CFBundleVersion', 'CFBundleShortVersionString')), 'Extension version mismatch: ' + name)
        entries[folder / executable] = ROOT / ent
    for p in entries:
        image(p, 2)
    for framework in app.rglob('*.framework'):
        metadata = plist(framework / 'Info.plist')
        executable = metadata.get('CFBundleExecutable')
        require(isinstance(executable, str) and re.fullmatch(r'[A-Za-z0-9_.+-]+', executable) is not None
                and executable not in ('.', '..') and metadata.get('CFBundleIdentifier'), 'Framework identity/executable missing: ' + str(framework))
        image(framework / executable, 6)
    for p in files(app):
        if p.suffix == '.dylib':
            image(p, 6)
        with p.open('rb') as stream:
            magic = stream.read(4)
        if magic in MAGICS:
            info = image(p)
            require(info['kind'] != 2 or p in entries, 'Unreviewed executable in app: ' + str(p))
    return entries

def xcresult(path):
    require(path.is_dir() and path.suffix == '.xcresult', 'Explicit successful .xcresult required: ' + str(path))
    # Xcode 16+ public summary. Fail closed on older schemas; never infer success from a log marker.
    summary = json.loads(run(['xcrun', 'xcresulttool', 'get', 'build-results', '--path', path]))
    require(summary.get('status') == 'succeeded' and summary.get('errorCount') == 0,
            'xcresult does not establish successful Xcode build: ' + str(path))
    return {'path': str(path), 'summary': summary, 'files': inventory(path)}

def profile_data():
    p = json.loads((ROOT / 'Packaging/MinisDevKit/profiles.json').read_text())
    require(p['schemaVersion'] == 1 and p['packageID'] == 'com.zengniu.minis.app', 'Profile schema/package mismatch')
    require(p['workerExecutables'] == WORKERS and p['daemonRelativePath'] == 'usr/libexec/zengniu-minis-devkitd'
            and p['daemonExecutable'] == 'zengniu-minis-devkitd' and p['workerDirectory'] == 'usr/libexec/zengniu-minis-devkit'
            and p['extensionDirectory'] == 'usr/share/zengniu-minis-devkit/development', 'Engine layout contract changed')
    require(p['bootstrapProfiles'] == {'rootless': {'prefix': '/var/jb', 'architecture': 'iphoneos-arm64'},
                                     'roothide': {'prefix': '', 'architecture': 'iphoneos-arm64e'}}, 'Bootstrap contract changed')
    require(p['launchLabel'] == 'com.zengniu.minis.devkitd' and p['serviceName'] == 'com.zengniu.minis.devkit.service', 'Service contract changed')
    return p

def copy(src, dst):
    if src.is_dir():
        files(src)
        shutil.copytree(src, dst)
    else:
        require(src.is_file() and not src.is_symlink(), 'Missing regular input: ' + str(src))
        shutil.copy2(src, dst)

def sign(path, entitlements, ldid):
    expected = plist(entitlements)
    run([ldid, '-S' + str(entitlements), path])
    actual = plistlib.loads(run([ldid, '-e', path]))
    require(actual == expected, 'ldid entitlement read-back mismatch: ' + str(path))

def deb_inventory(artifact, dpkg_deb='dpkg-deb', control=False):
    result = {}
    # Bound memory even for multi-GB app archives; stderr cannot fill a pipe.
    with tempfile.TemporaryFile() as errors:
        process = subprocess.Popen([str(dpkg_deb), '--ctrl-tarfile' if control else '--fsys-tarfile', str(artifact)], stdout=subprocess.PIPE, stderr=errors)
        try:
            with tarfile.open(fileobj=process.stdout, mode='r|*') as archive:
                for member in archive:
                    name = member.name.removeprefix('./')
                    require(not Path(name).is_absolute() and '..' not in Path(name).parts, 'Unsafe DEB member: ' + name)
                    if member.isdir():
                        continue
                    require(member.isfile() and name not in result, 'Duplicate or nonregular DEB member: ' + name)
                    stream = archive.extractfile(member)
                    h = hashlib.sha256()
                    for block in iter(lambda: stream.read(1024 * 1024), b''):
                        h.update(block)
                    result[name] = h.hexdigest()
            # Consume tar record padding before wait, so the writer cannot block.
            for block in iter(lambda: process.stdout.read(1024 * 1024), b''):
                pass
            require(process.wait() == 0, 'dpkg archive streaming failed: ' + str(artifact))
        finally:
            process.stdout.close()
            if process.poll() is None:
                process.kill()
            process.wait()
    return result

def isolated_layout(paths, profile, prefix):
    """No device-global aliases or original Minis-owned files may be shipped."""
    base = prefix.lstrip('/') + ('/' if prefix else '')
    directories = ['Applications/' + profile['appBundle'] + '/', profile['workerDirectory'] + '/', profile['extensionDirectory'] + '/']
    exact = {profile['daemonRelativePath'], profile['loginProfile'],
             'Library/LaunchDaemons/' + profile['launchLabel'] + '.plist'}
    for path in paths:
        require(path.startswith(base), 'Payload escapes bootstrap prefix: ' + path)
        relative = path[len(base):]
        require(relative in exact or any(relative.startswith(folder) for folder in directories),
                'Unreviewed/colliding installation path: ' + path)
    return {'isolatedInstallLayoutVerified': True, 'deviceGlobalCommandAliases': [],
            'packageID': profile['packageID'], 'appBundle': profile['appBundle']}


def normalize(root):
    root.chmod(0o755)
    for base, dirs, names in os.walk(root):
        for name in dirs:
            (Path(base) / name).chmod(0o755)
        for name in names:
            p = Path(base) / name
            with p.open('rb') as stream:
                macho = stream.read(4) in MAGICS
            p.chmod(0o755 if macho or p.stat().st_mode & 0o111 else 0o644)

def package(args):
    require(platform.system() == 'Darwin', 'Production packaging requires macOS/Xcode; Linux is for mock tests only')
    require(re.fullmatch(r'[0-9][0-9A-Za-z.+~:]*', args.version) is not None, 'Invalid Debian version')
    p = profile_data()
    app_products = args.app_products_dir.resolve(strict=True)
    app = app_products / p['appBundle']
    app_entries = validate_app(app, p)
    require(plist(app / 'Info.plist').get('CFBundleShortVersionString') == args.version,
            'App display version must exactly match Debian package version: ' + args.version)
    evidence = {'app': xcresult(args.app_xcresult.resolve(strict=True)) if args.app_xcresult else {'compilationSucceededVerified': False, 'reason': 'Coordinator must gate invocation on successful xcodebuild'}}
    sources = {'app': inventory(app)}
    inputs = [app_products, ROOT / 'scripts', ROOT / 'tools', ROOT / 'Packaging', ROOT / 'DevKit']
    if args.app_xcresult:
        inputs.append(args.app_xcresult.resolve())
    if args.format == 'deb':
        require(args.engine_products_dir and args.bootstrap, 'DEB requires --engine-products and --bootstrap')
        engines = args.engine_products_dir.resolve(strict=True)
        if args.swift_runtime_dir:
            runtime = args.swift_runtime_dir.resolve(strict=True)
        else:
            swiftc = Path(run(['xcrun', '--sdk', 'iphoneos', '--find', 'swiftc']).decode().strip())
            candidates = sorted((swiftc.parent.parent / 'lib').glob('swift-*/iphoneos/libswiftCompatibilitySpan.dylib'))
            require(len(candidates) == 1, 'Need exactly one toolchain CompatibilitySpan dylib; pass --swift-runtime-dir explicitly')
            runtime = candidates[0].parent.resolve(strict=True)
        inputs += [engines, runtime]
        if args.engine_xcresult:
            inputs.append(args.engine_xcresult.resolve())
        evidence['engine'] = xcresult(args.engine_xcresult.resolve(strict=True)) if args.engine_xcresult else {'compilationSucceededVerified': False, 'reason': 'Coordinator must gate invocation on successful xcodebuild'}
        engine_names = ['apelind'] + WORKERS
        for name in engine_names:
            image(engines / name, 2)
        resources = sorted(engines.glob('*.bundle')) + sorted(engines.glob('*.framework'))
        require((engines / 'kwwk_KWWKAI.bundle/Info.plist').is_file(), 'Missing worker kwwk_KWWKAI.bundle')
        libraries = sorted(engines.glob('*.dylib')) + (sorted(runtime.glob('*.dylib')) if args.swift_runtime_dir else [runtime / 'libswiftCompatibilitySpan.dylib'])
        require(any(x.name == 'libswiftCompatibilitySpan.dylib' for x in libraries), 'Runtime directory lacks libswiftCompatibilitySpan.dylib')
        require(len({x.name for x in libraries}) == len(libraries), 'Duplicate engine/runtime dylib names; supply an unambiguous runtime directory')
        sources['engine'] = {name: sha(engines / name) for name in engine_names}
        sources['workerResources'] = {x.name: inventory(x) for x in resources}
        sources['runtime'] = {x.name: sha(x) for x in libraries}
        for lib in libraries:
            image(lib, 6)
        require('/usr/lib/swift/libswiftCompatibilitySpan.dylib' in image(runtime / 'libswiftCompatibilitySpan.dylib', 6)['installNames'], 'Wrong Swift runtime install name')
    else:
        require(not any((args.engine_products_dir, args.engine_xcresult, args.swift_runtime_dir, args.bootstrap)), 'unsigned-app-tar accepts app inputs only')
    output = args.output.resolve()
    require(not any(output == x or output.is_relative_to(x) or x.is_relative_to(output) for x in inputs), 'Output overlaps repository or build inputs')
    require(not output.exists() or (output.is_dir() and not any(output.iterdir())), 'Output must be absent or an empty directory')
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.cloud-package-', dir=output.parent) as tmp:
        work = Path(tmp)
        publish = work / 'publish'
        publish.mkdir()
        root = work / 'payload'
        root.mkdir()
        if args.format == 'unsigned-app-tar':
            dest = root / 'Applications/ZengniuMinis.app'
            dest.parent.mkdir()
            copy(app, dest)
            for item in sorted(dest.rglob('*'), key=lambda x: len(x.parts), reverse=True):
                if item.name == '_CodeSignature' and item.is_dir():
                    shutil.rmtree(item)
                elif item.name == 'embedded.mobileprovision' and item.is_file():
                    item.unlink()
            for item in files(dest):
                with item.open('rb') as stream:
                    magic = stream.read(4)
                if magic in MAGICS:
                    data = item.read_bytes()
                    cursor = 32
                    signed_image = False
                    for _ in range(struct.unpack_from('<I', data, 16)[0]):
                        command, length = struct.unpack_from('<II', data, cursor)
                        signed_image |= command == 0x1d
                        cursor += length
                    if signed_image:
                        run(['codesign', '--remove-signature', item])
                    image(item)
            audit = dyld_module().audit_payload(root, '', MINIMUM_IOS)
            artifact = publish / ('ZengniuMinis-' + args.version + '-unsigned-app.tar.gz')
            with tarfile.open(artifact, 'w:gz') as archive:
                archive.add(dest, arcname='ZengniuMinis.app')
            signing = False
        else:
            require(shutil.which(args.ldid) and shutil.which(args.dpkg_deb), 'ldid and dpkg-deb must be installed')
            flavor = p['bootstrapProfiles'][args.bootstrap]
            prefix = flavor['prefix']
            installed = root / prefix.lstrip('/')
            installed.mkdir(parents=True, exist_ok=True)
            dest = installed / 'Applications/ZengniuMinis.app'
            dest.parent.mkdir()
            copy(app, dest)
            # The app/appex and the service executables have separate runpaths.
            # Supply the reviewed compiler back-deployment library to both.
            for library in libraries:
                if library.name.startswith('libswiftCompatibility'):
                    app_library = dest / 'Frameworks' / library.name
                    app_library.parent.mkdir(parents=True, exist_ok=True)
                    if app_library.exists():
                        require(sha(app_library) == sha(library), 'Conflicting app/engine Swift compatibility runtime: ' + library.name)
                    else:
                        copy(library, app_library)
            daemon = installed / p['daemonRelativePath']
            daemon.parent.mkdir(parents=True)
            copy(engines / 'apelind', daemon)
            workers = installed / p['workerDirectory']
            workers.mkdir()
            for name in WORKERS:
                copy(engines / name, workers / name)
            for source in resources + libraries:
                copy(source, workers / source.name)
            development = ROOT / 'DevKit/Apelin/Extensions/Development'
            target = installed / p['extensionDirectory']
            target.mkdir(parents=True)
            count = 0
            for extension in sorted(development.iterdir()):
                if extension.is_dir() and (extension / 'manifest.json').is_file():
                    copy(extension, target / extension.name)
                    count += 1
            require(count > 0, 'No development extension manifests')
            login = ROOT / 'DevKit/Apelin/Packaging/profile.d/com.zengniu.minis.devkit.sh'
            run(['/bin/sh', '-n', login])
            login_dest = installed / 'etc/profile.d' / login.name
            login_dest.parent.mkdir(parents=True)
            copy(login, login_dest)
            launch_text = (ROOT / 'DevKit/Apelin/Packaging/com.zengniu.minis.devkitd.plist').read_text().replace('@PREFIX@', prefix)
            launch = plistlib.loads(launch_text.encode())
            require(launch['Label'] == p['launchLabel'] and launch['MachServices'] == {p['serviceName']: True}
                    and launch['ProgramArguments'] == [prefix + '/' + p['daemonRelativePath']], 'Launch contract mismatch')
            launch_dir = installed / 'Library/LaunchDaemons'
            launch_dir.mkdir(parents=True)
            (launch_dir / (p['launchLabel'] + '.plist')).write_bytes(plistlib.dumps(launch))
            debian = root / 'DEBIAN'
            debian.mkdir()
            (debian / 'control').write_text('Package: %s\nName: Minis-曾牛牛\nVersion: %s\nArchitecture: %s\nMaintainer: Minis cloud build\nSection: Development\nPriority: optional\nIcon: https://gcore.jsdelivr.net/gh/ZengNiu01/openminis-ios15-build@318484bc6b6c22d3da28928396ceec6dc9f0c210/assets/branding/minis-cow-package-icon.png\nDepends: %s\nDescription: Minis and isolated development engine\n' % (p['packageID'], args.version, flavor['architecture'], DEPENDENCIES))
            for name in ('postinst', 'prerm', 'postrm'):
                text = (ROOT / 'Packaging/MinisDevKit' / name).read_text().replace('@PREFIX@', prefix)
                require(re.search(r'@[A-Z_]+@', text) is None, 'Unresolved maintainer placeholder')
                script = debian / name
                script.write_text(text)
                script.chmod(0o755)
                run(['/bin/sh', '-n', script])  # Parse only. NEVER run installer scripts.
            # Xcode signatures/provisioning no longer describe the thinned images.
            # Remove only staged metadata; submitted products remain unchanged.
            for item in sorted(dest.rglob('*'), key=lambda x: len(x.parts), reverse=True):
                if item.name == '_CodeSignature' and item.is_dir():
                    shutil.rmtree(item)
                elif item.name == 'embedded.mobileprovision' and item.is_file():
                    item.unlink()
            empty = work / 'empty.plist'
            empty.write_bytes(plistlib.dumps({}))
            ent_map = {dest / source.relative_to(app): ent for source, ent in app_entries.items()}
            ent_map[daemon] = ROOT / 'Packaging/MinisDevKit/Daemon.entitlements'
            ent_map.update({workers / name: ROOT / ('DevKit/Apelin/Packaging/Workers/' + name + '.entitlements') for name in WORKERS})
            signed = []
            normalize(root)
            # Libraries/frameworks first, then nested appex/engine entries; the
            # outer app executable is ALWAYS last, after every byte mutation.
            for item in sorted(files(root), key=lambda x: (x in ent_map, x == dest / p['appExecutable'], -len(x.parts), str(x))):
                with item.open('rb') as stream:
                    magic = stream.read(4)
                if magic in MAGICS:
                    info = image(item)
                    require(info['kind'] != 2 or item in ent_map, 'Unreviewed installed executable: ' + str(item))
                    ent = ent_map.get(item, empty)
                    sign(item, ent, args.ldid)
                    image(item)
                    signed.append({'path': item.relative_to(root).as_posix(), 'entitlements': plist(ent), 'sha256': sha(item)})
            # Read every image back AGAIN after all signing; catches side effects on earlier files.
            for row in signed:
                item = root / row['path']
                require(sha(item) == row['sha256'] and plistlib.loads(run([args.ldid, '-e', item])) == row['entitlements'], 'Final signed payload changed')
            audit = dyld_module().audit_payload(root, prefix, MINIMUM_IOS)
            artifact = publish / ('%s_%s_%s.deb' % (p['packageID'], args.version, flavor['architecture']))
            run([args.dpkg_deb, '--root-owner-group', '-Zgzip', '--build', root, artifact])
            for key, expected in [('Package', p['packageID']), ('Version', args.version), ('Architecture', flavor['architecture'])]:
                require(run([args.dpkg_deb, '-f', artifact, key]).decode().strip() == expected, 'DEB metadata mismatch: ' + key)
            # Read actual dpkg data archive without extracting ownership or mtimes.
            # This verifies every byte and rejects duplicate/symlink/special entries.
            expected_files = {k: v for k, v in inventory(root).items() if not k.startswith('DEBIAN/')}
            payload = deb_inventory(artifact, args.dpkg_deb)
            require(payload == expected_files, 'DEB payload differs from staged signed tree')
            layout_audit = isolated_layout(payload, p, prefix)
            require(not run([args.dpkg_deb, '-f', artifact, 'Conflicts', 'Replaces']).strip(),
                    'Independent package must not conflict with or replace another package')
            signing = True
        require(inventory(app) == sources['app'], 'App changed during packaging')
        if args.format == 'deb':
            require({name: sha(engines / name) for name in engine_names} == sources['engine']
                    and {x.name: inventory(x) for x in resources} == sources['workerResources']
                    and {x.name: sha(x) for x in libraries} == sources['runtime'], 'Engine inputs changed during packaging')
        report = {'schemaVersion': 1, 'format': args.format, 'bootstrap': args.bootstrap,
                  'minimumIOS': MINIMUM_IOS, 'artifact': artifact.name, 'sha256': sha(artifact), 'xcodeEvidence': evidence,
                  'inputSHA256': sources, 'signedEntitlementsReadBack': signing, 'dyldAudit': audit,
                  'installedOrExecuted': False, 'macOSBuildExecutedByPackager': False,
                  'deviceValidated': False, 'provenanceAuthenticated': False}
        if signing:
            report['signedImages'] = signed
            report['identity'] = layout_audit
        (publish / 'cloud-package-report.json').write_text(json.dumps(report, indent=2) + '\n')
        os.replace(publish, output)
    return report

def dispatch(args):
    if args.bootstrap != 'both':
        return package(args)
    require(args.format == 'deb', '--bootstrap both requires DEB format')
    output = args.output.resolve()
    require(not output.exists() or (output.is_dir() and not any(output.iterdir())), 'Output must be absent or empty')
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.cloud-both-', dir=output.parent) as temporary:
        publish = Path(temporary) / 'publish'
        publish.mkdir()
        reports = []
        for flavor in ('rootless', 'roothide'):
            child = argparse.Namespace(**vars(args))
            child.bootstrap = flavor
            child.output = Path(temporary) / flavor
            reports.append(package(child))
            for item in child.output.iterdir():
                name = ('cloud-package-' + flavor + '-report.json') if item.name == 'cloud-package-report.json' else item.name
                shutil.move(str(item), publish / name)
        report = {'schemaVersion': 1, 'bootstrap': 'both', 'packages': reports, 'installedOrExecuted': False, 'deviceValidated': False}
        (publish / 'cloud-package-report.json').write_text(json.dumps(report, indent=2) + '\n')
        os.replace(publish, output)
    return report

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--format', choices=('deb', 'unsigned-app-tar'), default='deb')
    parser.add_argument('--app-products', '--app-products-dir', dest='app_products_dir', type=Path, required=True)
    parser.add_argument('--app-xcresult', type=Path)
    parser.add_argument('--engine-products', '--engine-products-dir', dest='engine_products_dir', type=Path)
    parser.add_argument('--engine-xcresult', type=Path)
    parser.add_argument('--swift-runtime-dir', type=Path)
    parser.add_argument('--bootstrap', choices=('rootless', 'roothide', 'both'))
    parser.add_argument('--version', required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--ldid', default='ldid')
    parser.add_argument('--dpkg-deb', default='dpkg-deb')
    args = parser.parse_args()
    try:
        print(json.dumps(dispatch(args), indent=2))
        return 0
    except (OSError, ValueError, KeyError, TypeError, struct.error) as exc:
        print(json.dumps({'ok': False, 'artifactPublished': False, 'error': str(exc)}))
        return 2

if __name__ == '__main__':
    raise SystemExit(main())
