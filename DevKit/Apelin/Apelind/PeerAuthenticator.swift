import Darwin
import XPC

/// Decides before the first request is decoded: the audit token's euid (root
/// or mobile), the entitlements, then the executable on disk, which must be a
/// client this package installed and still owned by root or mobile and not
/// writable by anyone else. Require `platform-application` only while the app
/// carries it.
struct PeerAuthenticator {
    private static let requiredEntitlements = [
        AppProtocol.clientEntitlement,
        "com.apple.private.security.no-sandbox",
        "platform-application",
    ]

    let installRoot: String

    /// nil 表示通过；否则是拒绝原因（会被记进 daemon 日志）。
    func rejectionReason(_ connection: xpc_connection_t) -> String? {
        var token = audit_token_t()
        daemonConnectionAuditToken(connection, &token)
        let euid = token.val.1
        let pid = Int32(bitPattern: token.val.5)
        guard pid > 1, euid == 0 || euid == SpawnIdentity.mobile.uid else {
            return "euid=\(euid) pid=\(pid)"
        }
        for key in Self.requiredEntitlements where !hasEntitlement(key, token: &token) {
            return "pid=\(pid) 缺少权益 \(key)"
        }
        guard let path = executablePath(pid: pid) else {
            return "pid=\(pid) 读不到可执行路径"
        }
        guard isKnownClientPath(path) else {
            return "pid=\(pid) 路径不在白名单"
        }
        if let why = executableRejection(path) {
            return "pid=\(pid) \(why)"
        }
        return nil
    }

    /// [T-trollstore-client] 固定安装路径（越狱包）之外，也接受正常 Bundle 安装：
    /// TrollStore 装到 /var/containers/Bundle/Application/<UUID>/，UUID 每次安装
    /// 都不同，只能比后缀。单个请求的信任仍然建立在三个 entitlement 之上 ——
    /// 它们由签名产生，第三方伪造必须改签名；路径只是第二层。
    private func isKnownClientPath(_ path: String) -> Bool {
        let prefix = installRoot == "/" ? "" : installRoot
        if AppProtocol.clientPaths.contains(where: { canonicalPath(prefix + $0) == path }) {
            return true
        }
        return path.hasSuffix(AppProtocol.clientPathSuffix)
    }

    private func executableRejection(_ path: String) -> String? {
        var metadata = stat()
        guard stat(path, &metadata) == 0 else { return "stat 失败" }
        let owner = metadata.st_uid
        guard owner == 0 || owner == SpawnIdentity.mobile.uid else {
            return "属主 uid=\(owner) 不在 {0,501}"
        }
        guard metadata.st_mode & S_IFMT == S_IFREG else { return "不是普通文件" }
        guard metadata.st_mode & S_IXUSR != 0 else { return "owner 不可执行" }
        guard metadata.st_mode & (S_IWGRP | S_IWOTH) == 0 else {
            return "group/other 可写 mode=\(String(metadata.st_mode & 0o777, radix: 8))"
        }
        return nil
    }

    private func hasEntitlement(_ name: String, token: inout audit_token_t) -> Bool {
        guard let value = name.withCString({ daemonCopyEntitlement($0, &token) }) else { return false }
        return xpc_get_type(value) == AppXPC.typeBool && xpc_bool_get_value(value)
    }
}
