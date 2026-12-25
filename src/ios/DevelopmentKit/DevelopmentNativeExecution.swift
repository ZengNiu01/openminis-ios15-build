// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Darwin
import Foundation
import ApelinCore
import ApelinProtocol

/// The command comes from Minis' existing model. Identity and consent receipts
/// come from this app, never from the model's JSON. No provider is opened here.
enum DevelopmentNativeExecution {
    static let names: Set<String> = ["nativeRunStart", "nativeRunAttach", "nativeRunCancel", "nativeRunList"]
    typealias Send = @Sendable (AppOperation, JSONValue, [OwnedDescriptor]) async throws -> (JSONValue, [OwnedDescriptor])

    static func execute(_ name: String, fields: [String: JSONValue], input: OwnedDescriptor?,
                        ticket: MinisDevRequest, send: Send) async throws -> Any {
        try ticket.check()
        let sid: String
        switch ticket.caller {
        case let .chat(_, sessionID):
            guard sessionID == ticket.sessionID, UUID(uuidString: sessionID) != nil else {
                throw MinisDevFailure(code: "unscoped_caller", message: "原生执行需要真实发起会话。")
            }
            sid = sessionID
        case .manualUser: sid = "manual"
        case .unscopedCLI:
            throw MinisDevFailure(code: "unscoped_caller", message: "原生执行不接受未知调用者。")
        }
        let allowed: Set<String>
        switch name {
        case "nativeRunStart": allowed = ["executionID", "projectID", "spec", "workingDirectory", "timeoutSeconds", "asRoot", "input", "outputName", "outputTarget"]
        case "nativeRunAttach": allowed = ["taskID", "afterSeq", "waitMilliseconds"]
        case "nativeRunCancel": allowed = ["taskID"]
        case "nativeRunList": allowed = []
        default: throw MinisDevFailure(code: "unknown_operation", message: "未知原生命令操作。")
        }
        guard Set(fields.keys).isSubset(of: allowed), name == "nativeRunStart" || input == nil else {
            throw MinisDevFailure(code: "bad_request", message: "原生执行拒绝主机身份／授权字段、未知字段及不支持的输入描述符。")
        }
        var payload = fields
        payload["callerSessionID"] = .string(sid)
        let operation: AppOperation
        var outputResource: (descriptor: OwnedDescriptor, url: URL)?
        var retainOutput = false
        defer {
            if !retainOutput, let outputResource {
                outputResource.descriptor.close()
                try? FileManager.default.removeItem(at: outputResource.url)
            }
        }
        if name == "nativeRunStart" {
            let permissions = DevelopmentNativePermissions.current
            payload["workingDirectory"] = fields["workingDirectory"] ?? .string(".")
            // Hand the command its own session's attachment and workspace paths.
            // The container root carries a random UUID, so the app — not the model —
            // has to say where they are. Absolute paths only; the model never guesses.
            let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            // Manual runs have no chat session, so their workspace and
            // attachments live in the app-group shared area instead of a
            // session folder no one can open.
            let sessionRoot = sid == "manual"
                ? AIChatViewModel.minisSharedPersistentDir
                : library.appendingPathComponent("MinisChat/minis/\(sid)", isDirectory: true)
            let attachments = sessionRoot.appendingPathComponent("attachments", isDirectory: true)
            let workspace = sessionRoot.appendingPathComponent("workspace", isDirectory: true)
            try? FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            payload["environment"] = .object([
                "MINIS_ATTACHMENTS": .string(attachments.path),
                "MINIS_WORKSPACE": .string(workspace.path),
                "MINIS_SESSION": .string(sid),
                // The App Group shared area the File Provider exposes to the Files
                // app. Copying a package here is the path that already produces a
                // named attachment instead of a host-generated name.
                "MINIS_SHARED": .string(AIChatViewModel.minisSharedPersistentDir.path),
                // Default naming convention for exports: Minis-<version>.deb.
                "MINIS_VERSION": .string((Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unknown"),
            ])
            payload["timeoutSeconds"] = fields["timeoutSeconds"] ?? .number(120)
            payload["asRoot"] = fields["asRoot"] ?? .bool(false)
            payload["permissionMode"] = .string(permissions.mode.rawValue)
            payload["operationConfirmed"] = .bool(false)
            payload["ownerVerified"] = .bool(false)
            let run: NativeRunStartRequest
            do { run = try JSONValue.object(payload).decode(NativeRunStartRequest.self) }
            catch { throw MinisDevFailure(code: "bad_request", message: "原生命令参数不完整或类型错误：\(error)") }
            guard UUID(uuidString: run.executionID) != nil, (1...1800).contains(run.timeoutSeconds),
                  (run.input == nil) == (input == nil), run.input == nil || run.input?.index == 0 else {
                throw MinisDevFailure(code: "bad_request", message: "需要executionID UUID、1–1800秒超时；文件输入必须声明input={\"index\":0}并提供唯一描述符。")
            }
            let outputName = fields["outputName"]?.stringValue
            let outputTarget = fields["outputTarget"]?.stringValue
            if let outputName, let outputTarget {
                guard validBasename(outputName), ["attachments", "workspace"].contains(outputTarget) else {
                    throw MinisDevFailure(code: "bad_output_name", message: "输出只接受安全basename和attachments/workspace目标。")
                }
                outputResource = try makeOutput(sid: sid, executionID: run.executionID, target: outputTarget)
                payload["output"] = .object(["index": .number(Double(input == nil ? 0 : 1))])
                payload["outputName"] = .string(outputName)
                payload["outputTarget"] = .string(outputTarget)
            } else if outputName != nil || outputTarget != nil {
                throw MinisDevFailure(code: "bad_request", message: "outputName与outputTarget必须同时提供。")
            }
            let needsRootConsent = run.asRoot && permissions.mode != .full
            let needsScreenConsent = permissions.asksBeforeScreen && ScreenConsent.usesScreen(run.spec)
            if permissions.mode == .confirm || needsRootConsent || needsScreenConsent {
                let detail = String(decoding: try JSONCoding.encoder(pretty: true).encode(JSONValue.object(fields)), as: UTF8.self)
                try await DevelopmentApprovalGate.shared.request(operation: run.asRoot ? "root命令（仅本次）" : "nativeRunStart",
                    details: "发起会话：\(sid)\n执行身份：\(run.asRoot ? "root（uid 0）" : "mobile（uid 501）")\n输入：\(input == nil ? "无" : "原始只读附件，经stdin与FD3传入，不复制")\n请核对完整命令、参数、工作目录和目标项目：\n\(detail)",
                    ticket: ticket, requiresEveryTime: true)
                payload["operationConfirmed"] = .bool(true)
            }
            if needsRootConsent {
                guard await DevelopmentRootOwnerCheck.confirm() else {
                    throw MinisDevFailure(code: "owner_not_verified", message: "设备所有者验证未完成；没有发送root命令。")
                }
                payload["ownerVerified"] = .bool(true)
            }
            try ticket.check()
            try DevelopmentNativePermissions.checkUnchanged(permissions)
            if needsRootConsent, !(await DevelopmentRootOwnerCheck.isForeground) {
                throw MinisDevFailure(code: "foreground_required", message: "root单次授权要求保持前台；未发送命令。")
            }
            operation = .nativeRunStart
        } else if name == "nativeRunAttach" {
            payload["afterSeq"] = fields["afterSeq"] ?? .number(0)
            payload["waitMilliseconds"] = fields["waitMilliseconds"] ?? .number(1000)
            let attach = try JSONValue.object(payload).decode(NativeRunAttachRequest.self)
            guard (0...20000).contains(attach.waitMilliseconds) else {
                throw MinisDevFailure(code: "bad_request", message: "waitMilliseconds必须为0–20000的整数。")
            }
            operation = .nativeRunAttach
        } else if name == "nativeRunCancel" {
            _ = try JSONValue.object(payload).decode(NativeRunCancelRequest.self)
            operation = .nativeRunCancel
        } else { operation = .nativeRunList }
        try ticket.check()
        let (response, returned) = try await send(operation, .object(payload), (input.map { [$0] } ?? []) + (outputResource.map { [$0.descriptor] } ?? []))
        guard returned.isEmpty else { throw MinisDevFailure(code: "invalid_response", message: "原生命令回复不应包含描述符。") }
        if name == "nativeRunStart", let resource = outputResource,
           let handle = try? response.decode(TaskHandle.self), let outputName = fields["outputName"]?.stringValue,
           let target = fields["outputTarget"]?.stringValue {
            pendingLock.lock(); pending[handle.taskID.rawValue] = Pending(sid: sid, name: outputName, target: target, temporary: resource.url); pendingLock.unlock()
            retainOutput = true
        }
        var published: [String: Any]?
        if name == "nativeRunAttach", let batch = try? response.decode(TaskEventBatch.self) {
            published = try publishIfFinished(batch, sid: sid)
        }
        var modelValue = try JSONSerialization.jsonObject(with: JSONCoding.encode(response), options: [.fragmentsAllowed])
        if let published, var object = modelValue as? [String: Any] { object["publishedOutput"] = published; modelValue = object }
        return modelValue
    }

    private struct Pending { let sid: String; let name: String; let target: String; let temporary: URL }
    private static let pendingLock = NSLock()
    private static var pending: [String: Pending] = [:]
    private static let maxOutputBytes: off_t = 200 * 1024 * 1024
    private static let extensions: Set<String> = ["zip", "json", "log", "txt", "tar", "deb"]

    private static func validBasename(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 128, name != ".", name != "..", !name.contains(".."), !name.hasPrefix("."),
              !name.contains("/"), !name.contains("\\"), !name.utf8.contains(0),
              let ext = name.split(separator: ".", omittingEmptySubsequences: false).last.map(String.init) else { return false }
        return extensions.contains(ext.lowercased())
    }

    /// Where a named output lands. Chat calls stay inside the session's own
    /// attachments/workspace; manual runs have no session, so they publish
    /// into the app-group shared area that the Files app already exposes.
    enum NativeOutputLocation {
        static func guestPath(sid: String, target: String, name: String) -> String {
            sid == "manual" ? "/var/minis/shared/\(target)/\(name)" : "/var/minis/\(target)/\(name)"
        }

        static func minisURL(sid: String, target: String, name: String) -> String {
            let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
            return sid == "manual" ? "minis://shared/\(target)/" + encoded : "minis://\(target)/" + encoded
        }
    }

    private static func outputRoot(sid: String, target: String) throws -> URL {
        guard ["attachments", "workspace"].contains(target) else {
            throw MinisDevFailure(code: "bad_output_name", message: "输出目标只能是attachments或workspace。")
        }
        if sid == "manual" {
            let root = AIChatViewModel.minisSharedPersistentDir.appendingPathComponent(target, isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            return root
        }
        guard let root = MinisFsRouter.shared.hostURL(forGuest: "/var/minis/\(target)", sid: sid) else {
            throw MinisDevFailure(code: "unscoped_caller", message: "找不到发起会话的目标目录。")
        }
        return root
    }

    private static func makeOutput(sid: String, executionID: String, target: String) throws -> (descriptor: OwnedDescriptor, url: URL) {
        let root = try outputRoot(sid: sid, target: target)
        let folder = root.appendingPathComponent(".native-run", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var folderStat = stat()
        guard lstat(folder.path, &folderStat) == 0, folderStat.st_mode & S_IFMT == S_IFDIR,
              folderStat.st_mode & 0o077 == 0 else {
            throw MinisDevFailure(code: "output_temp_scope", message: "输出暂存目录不是私有真实目录。")
        }
        let url = folder.appendingPathComponent(executionID.lowercased() + ".part")
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw MinisDevFailure(code: "output_create_failed", message: "无法创建唯一会话临时输出文件。") }
        return (OwnedDescriptor(adopting: fd), url)
    }

    private static func publishIfFinished(_ batch: TaskEventBatch, sid: String) throws -> [String: Any]? {
        let key = batch.taskID.rawValue
        pendingLock.lock(); let item = pending[key]; pendingLock.unlock()
        guard let item, item.sid == sid, batch.state.isTerminal else { return nil }
        guard batch.state == .succeeded else {
            try? FileManager.default.removeItem(at: item.temporary)
            pendingLock.lock(); pending.removeValue(forKey: key); pendingLock.unlock()
            return nil
        }
        guard validBasename(item.name), ["attachments", "workspace"].contains(item.target),
              let root = try? outputRoot(sid: sid, target: item.target) else {
            throw MinisDevFailure(code: "output_scope", message: "输出目标不属于发起会话。")
        }
        let fd = open(item.temporary.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw MinisDevFailure(code: "output_missing", message: "任务输出临时文件不存在。") }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size >= 0, st.st_size <= maxOutputBytes else {
            throw MinisDevFailure(code: "output_limit", message: "输出不是普通文件或超过50MiB限制。")
        }
        let publishTemp = root.appendingPathComponent(".native-run/" + UUID().uuidString + ".publish")
        let destinationFD = open(publishTemp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard destinationFD >= 0 else { throw MinisDevFailure(code: "output_copy_failed", message: "无法建立原子发布副本。") }
        defer { close(destinationFD); try? FileManager.default.removeItem(at: publishTemp) }
        var hash = CryptoKit.SHA256(), crc: UInt32 = 0xffffffff, remaining = st.st_size
        var buffer = [UInt8](repeating: 0, count: 65536)
        while remaining > 0 {
            let n = read(fd, &buffer, min(buffer.count, Int(remaining)))
            guard n > 0 else { throw MinisDevFailure(code: "output_read_failed", message: "读取输出时发生短读。") }
            hash.update(data: Data(buffer[0..<n])); remaining -= off_t(n)
            for byte in buffer[0..<n] { crc ^= UInt32(byte); for _ in 0..<8 { crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xedb88320 : crc >> 1 } }
            var offset = 0
            while offset < n {
                let wrote = buffer.withUnsafeBytes { raw in write(destinationFD, raw.baseAddress!.advanced(by: offset), n - offset) }
                guard wrote > 0 else { throw MinisDevFailure(code: "output_copy_failed", message: "写入发布副本时失败。") }
                offset += wrote
            }
        }
        var after = stat()
        guard fstat(fd, &after) == 0, after.st_size == st.st_size, after.st_mtimespec.tv_sec == st.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == st.st_mtimespec.tv_nsec else {
            throw MinisDevFailure(code: "output_changed", message: "任务终态后输出文件仍在变化，拒绝发布。")
        }
        _ = fsync(destinationFD)
        let target = root.appendingPathComponent(item.name)
        guard link(publishTemp.path, target.path) == 0 else { throw MinisDevFailure(code: "output_publish_failed", message: "目标已存在或原子发布失败；未覆盖既有文件。") }
        try? FileManager.default.removeItem(at: publishTemp)
        try? FileManager.default.removeItem(at: item.temporary)
        pendingLock.lock(); pending.removeValue(forKey: key); pendingLock.unlock()
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let crcValue = crc ^ 0xffffffff
        let guest = NativeOutputLocation.guestPath(sid: sid, target: item.target, name: item.name)
        return ["name": item.name, "target": item.target, "path": guest,
                "minis_url": NativeOutputLocation.minisURL(sid: sid, target: item.target, name: item.name),
                "bytes": st.st_size,
                "sha256": digest, "crc32": String(format: "%08x", crcValue)]
    }
}
