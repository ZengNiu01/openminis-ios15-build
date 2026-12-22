// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import ApelinCore
import ApelinProtocol

/// The UI and CLI use this SAME service and policy path. No fallback to a
/// separately installed Apelin, root shell, simulator success, or worker exec.
actor DevelopmentRuntime {
    static let shared = DevelopmentRuntime()
    private let service = ApelinService(transport: DaemonClient.shared)
    private var grants: [DevelopmentProjectGrantKey: TimeInterval] = [:]
    private struct Terminal {
        let caller: DevelopmentCaller
        let sessionID: String
        var channel: DevelopmentTerminalChannel?
    }
    private var terminals: [String: Terminal] = [:]
    private var preparingEnvironment = false

    func revokeProjectGrants() { grants.removeAll() }

    static func failure(_ error: Error, requestID: String) -> NSDictionary {
        var detail: [String: Any]
        if let value = error as? MinisDevFailure {
            detail = ["code": value.code, "message": value.message]
            if !value.details.isEmpty { detail["details"] = value.details }
        } else if let value = error as? ApelinError {
            detail = ["code": value.code.rawValue, "message": value.message]
            if let reason = value.reason { detail["reason"] = reason.rawValue }
        } else {
            let value = error as NSError
            detail = ["code": "native_error", "message": value.localizedDescription,
                      "domain": value.domain, "native_code": value.code]
        }
        return ["ok": false, "tool": "minis-dev", "request_id": requestID, "error": detail,
                "timestamp": ISO8601DateFormatter().string(from: Date())] as NSDictionary
    }

    private func success(_ data: Any, operation: String, ticket: MinisDevRequest) -> NSDictionary {
        ["ok": true, "tool": "minis-dev", "operation": operation, "request_id": ticket.id,
         "data": data, "timestamp": ISO8601DateFormatter().string(from: Date())] as NSDictionary
    }

    func executeRecovering(operation name: String, json: String, input: OwnedDescriptor? = nil,
                           ticket initial: MinisDevRequest) async -> NSDictionary {
        let safeReads: Set<String> = ["hello", "toolchainStatus", "toolchainCatalog", "sdkList",
            "environmentAttach", "buildAttach", "confirmLoadedAttach", "installationList",
            "crashList", "crashOpen", "crashSymbolicate", "projectCheck", "gitStatus", "gitDiff",
            "gitRemoteList", "distributionRepositoryList", "installedPackageList", "nativeRunAttach", "nativeRunList", "nativeFileRead"]
        let capturedCaller = initial.caller
        let sid = initial.sessionID
        let run = await MainActor.run { sid.flatMap { ViewModelCache.shared.get(for: $0)?.receivedOutputRunID } }
        let recoveryEpisode = run ?? UUID()
        var ticket = initial
        defer { ticket.retireAttempt() }
        while true {
            if Task.isCancelled { return ticket.envelope(for: CancellationError()) }
            let result = await execute(operation: name, json: json, input: input, ticket: ticket)
            let failure = result["error"] as? [String: Any] ?? [:]
            let code = failure["code"] as? String ?? ""
            let transportLost = failure["reason"] as? String == "transportDisconnected"
            guard result["ok"] as? Bool == false, transportLost,
                  (safeReads.contains(name) || !ticket.didSubmitMutation),
                  ["unavailable", "backendUnavailable"].contains(code), let sid else {
                ticket.retireAttempt()
                return result
            }
            // Retire an internal failed attempt only when a new read lease
            // will replace it. This cannot enqueue a second mutation.
            initial.beginRecovery()
            ticket.retireAttempt()
            do {
                let episode = recoveryEpisode
                // XPC is not the model stream. Permit a single safe reattach,
                // never a timed loop, and preserve the actual native error.
                let stopped = await MainActor.run { () -> Bool in
                    guard let vm = ViewModelCache.shared.get(for: sid) else { return run != nil }
                    return vm.userDidCancel || (run != nil && vm.receivedOutputRunID != run)
                }
                guard !stopped else { throw CancellationError() }
                guard ticket === initial else {
                    await SessionAttentionCenter.shared.publish(sessionID: sid, kind: "connection",
                        title: "原生引擎连接中断", message: "暂未接回原任务，请核对原任务状态。",
                        key: "native-disconnect-" + episode.uuidString)
                    return result
                }
                try Task.checkCancellation()
                let next = MinisDevRequest(cli: initial.cli, fsContext: initial.fsContext)
                guard next.caller == capturedCaller, next.sessionID == sid else {
                    return next.envelope(for: MinisDevFailure(code: "unscoped_caller", message: "发起会话身份已变化，停止续查。"))
                }
                next.inheritApprovals(from: ticket)
                initial.followRecovery(next)
                try next.check()
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + next.lifetimeSeconds) { next.expireAttempt() }
                ticket = next
            } catch { return ticket.envelope(for: error) }
        }
    }

    func execute(operation name: String, json: String, input: OwnedDescriptor? = nil,
                 ticket: MinisDevRequest) async -> NSDictionary {
        let result: NSDictionary
        do {
            guard json.utf8.count <= 2 * 1024 * 1024 else {
                throw MinisDevFailure(code: "request_too_large", message: "JSON request exceeds 2 MiB.")
            }
            let request = try JSONCoding.decode(JSONValue.self, from: Data(json.utf8))
            guard case let .object(fields) = request else {
                throw MinisDevFailure(code: "bad_request", message: "--json requires an object.")
            }
            if name == "schema" {
                guard input == nil, Set(fields.keys).isSubset(of: ["operation"]) else {
                    throw MinisDevFailure(code: "bad_request", message: "schema accepts only an optional operation name.")
                }
                result = success(try DevelopmentOperations.schema(fields["operation"]?.stringValue), operation: name, ticket: ticket)
            } else {
                try ticket.check()
                if ticket.cli && ["ptyOpen", "ptyAttach", "ptyResize", "ptyClose", "terminalInput"].contains(name) {
                    throw MinisDevFailure(code: "terminal_manual_only", message: "原生交互终端在开发中心手动使用；AI设备命令请走原生agent单次审批链。")
                }
                let data: Any = try await MinisDevCall.$current.withValue(ticket) { () async throws -> Any in
                    if DevelopmentNativeExecution.names.contains(name) {
                        _ = try await send(.hello, try JSONValue(encoding: HelloRequest()))
                        return try await DevelopmentNativeExecution.execute(name, fields: fields, input: input, ticket: ticket) {
                            operation, request, descriptors in
                            try await self.send(operation, request, descriptors: descriptors)
                        }
                    }
                    if DevelopmentNativeToolHosts.names.contains(name) {
                        _ = try await send(.hello, try JSONValue(encoding: HelloRequest()))
                        return try await DevelopmentNativeToolHosts.shared.execute(name, fields: fields, input: input, ticket: ticket) {
                            operation, request, descriptors in
                            // Descriptor slots travel in slot order: slot i is
                            // descriptors[i], which is also descriptor i of the
                            // XPC request, so the app's index and the daemon's
                            // index are the same number and nothing is
                            // reordered or looked up by path on the way.
                            if operation == .toolHostCall,
                               let call = try? request.decode(ToolHostCallRequest.self) {
                                guard call.attachments.count == descriptors.count,
                                      call.attachments.enumerated().allSatisfy({ $0.element.descriptor.index == $0.offset }) else {
                                    throw MinisDevFailure(code: "bad_request", message: "动态工具附件槽位与描述符顺序不一致，未提交调用。")
                                }
                            }
                            return try await self.send(operation, request, descriptors: descriptors)
                        }
                    }
                    if DevelopmentAgentSessions.names.contains(name) {
                        guard input == nil else { throw MinisDevFailure(code: "bad_request", message: "原生会话不接受文件描述符。") }
                        // Reuse the engine namespace/client guard before any
                        // session call; never fall back to another Apelin app.
                        _ = try await send(.hello, try JSONValue(encoding: HelloRequest()))
                        return try await DevelopmentAgentSessions.shared.execute(name, fields: fields, ticket: ticket)
                    }
                    if name == "terminalInput" {
                        guard input == nil, Set(fields.keys) == ["taskID", "text"],
                              let id = fields["taskID"]?.stringValue, let text = fields["text"]?.stringValue,
                              text.utf8.count <= 4096, let terminal = terminals[id], terminal.caller == ticket.caller,
                              let channel = terminal.channel else { throw MinisDevFailure(code: "terminal_scope", message: "只可向当前调用者已连接的原生终端输入，每次最多 4096 字节。") }
                        let written = try ticket.local(mutation: true) { try channel.write(Data(text.utf8)) }
                        return ["bytesWritten": written] as [String: Any]
                    }
                    if name == "capabilities" {
                        guard fields.isEmpty, input == nil else { throw MinisDevFailure(code: "bad_request", message: "capabilities只接受json={}，不接受文件或任意命令。") }
                        return ["sourceTools": DevelopmentOperations.apelinCapabilityRows,
                                "count": DevelopmentOperations.apelinCapabilityRows.count,
                                "recommendedEnvironmentFlow": "environmentPrepare → environmentAttach至终态 → environmentPrepare复核 → projectSetEnvironment(当前项目) → projectCheck → buildStart/buildAttach",
                                "sourceReviewOnly": true, "deviceExecuted": false] as [String: Any]
                    }
                    if name == "projectSetEnvironment" {
                        guard input == nil else { throw MinisDevFailure(code: "bad_request", message: "环境绑定不接受文件描述符。") }
                        return try await setProjectEnvironment(fields, ticket: ticket)
                    }
                    if name == "environmentPrepare" {
                        guard input == nil else { throw MinisDevFailure(code: "bad_request", message: "environmentPrepare不接受input_path；本地SDK附件用sdkImport。") }
                        return try await prepareEnvironment(fields, ticket: ticket)
                    }
                    if name == "projectList" {
                        guard input == nil, fields.isEmpty else { throw MinisDevFailure(code: "bad_request", message: "projectList does not accept host paths or filters.") }
                        _ = try await send(.hello, try JSONValue(encoding: HelloRequest()))
                        return try ticket.local(mutation: false) { try DevelopmentProjectCatalog.list() }
                    }
                    if name == "sdkAnalyzeFramework" || name == "sdkReadHeader" {
                        guard input == nil else { throw MinisDevFailure(code: "bad_request", message: "SDK 分析不接受输入描述符。") }
                        return try await sdkRead(name, fields: fields, ticket: ticket)
                    }
                    if DevelopmentOperations.files.contains(name) {
                        guard input == nil else { throw MinisDevFailure(code: "bad_request", message: "Project files use JSON text/base64, not host input descriptors.") }
                        return try await projectFile(name, fields: fields, ticket: ticket)
                    }
                    return try await call(name, request: request, fields: fields, input: input, ticket: ticket)
                }
                result = success(data, operation: name, ticket: ticket)
            }
        } catch { result = ticket.envelope(for: error) }
        await MainActor.run {
            NativeOperationExperience.shared.observe(operation: name, envelope: result)
            DevelopmentCenterModel.shared.record(operation: name, envelope: result)
            // Native work finishes in the daemon after the page is gone; follow
            // the task this chat started so its terminal state can be announced
            // (system notification when the user is away).
            DevelopmentTaskAttention.shared.observe(operation: name, envelope: result, sessionID: ticket.sessionID)
        }
        return result
    }

    private static func redacted(_ value: JSONValue) -> JSONValue {
        switch value {
        case let .object(fields):
            return .object(fields.mapValues { redacted($0) }.merging(fields.filter {
                let key = $0.key.lowercased()
                return ["token", "password", "passcode", "credential", "secret", "apikey", "authorization"].contains { key.contains($0) }
            }.mapValues { _ in JSONValue.string("••••••") }) { _, masked in masked })
        case let .array(values): return .array(values.map(redacted))
        default: return value
        }
    }

    private func foundation(_ value: JSONValue) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONCoding.encode(value), options: [.fragmentsAllowed])
    }

    private func validate<R: OperationRequest>(_ type: R.Type, request: JSONValue) throws {
        do { _ = try request.decode(type) }
        catch { throw MinisDevFailure(code: "bad_request", message: "\(R.operation.rawValue) request: \(error)") }
    }

    private func send(_ operation: AppOperation, _ request: JSONValue,
                      descriptors: [OwnedDescriptor] = []) async throws -> (JSONValue, [OwnedDescriptor]) {
        guard AppProtocol.serviceName == "com.zengniu.minis.devkit.service",
              AppProtocol.clientEntitlement == "com.zengniu.minis.devkit.client",
              AppProtocol.clientPaths == ["/Applications/ZengniuMinis.app/ZengniuMinis"],
              // [T-trollstore-client] 常量完整性自检：devkitd 侧用这个后缀放行
              // TrollStore 安装（UUID 每次不同，只能比后缀）。这里一并钉住，
              // 避免客户端与服务端各自漂移。
              AppProtocol.clientPathSuffix == "/ZengniuMinis.app/ZengniuMinis",
              DataFolder.bundleIdentifier == "com.zengniu.minis.devkit" else {
            throw MinisDevFailure(code: "namespace_mismatch", message: "Refusing a non-isolated engine or non-Minis client identity.")
        }
        let sid = MinisDevCall.current?.sessionID
        let issuingRun = await MainActor.run { sid.flatMap { ViewModelCache.shared.get(for: $0)?.receivedOutputRunID } }
        if let sid {
            await SessionConnectionHealth.shared.awaitingTool(sid,
                operation: NativeOperationExperience.activity(operation.rawValue), connected: nil)
        }
        do {
            let reply = try await service.sendUntyped(operation, request: request, descriptors: descriptors)
            let stillCurrent = await MainActor.run { sid.flatMap { ViewModelCache.shared.get(for: $0)?.receivedOutputRunID } == issuingRun }
            if let sid, stillCurrent {
                await SessionConnectionHealth.shared.received(sid, channel: .native)
                if let batch = try? reply.0.decode(TaskEventBatch.self),
                   let event = batch.events.last(where: { $0.kind == "stage" || $0.kind == "progress" }),
                   let stage = event.payload?["stage"]?.stringValue {
                    await SessionConnectionHealth.shared.nativePhase(sid,
                        operation: DevelopmentNativeTaskProgress.stageTitle(stage))
                }
            }
            return reply
        } catch {
            if let sid, let native = error as? ApelinError,
               native.reason?.rawValue == "transportDisconnected" {
                await SessionConnectionHealth.shared.awaitingTool(sid,
                    operation: "原生连接中断，等待接回原任务", connected: false)
            }
            throw error
        }
    }

    private func call(_ name: String, request original: JSONValue, fields: [String: JSONValue],
                      input: OwnedDescriptor?, ticket: MinisDevRequest) async throws -> Any {
        guard let entry = try DevelopmentOperations.entries().first(where: { $0.operation.rawValue == name }) else {
            throw MinisDevFailure(code: "unknown_operation", message: "Operation is not in the development whitelist: \(name)")
        }
        guard Set(fields.keys).isSubset(of: entry.keys) else {
            throw MinisDevFailure(code: "bad_request", message: "Unknown or host-only fields are refused: \(Set(fields.keys).subtracting(entry.keys).sorted().joined(separator: ", "))")
        }
        let operation = entry.operation
        try validate(operation.requestType, request: original)
        if let wait = fields["waitMilliseconds"] {
            guard case let .number(value) = wait, value.isFinite, value.rounded() == value, (0...20000).contains(value) else {
                throw MinisDevFailure(code: "bad_request", message: "waitMilliseconds must be an integer in 0...20000.")
            }
        }
        try checkInput(operation, request: original, present: input != nil)
        if operation == .environmentAttach || operation == .environmentCancel,
           let taskID = fields["taskID"]?.stringValue, ticket.cli {
            try await DevelopmentSourceImportBindings.checkOwner(taskID: taskID, sid: ticket.sessionID)
        }
        // Capture before suspension; switching chats or rebinding during the
        // worker task must not make its result bind an unrelated conversation.
        let previousProject = operation == .sourceArchiveImport ? await MainActor.run {
            DevelopmentWorkspaceStore.shared.projectID(for: ticket.sessionID)
        } : nil
        var request = original
        if operation == .sourceArchiveImport, let currentProject = previousProject {
            // The caller cannot redirect a bound chat by choosing a new name/ID.
            // Keep descriptor and archive identity; bind the target on the host.
            var bound = try original.decode(SourceArchiveImportRequest.self)
            bound.targetProjectID = currentProject
            request = try JSONValue(encoding: bound)
        }
        var details = String(data: try JSONCoding.encoder(pretty: true).encode(Self.redacted(original)), encoding: .utf8) ?? ""
        if operation == .buildStart {
            let build = try original.decode(BuildStartRequest.self)
            let checkRequest = try JSONValue(encoding: ProjectCheckRequest(projectID: build.projectID, bootstrap: build.bootstrap))
            let (report, _) = try await send(.projectCheck, checkRequest)
            let check = try report.decode(ProjectCheckResponse.self)
            guard check.passed, let digests = check.descriptionDigests else {
                throw MinisDevFailure(code: "project_check_failed", message: "Fresh project check did not pass or has no approval digest; no build was submitted.", details: ["report": try foundation(report)])
            }
            var protected = fields
            protected["approvedBuildDigest"] = .string(digests.build)
            request = .object(protected)
            details += "\n\nFresh build-description digest: \(digests.build)\nPackaging-description digest: \(digests.packaging)\nThe worker must refuse a changed build description. This approval does not approve installation."
        }
        if operation == .uiAction {
            var protected = fields
            protected["refusedBundleIDs"] = .array(["com.zengniu.minis.app"].map { .string($0) })
            request = .object(protected)
        }
        if operation == .ptyAttach {
            let attach = try original.decode(PtyAttachRequest.self)
            guard let terminal = terminals[attach.taskID.rawValue], terminal.caller == ticket.caller else { throw MinisDevFailure(code: "terminal_scope", message: "终端只能由创建它的调用者读取或连接。") }
        }
        if operation == .ptyResize || operation == .ptyClose {
            let sessionID = fields["sessionID"]?.stringValue
            guard terminals.values.contains(where: { $0.sessionID == sessionID && $0.caller == ticket.caller }) else { throw MinisDevFailure(code: "terminal_scope", message: "终端会话归属不匹配。") }
        }
        // A user's explicit removal intent must match a real installed target.
        // Only an unambiguous name from the full device list is an alias for ID.
        var removalTarget: DevelopmentApprovalGate.RemovalTarget?
        if operation == .removeInstalledPackage {
            let removal = try request.decode(RemoveInstalledPackageRequest.self)
            let (listed, descriptors) = try await send(.installedPackageList,
                try JSONValue(encoding: InstalledPackageListRequest()))
            let packages = try listed.decode(InstalledPackageListResponse.self).packages
            guard descriptors.isEmpty,
                  let target = packages.first(where: { $0.packageID == removal.packageID }),
                  target.removable, target.version == removal.expectedVersion else {
                throw MinisDevFailure(code: "removal_target_changed", message: "卸载目标不存在、不允许移除或版本已变化，请重新读取真实已安装包；没有提交卸载。")
            }
            let exactName = target.displayName.flatMap { name in
                packages.filter { $0.displayName == name }.count == 1 &&
                    !packages.contains(where: { $0.packageID == name && $0.packageID != target.packageID }) ? name : nil
            }
            removalTarget = DevelopmentApprovalGate.RemovalTarget(packageID: target.packageID, displayName: exactName)
            details += "\n\n真实已安装目标：\(target.packageID)\n版本：\(target.version)\n名称：\(target.displayName ?? "未提供")"
        }
        // Engine connection and normal development work add no confirmation.
        let permissions = DevelopmentNativePermissions.current
        if DevelopmentOperations.needsApproval(operation, request: request),
           await DevelopmentApprovalGate.shared.requiresPrompt(operation: name, ticket: ticket, removalTarget: removalTarget) {
            let screenConsent = DevelopmentNativePermissions.isScreen(name) && permissions.asksBeforeScreen
            try await DevelopmentApprovalGate.shared.request(operation: name, details: details, ticket: ticket, requiresEveryTime: screenConsent)
        }
        try ticket.check()
        try DevelopmentNativePermissions.checkUnchanged(permissions)
        let (response, returned) = try await send(operation, request, descriptors: input.map { [$0] } ?? [])
        if operation == .ptyOpen {
            let opened = try response.decode(PtyOpenResponse.self)
            terminals[opened.task.taskID.rawValue] = Terminal(caller: ticket.caller, sessionID: opened.sessionID, channel: nil)
        }
        if operation == .ptyClose, let sessionID = fields["sessionID"]?.stringValue {
            terminals = terminals.filter { $0.value.sessionID != sessionID }
        }
        if operation == .ptyAttach {
            let attach = try original.decode(PtyAttachRequest.self)
            if attach.wantsDescriptor {
                guard returned.count == 1 else { throw MinisDevFailure(code: "terminal_descriptor", message: "原生终端没有返回唯一交互通道。") }
                terminals[attach.taskID.rawValue]?.channel = DevelopmentTerminalChannel(descriptor: returned[0])
                return try foundation(response)
            }
        }
        if operation == .captureScreen {
            let capture = try response.decode(CaptureScreenResponse.self)
            guard returned.count == 1, capture.image.index == 0 else { throw MinisDevFailure(code: "invalid_response", message: "截图没有返回唯一图像描述符。") }
            let bytes = try ticket.local(mutation: false) { try DevelopmentProjectFiles.readBounded(returned[0].rawValue, maximum: 8 * 1024 * 1024) }
            return ["width": capture.width, "height": capture.height, "base64": bytes.base64EncodedString(), "sha256": DevelopmentProjectFiles.digest(bytes)]
        }
        if operation == .crashOpen {
            let report = try response.decode(CrashOpenResponse.self)
            guard returned.indices.contains(report.descriptor.index), returned.count == 1 else {
                throw MinisDevFailure(code: "invalid_response", message: "Crash reply did not include exactly its declared descriptor.")
            }
            let bytes = try ticket.local(mutation: false) {
                try DevelopmentProjectFiles.readBounded(returned[report.descriptor.index].rawValue, maximum: DevelopmentProjectFiles.maximumBytes)
            }
            var file: [String: Any] = ["bytes": bytes.count, "base64": bytes.base64EncodedString(), "sha256": DevelopmentProjectFiles.digest(bytes)]
            if let text = String(data: bytes, encoding: .utf8) { file["text"] = text }
            return ["response": try foundation(response), "file": file]
        }
        guard returned.isEmpty else { throw MinisDevFailure(code: "invalid_response", message: "Unexpected file descriptors in a development reply.") }
        if operation == .sourceArchiveImport, let sid = ticket.sessionID {
            let handle = try response.decode(TaskHandle.self)
            await DevelopmentSourceImportBindings.remember(handle, sid: sid, previous: previousProject)
        }
        if operation == .environmentAttach {
            let batch = try response.decode(TaskEventBatch.self)
            let binding = try await DevelopmentSourceImportBindings.inspect(batch, sid: ticket.sessionID)
            var data = try foundation(response) as? [String: Any] ?? [:]
            if let binding { data["sourceImportBinding"] = binding }
            return data
        }
        if operation == .buildAttach, let sid = ticket.sessionID {
            let batch = try response.decode(TaskEventBatch.self)
            var data = try foundation(response) as? [String: Any] ?? [:]
            var attachments: [[String: Any]] = []
            for event in batch.events where event.kind == "artifact" {
                if let artifact = try event.payload?.decode(BuildArtifact.self) {
                    do { attachments.append(try ticket.local(mutation: true) { try DevelopmentArtifactAttachments.export(artifact, sessionID: sid) }) }
                    catch { data["attachment_error"] = "构建产物已生成，但附件导出失败：" + error.localizedDescription }
                }
            }
            if !attachments.isEmpty {
                data["attachments"] = attachments
                data["attachment_links"] = attachments.compactMap { item -> String? in
                    guard let name = item["name"] as? String, let url = item["minis_url"] as? String else { return nil }
                    let label = name.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
                    return "[\(label)](\(url))"
                }.joined(separator: "\n")
            }
            return data
        }
        return try foundation(response)
    }

    private func checkInput(_ operation: AppOperation, request: JSONValue, present: Bool) throws {
        var slot: Int?
        switch operation {
        case .toolchainSetup:
            if case let .package(value) = try request.decode(ToolchainSetupRequest.self).source { slot = value.index }
        case .sdkImport:
            if case let .file(value) = try request.decode(SDKImportRequest.self).source { slot = value.index }
        case .transferInspect:
            if case let .file(value) = try request.decode(TransferInspectRequest.self).source { slot = value.index }
        case .transferImport:
            if case let .file(value) = try request.decode(TransferImportRequest.self).source { slot = value.index }
        case .sourceArchiveImport:
            slot = try request.decode(SourceArchiveImportRequest.self).source.index
        case .nativeFileRead:
            slot = try request.decode(NativeFileReadRequest.self).input.index
        case .installPackage:
            let install = try request.decode(InstallPackageRequest.self)
            slot = install.input?.index
            guard slot == nil || install.artifactID == "input" else {
                throw MinisDevFailure(code: "bad_request", message: "安装附件只接受artifactID=input与input.index=0。")
            }
        default: break
        }
        guard (slot == nil || slot == 0), present == (slot != nil) else {
            throw MinisDevFailure(code: "bad_request", message: "input_path/--input is required exactly when toolchainSetup/sdkImport/transferInspect/transferImport/sourceArchiveImport/installPackage/nativeFileRead references descriptor index 0; other sources refuse it.")
        }
    }

    private func sdkRead(_ operation: String, fields: [String: JSONValue], ticket: MinisDevRequest) async throws -> Any {
        let allowed: Set<String> = ["sdkID", "projectID", "framework", "private", "symbol_filter", "header", "symbol"]
        guard Set(fields.keys).isSubset(of: allowed) else { throw MinisDevFailure(code: "bad_request", message: "SDK 分析含未知字段。") }
        var selected = fields["sdkID"]?.stringValue
        if selected == nil, let projectID = fields["projectID"]?.stringValue {
            let (checked, _) = try await send(.projectCheck, try JSONValue(encoding: ProjectCheckRequest(projectID: projectID)))
            selected = try checked.decode(ProjectCheckResponse.self).environment?.sdk.id
        }
        let (response, _) = try await send(.sdkList, try JSONValue(encoding: SDKListRequest()))
        let records = try response.decode(SDKListResponse.self).sdks
        let sdk = selected.flatMap { id in records.first { $0.id == id } } ?? (selected == nil && records.count == 1 ? records.first : nil)
        guard let sdk else { throw MinisDevFailure(code: "sdk_required", message: "请指定真实 sdkID 或已绑定 SDK 的 projectID。") }
        let path = BootstrapRootPath.rebased(sdk.path, onto: DataFolder.app.root.path)
        let tools = try DevelopmentFrameworkTools(sdk: DevelopmentSDKRoot(URL(fileURLWithPath: path, isDirectory: true)))
        return try ticket.local(mutation: false) {
            ["sdkID": sdk.id, "version": sdk.version, "text": operation == "sdkAnalyzeFramework" ? try tools.analyze(.object(fields)) : try tools.header(.object(fields))]
        }
    }

    private func projectFile(_ operation: String, fields: [String: JSONValue],
                             ticket: MinisDevRequest) async throws -> Any {
        let writing = operation == "projectFileWrite"
        let allowed: Set<String> = ["projectName", "projectID", "path"]
        guard Set(fields.keys).isSubset(of: writing ? allowed.union(["text", "base64", "expectedSHA256", "createOnly"]) : allowed),
              let name = fields["projectName"]?.stringValue,
              let id = fields["projectID"]?.stringValue,
              let path = fields["path"]?.stringValue else {
            throw MinisDevFailure(code: "bad_request", message: "Project operations require projectName, projectID and path, plus exactly one text/base64 on writes.")
        }
        _ = try DevelopmentProjectFiles.components(path, directory: operation == "projectFileList")
        var bytes: Data?
        if writing {
            if let expected = fields["expectedSHA256"], expected.stringValue == nil { throw MinisDevFailure(code: "bad_request", message: "expectedSHA256 must be a string.") }
            if let createOnly = fields["createOnly"], createOnly.boolValue == nil { throw MinisDevFailure(code: "bad_request", message: "createOnly must be a boolean.") }
            guard (fields["text"] != nil) != (fields["base64"] != nil) else {
                throw MinisDevFailure(code: "bad_request", message: "Specify exactly one of text or base64.")
            }
            if let text = fields["text"]?.stringValue { bytes = Data(text.utf8) }
            if let text = fields["base64"]?.stringValue { bytes = Data(base64Encoded: text) }
            guard let bytes, bytes.count <= DevelopmentProjectFiles.maximumBytes else {
                throw MinisDevFailure(code: "bad_request", message: "Invalid encoding or more than 1 MiB of source.")
            }
        }
        // Do not operate on an orphan data directory or a different bootstrap.
        let (helloJSON, _) = try await send(.hello, try JSONValue(encoding: HelloRequest()))
        let hello = try helloJSON.decode(HelloResponse.self)
        guard RoothideRoot.containing(hello.installRoot) == RoothideRoot.containing(Bundle.main.bundlePath),
              AppProtocol.serviceName == "com.zengniu.minis.devkit.service" else {
            throw MinisDevFailure(code: "layout_mismatch", message: "Minis and its isolated service disagree about the bootstrap root.")
        }
        let scope = try ticket.local(mutation: false) { try DevelopmentProjectFiles.scope(name: name, projectID: id) }
        // File access uses the verified issuing caller and descriptor-bound
        // project scope; engine bridging itself adds no confirmation dialog.
        return try ticket.local(mutation: writing) {
            switch operation {
            case "projectFileRead": return try DevelopmentProjectFiles.read(path: path, scope: scope)
            case "projectFileWrite":
                if let expected = fields["expectedSHA256"]?.stringValue {
                    let current = try DevelopmentProjectFiles.read(path: path, scope: scope)
                    guard current["sha256"] as? String == expected else { throw MinisDevFailure(code: "file_changed", message: "文件已被其他操作修改；请保留编辑内容并重新读取后合并。") }
                }
                if fields["createOnly"]?.boolValue == true {
                    do {
                        _ = try DevelopmentProjectFiles.read(path: path, scope: scope)
                        throw MinisDevFailure(code: "file_exists", message: "文件已存在，未覆盖原内容。")
                    } catch let error as MinisDevFailure {
                        guard let code = error.details["errno"] as? Int, code == Int(ENOENT) else { throw error }
                    }
                }
                return try DevelopmentProjectFiles.write(path: path, data: bytes!, scope: scope)
            default: return try DevelopmentProjectFiles.list(path: path, scope: scope)
            }
        }
    }
}

