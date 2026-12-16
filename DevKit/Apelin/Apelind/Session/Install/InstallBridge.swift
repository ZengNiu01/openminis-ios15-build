import ApelinCore
import ApelinProtocol
import CryptoKit
import Darwin
import Foundation

/// The session host's install bridge (Milestone 1 §8): the one place a
/// package reaches irisind, and the one place a managed package leaves.
///
/// Install: resolve the artifact (a build's, as the build worker recorded
/// it, or a file the app picked), copy it into root's private staging while
/// hashing it, refuse it unless the copy's digest is the one asked for (and
/// the build's), read its control file, apply the managed-package rules and
/// the agent's Confirm-mode rule, write the installation record with a
/// transaction ID chosen here, hand irisind the staged copy by descriptor,
/// relay its events into the task and keep its receipt. When irisind refuses
/// it, name the installed packages in its way (`InstallConflicts`), read
/// from the package database only then.
///
/// Every step that changes something is on disk first, so a host that stops
/// mid-way resumes: a staged install is submitted again under the same
/// transaction ID (irisind answers `dup` and runs nothing twice), a submitted
/// one is followed again from the last event relayed.
actor InstallBridge {
    struct Paths: Sendable {
        var installRoot: String
        /// `~/Documents/dev.openminis.devkit`, canonical: where artifacts may live.
        var dataFolder: String
        /// Root's, 0700.
        var staging: URL
    }

    static let maximumPackageBytes: Int64 = 4 << 30
    /// irisind is on demand: a miss is retried this long before it is an answer.
    static let serviceGrace: TimeInterval = 10
    /// A handshake sent and left unanswered this long is an answer too:
    /// launchd holds irisind's job, and its program never replies.
    static let handshakeLimit: TimeInterval = 20

    private let paths: Paths
    private let service: InstallService
    private let registry: TaskRegistry
    private let artifacts: ArtifactRegistry
    private let installations: InstallationStore
    private let packages: InstalledPackageSource
    private let fileLists: PackageFileLists
    private let approvals: ApprovalLedger
    private let pollInterval: TimeInterval
    private let grace: TimeInterval
    private let handshakeWait: TimeInterval
    /// What a handshake that failed, or a transaction that did, is put down to.
    private let diagnosis: InstallServiceDiagnosis
    private var checkedService = false
    /// Transactions followed past Irisin's `preparing` phase, after which its
    /// helper holds the package database's locks itself.
    private var pastDatabaseLocks: Set<UUID> = []

    init(
        paths: Paths,
        service: InstallService,
        registry: TaskRegistry,
        artifacts: ArtifactRegistry,
        installations: InstallationStore,
        packages: InstalledPackageSource,
        fileLists: PackageFileLists,
        approvals: ApprovalLedger,
        pollInterval: TimeInterval = 0.25,
        grace: TimeInterval = InstallBridge.serviceGrace,
        handshakeWait: TimeInterval = InstallBridge.handshakeLimit,
        diagnosis: InstallServiceDiagnosis? = nil,
    ) {
        self.paths = paths
        self.service = service
        self.registry = registry
        self.artifacts = artifacts
        self.installations = installations
        self.packages = packages
        self.fileLists = fileLists
        self.approvals = approvals
        self.pollInterval = pollInterval
        self.grace = grace
        self.handshakeWait = handshakeWait
        self.diagnosis = diagnosis ?? .live(installRoot: paths.installRoot)
    }

    // MARK: Explicit device-package removal (Minis 1.15.11)

    func listInstalled(_ request: InstalledPackageListRequest, caller: Caller) async throws -> InstalledPackageListResponse {
        guard case .app = caller else { throw ApelinError(.denied, "device package queries belong to the app") }
        if let id = request.packageID, !ManagedPackagePolicy.isValidPackageID(id) {
            throw ApelinError(.badRequest, "invalid packageID")
        }
        let values = try packages.installedPackages().values.filter {
            $0.isInstalled && (request.packageID == nil || $0.packageID == request.packageID)
        }.sorted { $0.packageID < $1.packageID }.map { entry in
            let protected = ManagedPackagePolicy.isReserved(entry.packageID, installed: entry, origin: .file)
            return InstalledDevicePackage(packageID: entry.packageID, version: entry.version,
                displayName: entry.displayName, removable: !protected,
                reason: protected ? "受保护的系统、引导环境或包管理器组件" : nil)
        }
        var removals: [DeviceRemovalSummary] = []
        for record in await registry.records(kind: .install)
            where record.resume?["deviceRemoval"]?.boolValue == true {
            guard let id = record.resume?["packageID"]?.stringValue,
                  request.packageID == nil || request.packageID == id,
                  let transactionID = record.resume?["transactionID"]?.stringValue,
                  let transaction = UUID(uuidString: transactionID) else { continue }
            var unknown = record.resume?["outcomeUnknown"]?.boolValue == true
            var receiptState = record.resume?["receiptState"]?.stringValue ?? record.state.rawValue
            if unknown, record.state.isTerminal,
               let status = try? await service.status(of: transaction), status.state.isFinished {
                let stillInstalled = try packages.installedPackages()[id]?.isInstalled == true
                if status.state != .succeeded || !stillInstalled {
                    unknown = false; receiptState = status.state.rawValue
                    await registry.resolveDeviceRemoval(record.id, transactionID: transactionID, state: receiptState)
                }
            }
            removals.append(DeviceRemovalSummary(taskID: record.id, packageID: id,
                transactionID: transactionID, state: receiptState, outcomeUnknown: unknown))
        }
        return InstalledPackageListResponse(packages: values, removals: removals.sorted { $0.taskID.rawValue < $1.taskID.rawValue })
    }

    private var preparingDeviceRemovals: Set<String> = []
    private var preparingPackageMutation = false

    func removeInstalled(_ request: RemoveInstalledPackageRequest, caller: Caller) async throws -> TaskHandle {
        guard !preparingPackageMutation else {
            throw ApelinError(.conflict, "另一个安装或卸载正在准备；未提交重复事务。")
        }
        preparingPackageMutation = true
        defer { preparingPackageMutation = false }

        guard case .app = caller else { throw ApelinError(.denied, "device package removal belongs to the app") }
        guard ManagedPackagePolicy.isValidPackageID(request.packageID), !request.expectedVersion.isEmpty,
              request.expectedVersion.utf8.count <= 256 else { throw ApelinError(.badRequest, "exact packageID and expectedVersion required") }
        // Reserve before suspension: two app requests cannot create two Irisin transactions.
        guard preparingDeviceRemovals.insert(request.packageID).inserted else {
            throw ApelinError(.conflict, "该包的卸载请求正在准备，请先查询原任务。")
        }
        defer { preparingDeviceRemovals.remove(request.packageID) }
        _ = try await listInstalled(InstalledPackageListRequest(packageID: request.packageID), caller: caller)
        for previous in await registry.records(kind: .install)
            where previous.resume?["deviceRemoval"]?.boolValue == true
                && previous.resume?["packageID"]?.stringValue == request.packageID {
            if !previous.state.isTerminal || previous.resume?["outcomeUnknown"]?.boolValue == true {
                throw ApelinError(.conflict, "该包已有未确定结果的卸载事务，请用buildAttach续查：\(previous.id.rawValue)")
            }
        }
        let allRecords = await installations.all()
        guard !allRecords.contains(where: { $0.packageID == request.packageID && [.staged, .submitted, .removing].contains($0.status) }) else {
            throw ApelinError(.conflict, "该包已有安装或移除事务，请先核对原任务。")
        }
        try await requireService()
        let freshRecords = await installations.all()
        guard !freshRecords.contains(where: { $0.packageID == request.packageID && [.staged, .submitted, .removing].contains($0.status) }) else {
            throw ApelinError(.conflict, "该包在连接期间出现其他安装或卸载事务，请先核对原任务。")
        }
        // Read again after the handshake; never remove a newer version than the user saw.
        let current = try packages.installedPackages()[request.packageID]
        guard let current, current.isInstalled, current.version == request.expectedVersion else {
            throw ApelinError(.conflict, "软件包已移除或版本已改变，请重新读取设备包状态。")
        }
        guard !ManagedPackagePolicy.isReserved(request.packageID, installed: current, origin: .file) else {
            throw ApelinError(.denied, "受保护的系统、引导环境或包管理器组件不在此插件卸载入口范围内。")
        }
        let handle = await registry.create(kind: .install, owner: nil)
        let transaction = UUID()
        let plan: JSONValue = .object([
            "deviceRemoval": .bool(true), "packageID": .string(request.packageID),
            "expectedVersion": .string(request.expectedVersion),
            "transactionID": .string(transaction.uuidString.lowercased()), "cursor": .string("0"),
            "outcomeUnknown": .bool(true),
        ])
        // Persist identity before the first Irisin submission. A restart uses this same UUID.
        await registry.setResume(handle.taskID, plan)
        await registry.append(handle.taskID, kind: "stage", payload: .object([
            "stage": .string("removing"), "packageID": .string(request.packageID),
            "transactionID": .string(transaction.uuidString.lowercased()),
        ]))
        Task { await self.runDeviceRemoval(handle.taskID, plan: plan) }
        return handle
    }

    private func runDeviceRemoval(_ taskID: TaskID, plan original: JSONValue, submit: Bool = true) async {
        guard let id = original["packageID"]?.stringValue,
              let version = original["expectedVersion"]?.stringValue,
              let transaction = original["transactionID"]?.stringValue.flatMap(UUID.init(uuidString:)) else { return }
        var plan = original
        var cursor = UInt64(original["cursor"]?.stringValue ?? "0") ?? 0
        var observedAmbiguousSubmission = false
        var submissionDefinitelyRejected = false
        do {
            // Irisin deduplicates this transaction UUID. Never generate another UUID on reconnect.
            if submit {
                _ = try await withServiceGrace {
                    do { return try await self.service.removePackage(transaction: transaction, packageID: id) }
                    catch {
                        let known = (error as? InstallServiceError)?.definitelyRejected == true
                        if !known { observedAmbiguousSubmission = true }
                        submissionDefinitelyRejected = known && !observedAmbiguousSubmission
                        throw error
                    }
                }
            }
            var missingSince: Date?
            while true {
                do {
                    let batch = try await service.events(of: transaction, after: cursor)
                    missingSince = nil
                    for event in batch.events where event.sequence > cursor {
                        await registry.append(taskID, kind: "irisin", payload: Self.payload(event))
                        cursor = event.sequence
                    }
                    if case var .object(fields) = plan {
                        fields["cursor"] = .string(String(cursor)); plan = .object(fields)
                        await registry.setResume(taskID, plan)
                    }
                    if batch.status.state.isFinished, cursor + 1 >= batch.status.nextSequence {
                        if batch.status.state == .succeeded {
                            // Receipt plus actual package state, not a task handle or empty installation list.
                            if try packages.installedPackages()[id]?.isInstalled == true {
                                throw ApelinError(.conflict, "Irisin报告完成，但设备仍显示该包已安装，请核对事务结果。")
                            }
                            for record in await installations.all() where record.packageID == id && record.status == .installed {
                                _ = try await installations.update(record.installationID) {
                                    $0.status = .removed; $0.removalReceipt = Self.receipt(batch.status)
                                    $0.removalTransactionID = transaction.uuidString.lowercased(); $0.removalTaskID = taskID.rawValue
                                }
                            }
                            if case var .object(fields) = plan {
                                fields["outcomeUnknown"] = .bool(false); await registry.setResume(taskID, .object(fields))
                            }
                            let result: JSONValue = .object([
                                "packageID": .string(id), "version": .string(version),
                                "transactionID": .string(transaction.uuidString.lowercased()),
                                "respringPerformed": .bool(false), "packageStateVerified": .bool(true),
                            ])
                            await registry.append(taskID, kind: "removed", payload: result)
                            await registry.append(taskID, kind: TaskEvent.stateKind, payload: .object([
                                "state": .string(TaskState.succeeded.rawValue), "result": result,
                            ]))
                        } else {
                            // A terminal Irisin receipt resolves whether it ran, even if it failed.
                            if case var .object(fields) = plan {
                                fields["outcomeUnknown"] = .bool(false); await registry.setResume(taskID, .object(fields))
                            }
                            await registry.finish(taskID, .failed, message: batch.status.failureText ?? "Irisin卸载事务未成功。")
                        }
                        return
                    }
                    if !batch.events.isEmpty, cursor + 1 < batch.status.nextSequence { continue }
                } catch let error as InstallServiceError where error.isTransient {
                    let since = missingSince ?? Date(); missingSince = since
                    if Date().timeIntervalSince(since) > 60 { throw error }
                }
                // Stopping observation does not cancel a submitted package transaction.
                if let record = await registry.record(taskID), record.state.isTerminal { return }
                try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
            }
        } catch {
            if submissionDefinitelyRejected {
                await registry.resolveDeviceRemoval(taskID, transactionID: transaction.uuidString.lowercased(), state: "refused")
                await registry.finish(taskID, .failed, message: "Irisin明确拒绝提交，未执行卸载：" + Self.message(error))
                return
            }
            await registry.append(taskID, kind: "outcome_unknown", payload: .object([
                "transactionID": .string(transaction.uuidString.lowercased()),
                "do_not_retry": .bool(true), "packageID": .string(id),
            ]))
            await registry.finish(taskID, .failed,
                message: "卸载结果待核对，保留原事务\(transaction.uuidString.lowercased())，请勿新建卸载请求：" + Self.message(error))
        }
    }

    // MARK: Install

    func install(_ request: InstallPackageRequest, caller: Caller, input: OwnedDescriptor? = nil) async throws -> TaskHandle {
        guard !preparingPackageMutation else {
            throw ApelinError(.conflict, "另一个安装或卸载正在准备；未提交重复事务。")
        }
        preparingPackageMutation = true
        defer { preparingPackageMutation = false }

        guard let digest = InstallDigest.normalized(request.digest) else {
            throw ApelinError(.badRequest, "digest must be the package's SHA-256: 64 hex digits")
        }

        // What is being installed, and who says so.
        let origin: InstallationRecord.Origin
        let source: String
        var artifact: ArtifactRegistry.Artifact?
        // The package ID the source promises, when the control file cannot be read.
        var expectedPackage: String?
        guard (request.input == nil) == (input == nil), request.input == nil || request.input?.index == 0 else {
            throw ApelinError(.badRequest, "安装文件描述符须唯一匹配slot 0。")
        }
        if input != nil {
            guard caller == .app, request.artifactID == "input" else {
                throw ApelinError(.denied, "只有已验证Minis app可以提交原始附件描述符。")
            }
            origin = .file
            source = "attachment-descriptor"
        } else if let toolchain = Self.toolchainID(request.artifactID) {
            // apelin-environment's local toolchain package (or the app
            // reinstalling it): `Environment/Artifacts/<artifactID>.deb`.
            guard caller == .app || caller.isEnvironment else {
                throw ApelinError(.denied, "a toolchain package is installed by the environment worker or the app")
            }
            origin = .environment
            source = paths.dataFolder + "/Environment/Artifacts/" + request.artifactID + ".deb"
            expectedPackage = ManagedPackagePolicy.toolchainPrefix + toolchain
        } else if request.artifactID.hasPrefix("file:") {
            guard caller == .app else {
                throw ApelinError(.denied, "only the app installs a file; the agent installs build artifacts")
            }
            let relative = String(request.artifactID.dropFirst(5))
            guard CanonicalPath.isPlainRelative(relative) else {
                throw ApelinError(.badRequest, "file: takes a path inside ~/Documents/dev.openminis.devkit")
            }
            origin = .file
            source = paths.dataFolder + "/" + relative
        } else {
            guard let found = await artifacts.artifact(request.artifactID) else {
                throw ApelinError(.notFound, "no build produced artifact \(request.artifactID)")
            }
            guard found.digest == digest else {
                throw ApelinError(.conflict, "artifact \(request.artifactID) is \(found.digest), not \(digest)")
            }
            guard caller == .app || caller.isAgent else {
                throw ApelinError(.denied, "build artifacts are installed by the app or the agent")
            }
            origin = .build
            source = found.path
            artifact = found
            expectedPackage = found.packageID
        }

        // Confirm mode, decided here whatever the agent concluded.
        if case let .worker(.agent, session) = caller {
            try await checkAgentInstall(artifact: artifact, session: session)
        }

        guard preparingDeviceRemovals.isEmpty else {
            throw ApelinError(.conflict, "有设备插件卸载正在准备，请先读取原任务。")
        }
        for task in await registry.records(kind: .install)
            where task.resume?["deviceRemoval"]?.boolValue == true {
            if !task.state.isTerminal || task.resume?["outcomeUnknown"]?.boolValue == true {
                throw ApelinError(.conflict, "设备卸载结果尚待核对，请先查询installedPackageList及buildAttach：" + task.id.rawValue)
            }
        }
        try await requireService()

        let installationID = UUID().uuidString.lowercased()
        let staged = paths.staging.appendingPathComponent(installationID + ".deb")
        let control: DebControlPeek.Control?
        do {
            let stagedDigest = try stage(from: source, to: staged, descriptor: input)
            guard stagedDigest == digest else {
                throw ApelinError(
                    .conflict,
                    "the package's SHA-256 is \(stagedDigest), not \(digest); it changed after it was approved",
                )
            }
            control = try readControl(staged)
        } catch {
            unlink(staged.path)
            throw error
        }

        let packageID: String
        let version: String
        switch (control, expectedPackage) {
        case let (control?, expected):
            if let expected, expected != control.packageID {
                unlink(staged.path)
                throw ApelinError(
                    .conflict,
                    "the package was expected to be \(expected); its control file says \(control.packageID)",
                )
            }
            packageID = control.packageID
            version = control.version
        case let (nil, expected?):
            // A control member compressed with something system code cannot
            // read (zstd): judged by the ID its source promised, and checked
            // against what irisind reports once it has read the package.
            packageID = expected
            version = artifact?.version ?? ""
        default:
            unlink(staged.path)
            throw ApelinError(
                .badRequest,
                "the package's control file could not be read (gzip, xz or uncompressed control members only)",
            )
        }

        do {
            try await ManagedPackagePolicy.checkInstall(
                packageID: packageID,
                origin: origin,
                installed: packages.installedPackages(),
                records: installations.all(),
            )
        } catch {
            unlink(staged.path)
            throw error
        }

        let handle = await registry.create(kind: .install, owner: nil)
        let now = Date()
        let record = InstallationRecord(
            installationID: installationID,
            origin: origin,
            artifactID: request.artifactID,
            artifactDigest: digest,
            projectID: artifact?.projectID,
            buildID: artifact?.buildID,
            packageID: packageID,
            version: version,
            packagingDigest: artifact?.packagingDigest,
            transactionID: UUID().uuidString.lowercased(),
            taskID: handle.taskID.rawValue,
            status: .staged,
            createdAt: now,
            updatedAt: now,
            followedSeq: 0,
            receipt: nil,
            removalTransactionID: nil,
            removalTaskID: nil,
            removalReceipt: nil,
        )
        do {
            try await installations.save(record)
        } catch {
            unlink(staged.path)
            await registry.finish(handle.taskID, .failed, message: Self.message(error))
            throw error
        }
        await registry.setResume(handle.taskID, .object(["installationID": .string(installationID)]))
        await registry.append(handle.taskID, kind: "stage", payload: .object([
            "stage": .string("staged"), "installationID": .string(installationID), "packageID": .string(packageID),
            "version": .string(version), "digest": .string(digest), "transactionID": .string(record.transactionID),
        ]))
        Task { await self.runInstall(installationID, taskID: handle.taskID) }
        return handle
    }

    /// Who is in the way of the install irisind just refused: the package's
    /// files as its build recorded them and its control's relations, against
    /// the package database as it is now.
    private func conflicts(
        blocking record: InstallationRecord,
        staged: URL,
    ) async -> (found: [InstallConflict], explanation: String?) {
        let files = await artifacts.artifact(record.artifactID)?.packageFiles ?? []
        let control = try? readControl(staged)
        guard let installed = try? packages.installedPackages() else { return ([], nil) }
        let found = await InstallConflicts.find(
            packageID: record.packageID,
            packageFiles: files,
            control: control,
            installed: installed,
            lists: fileLists,
            records: installations.all(),
        )
        return (found, InstallConflicts.explanation(found, installed: installed))
    }

    private func checkAgentInstall(artifact: ArtifactRegistry.Artifact?, session: String?) async throws {
        guard let artifact else { throw ApelinError(.denied, "the agent installs build artifacts only") }
        guard await approvals.mode(session: session).asks else { return }
        guard let project = artifact.projectID, let packaging = artifact.packagingDigest else {
            throw ApelinError(
                .denied,
                "approval required: the build recorded no packaging digest for \(artifact.artifactID), so the host cannot tell it matches the template",
            )
        }
        guard try await approvals.allows(packaging, kind: .packaging, project: project) else {
            throw ApelinError(
                .denied,
                "approval required: the packaging description \(packaging) of project \(project) changed since the template and was never approved",
            )
        }
    }

    private func runInstall(_ installationID: String, taskID: TaskID) async {
        guard var record = await installations.record(installationID) else {
            await registry.finish(taskID, .failed, message: "This installation could not be found. Try again.")
            return
        }
        guard let transaction = UUID(uuidString: record.transactionID) else {
            await registry.finish(taskID, .failed, message: "This installation's details are damaged. Install the package again.")
            return
        }
        let staged = paths.staging.appendingPathComponent(installationID + ".deb")
        // The package ID its source promised, before irisind names its own.
        let expected = record.packageID
        defer {
            if record.status != .staged {
                unlink(staged.path)
            }
        }

        var submissionDefinitelyRejected = false
        var observedAmbiguousSubmission = false
        do {
            if record.status == .staged {
                let descriptor = open(staged.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard descriptor >= 0 else {
                    throw ApelinError(.internal, "The package to install could not be found. Install it again.")
                }
                defer { close(descriptor) }
                // Persist intent before enqueue. A lost acknowledgement is
                // not proof that Irisin did not start this transaction.
                record = try await installations.update(installationID) { $0.status = .submitted }
                let status = try await withServiceGrace {
                    do {
                        return try await self.service.submitInstall(
                            transaction: transaction,
                            descriptor: descriptor,
                            sha256: record.artifactDigest,
                        )
                    } catch {
                        let known = (error as? InstallServiceError)?.definitelyRejected == true
                        if !known { observedAmbiguousSubmission = true }
                        // A later refusal cannot undo an earlier lost reply.
                        submissionDefinitelyRejected = known && !observedAmbiguousSubmission
                        throw error
                    }
                }
                record = try await installations.update(installationID) { $0.status = .submitted }
                await registry.append(taskID, kind: "stage", payload: .object([
                    "stage": .string("submitted"),
                    "transactionID": .string(record.transactionID),
                    "duplicate": .bool(status.duplicate),
                ]))
            }
            let final = try await follow(
                transaction,
                after: record.followedSeq,
                taskID: taskID,
                installationID: installationID,
            )
            // A follow taken up past the first event missed the phases before it.
            let lockedOut = pastDatabaseLocks.remove(transaction) == nil && record.followedSeq == 0
            let receipt = Self.receipt(final)
            if final.state == .succeeded {
                record = try await installations.update(installationID) {
                    $0.status = .installed
                    $0.receipt = receipt
                    $0.packageID = final.packageID ?? $0.packageID
                    if let version = final.version, !version.isEmpty {
                        $0.version = version
                    }
                }
                await finishInstalled(record, expecting: expected, taskID: taskID)
            } else if landed(record) {
                // irisind lost track of an install that went through: the
                // package database has the last word.
                record = try await installations.update(installationID) {
                    $0.status = .installed
                    $0.receipt = receipt
                    $0.receipt?.confirmed = true
                }
                await noteLanded(record, after: Self.unfinished(final), taskID: taskID)
                await finishInstalled(record, expecting: expected, taskID: taskID)
            } else {
                record = try await installations.update(installationID) {
                    $0.status = .failed
                    $0.receipt = receipt
                }
                let inTheWay = await conflicts(blocking: record, staged: staged)
                for conflict in inTheWay.found {
                    await registry.append(taskID, kind: "conflict", payload: try? JSONValue(encoding: conflict))
                }
                var message = final.failureText ?? Self.unfinished(final)
                    + ", and \(record.packageID) \(record.version) is not installed. Try again."
                if lockedOut, let busy = databaseBusy() {
                    // Irisin's helper takes the database's locks, without
                    // waiting, as its transaction starts: a failure before
                    // it got further was most likely theirs.
                    let reported: String = final.failureText ?? "\(Self.unfinished(final))."
                    message = "\(busy) Irisin reported: \(reported)"
                } else if let explanation = inTheWay.explanation {
                    message = final.failureText.map { "\(explanation) Irisin reported: \($0)" } ?? explanation
                }
                await registry.finish(taskID, .failed, message: message)
            }
        } catch {
            let neverSubmitted = record.status == .staged || submissionDefinitelyRejected
            if neverSubmitted {
                record.status = .failed
                _ = try? await installations.update(installationID) { $0.status = .failed }
            }
            // Submitted, then irisind could no longer be followed: it may
            // have finished all the same.
            if record.status == .submitted, landed(record),
               let installed = try? await installations.update(installationID, {
                   $0.status = .installed
                   $0.receipt = InstallationRecord.Receipt(
                       state: "unknown",
                       failureText: Self.message(error),
                       finishedAt: Date(),
                       confirmed: true,
                   )
               })
            {
                record = installed
                await noteLanded(record, after: Self.message(error), taskID: taskID)
                await finishInstalled(record, expecting: expected, taskID: taskID)
                return
            }
            if !neverSubmitted {
                await registry.append(taskID, kind: "outcome_unknown", payload: .object([
                    "outcome_unknown": .bool(true), "do_not_retry": .bool(true),
                    "transactionID": .string(record.transactionID),
                ]))
            }
            await registry.finish(
                taskID,
                .failed,
                message: neverSubmitted ? submissionFailure(error)
                    : "OUTCOME_UNKNOWN: transaction \(record.transactionID) may still be running. Do not retry installation; reconcile Irisin status first. " + Self.message(error),
            )
        }
    }

    /// Whether the package database shows this install done, whatever
    /// irisind answered: the package installed at the version submitted,
    /// its file list written since the installation was recorded. A
    /// reinstall of the version already there writes the list again, so it
    /// counts; a package that was there all along does not.
    private func landed(_ record: InstallationRecord) -> Bool {
        guard let current = try? packages.installedPackages()[record.packageID], current.isInstalled,
              current.version == record.version,
              let written = fileLists.written(of: record.packageID)
        else { return false }
        // A file's time is kept to the second on some volumes.
        return written.timeIntervalSince(record.createdAt) > -1
    }

    private func noteLanded(_ record: InstallationRecord, after problem: String, taskID: TaskID) async {
        NSLog("apelind-session: %@ %@ is installed although: %@", record.packageID, record.version, problem)
        await registry.append(taskID, kind: "stage", payload: .object([
            "stage": .string("confirmed"),
            "note": .string(
                "\(problem). The package database shows \(record.packageID) \(record.version) installed, so the installation is recorded.",
            ),
        ]))
    }

    /// What irisind's last status says of an install it did not call a
    /// success and gave no text for.
    private static func unfinished(_ status: InstallTransactionStatus) -> String {
        let exit = status.exitStatus.map { ", exit status \($0)" } ?? ""
        return "Irisin ended the installation as \(status.state.rawValue)\(exit) without saying why"
    }

    /// The task's end for a record now installed.
    private func finishInstalled(_ record: InstallationRecord, expecting expected: String, taskID: TaskID) async {
        // irisind read a different package than its source promised:
        // installed (and recorded, so it can be removed), but loudly.
        guard record.packageID == expected else {
            await registry.finish(
                taskID,
                .failed,
                message: "Installed \(record.packageID) instead of \(expected). Details are saved in installation \(record.installationID).",
            )
            return
        }
        let result = InstallResult(
            installationID: record.installationID,
            transactionID: record.transactionID,
            packageID: record.packageID,
            version: record.version,
            artifactDigest: record.artifactDigest,
            projectID: record.projectID,
            buildID: record.buildID,
        )
        let resultValue = try? JSONValue(encoding: result)
        await registry.append(taskID, kind: "result", payload: resultValue)
        // The last event carries the result too, for a reader that only keeps the last.
        await registry.append(taskID, kind: TaskEvent.stateKind, payload: .object([
            "state": .string(TaskState.succeeded.rawValue), "result": resultValue ?? .null,
        ]))
    }

    // MARK: Remove

    func remove(_ request: RemovePackageRequest, caller: Caller) async throws -> TaskHandle {
        guard !preparingPackageMutation else {
            throw ApelinError(.conflict, "另一个安装或卸载正在准备；未提交重复事务。")
        }
        preparingPackageMutation = true
        defer { preparingPackageMutation = false }

        guard InstallationStore.validID(request.installationID) else {
            throw ApelinError(.badRequest, "an installation ID is the lowercase UUID returned by the install")
        }
        let record = await installations.record(request.installationID)
        for task in await registry.records(kind: .install)
            where task.resume?["deviceRemoval"]?.boolValue == true {
            if !task.state.isTerminal || task.resume?["outcomeUnknown"]?.boolValue == true {
                throw ApelinError(.conflict, "有设备卸载结果未确定，请先核对原任务：" + task.id.rawValue)
            }
        }
        if let record, record.status == .submitted || record.status == .removing {
            throw ApelinError(.conflict, "An earlier install/removal has unresolved outcome; reconcile it before creating another.")
        }
        try await ManagedPackagePolicy.checkRemoval(
            record,
            installed: packages.installedPackages(),
            records: installations.all(),
        )
        guard var record else { throw ApelinError(.notFound, "no installation \(request.installationID)") }
        try Self.checkRemover(caller, of: record)

        // Removal is confirmed every time under Confirm (§7), whatever was approved before.
        if case let .worker(.agent, session) = caller, await approvals.mode(session: session).asks {
            guard let session,
                  await approvals.takeRemoval(installationID: record.installationID, session: session)
            else {
                throw ApelinError(
                    .denied,
                    "approval required: removing \(record.packageID) needs the user's approval for this removal",
                )
            }
        }

        try await requireService()
        let handle = await registry.create(kind: .install, owner: nil)
        do {
            record = try await installations.update(record.installationID) {
                $0.status = .removing
                $0.removalTransactionID = UUID().uuidString.lowercased()
                $0.removalTaskID = handle.taskID.rawValue
                $0.followedSeq = 0
            }
        } catch {
            await registry.finish(handle.taskID, .failed, message: Self.message(error))
            throw error
        }
        await registry.setResume(
            handle.taskID,
            .object(["installationID": .string(record.installationID), "removal": .bool(true)]),
        )
        await registry.append(handle.taskID, kind: "stage", payload: .object([
            "stage": .string("removing"), "installationID": .string(record.installationID),
            "packageID": .string(record.packageID), "transactionID": .string(record.removalTransactionID ?? ""),
        ]))
        Task { await self.runRemoval(record.installationID, taskID: handle.taskID) }
        return handle
    }

    private func runRemoval(_ installationID: String, taskID: TaskID) async {
        guard let record = await installations.record(installationID),
              let transaction = record.removalTransactionID.flatMap(UUID.init(uuidString:))
        else {
            await registry.finish(taskID, .failed, message: "This installation could not be found. Try again.")
            return
        }
        var submitted = false
        do {
            // Submitting again under the same ID is safe: irisind answers `dup`.
            _ = try await withServiceGrace {
                try await self.service.removePackage(transaction: transaction, packageID: record.packageID)
            }
            submitted = true
            let final = try await follow(
                transaction,
                after: record.followedSeq,
                taskID: taskID,
                installationID: installationID,
            )
            // A follow taken up past the first event missed the phases before it.
            let lockedOut = pastDatabaseLocks.remove(transaction) == nil && record.followedSeq == 0
            let receipt = Self.receipt(final)
            if final.state == .succeeded {
                try await installations.update(installationID) {
                    $0.status = .removed
                    $0.removalReceipt = receipt
                }
                if let line = pruneToolchainTree(of: record.packageID) {
                    await registry.append(taskID, kind: "log", payload: .object(["line": .string(line)]))
                }
                let removed: JSONValue = .object([
                    "installationID": .string(installationID), "packageID": .string(record.packageID),
                    "transactionID": .string(transaction.uuidString.lowercased()),
                ])
                await registry.append(taskID, kind: "removed", payload: removed)
                await registry.append(taskID, kind: TaskEvent.stateKind, payload: .object([
                    "state": .string(TaskState.succeeded.rawValue), "removed": removed,
                ]))
            } else {
                try await installations.update(installationID) {
                    $0.status = .installed
                    $0.removalReceipt = receipt
                }
                var message = final.failureText ?? "Irisin could not remove the package. Try again."
                if lockedOut, let busy = databaseBusy() {
                    message = final.failureText.map { "\(busy) Irisin reported: \($0)" } ?? busy
                }
                await registry.finish(taskID, .failed, message: message)
            }
        } catch {
            await registry.finish(taskID, .failed, message: submitted ? Self.message(error) : submissionFailure(error))
        }
    }

    /// Who removes what, beyond `ManagedPackagePolicy`: the app any record;
    /// the agent what a build installed, as it installs nothing else; the
    /// environment worker its toolchains only.
    private static func checkRemover(_ caller: Caller, of record: InstallationRecord) throws {
        switch caller {
        case .app:
            return
        case .worker(.agent, _):
            switch record.origin {
            case .build:
                return
            case .environment:
                throw ApelinError(.denied, "Apelin's toolchain packages are removed in Settings, not by the agent.")
            case .file:
                throw ApelinError(
                    .denied,
                    "This package was installed from a file, not by a project's build, so the agent cannot remove it. Remove it with your preferred package manager.",
                )
            }
        case .worker(.environment, _):
            guard record.origin == .environment else {
                throw ApelinError(
                    .denied,
                    "the environment worker removes the toolchain packages it installed, nothing else",
                )
            }
        case .worker:
            throw ApelinError(.denied, "removePackage is not available to this caller")
        }
    }

    // MARK: List

    /// Per package still on the device, the newest record this bridge
    /// installed it under, newest first, each with whether `remove` from
    /// this caller would act on it and, if not, the refusal it would give.
    func list(_ request: InstallationListRequest, caller: Caller) async throws -> InstallationListResponse {
        let installed = try packages.installedPackages()
        let records = await installations.all()
        var newest: [String: InstallationRecord] = [:]
        // Oldest first: a later install of a package supersedes an earlier
        // one, and a removal under way is listed as that, not as the
        // install before it.
        for record in records where record.status == .installed || record.status == .removing {
            newest[record.packageID] = record
        }
        let listed = newest.values.filter {
            installed[$0.packageID]?.isInstalled == true
                && (request.packageID == nil || $0.packageID == request.packageID)
                && (request.projectID == nil || $0.projectID == request.projectID)
        }
        return InstallationListResponse(installations: listed.sorted { $0.createdAt > $1.createdAt }.map { record in
            var refusal: String?
            do {
                try ManagedPackagePolicy.checkRemoval(record, installed: installed, records: records)
                try Self.checkRemover(caller, of: record)
            } catch {
                refusal = Self.message(error)
            }
            return InstallationSummary(
                installationID: record.installationID,
                packageID: record.packageID,
                version: record.version,
                projectID: record.projectID,
                buildID: record.buildID,
                installedAt: record.receipt?.finishedAt ?? record.createdAt,
                removable: refusal == nil,
                reason: refusal,
            )
        })
    }

    // MARK: Toolchain folders

    /// After a toolchain package's removal: the folders roothide's `.jbroot`
    /// links kept from going (`ToolchainTreePruner`). Answers the line for
    /// the removal's log; nil for another package, or nothing left behind.
    private func pruneToolchainTree(of packageID: String) -> String? {
        guard let id = ToolchainTreePruner.toolchainID(packageID: packageID) else { return nil }
        let folder = "usr/lib/zengniu-minis-devkit/toolchains/" + id
        switch ToolchainTreePruner.prune(installRoot: paths.installRoot, id: id) {
        case .pruned: return "Removed the empty folders the toolchain left in \(folder)."
        case .absent: return nil
        case let .kept(reason): return "Left \(folder) in place: \(reason)."
        }
    }

    /// At start, before anything can install: the folders left behind by
    /// every toolchain whose package is not on the device and that no
    /// install or removal still handles — after a removal nothing pruned (an
    /// earlier Apelin's, or one cut short), or files taken away outside
    /// Apelin. A tree whose package dpkg lists is dpkg's, and stays.
    func pruneLeftoverToolchains() async {
        // Without the package list, a tree in use cannot be told apart.
        guard let database = try? packages.installedPackages() else { return }
        let handled = await Set(installations.all().filter {
            [.staged, .submitted, .removing].contains($0.status)
        }.map(\.packageID))
        for id in ToolchainTreePruner.toolchainIDs(installRoot: paths.installRoot) {
            let packageID = ManagedPackagePolicy.toolchainPrefix + id
            // dpkg may keep a removed package's stanza, as `… not-installed`.
            if let entry = database[packageID], !entry.status.hasSuffix(" not-installed") {
                continue
            }
            guard !handled.contains(packageID) else { continue }
            if ToolchainTreePruner.prune(installRoot: paths.installRoot, id: id) == .pruned {
                NSLog("apelind-session: removed the empty folders toolchain %@ left", id)
            }
        }
    }

    // MARK: Respring

    func respring() async throws {
        try await requireService()
        let transaction = UUID()
        _ = try await withServiceGrace { try await self.service.respring(transaction: transaction) }
    }

    // MARK: Resume

    /// Picks up an install or removal task the previous host left running.
    func resume(_ record: TaskRegistry.Record) async -> Bool {
        if record.resume?["deviceRemoval"]?.boolValue == true, let plan = record.resume {
            Task { await self.runDeviceRemoval(record.id, plan: plan, submit: false) }
            return true
        }
        guard let installationID = record.resume?["installationID"]?.stringValue,
              let installation = await installations.record(installationID) else { return false }
        await registry.append(record.id, kind: "stage", payload: .object(["stage": .string("resumed")]))
        if record.resume?["removal"]?.boolValue == true {
            guard installation.status == .removing else { return false }
            Task { await self.runRemoval(installationID, taskID: record.id) }
            return true
        }
        guard installation.status == .staged || installation.status == .submitted else { return false }
        Task { await self.runInstall(installationID, taskID: record.id) }
        return true
    }

    /// Records whose task ended before irisind did (the host lost contact):
    /// ask irisind how the transaction ended and keep the receipt.
    func reconcile() async {
        for record in await installations.all() where record.status == .submitted || record.status == .removing {
            let removing = record.status == .removing
            guard let transaction = (removing ? record.removalTransactionID : record.transactionID).flatMap(UUID.init(uuidString:)),
                  let task = (removing ? record.removalTaskID : record.taskID).map({ TaskID(rawValue: $0) }),
                  await registry.record(task)?.state.isTerminal ?? true,
                  let status = try? await service.status(of: transaction), status.state.isFinished else { continue }
            let receipt = Self.receipt(status)
            _ = try? await installations.update(record.installationID) {
                if removing {
                    $0.status = status.state == .succeeded ? .removed : .installed
                    $0.removalReceipt = receipt
                } else {
                    $0.status = status.state == .succeeded ? .installed : .failed
                    $0.receipt = receipt
                }
            }
        }
    }

    // MARK: Helpers

    /// Relays irisind's events into the task until the transaction ends.
    private func follow(
        _ transaction: UUID,
        after: UInt64,
        taskID: TaskID,
        installationID: String,
    ) async throws -> InstallTransactionStatus {
        var cursor = after
        var missingSince: Date?
        while true {
            do {
                let batch = try await service.events(of: transaction, after: cursor)
                missingSince = nil
                for event in batch.events where event.sequence > cursor {
                    await registry.append(taskID, kind: "irisin", payload: Self.payload(event))
                    cursor = event.sequence
                    if let phase = event.phase, phase != "preparing" {
                        pastDatabaseLocks.insert(transaction)
                    }
                }
                if !batch.events.isEmpty {
                    _ = try? await installations.update(installationID) { $0.followedSeq = cursor }
                }
                if batch.status.state.isFinished, cursor + 1 >= batch.status.nextSequence {
                    return batch.status
                }
                if !batch.events.isEmpty, cursor + 1 < batch.status.nextSequence {
                    continue
                }
            } catch let error as InstallServiceError where error.isTransient {
                let since = missingSince ?? Date()
                missingSince = since
                if Date().timeIntervalSince(since) > 60 {
                    throw error
                }
            }
            if let record = await registry.record(taskID), record.state.isTerminal {
                throw ApelinError(.cancelled, "the task ended")
            }
            try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
    }

    private func withServiceGrace<T>(_ body: () async throws -> T) async throws -> T {
        let start = Date()
        while true {
            do {
                return try await body()
            } catch let error as InstallServiceError
                where error.isTransient && Date().timeIntervalSince(start) < grace
            {
                try? await Task.sleep(nanoseconds: retryNanoseconds)
            }
        }
    }

    /// Between two attempts within the grace: a second, or less for a grace
    /// shorter than four.
    private var retryNanoseconds: UInt64 {
        UInt64(min(1, grace / 4) * 1_000_000_000)
    }

    /// irisind's handshake, retried through the grace like any call, and
    /// each attempt bounded besides: an answer that never comes would hold
    /// the install, and the setup waiting on it, for good.
    private func handshake() async throws -> InstallServiceInfo {
        let start = Date()
        let service = service
        while true {
            let left = max(handshakeWait - Date().timeIntervalSince(start), 0.05)
            let attempt = await Patience.answer(within: left) { () async -> Result<InstallServiceInfo, Error> in
                do {
                    return try await .success(service.serviceInfo())
                } catch {
                    return .failure(error)
                }
            }
            switch attempt {
            case nil:
                // The call is still out; give it up so it does not stay so.
                service.reset()
                throw InstallServiceError(.noAnswer)
            case let .success(info)?:
                return info
            case let .failure(error as InstallServiceError)?
                where error.isTransient && Date().timeIntervalSince(start) < grace:
                try? await Task.sleep(nanoseconds: retryNanoseconds)
            case let .failure(error)?:
                throw error
            }
        }
    }

    private func requireService() async throws {
        guard !checkedService else { return }
        let info: InstallServiceInfo
        do {
            info = try await handshake()
        } catch let error as InstallServiceError {
            switch error.code {
            case .unavailable, .interrupted, .noAnswer:
                let problem = diagnosis.problem(after: error.code, packages: packages)
                NSLog(
                    "apelind-session: irisind did not answer the handshake (%@); found %@",
                    error.description,
                    String(describing: problem),
                )
                throw ApelinError(.unavailable, problem.message)
            default: throw ApelinError(.unavailable, Self.message(error))
            }
        }
        let missing = InstallServiceRequirement.capabilities.subtracting(info.capabilities)
        guard missing.isEmpty else {
            NSLog("apelind-session: irisind lacks %@", missing.sorted().joined(separator: ", "))
            throw ApelinError(
                .unavailable,
                "This version of Irisin cannot install packages for Apelin. Update Irisin, then try again.",
            )
        }
        guard Self.sameRoot(info.installRoot, paths.installRoot) else {
            throw ApelinError(
                .unavailable,
                "Irisin installs to \(info.installRoot), but Apelin is installed in \(paths.installRoot). Make sure Apelin and Irisin are installed in the same location, then try again.",
            )
        }
        checkedService = true
    }

    /// Why a transaction could not be handed to irisind (a resumed one is
    /// handed over with no handshake first): when irisind stayed away, the
    /// cause as for a failed handshake; anything else in its own words.
    private func submissionFailure(_ error: Error) -> String {
        guard let failure = error as? InstallServiceError, failure.isTransient else {
            return Self.message(error)
        }
        return diagnosis.problem(after: failure.code, packages: packages).message
    }

    /// After a transaction that never got past Irisin's `preparing` phase
    /// failed: who holds the package database now, as the sentence that
    /// goes before Irisin's own words; nil when nobody does.
    private func databaseBusy() -> String? {
        let holders = diagnosis.lockHolders()
        guard let sentence = PackageDatabaseLock.sentence(holders) else { return nil }
        NSLog("apelind-session: the package database is held by %@", String(describing: holders))
        return sentence
    }

    private static func sameRoot(_ a: String, _ b: String) -> Bool {
        (CanonicalPath.resolve(a) ?? a) == (CanonicalPath.resolve(b) ?? b)
    }

    /// Copies `source` into `staged` (a new file root owns), hashing as it
    /// goes; answers the copy's digest. The source must be a regular file
    /// whose open descriptor still lies inside the data folder.
    private func stage(from source: String, to staged: URL, descriptor: OwnedDescriptor? = nil) throws -> String {
        guard !CanonicalPath.containsNUL(source) else { throw ApelinError(.badRequest, "the path contains a NUL byte") }
        let input = descriptor.map { fcntl($0.rawValue, F_DUPFD_CLOEXEC, 64) } ?? open(source, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw ApelinError(.notFound, "\(source): \(String(cString: strerror(errno)))") }
        defer { close(input) }
        // Where the descriptor actually is, after every link in the path was
        // followed: a mobile-writable folder swapped for a link cannot send
        // the host to read another file.
        if descriptor == nil {
            guard let opened = FileScopes.descriptorPath(input), let folder = CanonicalPath.resolve(paths.dataFolder),
                  CanonicalPath.isCanonical(opened, inside: folder) else {
                throw ApelinError(.denied, "an artifact lives inside ~/Documents/dev.openminis.devkit")
            }
        } else if fcntl(input, F_GETFL) & O_ACCMODE != O_RDONLY {
            throw ApelinError(.denied, "附件输入必须以只读描述符提交。")
        }
        var metadata = stat()
        guard fstat(input, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
            throw ApelinError(.badRequest, "\(source) is not a regular file")
        }
        guard metadata.st_size > 0, Int64(metadata.st_size) <= Self.maximumPackageBytes else {
            throw ApelinError(.badRequest, "a package must be 1 byte to \(Self.maximumPackageBytes >> 30) GiB")
        }
        try FileManager.default.createDirectory(
            at: paths.staging,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700],
        )
        let output = open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw ApelinError(.internal, "staging: \(String(cString: strerror(errno)))") }
        defer { close(output) }
        var hash = SHA256()
        let size = 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        var offset: off_t = 0
        while true {
            let count = pread(input, buffer, size, offset)
            if count < 0, errno == EINTR {
                continue
            }
            guard count >= 0 else {
                throw ApelinError(.internal, "reading \(source): \(String(cString: strerror(errno)))")
            }
            if count == 0 {
                break
            }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
            var written = 0
            while written < count {
                let result = write(output, buffer.advanced(by: written), count - written)
                if result < 0, errno == EINTR {
                    continue
                }
                guard result > 0 else { throw ApelinError(.internal, "staging: \(String(cString: strerror(errno)))") }
                written += result
            }
            offset += off_t(count)
            guard Int64(offset) <= Self.maximumPackageBytes else {
                throw ApelinError(.badRequest, "a package is at most \(Self.maximumPackageBytes >> 30) GiB")
            }
        }
        var after = stat()
        guard fstat(input, &after) == 0, after.st_size == metadata.st_size,
              after.st_dev == metadata.st_dev, after.st_ino == metadata.st_ino,
              after.st_mtimespec.tv_sec == metadata.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == metadata.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == metadata.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == metadata.st_ctimespec.tv_nsec else {
            throw ApelinError(.conflict, "安装附件在校验期间改变，未提交安装。")
        }
        guard fsync(output) == 0 else { throw ApelinError(.internal, "staging: \(String(cString: strerror(errno)))") }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func readControl(_ staged: URL) throws -> DebControlPeek.Control? {
        let descriptor = open(staged.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw ApelinError(.internal, "The package to install could not be found. Install it again.")
        }
        defer { close(descriptor) }
        do {
            return try DebControlPeek.read(descriptor: descriptor)
        } catch DebControlPeek.Failure.notADebian {
            throw ApelinError(.badRequest, "the artifact is not a Debian package")
        } catch {
            return nil
        }
    }

    /// `toolchain-<id>` → `<id>` (lowercase letters, digits, `.` and `-`).
    static func toolchainID(_ artifactID: String) -> String? {
        guard artifactID.hasPrefix("toolchain-") else { return nil }
        let id = String(artifactID.dropFirst(10))
        guard !id.isEmpty,
              id.count <= 128,
              !id.hasPrefix("."),
              id.utf8.allSatisfy({
                  (48 ... 57).contains($0) || (97 ... 122).contains($0) || (65 ... 90).contains($0)
                      || $0 == 45 || $0 == 46
              })
        else { return nil }
        return id.lowercased()
    }

    private static func receipt(_ status: InstallTransactionStatus) -> InstallationRecord.Receipt {
        InstallationRecord.Receipt(
            state: status.state.rawValue,
            exitStatus: status.exitStatus,
            packageID: status.packageID,
            version: status.version,
            failure: status.failure,
            failureText: status.failureText,
            finishedAt: Date(),
        )
    }

    private static func payload(_ event: InstallTransactionEvent) -> JSONValue {
        var fields: [String: JSONValue] = [
            "seq": .number(Double(event.sequence)),
            "kind": .string(event.kind),
            "text": .string(event.text),
        ]
        if let value = event.phase {
            fields["phase"] = .string(value)
        }
        if let value = event.step {
            fields["step"] = .string(value)
        }
        if let value = event.packageID {
            fields["package"] = .string(value)
        }
        if let value = event.version {
            fields["version"] = .string(value)
        }
        if let value = event.completed {
            fields["done"] = .number(Double(value))
        }
        if let value = event.total {
            fields["total"] = .number(Double(value))
        }
        if let value = event.exitStatus {
            fields["exit"] = .number(Double(value))
        }
        if let value = event.problem {
            fields["problem"] = .string(value)
        }
        return .object(fields)
    }

    private static func message(_ error: Error) -> String {
        if let error = error as? ApelinError {
            return error.message.isEmpty ? error.code.rawValue : error.message
        }
        if let error = error as? InstallServiceError {
            return error.message.isEmpty ? error.description : error.message
        }
        return String(describing: error)
    }
}
