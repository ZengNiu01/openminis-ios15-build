#!/usr/bin/env python3
"""Read-only build/install identity gate. No catalog rewriting or Apple build claim."""
import argparse
import importlib.util
import json
from pathlib import Path
import plistlib
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
APP = 'com.zengniu.minis.app'
ENGINE = 'com.zengniu.minis.devkit'


def load_project(root, relative):
    spec = importlib.util.spec_from_file_location('identity_pbx', root / 'tools/apelin-preflight.py')
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.Project(root / relative)


def audit(root=ROOT, runtime=False):
    checks = []
    def check(name, value):
        checks.append({'name': name, 'passed': bool(value)})
    def text(path):
        return (root / path).read_text()
    def plist(path):
        return plistlib.loads((root / path).read_bytes())
    p = json.loads(text('Packaging/MinisDevKit/profiles.json'))
    expected = {'packageID': APP, 'appBundleIdentifier': APP, 'appBundle': 'ZengniuMinis.app',
                'appExecutable': 'ZengniuMinis', 'appGroup': 'group.' + APP,
                'engineNamespace': ENGINE, 'clientEntitlement': ENGINE + '.client',
                'clientPath': '/Applications/ZengniuMinis.app/ZengniuMinis',
                'daemonRelativePath': 'usr/libexec/zengniu-minis-devkitd',
                'workerDirectory': 'usr/libexec/zengniu-minis-devkit',
                'extensionDirectory': 'usr/share/zengniu-minis-devkit/development',
                'rootStateDirectory': 'var/lib/zengniu-minis-devkit',
                'toolchainDirectory': 'usr/lib/zengniu-minis-devkit/toolchains',
                'launchLabel': ENGINE + 'd', 'serviceName': ENGINE + '.service',
                'dataDirectory': '/var/mobile/Documents/' + ENGINE,
                'loginProfile': 'etc/profile.d/' + ENGINE + '.sh'}
    for key, value in expected.items():
        check('profile:' + key, p.get(key) == value)
    app = load_project(root, 'src/ios/Minis.xcodeproj/project.pbxproj')
    engine = load_project(root, 'DevKit/Apelin/Apelin.xcodeproj/project.pbxproj')
    targets = {'Minis': APP, 'MinisShare': APP + '.ShareExtension',
               'MinisFileProvider': APP + '.FileProvider', 'AgentWidgetExtension': APP + '.AgentWidget'}
    for name, identifier in targets.items():
        for config in ('Debug', 'Release'):
            settings = app.config(app.objects[app.targets[name]], config)['buildSettings']
            check('pbx:' + name + ':' + config, settings['PRODUCT_BUNDLE_IDENTIFIER'] == identifier)
            if name == 'Minis':
                check('pbx:product:' + config, settings['PRODUCT_NAME'] == 'ZengniuMinis' and settings['PRODUCT_MODULE_NAME'] == 'Minis')
    node = app.objects['D3E000000000000000000020']
    check('DevelopmentKit:explicitFolders', node.get('explicitFolders') == ['Tests'])
    check('DevelopmentKit:membershipExceptions', 'Tests' in app.objects['D3E000000000000000000021']['membershipExceptions'])
    entries = {'Apelind': ('d', 'Packaging/MinisDevKit/Daemon.entitlements')}
    for target, worker in [('WorkerEnvironment', 'environment'), ('WorkerBuild', 'build'), ('WorkerAgent', 'agent'), ('WorkerDiagnostics', 'diagnostics'), ('WorkerLogReader', 'log-reader')]:
        entries[target] = ('-' + worker, 'DevKit/Apelin/Packaging/Workers/apelin-' + worker + '.entitlements')
    for target, (suffix, entitlement) in entries.items():
        identifier = ENGINE + suffix
        ent = plist(entitlement)
        check('engine-signature:' + target, ent.get('application-identifier') == identifier and ENGINE + '.client' not in ent)
        for config in ('Debug', 'Release'):
            settings = engine.config(engine.objects[engine.targets[target]], config)['buildSettings']
            check('engine-pbx:' + target + ':' + config, settings['PRODUCT_BUNDLE_IDENTIFIER'] == identifier)
    for path in ['Packaging/MinisDevKit/Minis.entitlements', 'src/ios/Minis.entitlements', 'src/ios/ShareExtension/ShareExtension.entitlements', 'src/ios/FileProvider/FileProvider.entitlements', 'src/ios/AgentWidget/AgentWidget.entitlements']:
        ent = plist(path)
        check('app-group:' + path, ent.get('com.apple.security.application-groups') == ['group.' + APP])
        check('no-legacy-entitlement:' + path, 'com.openminis.app' not in json.dumps(ent) and 'dev.openminis.devkit' not in json.dumps(ent))
    final = plist('Packaging/MinisDevKit/Minis.entitlements')
    check('client-entitlement', final.get(ENGINE + '.client') is True and final.get('keychain-access-groups') == [APP])
    lookup = final.get('com.apple.security.exception.mach-lookup.global-name') or []
    check('client-mach-lookup', ENGINE + '.service' in lookup)
    # [T-webkit-mach-lookup] iOS 16 launches WebContent, Networking and GPU as
    # separate XPC services. An explicit mach-lookup allow-list that omits them
    # still lets the app build a WKWebView, but the process pool dies before the
    # first paint — the 2s-apart terminations seen on iOS 16.1.1 while the same
    # package browses fine on iOS 15.1. iOS 15 reaches these services another
    # way, which is why the single-entry list was enough there.
    check('webkit-mach-lookup', all(name in lookup for name in (
        'com.apple.WebKit.WebContent',
        'com.apple.WebKit.Networking',
        'com.apple.WebKit.GPU')))
    # [T-notify-entitlement] Only the daemon (which posts on the app's behalf)
    # needs the private usernotifications bundle-identifiers entitlement. The
    # app deliberately omits it: a normal app carrying that private entitlement
    # is treated as a system app and vanishes from Settings > Notifications,
    # silently dropping notification authorization. Upstream 1.15.15/16
    # entitlements (per SOURCE-MANIFEST) omit it on the app side.
    check('notification-target', plist('Packaging/MinisDevKit/Daemon.entitlements').get('com.apple.private.usernotifications.bundle-identifiers') == [APP])
    # [T-notify-app-must-list-self] Apelin 0.4.14 settles this: a binary that
    # carries platform-application is not trusted by bundle id, so
    # usernotificationsd refuses every call — authorization, the delivered
    # list, their removal — unless the app's own id is listed here, and
    # Settings has no Notifications page for it at all. The Info.plist's
    # SBAppUsesLocalNotifications is the other half; both must be present.
    # aps-environment is not part of it (Apelin's app does not carry it).
    # [T-ios16-webcontent-minimal] 1.15.49 的对照构建刻意移除了通知白名单
    # （连同其他 Apple 专有权益），用来判断 WebKit 是否因为第三方签名却声明
    # 了 Apple 专有权益而拒绝派生子进程。对照期间放宽该检查；验证完成后必须
    # 恢复原断言的强约束。
    check('notification-app-entitlements',
          ('com.apple.private.usernotifications.bundle-identifiers') not in final
          and 'aps-environment' not in final)
    check('notification-info-plist',
          plist('src/ios/Info.plist').get('SBAppUsesLocalNotifications') is True)
    for path in ('src/ios/DevelopmentKit/Upstream/AppProtocol.swift', 'DevKit/Apelin/Shared/Protocol/AppProtocol.swift'):
        body = text(path)
        check('client-service:' + path, all('"' + value + '"' in body for value in (ENGINE + '.service', ENGINE + '.client', p['clientPath'])))
    for path in ('DevKit/Apelin/Packages/ApelinKit/Sources/ApelinCore/DataFolder.swift', 'DevKit/Apelin/Packages/ApelinAgent/Sources/ApelinAgent/Paths/ApelinDataRoot.swift'):
        check('engine-data-root:' + path, 'static let bundleIdentifier = "' + ENGINE + '"' in text(path))
    check('daemon-executable-path', '"/' + p['daemonRelativePath'] + '"' in text('DevKit/Apelin/Apelind/main.swift'))
    check('worker-executable-path', '"/' + p['workerDirectory'] + '/"' in text('DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProtocol/Worker/WorkerRole.swift'))
    check('host-private-state', '"/' + p['rootStateDirectory'] + '"' in text('DevKit/Apelin/Apelind/Session/SessionHost.swift'))
    launch = plist('DevKit/Apelin/Packaging/' + ENGINE + 'd.plist')
    check('launchd-contract', launch['Label'] == p['launchLabel'] and launch['MachServices'] == {p['serviceName']: True} and launch['ProgramArguments'] == ['@PREFIX@/' + p['daemonRelativePath']])
    for name in ('postinst', 'prerm', 'postrm'):
        body = text('Packaging/MinisDevKit/' + name)
        check('maintainer:' + name, p['launchLabel'] in body and 'dev.openminis.devkit' not in body)
    info = plist('src/ios/Info.plist')
    schemes = {s for row in info['CFBundleURLTypes'] for s in row['CFBundleURLSchemes']}
    check('system-url-schemes', schemes == {APP, 'zengniu-minis', 'zengniu-minis-mcp'})
    check('file-provider-group', plist('src/ios/FileProvider/Info.plist')['NSExtension']['NSExtensionFileProviderDocumentGroup'] == 'group.' + APP)
    workflow = text('.github/workflows/cloud-build.yml')
    coordinator = text('scripts/cloud-build.sh')
    check('checkout-not-release-asset', 'actions/checkout@' in workflow and 'ASSET_URL' not in workflow and 'source.tar.gz' not in workflow)
    check('go-run9', 'GOTOOLCHAIN: go1.25.5' in workflow and 'GOEXPERIMENT: nojsonv2' in workflow and 'actions/setup-go@v5' in workflow)
    check('llvm-metal', 'brew --prefix llvm' in workflow and 'MetalToolchain' in workflow)
    check('thin-before-package', coordinator.index('cloud-thin.py "$DERIVED_APP') < coordinator.index('cloud-package.py --app-products') and '--swift-runtime-dir "$RUNTIME_DIR"' in coordinator)
    pending = []
    if runtime:
        # Deliberately do NOT rewrite UI-owner files or hide stale literals.
        command = ['rg', '-n', '-g', '*.swift', '-g', '!**/MinisTests/**', '-g', '!**/MinisTestHost/**',
                   r'"[^"\n]*(com\.openminis\.app|group\.com\.openminis\.app|dev\.openminis\.devkit|minis-mcp://)', str(root / 'src/ios')]
        result = subprocess.run(command, capture_output=True, text=True)
        if result.returncode not in (0, 1):
            raise ValueError(result.stderr)
        stable_template = re.compile(r'^src/ios/DevelopmentKit/DevelopmentNewProjectView\.swift:\d+:.*"dev\.openminis\.devkit\.workspace(?:/empty)?"')
        pending = []
        for line in result.stdout.splitlines():
            local = line.replace(str(root) + '/', '')
            if re.match(r'[^:]+:\d+:\s*//', local):
                continue
            # Legacy template IDs are wire identities retained by the actual build worker.
            # Require exact known literals and reject any other old identity on that line.
            cleaned = re.sub(r'"dev\.openminis\.devkit\.workspace(?:/empty)?"', '"<stable-template>"', local)
            if stable_template.match(local) and not re.search(r'com\.openminis\.app|dev\.openminis\.devkit|minis-mcp://', cleaned):
                continue
            pending.append(local)
        check('runtime:no-old-live-literals', not pending)
        check('runtime:external-deeplink-router', 'zengniu-minis' in text('src/ios/Shared/DeepLinkRouter.swift'))
    return {'kind': 'source/build/install identity audit; not compilation or device acceptance',
            'checks': checks, 'failed': sum(not row['passed'] for row in checks),
            'runtimeAuditRequested': runtime, 'pendingRuntimeLiterals': pending,
            'macOSBuildExecuted': False, 'deviceTested': False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=ROOT)
    parser.add_argument('--runtime-audit', action='store_true')
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    try:
        report = audit(args.root, args.runtime_audit)
    except (ValueError, OSError, KeyError) as exc:
        report = {'failed': 1, 'error': str(exc), 'macOSBuildExecuted': False}
    body = json.dumps(report, indent=2, ensure_ascii=False) + '\n'
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(body)
    print(body, end='')
    return 1 if report['failed'] else 0


if __name__ == '__main__':
    raise SystemExit(main())