// MARK: - Native environment preparation

extension DevelopmentRuntime {
    /// A bounded orchestration step, not another installer. Worker tasks own
    /// downloads/install/self-tests and survive this 110-second bridge call.
    private func prepareEnvironment(_ fields: [String: JSONValue], ticket: MinisDevRequest) async throws -> [String: Any] {
        guard Set(fields.keys).isSubset(of: ["swift", "retryFailed"]),
              fields["swift"] == nil || fields["swift"]?.boolValue != nil,
              fields["retryFailed"] == nil || fields["retryFailed"]?.boolValue != nil else {
            throw MinisDevFailure(code: "bad_request", message: "environmentPrepare只接受swift和retryFailed两个布尔值。")
        }
        guard !preparingEnvironment else {
            throw MinisDevFailure(code: "environment_prepare_busy", message: "另一个请求正在检查或提交环境准备，请稍后查询；未重复安装。")
        }
        preparingEnvironment = true
        defer { preparingEnvironment = false }
        let needsSwift = fields["swift"]?.boolValue ?? false
        let retryFailed = fields["retryFailed"]?.boolValue ?? false
        var justSelfTested = false
        let journalKey = "developmentKit.environmentPreparation.v1"
        let defaults = UserDefaults.standard
        try ticket.check()
        _ = try await send(.hello, try JSONValue(encoding: HelloRequest()))

        // A write-ahead record prevents a timeout from causing a second install.
        // A known handle is always reconciled before planning another step.
        if let record = defaults.dictionary(forKey: journalKey) as? [String: String] {
            guard let taskID = record["taskID"] else {
                throw MinisDevFailure(code: "environment_outcome_unknown",
                    message: "上次环境准备已提交，但未收到任务句柄。请先查询toolchainStatus/sdkList的activeTasks及任务历史核对，禁止自动重发安装。",
                    details: ["do_not_retry": true, "record": record])
            }
            let (value, returned) = try await send(.environmentAttach,
                try JSONValue(encoding: EnvironmentAttachRequest(taskID: TaskID(taskID), waitMilliseconds: 1000)))
            guard returned.isEmpty else { throw MinisDevFailure(code: "invalid_response", message: "环境任务不应返回文件描述符。") }
            let batch = try value.decode(TaskEventBatch.self)
            if !batch.finished {
                return try environmentPending(taskID: taskID, stage: record["operation"] ?? "environment", batch: value)
            }
            if batch.state != .succeeded, !retryFailed {
                return ["state": "failed", "ready": false, "taskID": taskID,
                        "task": try foundation(value), "do_not_retry": true,
                        "message": "原生环境任务未成功，保留完整事件；先处理源连接或安装错误。只有确认任务已失败且要重试时才传retryFailed:true。",
                        "networkGuidance": Self.environmentNetworkGuidance]
            }
            justSelfTested = batch.state == .succeeded && record["operation"] == "toolchainSelfTest"
            if !justSelfTested { defaults.removeObject(forKey: journalKey) }
        }

        let (statusValue, _) = try await send(.toolchainStatus, try JSONValue(encoding: ToolchainStatusRequest()))
        let status = try statusValue.decode(ToolchainStatusResponse.self)
        let (sdkValue, _) = try await send(.sdkList, try JSONValue(encoding: SDKListRequest(includeSources: true)))
        let sdks = try sdkValue.decode(SDKListResponse.self)
        if let active = (status.activeTasks + sdks.activeTasks).first {
            // Tasks started in the UI or another chat also count. Observe them,
            // rather than submitting a duplicate setup/import alongside them.
            return ["state": "pending", "ready": false, "taskID": active.taskID.rawValue,
                    "attachOperation": "environmentAttach", "message": "已有原生环境任务运行，先读取该任务至终态，再调用environmentPrepare复核。",
                    "next": "environmentAttach", "continuePreparation": "environmentPrepare"]
        }
        let usable = status.toolchains.filter { toolchain in
            guard toolchain.components.contains(where: { $0.kind == .c }),
                  toolchain.compatibility?.unavailableReason == nil else { return false }
            if needsSwift {
                return toolchain.components.contains { $0.kind == .swift }
                    && toolchain.swiftRequirements?.unavailableReason == nil
            }
            return true
        }.sorted { a, b in
            if (a.id == status.defaultID) != (b.id == status.defaultID) { return a.id == status.defaultID }
            return a.version.compare(b.version, options: .numeric) == .orderedDescending
        }
        func compatibleSDK(_ sdk: SDKRecord, _ toolchain: ToolchainRecord) -> Bool {
            guard sdk.canonicalName.lowercased().hasPrefix("iphoneos"),
                  SDKVersionLimit.allows(sdkVersion: sdk.version, newestSDK: toolchain.newestSDK) else { return false }
            if needsSwift, let newest = toolchain.newestSDK {
                return sdk.version.split(separator: ".").first == newest.split(separator: ".").first
            }
            return true
        }
        // Prefer any existing compatible pair over downloading another SDK.
        for toolchain in usable {
            if let sdk = sdks.sdks.filter({ compatibleSDK($0, toolchain) }).sorted(by: {
                if ($0.version == toolchain.selfTestSDK) != ($1.version == toolchain.selfTestSDK) {
                    return $0.version == toolchain.selfTestSDK
                }
                return $0.version.compare($1.version, options: .numeric) == .orderedDescending
            }).first {
                if toolchain.components.contains(where: { $0.selfCheckPassed == false })
                    || toolchain.selfTests?.contains(where: { !$0.passed }) == true {
                    return ["state": "blocked", "ready": false, "toolchainID": toolchain.id,
                            "toolchain": try foundation(JSONValue(encoding: toolchain)),
                            "message": "工具链已登记，但原生自检有失败项。请查看测试详情，不重复安装、不开始构建。"]
                }
                if justSelfTested && (toolchain.selfTestSDK != sdk.version || toolchain.selfTests?.isEmpty != false) {
                    return ["state": "blocked", "ready": false, "toolchainID": toolchain.id,
                            "toolchain": try foundation(JSONValue(encoding: toolchain)),
                            "message": "原生自检任务已结束，但尚无当前SDK对应的有效结果；停止自动重复自检，请查看任务事件。"]
                }
                if toolchain.selfTestSDK != sdk.version {
                    // A previous SDK may have been removed. Self-test checks
                    // the registered replacement; don't claim this pair tested.
                    let handle = try await submitEnvironmentStep(.toolchainSelfTest,
                        request: JSONValue(encoding: ToolchainSelfTestRequest(id: toolchain.id)),
                        ticket: ticket, journalKey: journalKey)
                    return try environmentPending(taskID: handle.taskID.rawValue, stage: "toolchainSelfTest", batch: nil)
                }
                guard let tests = toolchain.selfTests, !tests.isEmpty else {
                    let handle = try await submitEnvironmentStep(.toolchainSelfTest,
                        request: JSONValue(encoding: ToolchainSelfTestRequest(id: toolchain.id)),
                        ticket: ticket, journalKey: journalKey)
                    return try environmentPending(taskID: handle.taskID.rawValue, stage: "toolchainSelfTest", batch: nil)
                }
                defaults.removeObject(forKey: journalKey)
                return ["state": "ready", "ready": true, "toolchainID": toolchain.id, "sdkID": sdk.id,
                        "toolchain": try foundation(JSONValue(encoding: toolchain)),
                        "sdk": try foundation(JSONValue(encoding: sdk)),
                        "environment": ["toolchainID": toolchain.id, "sdkID": sdk.id],
                        "message": "已复核真实注册记录，工具链与兼容SDK可选用。继续当前项目projectCheck，返回检查通过后才能buildStart；环境就绪不代表构建成功。",
                        "projectBindingChanged": false]
            }
        }

        let operation: AppOperation
        let request: JSONValue
        if let toolchain = usable.first {
            let (sourcesValue, _) = try await send(.sdkList,
                try JSONValue(encoding: SDKListRequest(includeSources: true, readSources: true)))
            let listed = try sourcesValue.decode(SDKListResponse.self)
            var offers: [(url: String, branch: String, version: String)] = []
            for source in listed.sources ?? [] where source.enabled {
                guard let url = URL(string: source.url), url.scheme == "https", url.host != nil else { continue }
                for branch in source.branches ?? [] {
                    guard branch.hasPrefix(source.branchPrefix) else { continue }
                    let tail = String(branch.dropFirst(source.branchPrefix.count))
                    guard tail.lowercased().hasPrefix("iphoneos") else { continue }
                    let version = String(tail.dropFirst(8))
                    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
                    guard (1...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { $0 >= 48 && $0 <= 57 } }),
                          SDKVersionLimit.allows(sdkVersion: version, newestSDK: toolchain.newestSDK) else { continue }
                    if needsSwift, let newest = toolchain.newestSDK,
                       version.split(separator: ".").first != newest.split(separator: ".").first { continue }
                    offers.append((source.url, branch, version))
                }
            }
            let recommendation = needsSwift ? toolchain.compatibility?.recommendedSwiftSDK : toolchain.compatibility?.recommendedSDK
            let preferred = offers.first(where: { $0.version == recommendation }) ?? offers.sorted {
                $0.version.compare($1.version, options: .numeric) == .orderedDescending
            }.first
            guard let offer = preferred else {
                throw MinisDevFailure(code: "sdk_source_unavailable", message: "已安装工具链，但已启用SDK源未返回兼容的iPhoneOS SDK；这不是编译错误。",
                    details: ["sources": try foundation(sourcesValue), "toolchainID": toolchain.id,
                              "networkGuidance": Self.environmentNetworkGuidance])
            }
            if justSelfTested {
                return ["state": "blocked", "ready": false,
                        "message": "原生自检已结束，但登记环境仍缺兼容SDK。停止重复自检，请查看任务结果与SDK登记。"]
            }
            operation = .sdkImport
            request = try JSONValue(encoding: SDKImportRequest(source: .repository(url: offer.url, branch: offer.branch)))
        } else {
            // The worker fetches its self-test SDK automatically; do not block
            // toolchain setup merely because the installed SDK list is empty.
            let (catalogValue, _) = try await send(.toolchainCatalog, try JSONValue(encoding: ToolchainCatalogRequest()))
            let catalog = try catalogValue.decode(ToolchainCatalogResponse.self)
            let candidates = catalog.products.filter {
                $0.unsupportedReason == nil && $0.compatibility?.unavailableReason == nil
                    && (!needsSwift || ($0.supportsSwift == true && $0.swiftUnavailableReason == nil
                        && $0.swiftRequirements?.unavailableReason == nil))
            }.sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
            guard let product = candidates.first else {
                throw MinisDevFailure(code: "toolchain_unavailable", message: "Apple目录未返回适合当前设备的工具链，未猜测版本或绕过CPU/系统门禁。",
                    details: ["catalog": try foundation(catalogValue)])
            }
            operation = .toolchainSetup
            request = try JSONValue(encoding: ToolchainSetupRequest(source: .appleCatalog(productID: product.productID),
                components: needsSwift ? [.c, .swift] : [.c]))
        }
        let handle = try await submitEnvironmentStep(operation, request: request,
                                                     ticket: ticket, journalKey: journalKey)
        return try environmentPending(taskID: handle.taskID.rawValue, stage: operation.rawValue, batch: nil)
    }
    private func submitEnvironmentStep(_ operation: AppOperation, request: JSONValue,
                                       ticket: MinisDevRequest, journalKey: String) async throws -> TaskHandle {
        try ticket.check()
        let defaults = UserDefaults.standard
        defaults.set(["operation": operation.rawValue, "requestID": ticket.id,
                      "owner": ticket.sessionID ?? "manual"], forKey: journalKey)
        do {
            let (value, returned) = try await send(operation, request)
            guard returned.isEmpty else { throw MinisDevFailure(code: "invalid_response", message: "环境准备返回了意外描述符。") }
            let handle = try value.decode(TaskHandle.self)
            defaults.set(["operation": operation.rawValue, "requestID": ticket.id,
                          "taskID": handle.taskID.rawValue, "owner": ticket.sessionID ?? "manual"], forKey: journalKey)
            await MainActor.run {
                DevelopmentTaskStore.shared.add(handle, title: "自动准备工具链与 SDK", projectID: nil)
            }
            return handle
        } catch let failure as ApelinError {
            // A conflict/notFound may follow a mutation inside a worker. Only
            // definite pre-dispatch rejection proves no accepted task exists.
            if [.badRequest, .denied, .unknownOperation, .unsupportedVersion].contains(failure.code)
                || (failure.reason?.rawValue == "transportDisconnected" && !ticket.didSubmitMutation) {
                defaults.removeObject(forKey: journalKey)
            }
            throw failure
        }
    }
    private func environmentPending(taskID: String, stage: String, batch: JSONValue?) throws -> [String: Any] {
        var result: [String: Any] = ["state": "pending", "ready": false, "taskID": taskID,
            "stage": stage, "attachOperation": "environmentAttach", "continuePreparation": "environmentPrepare",
            "message": "已启动或接回Apelin原生环境任务。用environmentAttach读取进度至终态，再调用environmentPrepare复核；任务句柄不是安装成功。",
            "networkGuidance": Self.environmentNetworkGuidance]
        if let batch { result["task"] = try foundation(batch) }
        return result
    }
    private static var environmentNetworkGuidance: String {
        "SDK源SecureTransport/OSStatus -9806表示HTTPS/TLS连接被中断，不能据此断言编译失败或SDK不受支持。保留源URL、分支和原始错误；核对设备时间、网络/代理与源可达性，或用sdkImport导入真实附件/已验证HTTPS源。不得关闭证书校验、伪造安装记录或未知结果自动重发。"
    }
}


