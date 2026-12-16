import ApelinProtocol

/// Agent tool extensions, started by the host from their installed manifests
/// as mobile (Session/ToolHost). A session is its opener's.
enum ToolHostHandler: DomainHandler {
    static func handle(_ request: HostRequest, host: SessionHost) async -> HostReply {
        switch request.operation {
        case .toolHostOpen:
            return await request.serve(ToolHostOpenRequest.self) { open in
                try await host.toolHosts.open(open, caller: request.caller)
            }
        case .toolHostCall:
            // Files go both ways as descriptors beside the envelope. Before the
            // session copies anything, the Minis slot policy is applied here:
            // a slot is a descriptor index only, each index names one
            // descriptor once, and every descriptor is checked with fstat
            // (S_IFREG, not a symlink, at most 50 MiB) so nothing is relayed
            // for a file the app should not have offered.
            do {
                let call = try request.decode(ToolHostCallRequest.self)
                try checkMinisSlots(call, descriptors: request.descriptors)
                let (response, descriptors) = try await host.toolHosts.call(
                    call,
                    descriptors: request.descriptors,
                    caller: request.caller,
                )
                return (.success(request.requestID, response), descriptors)
            } catch {
                return request.fail(error)
            }
        case .toolHostClose:
            return await request.serve(ToolHostCloseRequest.self) { close in
                try await host.toolHosts.close(close, caller: request.caller)
            }
        default:
            return request.fail(ApelinError(.badRequest, "\(request.operation.rawValue) is not a toolhost operation"))
        }
    }

    /// The Minis dynamic-extension byte channel: the tool's JSON names slots
    /// (`{"index":0}`, `{"index":1}` …) and nothing else — no path, no session
    /// id, no host path, no container URL, no authorization field ever reaches
    /// the host, because `ToolHostAttachmentSlot` can only carry a
    /// `DescriptorSlot` index. A slot that names no descriptor this request
    /// carries, or one another slot already named, is refused; then each named
    /// descriptor is fstat-checked against the 50 MiB input bound. No path is
    /// opened here: the bytes come from the descriptor the app already opened
    /// read-only in its own routed session directory.
    private static func checkMinisSlots(_ call: ToolHostCallRequest, descriptors: [OwnedDescriptor]) throws {
        guard call.attachments.count <= min(ToolHostCallRequest.maximumAttachments, ToolHostBytesLimits.maximumSlots) else {
            throw ApelinError(.badRequest, "a call names at most \(ToolHostBytesLimits.maximumSlots) attachment slots")
        }
        var named = Set<Int>()
        for slot in call.attachments {
            let index = slot.descriptor.index
            guard index >= 0, descriptors.indices.contains(index) else {
                throw ApelinError(
                    .badRequest,
                    "attachment slot \(index) names no descriptor this request carries",
                )
            }
            guard named.insert(index).inserted else {
                throw ApelinError(.badRequest, "attachment slot \(index) is named more than once")
            }
            _ = try AttachmentCopies.validateMinisInput(
                descriptors[index].rawValue,
                maximumBytes: ToolHostBytesLimits.inputBytes,
            )
        }
    }
}
