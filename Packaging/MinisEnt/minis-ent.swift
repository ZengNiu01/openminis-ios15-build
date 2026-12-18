// minis-ent — privileged helper for MinisEnt.app.
//
// Why a native binary and not a shell script: iOS ignores the setuid bit on
// interpreter scripts. A `#!/bin/sh` helper installed 4755 still runs as
// `mobile`, so it cannot write the app bundle under /Applications and the
// switch silently fails. This file is compiled to a real Mach-O, which is the
// only thing the kernel will start with elevated credentials.
//
// Why no PlistBuddy: the helper has to work on every bootstrap we ship for.
// Foundation reads and writes the XML plist that `ldid -e` prints, so the only
// external tool left is ldid itself, and even that is probed for rather than
// assumed to live in one place.
//
// It never trusts its own idea of the current state: every command re-reads the
// binary's entitlements with ldid and reports what is actually there.

import Foundation

// MARK: - Locations

private let workDir = ProcessInfo.processInfo.environment["MINIS_ENT_WORK"]
    ?? "/var/mobile/Library/MinisEnt"

/// The app bundle. roothide redirects package paths through a randomly named
/// `.jbroot-*` directory under Bundle/Application; normal iOS installations
/// also place application bundles inside a UUID-named directory there.
/// Enumerate those layouts instead of assuming the app bundle is directly at
/// `/var/containers/Bundle/Application/ZengniuMinis.app`.
private let appCandidates: [String] = {
    if let override = ProcessInfo.processInfo.environment["MINIS_ENT_APP"] { return [override] }
    var candidates = [
        "/Applications/ZengniuMinis.app",
        "/var/jb/Applications/ZengniuMinis.app",
        "/var/containers/Bundle/Application/ZengniuMinis.app",
    ]
    let root = "/var/containers/Bundle/Application"
    if let entries = try? FileManager.default.contentsOfDirectory(atPath: root) {
        for name in entries.sorted() {
            let base = root + "/" + name
            if name.hasPrefix(".jbroot-") {
                candidates.append(base + "/Applications/ZengniuMinis.app")
                candidates.append(base + "/var/jb/Applications/ZengniuMinis.app")
            } else {
                candidates.append(base + "/ZengniuMinis.app")
            }
        }
    }
    return candidates
}()

private let ldidCandidates: [String] = {
    if let override = ProcessInfo.processInfo.environment["MINIS_ENT_LDID"] { return [override] }
    return [
        "/usr/bin/ldid",
        "/var/jb/usr/bin/ldid",
        "/usr/local/bin/ldid",
        "/var/jb/usr/local/bin/ldid",
        "/opt/homebrew/bin/ldid",
    ]
}()

private let killallCandidates = ["/usr/bin/killall", "/var/jb/usr/bin/killall", "/bin/killall"]

// MARK: - Small process runner

private struct RunResult {
    let code: Int32
    let out: String
    let err: String
    var ok: Bool { code == 0 }
}

/// posix_spawn with stdout/stderr captured through a pipe. Process/NSTask do
/// not exist in the iOS SDK.
private func run(_ path: String, _ args: [String]) -> RunResult {
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { return RunResult(code: -1, out: "", err: "pipe() failed") }

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO)
    posix_spawn_file_actions_adddup2(&actions, fds[1], STDERR_FILENO)
    posix_spawn_file_actions_addclose(&actions, fds[0])
    posix_spawn_file_actions_addclose(&actions, fds[1])

    let argv: [UnsafeMutablePointer<CChar>?] = ([path] + args).map { strdup($0) } + [nil]
    var pid: pid_t = 0
    let spawned = argv.withUnsafeBufferPointer { buffer in
        posix_spawn(&pid, path, &actions, nil,
                    UnsafeMutablePointer(mutating: buffer.baseAddress), environ)
    }
    for pointer in argv where pointer != nil { free(pointer) }
    posix_spawn_file_actions_destroy(&actions)
    close(fds[1])

    guard spawned == 0 else {
        close(fds[0])
        return RunResult(code: spawned, out: "", err: "cannot start \(path) (errno \(spawned))")
    }

    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 8192)
    while true {
        let count = read(fds[0], &buffer, buffer.count)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    close(fds[0])

    var status: Int32 = 0
    waitpid(pid, &status, 0)
    let exitCode = (status & 0x7f) == 0 ? (status >> 8) & 0xff : status
    let text = String(data: data, encoding: .utf8) ?? ""
    // stdout and stderr share one pipe, so the split is by convention: the
    // first line that starts with "error:" is the diagnostic.
    var out = "", err = ""
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
        if line.hasPrefix("error:") { err += line + "\n" } else { out += line + "\n" }
    }
    return RunResult(code: exitCode, out: out, err: err)
}

// MARK: - Output

private func say(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
private func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data(("error: " + text + "\n").utf8))
    exit(1)
}

// MARK: - Tool discovery

private func firstExecutable(_ candidates: [String]) -> String? {
    candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
}