extension DevelopmentRuntime {
    /// Reuse the original Apelin four-string rebind algorithm, scoped to the
    /// host-derived current project and native checked registry digests.
    private func setProjectEnvironment(_ fields: [String: JSONValue], ticket: MinisDevRequest) async throws -> [String: Any] {
        guard Set(fields.keys).isSubset(of: ["toolchainID", "sdkID"]),
              !fields.isEmpty, fields.values.allSatisfy({ !($0.stringValue ?? "").isEmpty }) else {
            throw MinisDevFailure(code: "bad_request", message: "只接受真实已登记的toolchainID和／或sdkID。")
        }
        guard let sid = ticket.sessionID,
              let project = await MainActor.run(body: { DevelopmentWorkspaceStore.shared.project(for: sid) }) else {
            throw MinisDevFailure(code: "project_required", message: "请在已绑定项目的会话调用环境绑定；不按模型传入的路径或项目名猜目标。")
        }
        _ = try await send(.hello, try JSONValue(encoding: HelloRequest()))
        let scope = try ticket.local(mutation: false) {
            try DevelopmentProjectFiles.scope(name: project.name, projectID: project.id)
        }
        let before = try ticket.local(mutation: false) {
            try DevelopmentProjectFiles.read(path: "apelin-project.json", scope: scope)
        }
        guard let encoded = before["base64"] as? String, let bytes = Data(base64Encoded: encoded),
              let expected = before["sha256"] as? String,
              let original = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw MinisDevFailure(code: "invalid_manifest", message: "当前项目配置不能按原格式读取，未修改。")
        }
        guard (original["buildSystem"] as? String) != "external", (original["kind"] as? String) != "workspace" else {
            throw MinisDevFailure(code: "external_workspace", message: "这是外部构建工作区，不强绑Apelin构建环境。请沿原工程构建工具执行，不伪造原生配方。")
        }
        let choice = ProjectEnvironmentChoice(toolchainID: fields["toolchainID"]?.stringValue,
                                              sdkID: fields["sdkID"]?.stringValue)
        let (value, _) = try await send(.projectCheck,
            try JSONValue(encoding: ProjectCheckRequest(projectID: project.id, environment: choice)))
        let report = try value.decode(ProjectCheckResponse.self)
        let environmentErrors = report.diagnostics.filter { $0.severity == .error && $0.code.hasPrefix("environment.") }
        guard environmentErrors.isEmpty, let binding = report.environment else {
            throw MinisDevFailure(code: "environment_check_failed", message: "原生检查未返回兼容环境，未写入项目。",
                                  details: ["report": try foundation(value)])
        }
        let edit = try DevelopmentProjectEnvironmentEdit.rebind(bytes, toolchain: binding.toolchain, sdk: binding.sdk)
        let current = await MainActor.run { DevelopmentWorkspaceStore.shared.projectID(for: sid) }
        guard current == project.id else {
            throw MinisDevFailure(code: "project_scope_changed", message: "等待原生检查时会话项目已改变；原项目与新项目均未写入。")
        }
        let result = try ticket.local(mutation: edit.data != bytes) { () -> [String: Any] in
            let latest = try DevelopmentProjectFiles.read(path: "apelin-project.json", scope: scope)
            guard latest["sha256"] as? String == expected else {
                throw MinisDevFailure(code: "file_changed", message: "项目配置在检查期间被修改；保留更改，请重新读取并检查。")
            }
            if edit.data == bytes { return ["changed": false] }
            return try DevelopmentProjectFiles.write(path: "apelin-project.json", data: edit.data, scope: scope)
        }
        return ["projectID": project.id, "changed": edit.changed, "commit": result,
                "environment": try foundation(JSONValue(encoding: binding)),
                "report": try foundation(value),
                "next": "projectCheck → buildStart → buildAttach",
                "message": "仅更新当前项目环境绑定，构建前仍需重新projectCheck；未开始构建或安装产物。"]
    }
}
