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

    func authenticate(_ connection: xpc_connection_t) -> Bool {
        var token = audit_token_t()
        daemonConnectionAuditToken(connection, &token)
        let euid = token.val.1
        let pid = Int32(bitPattern: token.val.5)
        guard pid > 1, euid == 0 || euid == SpawnIdentity.mobile.uid,
              Self.requiredEntitlements.allSatisfy({ hasEntitlement($0, token: &token) }),
              let path = executablePath(pid: pid) else { return false }
        return isKnownClientPath(path) && isClientExecutable(path)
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

    /// TrollStore 装的 app 属主是 mobile，不是 root，所以这里放宽到 mobile ——
    /// 但仍要求是普通可执行文件，且不可被 group/other 写。
    private func isClientExecutable(_ path: String) -> Bool {
        var metadata = stat()
        guard stat(path, &metadata) == 0 else { return false }
        let owner = metadata.st_uid
        return (owner == 0 || owner == SpawnIdentity.mobile.uid)
            && metadata.st_mode & S_IFMT == S_IFREG
            && metadata.st_mode & S_IXUSR != 0
            && metadata.st_mode & (S_IWGRP | S_IWOTH) == 0
    }

    private func hasEntitlement(_ name: String, token: inout audit_token_t) -> Bool {
        guard let value = name.withCString({ daemonCopyEntitlement($0, &token) }) else { return false }
        return xpc_get_type(value) == AppXPC.typeBool && xpc_bool_get_value(value)
    }
}