private func locateApp() -> URL {
    // A path recorded at install time, or typed into the panel, is the only
    // source that survives this environment: when a process runs inside an app
    // container, every /Applications probe can be redirected to the bootstrap
    // (or refused outright), so fileExists answers false for paths that dpkg
    // really did write. postinst records the dpkg view while it is still root
    // and unsandboxed.
    let recorded = workDir + "/app.path"
    if let text = try? String(contentsOfFile: recorded, encoding: .utf8) {
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !path.isEmpty, FileManager.default.fileExists(atPath: path + "/ZengniuMinis") {
            return URL(fileURLWithPath: path)
        }
    }
    if let fromDpkg = appBundleFromDpkg(),
       FileManager.default.fileExists(atPath: fromDpkg + "/ZengniuMinis") {
        return URL(fileURLWithPath: fromDpkg)
    }
    for path in appCandidates where FileManager.default.fileExists(atPath: path + "/ZengniuMinis") {
        return URL(fileURLWithPath: path)
    }
    fail("找不到 Minis 应用。已查找：\n" + ([recorded, "dpkg -L com.zengniu.minis.app"] + appCandidates)
        .map { "  " + $0 }.joined(separator: "\n")
         + "\n如果 Minis 安装位置仍不同，把该 .app 目录的完整路径写入 \(recorded) 后重试。")
}

/// Asks dpkg where it put the package. The database itself may be reachable
/// even when the installed path is not visible from this process.
private func appBundleFromDpkg() -> String? {
    guard let dpkg = firstExecutable(["/usr/bin/dpkg", "/var/jb/usr/bin/dpkg", "/bin/dpkg"]) else { return nil }
    let result = run(dpkg, ["-L", "com.zengniu.minis.app"])
    guard result.ok else { return nil }
    for line in result.out.split(separator: "\n") {
        let path = line.trimmingCharacters(in: .whitespaces)
        if path.hasSuffix(".app") { return path }
    }
    return nil
}

private func locateLdid() -> String {
    guard let path = firstExecutable(ldidCandidates) else {
        fail("找不到 ldid。已查找：\n" + ldidCandidates.map { "  " + $0 }.joined(separator: "\n")
             + "\n请确认 ldid 已安装（dpkg -l ldid）。")
    }
    return path
}

// MARK: - Entitlements

/// `ldid -e <binary>` prints the signature's entitlements as an XML plist.
private func readEntitlements(of binary: String, ldid: String) -> [String: Any] {
    let result = run(ldid, ["-e", binary])
    guard result.ok else { fail("ldid -e 失败：\(result.err.isEmpty ? "exit \(result.code)" : result.err)") }
    guard let data = result.out.data(using: .utf8), !data.isEmpty else { return [:] }
    guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
          let dictionary = plist as? [String: Any] else {
        fail("无法解析 \(binary) 的签名权益（ldid -e 的输出不是 plist）")
    }
    return dictionary
}

private func writeEntitlements(_ dictionary: [String: Any], to path: String) {
    guard let data = try? PropertyListSerialization.data(
        fromPropertyList: dictionary, format: .xml, options: 0) else {
        fail("无法序列化权益 plist")
    }
    do {
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    } catch {
        fail("无法写入 \(path)：\(error.localizedDescription)")
    }
}

// MARK: - Backup

private func backupPaths() -> (binary: String, entitlements: String) {
    ("\(workDir)/ZengniuMinis.orig", "\(workDir)/original.entitlements")
}

private func ensureBackup(app: URL, ldid: String) {
    let fm = FileManager.default
    do {
        try fm.createDirectory(atPath: workDir, withIntermediateDirectories: true)
    } catch {
        fail("无法创建 \(workDir)：\(error.localizedDescription)")
    }
    let (backupBinary, backupEntitlements) = backupPaths()
    let binary = app.appendingPathComponent("ZengniuMinis").path

    if !fm.fileExists(atPath: backupBinary) {
        do {
            try fm.copyItem(atPath: binary, toPath: backupBinary)
        } catch {
            fail("无法备份 \(binary)：\(error.localizedDescription)")
        }
        let entitlements = readEntitlements(of: binary, ldid: ldid)
        writeEntitlements(entitlements, to: backupEntitlements)
        say("已备份原始二进制与权益到 \(workDir)")
    }
    if !fm.fileExists(atPath: backupEntitlements) {
        writeEntitlements(readEntitlements(of: backupBinary, ldid: ldid), to: backupEntitlements)
    }
}

// MARK: - Commands

private func respring() {
    say("正在重启桌面，让新签名生效…")
    if let killall = firstExecutable(killallCandidates) {
        _ = run(killall, ["-9", "SpringBoard"])
    } else {
        say("提示：未找到 killall，请手动重启桌面。")
    }
}

