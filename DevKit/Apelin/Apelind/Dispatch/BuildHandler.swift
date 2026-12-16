import ApelinProtocol

/// Builds, served by apelin-build. One process per build is the plan;
/// pass a per-build `instance` to `startTask` when the worker is ready for it.
enum BuildHandler: DomainHandler {
    static func handle(_ request: HostRequest, host: SessionHost) async -> HostReply {
        switch request.operation {
        case .buildStart:
            return await host.startTask(request, kind: .build, role: .build, resumable: true)
        case .buildAttach:
            return await host.attach(request, BuildAttachRequest.self)
        case .buildCancel:
            do {
                let cancel = try request.decode(BuildCancelRequest.self)
                if await host.registry.record(cancel.taskID)?.kind == .install {
                    throw ApelinError(.denied, "Irisin事务提交后不可由停止观察撤销；请buildAttach核对原结果。")
                }
            } catch { return request.fail(error) }
            return await host.cancel(request, BuildCancelRequest.self)
        default:
            return request.fail(ApelinError(.badRequest, "\(request.operation.rawValue) is not a build operation"))
        }
    }
}
