import ApelinCore
import ApelinProtocol
import CryptoKit
import Darwin
import Foundation

/// Native commands from the authenticated Minis app, using its existing model.
/// No agent worker, provider account or model credential participates here.
actor NativeExecution {
    static let shared = NativeExecution()
    private var preparing: Set<String> = []

    static func principal(_ value: String?) throws -> String {
        guard let value else { throw ApelinError(.denied, "原生执行缺少真实调用会话。") }
        if value == "manual" { return value }
        guard let uuid = UUID(uuidString: value) else { throw ApelinError(.denied, "原生执行缺少真实调用会话。") }
        return uuid.uuidString.lowercased()
    }

    private static let outputExtensions: Set<String> = ["zip", "json", "log", "txt", "tar", "deb"]
    private static func validOutputName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 128, name != ".", name != "..", !name.contains(".."),
              !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"), !name.utf8.contains(0),
              let ext = name.split(separator: ".", omittingEmptySubsequences: false).last.map(String.init),
              outputExtensions.contains(ext.lowercased()) else { return false }
        return true
    }

    func start(_ run: NativeRunStartRequest, descriptors: [OwnedDescriptor], host: SessionHost) async throws -> TaskHandle {
        let sid = try Self.principal(run.callerSessionID)
        let outputIndex = run.input == nil ? 0 : 1
        let hasOutput = run.output != nil
        guard !hasOutput || (sid != "manual" && run.output?.index == outputIndex && run.outputName.map(Self.validOutputName) == true && run.outputTarget != nil),
              hasOutput || (run.outputName == nil && run.outputTarget == nil) else {
            throw ApelinError(.badRequest, "原生输出必须使用附件名、目标枚举和独立描述符槽。")
        }
        let expectedDescriptors = (run.input == nil ? 0 : 1) + (hasOutput ? 1 : 0)
        guard let uuid = UUID(uuidString: run.executionID), (1...1800).contains(run.timeoutSeconds),
              run.input == nil || run.input?.index == 0,
              descriptors.count == expectedDescriptors,
              (!hasOutput || descriptors.last?.rawValue != descriptors.first?.rawValue) else {
            throw ApelinError(.badRequest, "原生执行需要UUID、1–1800秒超时及唯一输入描述符0。")
        }
        guard run.permissionMode != .confirm || run.operationConfirmed,
              !run.asRoot || run.permissionMode == .full || (run.operationConfirmed && run.ownerVerified) else {
            throw ApelinError(.denied, "当前权限模式要求这一次命令的确认与设备所有者验证。")
        }
        var fields: [String: JSONValue] = [
            "spec": try JSONValue(encoding: run.spec), "directory": .string(run.workingDirectory),
            "root": .bool(run.asRoot), "timeout": .number(Double(run.timeoutSeconds)),
            "project": run.projectID.map(JSONValue.string) ?? .null,
        ]
        if run.input != nil, let input = descriptors.first {
            var st = stat()
            let flags = fcntl(input.rawValue, F_GETFL)
            guard flags >= 0, fstat(input.rawValue, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  st.st_size >= 0, st.st_size <= 4 << 30, flags & O_ACCMODE == O_RDONLY else {
                throw ApelinError(.badRequest, "原生文件输入必须是只读普通文件。")
            }
            fields["input"] = .string("\(st.st_dev):\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec)")
        }
        if let output = hasOutput ? descriptors.last : nil {
            var st = stat()
            let flags = fcntl(output.rawValue, F_GETFL)
            guard flags >= 0, fstat(output.rawValue, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  flags & O_ACCMODE != O_RDONLY, st.st_size == 0 else {
                throw ApelinError(.badRequest, "原生输出描述符必须是空的、可写普通文件。")
            }
            fields["outputName"] = .string(run.outputName!)
            fields["outputTarget"] = .string(run.outputTarget!.rawValue)
            fields["outputIdentity"] = .string("\(st.st_dev):\(st.st_ino)")
        }
        let encoder = JSONCoding.encoder()
        encoder.outputFormatting.insert(.sortedKeys)
        let fingerprint = SHA256.hash(data: try encoder.encode(JSONValue.object(fields))).map { String(format: "%02x", $0) }.joined()
        let executionID = uuid.uuidString.lowercased()
        let reservation = sid + ":" + executionID
        guard preparing.insert(reservation).inserted else {
            throw ApelinError(.conflict, "同一原生执行请求正在准备，请查询原任务。")
        }
        defer { preparing.remove(reservation) }
        for record in await host.registry.records(kind: .nativeRun)
            where record.resume?["callerSessionID"]?.stringValue == sid && record.resume?["executionID"]?.stringValue == executionID {
            guard record.resume?["fingerprint"]?.stringValue == fingerprint else {
                throw ApelinError(.conflict, "executionID已绑定其他命令、目录或文件。")
            }
            return TaskHandle(taskID: record.id, kind: .nativeRun)
        }
        let project: ResolvedProject
        if let id = run.projectID {
            project = try AgentProjects.resolve(home: host.home, projectID: id, projectName: nil)
        } else {
            // postinst normally creates the data root, but a first run can
            // precede it. Use mobile's existing home in that case; never mkdir
            // a fake project (or root-owned Documents) for a device command.
            let path: String
            var metadata = stat()
            if lstat(host.dataFolder.root.path, &metadata) == 0 {
                guard metadata.st_mode & S_IFMT == S_IFDIR,
                      let resolved = CanonicalPath.resolve(host.dataFolder.root.path) else {
                    throw ApelinError(.denied, "原生数据根目录不是可用的真实目录。")
                }
                path = resolved
            } else {
                guard errno == ENOENT, let home = CanonicalPath.resolve(host.home),
                      stat(home, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR else {
                    throw ApelinError(.notFound, "原生数据目录及mobile主目录均不可用。")
                }
                path = home
            }
            // Ephemeral execution context required by the shared process
            // environment API only; no project is registered or written.
            project = ResolvedProject(id: ResolvedProject.temporaryIDPrefix + sid, name: "Minis native command", path: path)
        }
        let identity: AgentRunCode.Identity = run.asRoot ? .root : .mobile(preset: nil)
        let request = AgentRunCodeRequest(sessionID: "minis-native:" + reservation, spec: run.spec,
            workingDirectory: run.workingDirectory, timeoutSeconds: run.timeoutSeconds, approval: .relaxed, asRoot: run.asRoot)
        let directory = try AgentRunCode.workingDirectory(run.workingDirectory, project: project.path)
        var environment = AgentRunCode.environment(preset: nil, project: project, installRoot: host.installRoot,
            home: host.home, asRoot: run.asRoot)
        // The app injects MINIS_ATTACHMENTS / MINIS_WORKSPACE so a command can reach
        // its own session's files without guessing a container path. Later entries
        // win, so drop any preset line with the same key first.
        if let extra = run.environment {
            for key in extra.keys.sorted() {
                environment.removeAll { $0.hasPrefix(key + "=") }
                environment.append(key + "=" + (extra[key] ?? ""))
            }
        }
        _ = try AgentRunCode.invocation(run.spec, as: identity,
            environment: environment, installRoot: host.installRoot, directory: directory)
        // Capture before publishing a handle: a cancel during registry awaits
        // also kills a command that has not spawned yet.
        let stops = AgentRunCode.stopCount(session: request.sessionID)
        let handle = await host.registry.create(kind: .nativeRun, owner: nil)
        await host.registry.setResume(handle.taskID, .object([
            "callerSessionID": .string(sid), "executionID": .string(executionID),
            "fingerprint": .string(fingerprint), "asRoot": .bool(run.asRoot),
            "processSession": .string(request.sessionID), "neverReplay": .bool(true),
        ]))
        await host.registry.append(handle.taskID, kind: "stage", payload: .object([
            "stage": .string("runningNativeCommand"), "asRoot": .bool(run.asRoot),
            "modelHost": .string("Minis"), "requiresModelSignIn": .bool(false),
            "inputAccess": .string(descriptors.isEmpty ? "none" : "descriptor"),
        ]))
        Task {
            do {
                if await host.registry.record(handle.taskID)?.cancelRequested == true {
                    await host.registry.finish(handle.taskID, .cancelled)
                    return
                }
                let result = try await AgentRunCode.run(request, as: identity, project: project,
                    installRoot: host.installRoot, home: host.home, stopsSeen: stops, input: run.input == nil ? nil : descriptors.first,
                    output: hasOutput ? descriptors.last : nil)
                if hasOutput, let output = descriptors.last {
                    var metadata = stat()
                    guard fstat(output.rawValue, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
                          metadata.st_size >= 0, metadata.st_size < 200 * 1024 * 1024 else {
                        throw ApelinError(.badRequest, "原生命令输出超出50MiB限制或文件无效。")
                    }
                }
                await host.registry.append(handle.taskID, kind: "result", payload: try JSONValue(encoding: result))
                let stopped = await host.registry.record(handle.taskID)?.cancelRequested == true
                await host.registry.finish(handle.taskID, stopped ? .cancelled : (result.exitCode == 0 && !result.timedOut ? .succeeded : .failed))
            } catch {
                let stopped = await host.registry.record(handle.taskID)?.cancelRequested == true
                await host.registry.finish(handle.taskID, stopped ? .cancelled : .failed, message: String(describing: error))
            }
        }
        return handle
    }

    func owned(_ task: TaskID, sid: String?, host: SessionHost) async throws -> TaskRegistry.Record {
        // Typed manual task UI has no chat principal. This method is reachable
        // only through the authenticated app; nil is its manual-user principal.
        let sid = try Self.principal(sid ?? "manual")
        guard let record = await host.registry.record(task), record.kind == .nativeRun,
              record.resume?["callerSessionID"]?.stringValue == sid else {
            throw ApelinError(.denied, "只能读取或停止发起会话的原生任务。")
        }
        return record
    }
}