private func status(app: URL, ldid: String) {
    let fm = FileManager.default
    let binary = app.appendingPathComponent("ZengniuMinis").path
    let current = readEntitlements(of: binary, ldid: ldid)
    let (backupBinary, _) = backupPaths()

    say("── Minis 签名与权益 ──")
    say(pad("应用路径", 26) + app.path)
    say(pad("helper", 26) + CommandLine.arguments[0])
    say(pad("运行身份", 26) + "uid \(getuid())" + (getuid() == 0 ? "（root）" : "（不是 root，setuid 未生效）"))

    let keys = [
        "platform-application",
        "com.apple.private.security.no-sandbox",
        "com.zengniu.minis.devkit.client",
        "com.apple.private.usernotifications.bundle-identifiers",
        "com.apple.security.exception.mach-lookup.global-name",
    ]
    for key in keys {
        say(pad(key, 26) + (current[key] != nil ? "有" : "无"))
    }

    say("")
    if fm.fileExists(atPath: backupBinary) {
        let same = filesIdentical(binary, backupBinary)
        say(same ? "状态：原始签名（未切换）" : "状态：已重新签名（可用 restore 还原）")
        say("备份：\(backupBinary)")
    } else {
        say("状态：尚未备份（首次切换时会自动备份）")
    }
}

private func pad(_ text: String, _ width: Int) -> String {
    // CJK characters occupy two columns in a terminal; count them as two so
    // the value column lines up for the Chinese labels too.
    var columns = 0
    for scalar in text.unicodeScalars {
        columns += scalar.value > 0x2E80 ? 2 : 1
    }
    return text + String(repeating: " ", count: max(1, width - columns))
}

private func filesIdentical(_ a: String, _ b: String) -> Bool {
    guard let dataA = FileManager.default.contents(atPath: a),
          let dataB = FileManager.default.contents(atPath: b) else { return false }
    return dataA == dataB
}

private func switchOff(_ key: String, label: String, app: URL, ldid: String) {
    let fm = FileManager.default
    ensureBackup(app: app, ldid: ldid)
    let binary = app.appendingPathComponent("ZengniuMinis").path
    let (backupBinary, backupEntitlements) = backupPaths()

    guard var entitlements = plistDictionary(backupEntitlements) else {
        fail("无法读取备份的权益文件 \(backupEntitlements)")
    }
    if entitlements[key] == nil {
        say("\(label) 本来就不在签名里，无需切换。")
        return
    }

    entitlements.removeValue(forKey: key)
    let variant = "\(workDir)/variant.entitlements"
    writeEntitlements(entitlements, to: variant)

    // Keep the pre-switch binary so a half-applied state is recoverable even
    // if the backup snapshot was taken by an older version of this tool.
    let beforeSwitch = "\(workDir)/ZengniuMinis.before-switch"
    try? fm.removeItem(atPath: beforeSwitch)
    try? fm.copyItem(atPath: binary, toPath: beforeSwitch)

    let signed = run(ldid, ["-S" + variant, binary])
    guard signed.ok else {
        fail("ldid 重新签名失败：\(signed.err.isEmpty ? "exit \(signed.code)" : signed.err)\n"
             + "运行 minis-ent restore 还原。")
    }

    // Trust the result, not the request: re-read and confirm the key is gone.
    if readEntitlements(of: binary, ldid: ldid)[key] != nil {
        _ = run(ldid, ["-S" + backupEntitlements, binary])
        fail("重新签名后 \(key) 仍然存在；已回滚。")
    }

    say("已从签名中移除 \(label)")
    say("若 Minis 无法启动，在终端执行：minis-ent restore")
    _ = backupBinary
    respring()
}

private func plistDictionary(_ path: String) -> [String: Any]? {
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
}

private func restore(app: URL, ldid: String) {
    let fm = FileManager.default
    let binary = app.appendingPathComponent("ZengniuMinis").path
    let (backupBinary, _) = backupPaths()
    guard fm.fileExists(atPath: backupBinary) else {
        fail("还没有备份，无可还原。")
    }
    try? fm.removeItem(atPath: binary)
    do {
        try fm.copyItem(atPath: backupBinary, toPath: binary)
    } catch {
        fail("无法还原 \(binary)：\(error.localizedDescription)")
    }
    say("已还原原始签名")
    _ = ldid
    respring()
}

private func usage() {
    say("""
    用法: minis-ent <命令>

      status            显示当前签名带了哪些关键权益
      off platform      移除 platform-application
      off sandbox       移除 no-sandbox
      restore           还原为 deb 安装时的原始签名
      backup            只创建备份，不做修改
    """)
}

// MARK: - Entry point

let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? ""

switch command {
case "status", "backup", "off", "restore":
    let app = locateApp()
    let ldid = locateLdid()
    switch command {
    case "status":
        status(app: app, ldid: ldid)
    case "backup":
        ensureBackup(app: app, ldid: ldid)
        say("备份就绪：\(workDir)")
    case "off":
        switch arguments.count > 1 ? arguments[1] : "" {
        case "platform": switchOff("platform-application", label: "platform-application", app: app, ldid: ldid)
        case "sandbox": switchOff("com.apple.private.security.no-sandbox", label: "no-sandbox", app: app, ldid: ldid)
        case let other: fail("未知选项：\(other)（可用 platform / sandbox）")
        }
    case "restore":
        restore(app: app, ldid: ldid)
    default:
        break
    }
case "", "-h", "--help", "help":
    usage()
default:
    fail("未知命令：\(command)")
}
