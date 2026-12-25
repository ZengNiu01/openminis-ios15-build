import Darwin
import Foundation

// apelind is two processes from one executable:
//
// - the launchd job (no arguments): a thin, authenticated proxy, on demand —
//   launchd starts it for a message to its Mach service, and it exits once
//   it has been idle with no connection, request or session work (Proxy,
//   WorkLedger);
// - `apelind-session` (`--session`, a socketpair as descriptor 3): the
//   session host it starts as its child, which owns tasks and workers
//   (SessionHost).

private let executableSuffix = "/usr/libexec/zengniu-minis-devkitd"

// [T-daemon-must-be-root] launcher 若是把 daemon 放进 gui 域、又有可能以登录用户
// 身份跑，就必须先确认自己是 root：否则 posix_spawnattr_set_uid_np 会失败，
// 而 App 会看到一个「连上了但什么都干不了」的假可用状态。宁可立刻退出，
// 让 App 拿到明确的 backendUnavailable。
NSLog("apelind: start uid=%u euid=%u pid=%d", getuid(), geteuid(), getpid())
guard geteuid() == 0 else {
    NSLog("apelind: refusing to run as non-root (uid=%d)", geteuid())
    exit(EX_CONFIG)
}

// No install prefix is written in Swift: the root is whatever this executable
// was started from, and an unrecognised path refuses to start.
guard let ownPath = executablePath(pid: getpid()), ownPath.hasSuffix(executableSuffix) else {
    NSLog("apelind: refusing to start from an unrecognised path")
    exit(EX_CONFIG)
}

private let installRoot: String = {
    let root = String(ownPath.dropLast(executableSuffix.count))
    return root.isEmpty ? "/" : root
}()

if CommandLine.arguments.dropFirst().first == SessionLink.sessionArgument {
    SessionHost(installRoot: installRoot, ownPath: ownPath).run()
} else {
    Proxy(installRoot: installRoot, ownExecutable: ownPath).run()
}
